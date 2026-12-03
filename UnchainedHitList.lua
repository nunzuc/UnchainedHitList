local ADDON_NAME = "UnchainedHitList"
local PREFIX = "UHL_V1"

if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then
    C_ChatInfo.RegisterAddonMessagePrefix(PREFIX)
end

-- Globale Tastaturbelegungs-Texte (für WoW Keybindings-Menü)
BINDING_HEADER_UNCHAINEDHITLIST = "Unchained Hit List"
BINDING_NAME_UHL_ADD_TARGET = "Aktuelles Ziel auf Hit List setzen"
BINDING_NAME_UHL_TOGGLE_UI = "Hit-List-Fenster öffnen/schließen"

local frame = CreateFrame("Frame")
local lastAlert = {}
local ALERT_COOLDOWN = 15
local debugMode = false
local lastSyncTime = 0
local mainWindow = nil
local RefreshListUI -- Vorwärtsdeklaration

local syncSummary = {
    timer = nil,
    senders = {},
    added = 0,
    removed = 0,
    receivedAny = false,
}

local function NormalizeName(rawName)
    if not rawName or rawName == "" then return nil end
    local shortName = strsplit("-", rawName)
    shortName = strtrim(shortName)
    if shortName == "" then return nil end
    return shortName:sub(1, 1):upper() .. shortName:sub(2):lower()
end

local function Print(msg)
    DEFAULT_CHAT_FRAME:AddMessage("|cffff3333[Unchained Hit List]|r " .. msg)
end

local function Debug(msg)
    if debugMode then
        DEFAULT_CHAT_FRAME:AddMessage("|cff8888ff[UHL-Debug]|r " .. msg)
    end
end

local function FlushSyncSummary()
    syncSummary.timer = nil
    if not syncSummary.receivedAny then return end

    local senderList = {}
    for s in pairs(syncSummary.senders) do
        table.insert(senderList, s)
    end
    table.sort(senderList)

    local senderText = (#senderList > 0) and (" von |cffffcc00" .. table.concat(senderList, ", ") .. "|r") or ""
    local details = {}

    if syncSummary.added > 0 then
        table.insert(details, string.format("|cff00ff00+%d hinzugefügt|r", syncSummary.added))
    end
    if syncSummary.removed > 0 then
        table.insert(details, string.format("|cffff6666-%d entfernt|r", syncSummary.removed))
    end

    if #details > 0 then
        Print(string.format("Mit der Gilde gesynct%s (%s).", senderText, table.concat(details, ", ")))
    else
        Print(string.format("Mit der Gilde gesynct%s (bereits auf dem neuesten Stand).", senderText))
    end

    syncSummary.senders = {}
    syncSummary.added = 0
    syncSummary.removed = 0
    syncSummary.receivedAny = false
end

local function QueueSyncSummary(senderName, deltaAdded, deltaRemoved)
    syncSummary.receivedAny = true
    if senderName then
        syncSummary.senders[senderName] = true
    end
    syncSummary.added = syncSummary.added + (deltaAdded or 0)
    syncSummary.removed = syncSummary.removed + (deltaRemoved or 0)

    if syncSummary.timer then
        syncSummary.timer:Cancel()
    end
    syncSummary.timer = C_Timer.NewTimer(0.4, FlushSyncSummary)
end

local function SendSyncMessage(payload)
    if not IsInGuild() then
        Debug("Nicht in einer Gilde - Versand abgebrochen.")
        return
    end
    Debug("Sende: " .. payload)
    C_ChatInfo.SendAddonMessage(PREFIX, payload, "GUILD")
end

-- Zentrale Add-Logik (für Chat, Target, Keybind & UI)
local function AddTargetToHitList(rawName, rawReason)
    local name = NormalizeName(rawName)
    if not name then
        Print("Bitte einen gültigen Spielernamen angeben.")
        return
    end
    local reason = (rawReason and strtrim(rawReason) ~= "") and strtrim(rawReason) or "Kein Grund angegeben"
    local now = time()
    local me = NormalizeName(UnitName("player"))

    UnchainedHitListDB.removed[name] = nil
    UnchainedHitListDB.list[name] = { reason = reason, by = me, ts = now }
    Print(string.format("|cffffcc00%s|r auf die Hit List gesetzt (%s).", name, reason))

    local safeReason = reason:gsub("[|;]", "/")
    SendSyncMessage(string.format("ADD|%s|%s|%s|%d", name, safeReason, me, now))

    if RefreshListUI then RefreshListUI() end
end

-- Schnelle Hilfsfunktion: Aktuelles Ziel hinzufügen
local function AddCurrentTarget(customReason, sourceLabel)
    if not UnitExists("target") or not UnitIsPlayer("target") then
        Print("Kein gültiger Spieler im Ziel.")
        return
    end
    if UnitIsFriend("player", "target") then
        Print("Verbündete Spieler können nicht hinzugefügt werden.")
        return
    end
    local reason = (customReason and strtrim(customReason) ~= "") and strtrim(customReason)
        or (sourceLabel or "Schnell-Markierung auf Ziel")
    AddTargetToHitList(UnitName("target"), reason)
end

-- Globale Funktionen für Keybindings.xml / Tastaturbelegung
function UHL_QuickAddTarget()
    AddCurrentTarget(nil, "Per Tastenkürzel markiert")
end

-- Zentrale Remove-Logik (für Chat & UI)
local function RemoveTargetFromHitList(rawName)
    local name = NormalizeName(rawName)
    if not name then return end
    local now = time()

    UnchainedHitListDB.list[name] = nil
    UnchainedHitListDB.removed[name] = now
    Print(string.format("|cff00ff00%s|r von der Hit List entfernt.", name))
    SendSyncMessage(string.format("DEL|%s|%d", name, now))

    if RefreshListUI then RefreshListUI() end
end

-- Eingehenden Sync anwenden (Add)
local function ApplyAdd(name, reason, addedBy, timestamp, sourceSender)
    name = NormalizeName(name)
    if not name then return false end

    reason = (reason and reason ~= "") and reason or "Kein Grund angegeben"
    addedBy = addedBy or "?"
    timestamp = tonumber(timestamp) or time()

    local removedTs = UnchainedHitListDB.removed[name]
    if removedTs and (removedTs + 60) >= timestamp then
        Debug("Ignoriere ADD für " .. name .. " (bereits gelöscht).")
        return false
    end

    local existing = UnchainedHitListDB.list[name]
    local isNewOrChanged = (not existing) or (existing.reason ~= reason) or ((existing.ts or 0) < timestamp)

    if existing and existing.ts and existing.ts >= timestamp then
        return false
    end

    UnchainedHitListDB.list[name] = {
        reason = reason,
        by = addedBy,
        ts = timestamp,
    }
    UnchainedHitListDB.removed[name] = nil

    if sourceSender then
        QueueSyncSummary(sourceSender, isNewOrChanged and 1 or 0, 0)
    end
    if RefreshListUI then RefreshListUI() end
    return true
end

-- Eingehenden Sync anwenden (Remove)
local function ApplyRemove(name, timestamp, sourceSender)
    name = NormalizeName(name)
    if not name then return false end

    timestamp = tonumber(timestamp) or time()

    local existing = UnchainedHitListDB.list[name]
    if existing and existing.ts and existing.ts > (timestamp + 60) then
        Debug("Ignoriere DEL für " .. name .. " (neuerer Eintrag vorhanden).")
        return false
    end

    local hadEntry = (UnchainedHitListDB.list[name] ~= nil)
    UnchainedHitListDB.list[name] = nil

    local prevRemoved = UnchainedHitListDB.removed[name] or 0
    if timestamp > prevRemoved then
        UnchainedHitListDB.removed[name] = timestamp
    end

    if sourceSender then
        QueueSyncSummary(sourceSender, 0, hadEntry and 1 or 0)
    end
    if RefreshListUI then RefreshListUI() end
    return true
end

-- Komplette Datenbank gebündelt senden
local function BroadcastFullSync()
    if not IsInGuild() then return end

    local queue = {}
    local buffer = ""

    for name, data in pairs(UnchainedHitListDB.list) do
        local safeReason = (data.reason or ""):gsub("[|;]", "/")
        local safeBy = (data.by or "?"):gsub("[|;]", "")
        local entry = string.format("A|%s|%s|%s|%d", name, safeReason, safeBy, data.ts or 0)

        if #buffer + #entry + 1 > 220 then
            table.insert(queue, buffer)
            buffer = entry
        else
            buffer = (buffer == "") and entry or (buffer .. ";" .. entry)
        end
    end

    for name, ts in pairs(UnchainedHitListDB.removed) do
        local entry = string.format("D|%s|%d", name, ts or 0)
        if #buffer + #entry + 1 > 220 then
            table.insert(queue, buffer)
            buffer = entry
        else
            buffer = (buffer == "") and entry or (buffer .. ";" .. entry)
        end
    end

    if buffer ~= "" then
        table.insert(queue, buffer)
    end

    for i, packet in ipairs(queue) do
        C_Timer.After((i - 1) * 0.35, function()
            SendSyncMessage("BULK:" .. packet)
        end)
    end
end

-- Einheit prüfen und Alarm auslösen
local function CheckUnit(unit)
    if not UnitExists(unit) or not UnitIsPlayer(unit) then return end
    if UnitIsFriend("player", unit) then return end

    local name = NormalizeName(UnitName(unit))
    if not name or not UnchainedHitListDB.list[name] then return end

    local now = GetTime()
    if lastAlert[name] and (now - lastAlert[name]) < ALERT_COOLDOWN then
        return
    end
    lastAlert[name] = now

    local info = UnchainedHitListDB.list[name]
    local warningText = string.format("HIT LIST: %s (%s)", name:upper(), info.reason)

    RaidNotice_AddMessage(RaidWarningFrame, warningText, ChatTypeInfo["RAID_WARNING"])
    PlaySound(SOUNDKIT.RAID_WARNING, "Master")
    Print(string.format("|cffff0000ALARM!|r %s gesichtet! Grund: |cffffcc00%s|r (von %s)", name, info.reason, info.by))
end

-- ============================================================================
-- HAUPTFENSTER (UI)
-- ============================================================================
local function CreateMainWindow()
    if mainWindow then return mainWindow end

    local f = CreateFrame("Frame", "UnchainedHitListMainFrame", UIParent, "BasicFrameTemplateWithInset")
    f:SetSize(440, 420)
    f:SetPoint("CENTER")
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    f:SetFrameStrata("DIALOG")
    f:Hide()

    tinsert(UISpecialFrames, "UnchainedHitListMainFrame")

    f.TitleText:SetText("Unchained Hit List")

    local nameLabel = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    nameLabel:SetPoint("TOPLEFT", 18, -34)
    nameLabel:SetText("Spielername:")

    local nameBox = CreateFrame("EditBox", nil, f, "InputBoxTemplate")
    nameBox:SetSize(130, 22)
    nameBox:SetPoint("TOPLEFT", 20, -48)
    nameBox:SetAutoFocus(false)

    local reasonLabel = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    reasonLabel:SetPoint("TOPLEFT", 162, -34)
    reasonLabel:SetText("Grund:")

    local reasonBox = CreateFrame("EditBox", nil, f, "InputBoxTemplate")
    reasonBox:SetSize(252, 22)
    reasonBox:SetPoint("TOPLEFT", 164, -48)
    reasonBox:SetAutoFocus(false)

    local addBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    addBtn:SetSize(130, 24)
    addBtn:SetPoint("TOPLEFT", 16, -76)
    addBtn:SetText("Hinzufügen")
    addBtn:SetScript("OnClick", function()
        local n = nameBox:GetText()
        local r = reasonBox:GetText()
        if n and strtrim(n) ~= "" then
            AddTargetToHitList(n, r)
            nameBox:SetText("")
            reasonBox:SetText("")
            nameBox:ClearFocus()
            reasonBox:ClearFocus()
        else
            Print("Bitte zuerst einen Spielernamen eingeben.")
        end
    end)

    nameBox:SetScript("OnEnterPressed", function() addBtn:Click() end)
    reasonBox:SetScript("OnEnterPressed", function() addBtn:Click() end)

    local targetBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    targetBtn:SetSize(150, 24)
    targetBtn:SetPoint("LEFT", addBtn, "RIGHT", 8, 0)
    targetBtn:SetText("Ziel übernehmen")
    targetBtn:SetScript("OnClick", function()
        AddCurrentTarget(reasonBox:GetText(), "Per Button auf Ziel markiert")
        reasonBox:SetText("")
        reasonBox:ClearFocus()
    end)

    local syncBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    syncBtn:SetSize(116, 24)
    syncBtn:SetPoint("LEFT", targetBtn, "RIGHT", 8, 0)
    syncBtn:SetText("Gilden-Sync")
    syncBtn:SetScript("OnClick", function()
        BroadcastFullSync()
        SendSyncMessage("REQ")
        Print("Synchronisation an die Gilde gesendet.")
    end)

    local scrollFrame = CreateFrame("ScrollFrame", nil, f, "UIPanelScrollFrameTemplate")
    scrollFrame:SetPoint("TOPLEFT", 16, -110)
    scrollFrame:SetPoint("BOTTOMRIGHT", -36, 44)

    local content = CreateFrame("Frame", nil, scrollFrame)
    content:SetSize(380, 250)
    scrollFrame:SetScrollChild(content)

    local rowPool = {}

    RefreshListUI = function()
        if not f:IsShown() then return end

        for _, row in ipairs(rowPool) do
            row:Hide()
        end

        local sortedNames = {}
        for name in pairs(UnchainedHitListDB.list) do
            table.insert(sortedNames, name)
        end
        table.sort(sortedNames)

        local yOffset = 0
        for idx, name in ipairs(sortedNames) do
            local info = UnchainedHitListDB.list[name]
            local row = rowPool[idx]

            if not row then
                row = CreateFrame("Frame", nil, content)
                row:SetSize(380, 26)

                row.bg = row:CreateTexture(nil, "BACKGROUND")
                row.bg:SetAllPoints()
                row.bg:SetColorTexture(1, 1, 1, (idx % 2 == 0) and 0.06 or 0.02)

                row.delBtn = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
                row.delBtn:SetSize(24, 20)
                row.delBtn:SetPoint("RIGHT", -4, 0)
                row.delBtn:SetText("X")

                row.text = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
                row.text:SetPoint("LEFT", 6, 0)
                row.text:SetPoint("RIGHT", row.delBtn, "LEFT", -6, 0)
                row.text:SetJustifyH("LEFT")

                rowPool[idx] = row
            end

            row:SetPoint("TOPLEFT", 0, -yOffset)
            row.text:SetText(string.format("|cffffcc00%s|r - %s |cff888888(von %s)|r", name, info.reason, info.by))
            row.delBtn:SetScript("OnClick", function()
                RemoveTargetFromHitList(name)
            end)
            row:Show()

            yOffset = yOffset + 28
        end

        content:SetHeight(math.max(yOffset, 250))
    end

    local chatListBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    chatListBtn:SetSize(120, 24)
    chatListBtn:SetPoint("BOTTOMLEFT", 16, 12)
    chatListBtn:SetText("In Chat posten")
    chatListBtn:SetScript("OnClick", function()
        SlashCmdList["UNCHAINEDHITLIST"]("list")
    end)

    local clearBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    clearBtn:SetSize(120, 24)
    clearBtn:SetPoint("LEFT", chatListBtn, "RIGHT", 8, 0)
    clearBtn:SetText("Liste leeren")
    clearBtn:SetScript("OnClick", function()
        StaticPopupDialogs["UHL_CONFIRM_CLEAR"] = {
            text = "Möchtest du deine lokale Unchained Hit List wirklich komplett leeren?",
            button1 = "Ja, leeren",
            button2 = "Abbrechen",
            OnAccept = function()
                UnchainedHitListDB.list = {}
                UnchainedHitListDB.removed = {}
                Print("Lokale Datenbank komplett geleert.")
                RefreshListUI()
            end,
            timeout = 0,
            whileDead = true,
            hideOnEscape = true,
        }
        StaticPopup_Show("UHL_CONFIRM_CLEAR")
    end)

    local debugBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    debugBtn:SetSize(110, 24)
    debugBtn:SetPoint("LEFT", clearBtn, "RIGHT", 8, 0)
    debugBtn:SetText("Debug: AUS")
    debugBtn:SetScript("OnClick", function(self)
        debugMode = not debugMode
        self:SetText("Debug: " .. (debugMode and "AN" or "AUS"))
        Print("Debug-Modus: " .. (debugMode and "|cff00ff00AN|r" or "|cffff0000AUS|r"))
    end)

    f:SetScript("OnShow", RefreshListUI)
    mainWindow = f
    return f
end

function UHL_ToggleMainWindow()
    local win = CreateMainWindow()
    if win:IsShown() then
        win:Hide()
    else
        win:Show()
    end
end

-- ============================================================================
-- RECHTSKLICK-MENÜ (UNIT POPUP)
-- ============================================================================
local function SetupUnitPopup()
    if Menu and Menu.ModifyMenu then
        local function AddMenuOption(owner, rootDescription, contextData)
            local name = contextData and contextData.name
            if not name then
                local unit = contextData and contextData.unit
                if unit and UnitExists(unit) and UnitIsPlayer(unit) and not UnitIsFriend("player", unit) then
                    name = UnitName(unit)
                end
            end
            if name and NormalizeName(name) ~= NormalizeName(UnitName("player")) then
                rootDescription:CreateButton("|cffff3333Auf Unchained Hit List setzen|r", function()
                    AddTargetToHitList(name, "Per Rechtsklick-Menü markiert")
                end)
            end
        end

        for _, menuTag in ipairs({ "MENU_UNIT_PLAYER", "MENU_UNIT_ENEMY_PLAYER", "MENU_CHAT_ROSTER", "MENU_UNIT_FRIEND" }) do
            pcall(Menu.ModifyMenu, menuTag, AddMenuOption)
        end
    end
end

-- ============================================================================
-- MINIMAP BUTTON
-- ============================================================================
local function CreateMinimapButton()
    local btn = CreateFrame("Button", "UnchainedHitListMinimapButton", Minimap)
    btn:SetSize(32, 32)
    btn:SetFrameStrata("MEDIUM")
    btn:SetFrameLevel(8)
    btn:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

    local overlay = btn:CreateTexture(nil, "OVERLAY")
    overlay:SetSize(53, 53)
    overlay:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    overlay:SetPoint("TOPLEFT")

    local icon = btn:CreateTexture(nil, "BACKGROUND")
    icon:SetSize(20, 20)
    icon:SetTexture("Interface\\TargetingFrame\\UI-RaidTargetingIcon_8")
    icon:SetPoint("CENTER", 0, 1)

    local function UpdatePosition()
        local angle = math.rad(UnchainedHitListDB.minimapAngle or 220)
        local radius = 80
        local x = math.cos(angle) * radius
        local y = math.sin(angle) * radius
        btn:SetPoint("CENTER", Minimap, "CENTER", x, y)
    end

    btn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    btn:RegisterForDrag("LeftButton")

    btn:SetScript("OnDragStart", function(self)
        self:SetScript("OnUpdate", function()
            local mx, my = Minimap:GetCenter()
            local cx, cy = GetCursorPosition()
            local scale = Minimap:GetEffectiveScale()
            cx, cy = cx / scale, cy / scale
            local angle = math.deg(math.atan2(cy - my, cx - mx))
            UnchainedHitListDB.minimapAngle = angle
            btn:ClearAllPoints()
            UpdatePosition()
        end)
    end)

    btn:SetScript("OnDragStop", function(self)
        self:SetScript("OnUpdate", nil)
    end)

    btn:SetScript("OnClick", function(_, button)
        if button == "LeftButton" then
            UHL_ToggleMainWindow()
        elseif button == "RightButton" then
            AddCurrentTarget(nil, "Per Minimap-Klick hinzugefügt")
        end
    end)

    btn:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:AddLine("|cffff3333Unchained Hit List|r")
        GameTooltip:AddLine("|cffffffffLinksklick:|r Fenster öffnen/schließen", 0.8, 0.8, 0.8)
        GameTooltip:AddLine("|cffffffffRechtsklick:|r Aktuelles Ziel auf Hit List setzen", 0.8, 0.8, 0.8)
        GameTooltip:AddLine("|cffffffffZiehen:|r Button verschieben", 0.6, 0.6, 0.6)
        GameTooltip:Show()
    end)

    btn:SetScript("OnLeave", function()
        GameTooltip:Hide()
    end)

    UpdatePosition()
end

-- ============================================================================
-- EVENTS & SLASH COMMANDS
-- ============================================================================
frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:RegisterEvent("CHAT_MSG_ADDON")
frame:RegisterEvent("PLAYER_TARGET_CHANGED")
frame:RegisterEvent("UPDATE_MOUSEOVER_UNIT")
frame:RegisterEvent("NAME_PLATE_UNIT_ADDED")

frame:SetScript("OnEvent", function(_, event, arg1, arg2, arg3, arg4)
    if event == "ADDON_LOADED" and arg1 == ADDON_NAME then
        UnchainedHitListDB = UnchainedHitListDB or {}
        UnchainedHitListDB.list = UnchainedHitListDB.list or {}
        UnchainedHitListDB.removed = UnchainedHitListDB.removed or {}
        UnchainedHitListDB.minimapAngle = UnchainedHitListDB.minimapAngle or 220
        CreateMinimapButton()
        SetupUnitPopup()

    elseif event == "PLAYER_ENTERING_WORLD" then
        C_Timer.After(5, function()
            if IsInGuild() then
                SendSyncMessage("REQ")
            end
        end)

    elseif event == "CHAT_MSG_ADDON" then
        local prefix, message, channel, sender = arg1, arg2, arg3, arg4
        if prefix ~= PREFIX or channel ~= "GUILD" then return end

        local myName = NormalizeName(UnitName("player"))
        local senderName = NormalizeName(sender)
        if not senderName or senderName == myName then return end

        Debug("Empfangen von " .. senderName .. ": " .. message)

        if message == "REQ" then
            if (GetTime() - lastSyncTime) > 5 then
                lastSyncTime = GetTime()
                BroadcastFullSync()
            end

        elseif message:sub(1, 5) == "BULK:" then
            local body = message:sub(6)
            for chunk in string.gmatch(body, "[^;]+") do
                local cmd, p1, p2, p3, p4 = strsplit("|", chunk)
                if cmd == "A" then
                    ApplyAdd(p1, p2, p3, p4, senderName)
                elseif cmd == "D" then
                    ApplyRemove(p1, p2, senderName)
                end
            end

        else
            local cmd, p1, p2, p3, p4 = strsplit("|", message)
            if cmd == "ADD" then
                ApplyAdd(p1, p2, p3, p4, senderName)
            elseif cmd == "DEL" then
                ApplyRemove(p1, p2, senderName)
            end
        end

    elseif event == "PLAYER_TARGET_CHANGED" then
        CheckUnit("target")

    elseif event == "UPDATE_MOUSEOVER_UNIT" then
        CheckUnit("mouseover")

    elseif event == "NAME_PLATE_UNIT_ADDED" then
        CheckUnit(arg1)
    end
end)

-- Schneller Ziel-Befehl: /uhlt [optionaler Grund]
SLASH_UNCHAINEDHITLIST_TARGET1 = "/uhlt"
SlashCmdList["UNCHAINEDHITLIST_TARGET"] = function(input)
    local reason = strtrim(input or "")
    AddCurrentTarget(reason ~= "" and reason or nil, "Per /uhlt markiert")
end

-- Hauptbefehl: /uhl
SLASH_UNCHAINEDHITLIST1 = "/uhl"
SlashCmdList["UNCHAINEDHITLIST"] = function(input)
    local cmd, rest = strsplit(" ", strtrim(input), 2)
    cmd = (cmd or ""):lower()

    if cmd == "" or cmd == "ui" or cmd == "show" then
        UHL_ToggleMainWindow()

    elseif cmd == "add" then
        if not rest or rest == "" then
            Print("Nutzung: /uhl add Spielername Grund")
            return
        end
        local name, reason = strsplit(" ", strtrim(rest), 2)
        AddTargetToHitList(name, reason)

    elseif cmd == "target" or cmd == "t" then
        AddCurrentTarget(rest, "Per /uhl target markiert")

    elseif cmd == "remove" or cmd == "del" then
        if not rest or rest == "" then
            Print("Nutzung: /uhl remove Spielername")
            return
        end
        RemoveTargetFromHitList(rest)

    elseif cmd == "list" then
        Print("Aktuelle Unchained Hit List:")
        local count = 0
        for name, info in pairs(UnchainedHitListDB.list) do
            count = count + 1
            DEFAULT_CHAT_FRAME:AddMessage(string.format(" - |cffffcc00%s|r: %s |cff888888(von %s)|r", name, info.reason, info.by))
        end
        if count == 0 then
            DEFAULT_CHAT_FRAME:AddMessage(" (Liste ist leer)")
        end

    elseif cmd == "sync" then
        BroadcastFullSync()
        SendSyncMessage("REQ")
        Print("Synchronisation an die Gilde gesendet.")

    elseif cmd == "clear" then
        UnchainedHitListDB.list = {}
        UnchainedHitListDB.removed = {}
        Print("Lokale Datenbank komplett geleert.")
        if RefreshListUI then RefreshListUI() end

    elseif cmd == "debug" then
        debugMode = not debugMode
        Print("Debug-Modus: " .. (debugMode and "|cff00ff00AN|r" or "|cffff0000AUS|r"))

    else
        Print("Befehle:")
        DEFAULT_CHAT_FRAME:AddMessage(" /uhlt [Grund] - Aktuelles Ziel blitzschnell hinzufügen")
        DEFAULT_CHAT_FRAME:AddMessage(" /uhl - Öffnet das Hit-List-Fenster")
        DEFAULT_CHAT_FRAME:AddMessage(" /uhl add <Name> <Grund> - Spieler hinzufügen")
        DEFAULT_CHAT_FRAME:AddMessage(" /uhl target <Grund> - Aktuelles Ziel hinzufügen")
        DEFAULT_CHAT_FRAME:AddMessage(" /uhl remove <Name> - Spieler entfernen")
        DEFAULT_CHAT_FRAME:AddMessage(" /uhl list - Liste im Chat anzeigen")
        DEFAULT_CHAT_FRAME:AddMessage(" /uhl sync - Manuellen Gilden-Abgleich anstoßen")
        DEFAULT_CHAT_FRAME:AddMessage(" /uhl clear - Lokale Liste komplett leeren")
        DEFAULT_CHAT_FRAME:AddMessage(" /uhl debug - Sync-Meldungen im Chat anzeigen")
    end
end