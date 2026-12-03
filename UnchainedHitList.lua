local ADDON_NAME = "UnchainedHitList"
local PREFIX = "UHL_V1"

if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then
    C_ChatInfo.RegisterAddonMessagePrefix(PREFIX)
end

BINDING_HEADER_UNCHAINEDHITLIST = "Unchained Hit List"
BINDING_NAME_UHL_ADD_TARGET = "Aktuelles Ziel auf Hit List setzen"
BINDING_NAME_UHL_TOGGLE_UI = "Hit-List-Fenster öffnen/schließen"

local frame = CreateFrame("Frame")
local lastAlert = {}
local ALERT_COOLDOWN = 15
local debugMode = false
local lastSyncTime = 0
local mainWindow = nil
local RefreshListUI

-- Nur beim eigenen Login genau eine zusammenfassende Chat-Meldung ausgeben
local ownLoginSyncPending = false
local ownLoginSyncTimer = nil
local loginSyncStats = { added = 0, removed = 0, anyPacket = false }

local CLASS_COLORS = {
    WARRIOR = "C79C6E",
    PALADIN = "F58CBA",
    HUNTER = "ABD473",
    ROGUE = "FFF569",
    PRIEST = "FFFFFF",
    DEATHKNIGHT = "C41F3B",
    SHAMAN = "0070DE",
    MAGE = "69CCF0",
    WARLOCK = "9482C9",
    MONK = "00FF96",
    DRUID = "FF7D0A",
    DEMONHUNTER = "A330C9",
    EVOKER = "33937F",
}

-- UTF-8 sicher behandeln: Realm-Suffix abtrennen, Kyrillisch & Akzente erhalten
local function NormalizeName(rawName)
    if not rawName or rawName == "" then return nil end
    local shortName = strsplit("-", rawName)
    shortName = strtrim(shortName)
    if shortName == "" then return nil end
    return shortName
end

local function Print(msg)
    DEFAULT_CHAT_FRAME:AddMessage("|cffff3333[Unchained Hit List]|r " .. msg)
end

local function Debug(msg)
    if debugMode then
        DEFAULT_CHAT_FRAME:AddMessage("|cff8888ff[UHL-Debug]|r " .. msg)
    end
end

local function SendSyncMessage(payload)
    if not IsInGuild() then
        Debug("Nicht in einer Gilde - Versand abgebrochen.")
        return
    end
    Debug("Sende: " .. payload)
    C_ChatInfo.SendAddonMessage(PREFIX, payload, "GUILD")
end

local function FormatLastSeen(ts)
    if not ts or ts <= 0 then return "-" end
    return date("%Y-%m-%d %H:%M", ts)
end

local function ColorizeName(name, classFile)
    local hex = classFile and CLASS_COLORS[classFile] or "FFD100"
    return string.format("|cff%s%s|r", hex, name)
end

local function EmitOwnLoginSummary()
    ownLoginSyncPending = false
    ownLoginSyncTimer = nil

    local parts = {}
    if loginSyncStats.added > 0 then
        table.insert(parts, string.format("|cff00ff00+%d|r", loginSyncStats.added))
    end
    if loginSyncStats.removed > 0 then
        table.insert(parts, string.format("|cffff6666-%d|r", loginSyncStats.removed))
    end

    if #parts > 0 then
        Print(string.format("Mit der Gilde gesynct (%s).", table.concat(parts, ", ")))
    else
        Print("Mit der Gilde gesynct (aktuell).")
    end

    loginSyncStats.added = 0
    loginSyncStats.removed = 0
    loginSyncStats.anyPacket = false
end

local function ScheduleOwnLoginSummary(deltaAdded, deltaRemoved)
    if not ownLoginSyncPending then return end
    loginSyncStats.anyPacket = true
    loginSyncStats.added = loginSyncStats.added + (deltaAdded or 0)
    loginSyncStats.removed = loginSyncStats.removed + (deltaRemoved or 0)

    if ownLoginSyncTimer then
        ownLoginSyncTimer:Cancel()
    end
    ownLoginSyncTimer = C_Timer.NewTimer(1.2, EmitOwnLoginSummary)
end

local function SerializeEntry(name, data)
    local safeReason = (data.reason or ""):gsub("[|;]", "/")
    local safeBy = (data.by or "?"):gsub("[|;]", "")
    local safeZone = (data.zone or ""):gsub("[|;]", "/")
    local safeClass = (data.class or ""):gsub("[|;]", "")
    return string.format("A|%s|%s|%s|%d|%d|%s|%s",
        name,
        safeReason,
        safeBy,
        data.ts or 0,
        data.lastSeen or 0,
        safeZone,
        safeClass
    )
end

local function AddTargetToHitList(rawName, rawReason, classFile, zoneName, lastSeenTs)
    local name = NormalizeName(rawName)
    if not name then
        Print("Bitte einen gültigen Spielernamen angeben.")
        return
    end

    local prev = UnchainedHitListDB.list[name]
    local reason = (rawReason and strtrim(rawReason) ~= "") and strtrim(rawReason)
        or (prev and prev.reason)
        or "KoS"
    local now = time()
    local me = NormalizeName(UnitName("player")) or "?"

    UnchainedHitListDB.removed[name] = nil
    UnchainedHitListDB.list[name] = {
        type = "KoS",
        reason = reason,
        by = me,
        ts = now,
        lastSeen = lastSeenTs or (prev and prev.lastSeen) or 0,
        zone = (zoneName and zoneName ~= "") and zoneName or (prev and prev.zone) or "",
        class = classFile or (prev and prev.class) or "",
    }

    Print(string.format("|cffffcc00%s|r auf die Hit List gesetzt (%s).", name, reason))
    SendSyncMessage(SerializeEntry(name, UnchainedHitListDB.list[name]))

    if RefreshListUI then RefreshListUI() end
end

local function AddCurrentTarget(customReason, sourceLabel)
    if not UnitExists("target") or not UnitIsPlayer("target") then
        Print("Kein gültiger Spieler im Ziel.")
        return
    end
    if UnitIsFriend("player", "target") then
        Print("Verbündete Spieler können nicht hinzugefügt werden.")
        return
    end

    local _, classFile = UnitClass("target")
    local zoneText = GetZoneText() or ""
    local reason = (customReason and strtrim(customReason) ~= "") and strtrim(customReason)
        or (sourceLabel or "KoS")

    AddTargetToHitList(UnitName("target"), reason, classFile, zoneText, time())
end

function UHL_QuickAddTarget()
    AddCurrentTarget(nil, "Schnell-Markierung")
end

local function RemoveTargetFromHitList(rawName)
    local name = NormalizeName(rawName)
    if not name then
        Print("Kein Name zum Entfernen angegeben.")
        return
    end
    local now = time()

    UnchainedHitListDB.list[name] = nil
    UnchainedHitListDB.removed[name] = now
    Print(string.format("|cff00ff00%s|r von der Hit List entfernt.", name))
    SendSyncMessage(string.format("DEL|%s|%d", name, now))

    if RefreshListUI then RefreshListUI() end
end

local function ApplyAdd(name, reason, addedBy, timestamp, lastSeenTs, zoneName, classFile)
    name = NormalizeName(name)
    if not name then return false end

    reason = (reason and reason ~= "") and reason or "KoS"
    addedBy = addedBy or "?"
    timestamp = tonumber(timestamp) or time()
    lastSeenTs = tonumber(lastSeenTs) or 0
    zoneName = zoneName or ""
    classFile = classFile or ""

    local removedTs = UnchainedHitListDB.removed[name]
    if removedTs and (removedTs + 60) >= timestamp then
        return false
    end

    local existing = UnchainedHitListDB.list[name]
    local isNew = (existing == nil)

    if existing and existing.ts and existing.ts > (timestamp + 60) then
        -- Nur neuere Sichtung/Zone übernehmen
        if lastSeenTs > (existing.lastSeen or 0) then
            existing.lastSeen = lastSeenTs
            if zoneName ~= "" then existing.zone = zoneName end
            if classFile ~= "" then existing.class = classFile end
            if RefreshListUI then RefreshListUI() end
        end
        return false
    end

    UnchainedHitListDB.list[name] = {
        type = "KoS",
        reason = reason,
        by = addedBy,
        ts = timestamp,
        lastSeen = math.max(lastSeenTs, (existing and existing.lastSeen) or 0),
        zone = (zoneName ~= "") and zoneName or ((existing and existing.zone) or ""),
        class = (classFile ~= "") and classFile or ((existing and existing.class) or ""),
    }
    UnchainedHitListDB.removed[name] = nil

    if isNew then
        ScheduleOwnLoginSummary(1, 0)
    end
    if RefreshListUI then RefreshListUI() end
    return true
end

local function ApplyRemove(name, timestamp)
    name = NormalizeName(name)
    if not name then return false end

    timestamp = tonumber(timestamp) or time()
    local existing = UnchainedHitListDB.list[name]
    if existing and existing.ts and existing.ts > (timestamp + 60) then
        return false
    end

    local hadEntry = (existing ~= nil)
    UnchainedHitListDB.list[name] = nil

    local prevRemoved = UnchainedHitListDB.removed[name] or 0
    if timestamp > prevRemoved then
        UnchainedHitListDB.removed[name] = timestamp
    end

    if hadEntry then
        ScheduleOwnLoginSummary(0, 1)
    end
    if RefreshListUI then RefreshListUI() end
    return true
end

local function BroadcastFullSync()
    if not IsInGuild() then return end

    local queue = {}
    local buffer = ""

    for name, data in pairs(UnchainedHitListDB.list) do
        local safeReason = (data.reason or ""):gsub("[|;]", "/")
        local safeBy = (data.by or "?"):gsub("[|;]", "")
        local safeZone = (data.zone or ""):gsub("[|;]", "/")
        local safeClass = (data.class or ""):gsub("[|;]", "")
        local entry = string.format("A|%s|%s|%s|%d|%d|%s|%s",
            name,
            safeReason,
            safeBy,
            data.ts or 0,
            data.lastSeen or 0,
            safeZone,
            safeClass
        )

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

local function UpdateSightingInfo(name, unit)
    local entry = UnchainedHitListDB.list[name]
    if not entry then return end

    local now = time()
    local zone = GetZoneText() or entry.zone or ""
    local _, classFile = UnitClass(unit)

    entry.lastSeen = now
    if zone ~= "" then entry.zone = zone end
    if classFile and classFile ~= "" then entry.class = classFile end

    if RefreshListUI then RefreshListUI() end
end

local function CheckUnit(unit)
    if not UnitExists(unit) or not UnitIsPlayer(unit) then return end
    if UnitIsFriend("player", unit) then return end

    local name = NormalizeName(UnitName(unit))
    if not name or not UnchainedHitListDB.list[name] then return end

    UpdateSightingInfo(name, unit)

    local now = GetTime()
    if lastAlert[name] and (now - lastAlert[name]) < ALERT_COOLDOWN then
        return
    end
    lastAlert[name] = now

    local info = UnchainedHitListDB.list[name]
    local warningText = string.format("HIT LIST: %s (%s)", name, info.reason)

    RaidNotice_AddMessage(RaidWarningFrame, warningText, ChatTypeInfo["RAID_WARNING"])
    PlaySound(SOUNDKIT.RAID_WARNING, "Master")
    Print(string.format("|cffff0000ALARM!|r %s gesichtet! Grund: |cffffcc00%s|r", ColorizeName(name, info.class), info.reason))
end

-- ============================================================================
-- HAUPTFENSTER (KLASSISCHES KOS-LAYOUT)
-- ============================================================================
local function CreateMainWindow()
    if mainWindow then return mainWindow end

    local f = CreateFrame("Frame", "UnchainedHitListMainFrame", UIParent, "BackdropTemplate")
    f:SetSize(740, 470)
    f:SetPoint("CENTER")
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    f:SetFrameStrata("DIALOG")
    f:Hide()

    tinsert(UISpecialFrames, "UnchainedHitListMainFrame")

    f:SetBackdrop({
        bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Gold-Border",
        tile = true,
        tileSize = 32,
        edgeSize = 32,
        insets = { left = 11, right = 12, top = 12, bottom = 11 },
    })

    -- Totenkopf-Emblem oben links
    local emblemFrame = CreateFrame("Frame", nil, f)
    emblemFrame:SetSize(64, 64)
    emblemFrame:SetPoint("TOPLEFT", -10, 10)
    emblemFrame:SetFrameLevel(f:GetFrameLevel() + 4)

    local skullIcon = emblemFrame:CreateTexture(nil, "ARTWORK")
    skullIcon:SetSize(38, 38)
    skullIcon:SetPoint("CENTER", 0, 0)
    skullIcon:SetTexture("Interface\\TargetingFrame\\UI-RaidTargetingIcon_8")

    local wreath = emblemFrame:CreateTexture(nil, "OVERLAY")
    wreath:SetSize(64, 64)
    wreath:SetPoint("CENTER", 0, 0)
    wreath:SetTexture("Interface\\AchievementFrame\\UI-Achievement-IconFrame")

    -- Titel oben mittig
    local titleText = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    titleText:SetPoint("TOP", 0, -16)
    titleText:SetFont(titleText:GetFont(), 18, "OUTLINE")
    titleText:SetTextColor(1, 0.82, 0)
    titleText:SetText("Unchained Hit List")

    -- Schließen-Button oben rechts
    local closeBtn = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    closeBtn:SetPoint("TOPRIGHT", -4, -4)
    closeBtn:SetScript("OnClick", function() f:Hide() end)

    -- Kopfzeile: Name-Eingabe + Add / Share / Remove
    local nameLabel = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    nameLabel:SetPoint("TOPLEFT", 58, -50)
    nameLabel:SetText("Name")
    nameLabel:SetTextColor(1, 0.82, 0)

    local nameBox = CreateFrame("EditBox", nil, f, "InputBoxTemplate")
    nameBox:SetSize(175, 22)
    nameBox:SetPoint("LEFT", nameLabel, "RIGHT", 10, 0)
    nameBox:SetAutoFocus(false)
    nameBox:SetFontObject("ChatFontNormal")

    local selectedName = nil

    local function MakeActionButton(text, xOffset, onClick)
        local btn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
        btn:SetSize(112, 24)
        btn:SetPoint("TOPLEFT", xOffset, -48)
        btn:SetText(text)
        btn:SetScript("OnClick", onClick)
        return btn
    end

    local addBtn = MakeActionButton("Add", 325, function()
        local raw = strtrim(nameBox:GetText() or "")
        if raw ~= "" then
            AddTargetToHitList(raw, "KoS")
            selectedName = NormalizeName(raw)
            nameBox:SetText("")
            nameBox:ClearFocus()
        elseif UnitExists("target") and UnitIsPlayer("target") and not UnitIsFriend("player", "target") then
            AddCurrentTarget("KoS", "KoS")
            selectedName = NormalizeName(UnitName("target"))
        else
            Print("Namen eingeben oder feindlichen Spieler anvisieren.")
        end
    end)

    MakeActionButton("Share", 447, function()
        BroadcastFullSync()
        SendSyncMessage("REQ")
        Print("Liste mit der Gilde synchronisiert.")
    end)

    MakeActionButton("Remove", 569, function()
        local raw = strtrim(nameBox:GetText() or "")
        local targetToRemove = (raw ~= "" and raw) or selectedName
        if targetToRemove then
            RemoveTargetFromHitList(targetToRemove)
            if NormalizeName(targetToRemove) == selectedName then
                selectedName = nil
            end
            nameBox:SetText("")
            nameBox:ClearFocus()
        else
            Print("Eintrag auswählen oder Namen in das Feld 'Name' eintippen.")
        end
    end)

    nameBox:SetScript("OnEnterPressed", function() addBtn:Click() end)

    -- Tabellen-Kopfzeilen (Name | Type | Last seen | Zone | Notes)
    local headerBar = CreateFrame("Frame", nil, f)
    headerBar:SetSize(704, 24)
    headerBar:SetPoint("TOPLEFT", 18, -84)

    local function AddColHeader(label, x, width, align)
        local fs = headerBar:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        fs:SetPoint("LEFT", x, 0)
        fs:SetWidth(width)
        fs:SetJustifyH(align or "LEFT")
        fs:SetTextColor(1, 0.82, 0)
        fs:SetText(label)
        return fs
    end

    AddColHeader("Name", 8, 210, "LEFT")
    AddColHeader("Type", 222, 65, "LEFT")
    AddColHeader("Last seen", 292, 145, "LEFT")
    AddColHeader("Zone", 442, 185, "LEFT")
    AddColHeader("Notes", 632, 65, "CENTER")

    -- Hauptbereich (Players / Guilds / Stats / Honor / Options)
    local currentTab = "Players"
    local tabPanels = {}
    local tabButtons = {}

    local playersPanel = CreateFrame("Frame", nil, f, "BackdropTemplate")
    playersPanel:SetSize(704, 316)
    playersPanel:SetPoint("TOPLEFT", 18, -110)
    playersPanel:SetBackdrop({
        bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        tile = true,
        tileSize = 16,
        edgeSize = 12,
        insets = { left = 4, right = 4, top = 4, bottom = 4 },
    })
    playersPanel:SetBackdropColor(0.05, 0.05, 0.06, 0.78)
    playersPanel:SetBackdropBorderColor(0.45, 0.45, 0.45, 0.8)
    tabPanels["Players"] = playersPanel

    local scrollFrame = CreateFrame("ScrollFrame", nil, playersPanel, "UIPanelScrollFrameTemplate")
    scrollFrame:SetPoint("TOPLEFT", 6, -6)
    scrollFrame:SetPoint("BOTTOMRIGHT", -26, 6)

    local content = CreateFrame("Frame", nil, scrollFrame)
    content:SetSize(666, 300)
    scrollFrame:SetScrollChild(content)

    local rowPool = {}

    local function CreateInfoPanel(tabName, title)
        local panel = CreateFrame("Frame", nil, f, "BackdropTemplate")
        panel:SetSize(704, 316)
        panel:SetPoint("TOPLEFT", 18, -110)
        panel:SetBackdrop({
            bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            tile = true,
            tileSize = 16,
            edgeSize = 12,
            insets = { left = 4, right = 4, top = 4, bottom = 4 },
        })
        panel:SetBackdropColor(0.05, 0.05, 0.06, 0.78)
        panel:SetBackdropBorderColor(0.45, 0.45, 0.45, 0.8)
        panel:Hide()

        panel.heading = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
        panel.heading:SetPoint("TOPLEFT", 18, -18)
        panel.heading:SetText(title)

        panel.body = panel:CreateFontString(nil, "OVERLAY", "ChatFontNormal")
        panel.body:SetPoint("TOPLEFT", 18, -48)
        panel.body:SetWidth(665)
        panel.body:SetJustifyH("LEFT")
        panel.body:SetJustifyV("TOP")

        tabPanels[tabName] = panel
        return panel
    end

    local guildPanel = CreateInfoPanel("Guilds", "Gilden-Synchronisation (Unchained)")
    local statsPanel = CreateInfoPanel("Stats", "Statistik")
    local honorPanel = CreateInfoPanel("Honor", "Letzte Sichtungen")
    local optionsPanel = CreateInfoPanel("Options", "Optionen")

    local optDebugBtn = CreateFrame("Button", nil, optionsPanel, "UIPanelButtonTemplate")
    optDebugBtn:SetSize(160, 24)
    optDebugBtn:SetPoint("TOPLEFT", 18, -115)
    optDebugBtn:SetText("Debug-Log: AUS")
    optDebugBtn:SetScript("OnClick", function(self)
        debugMode = not debugMode
        self:SetText("Debug-Log: " .. (debugMode and "AN" or "AUS"))
    end)

    local optClearBtn = CreateFrame("Button", nil, optionsPanel, "UIPanelButtonTemplate")
    optClearBtn:SetSize(160, 24)
    optClearBtn:SetPoint("LEFT", optDebugBtn, "RIGHT", 12, 0)
    optClearBtn:SetText("Lokale Liste leeren")
    optClearBtn:SetScript("OnClick", function()
        StaticPopupDialogs["UHL_CONFIRM_CLEAR"] = {
            text = "Nur deine lokale Hit List komplett leeren?",
            button1 = "Ja, leeren",
            button2 = "Abbrechen",
            OnAccept = function()
                UnchainedHitListDB.list = {}
                UnchainedHitListDB.removed = {}
                selectedName = nil
                Print("Lokale Liste geleert.")
                if RefreshListUI then RefreshListUI() end
            end,
            timeout = 0,
            whileDead = true,
            hideOnEscape = true,
        }
        StaticPopup_Show("UHL_CONFIRM_CLEAR")
    end)

    StaticPopupDialogs["UHL_EDIT_NOTE"] = {
        text = "Notiz für %s eingeben:",
        button1 = "Speichern",
        button2 = "Abbrechen",
        hasEditBox = true,
        OnShow = function(self, data)
            local entry = data and UnchainedHitListDB.list[data]
            self.editBox:SetText((entry and entry.reason) or "")
            self.editBox:SetFocus()
        end,
        OnAccept = function(self, data)
            local text = strtrim(self.editBox:GetText() or "")
            if data and UnchainedHitListDB.list[data] then
                AddTargetToHitList(data, text ~= "" and text or "KoS")
            end
        end,
        EditBoxOnEnterPressed = function(self, data)
            local text = strtrim(self:GetText() or "")
            if data and UnchainedHitListDB.list[data] then
                AddTargetToHitList(data, text ~= "" and text or "KoS")
            end
            self:GetParent():Hide()
        end,
        timeout = 0,
        whileDead = true,
        hideOnEscape = true,
    }

    local function RefreshSubPanels()
        local total = 0
        local seenCount = 0
        local contributors = {}
        local recentList = {}

        for name, info in pairs(UnchainedHitListDB.list) do
            total = total + 1
            if (info.lastSeen or 0) > 0 then
                seenCount = seenCount + 1
                table.insert(recentList, { name = name, info = info })
            end
            if info.by and info.by ~= "?" then
                contributors[info.by] = (contributors[info.by] or 0) + 1
            end
        end

        table.sort(recentList, function(a, b)
            return (a.info.lastSeen or 0) > (b.info.lastSeen or 0)
        end)

        local contribNames = {}
        for k in pairs(contributors) do table.insert(contribNames, k) end
        table.sort(contribNames)

        guildPanel.body:SetText(string.format(
            "Gildenstatus: %s\nSync-Kanal: Gilde (automatisch beim Login & in Echtzeit)\nAktive Einträge: %d\nBeteiligte Gildenmitglieder: %s",
            IsInGuild() and "|cff00ff00Verbunden|r" or "|cffff6666Keine Gilde|r",
            total,
            (#contribNames > 0) and table.concat(contribNames, ", ") or "-"
        ))

        statsPanel.body:SetText(string.format(
            "Einträge insgesamt: %d\nDavon bereits gesichtet: %d\nNoch nie gesichtet: %d",
            total,
            seenCount,
            total - seenCount
        ))

        local lines = {}
        for i = 1, math.min(10, #recentList) do
            local item = recentList[i]
            table.insert(lines, string.format("%s — %s (%s)",
                FormatLastSeen(item.info.lastSeen),
                ColorizeName(item.name, item.info.class),
                (item.info.zone ~= "" and item.info.zone or "-")
            ))
        end
        honorPanel.body:SetText(#lines > 0 and table.concat(lines, "\n") or "Noch keine Sichtungen protokolliert.")

        optionsPanel.body:SetText("Schnell-Befehle: /uhlt [Grund], /uhl add <Name> <Grund>, /uhl remove <Name>, /uhl list, /uhl sync")
        optDebugBtn:SetText("Debug-Log: " .. (debugMode and "AN" or "AUS"))
    end

    RefreshListUI = function()
        if not f:IsShown() then return end

        for name, panel in pairs(tabPanels) do
            panel:SetShown(name == currentTab)
        end
        for name, tabBtn in pairs(tabButtons) do
            if name == currentTab then
                tabBtn:LockHighlight()
            else
                tabBtn:UnlockHighlight()
            end
        end

        RefreshSubPanels()

        if currentTab ~= "Players" then return end

        for _, row in ipairs(rowPool) do
            row:Hide()
        end

        local filterText = strtrim(nameBox:GetText() or "")
        local sortedEntries = {}
        for name, info in pairs(UnchainedHitListDB.list) do
            if filterText == "" or name:find(filterText, 1, true) then
                table.insert(sortedEntries, { name = name, info = info })
            end
        end

        table.sort(sortedEntries, function(a, b)
            local aSeen = a.info.lastSeen or 0
            local bSeen = b.info.lastSeen or 0
            if aSeen ~= bSeen then
                return aSeen > bSeen
            end
            return a.name < b.name
        end)

        local yOffset = 0
        for idx, item in ipairs(sortedEntries) do
            local name = item.name
            local info = item.info
            local row = rowPool[idx]

            if not row then
                row = CreateFrame("Button", nil, content)
                row:SetSize(666, 22)

                row.highlight = row:CreateTexture(nil, "HIGHLIGHT")
                row.highlight:SetAllPoints()
                row.highlight:SetColorTexture(1, 1, 1, 0.10)

                row.selectedTex = row:CreateTexture(nil, "BACKGROUND")
                row.selectedTex:SetAllPoints()
                row.selectedTex:SetColorTexture(1, 0.82, 0, 0.16)
                row.selectedTex:Hide()

                row.stripeTex = row:CreateTexture(nil, "BACKGROUND")
                row.stripeTex:SetAllPoints()
                row.stripeTex:SetColorTexture(1, 1, 1, (idx % 2 == 0) and 0.05 or 0.015)

                row.icon = row:CreateTexture(nil, "ARTWORK")
                row.icon:SetSize(16, 16)
                row.icon:SetPoint("LEFT", 6, 0)

                row.nameText = row:CreateFontString(nil, "OVERLAY", "ChatFontNormal")
                row.nameText:SetPoint("LEFT", row.icon, "RIGHT", 6, 0)
                row.nameText:SetWidth(188)
                row.nameText:SetJustifyH("LEFT")

                row.typeText = row:CreateFontString(nil, "OVERLAY", "ChatFontNormal")
                row.typeText:SetPoint("LEFT", 214, 0)
                row.typeText:SetWidth(60)
                row.typeText:SetJustifyH("LEFT")
                row.typeText:SetTextColor(1, 0.82, 0)

                row.seenText = row:CreateFontString(nil, "OVERLAY", "ChatFontNormal")
                row.seenText:SetPoint("LEFT", 284, 0)
                row.seenText:SetWidth(145)
                row.seenText:SetJustifyH("LEFT")
                row.seenText:SetTextColor(0.9, 0.9, 0.9)

                row.zoneText = row:CreateFontString(nil, "OVERLAY", "ChatFontNormal")
                row.zoneText:SetPoint("LEFT", 434, 0)
                row.zoneText:SetWidth(180)
                row.zoneText:SetJustifyH("LEFT")
                row.zoneText:SetTextColor(0.9, 0.9, 0.9)

                row.noteBtn = CreateFrame("Button", nil, row)
                row.noteBtn:SetSize(18, 18)
                row.noteBtn:SetPoint("LEFT", 632, 0)

                row.noteIcon = row.noteBtn:CreateTexture(nil, "ARTWORK")
                row.noteIcon:SetAllPoints()
                row.noteIcon:SetTexture("Interface\\Buttons\\UI-GuildButton-PublicNote-Up")

                rowPool[idx] = row
            end

            row:SetPoint("TOPLEFT", 0, -yOffset)
            row.selectedTex:SetShown(name == selectedName)

            if info.class and CLASS_ICON_TCOORDS and CLASS_ICON_TCOORDS[info.class] then
                row.icon:SetTexture("Interface\\Glues\\CharacterCreate\\UI-CharacterCreate-Classes")
                row.icon:SetTexCoord(unpack(CLASS_ICON_TCOORDS[info.class]))
            else
                row.icon:SetTexture("Interface\\TargetingFrame\\UI-RaidTargetingIcon_8")
                row.icon:SetTexCoord(0, 1, 0, 1)
            end

            row.nameText:SetText(ColorizeName(name, info.class))
            row.typeText:SetText(info.type or "KoS")
            row.seenText:SetText(FormatLastSeen(info.lastSeen))
            row.zoneText:SetText((info.zone and info.zone ~= "") and info.zone or "-")

            row.noteBtn:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                GameTooltip:AddLine(name, 1, 0.82, 0)
                GameTooltip:AddLine("Grund / Notiz: " .. (info.reason or "-"), 1, 1, 1, true)
                if info.by and info.by ~= "?" then
                    GameTooltip:AddLine("Eingetragen von: " .. info.by, 0.7, 0.7, 0.7)
                end
                GameTooltip:AddLine("Klicken zum Bearbeiten", 0.5, 0.8, 1)
                GameTooltip:Show()
            end)
            row.noteBtn:SetScript("OnLeave", function()
                GameTooltip:Hide()
            end)
            row.noteBtn:SetScript("OnClick", function()
                selectedName = name
                StaticPopup_Show("UHL_EDIT_NOTE", name, nil, name)
            end)

            row:SetScript("OnClick", function(_, button)
                if button == "RightButton" then
                    RemoveTargetFromHitList(name)
                else
                    selectedName = name
                    nameBox:SetText(name)
                    RefreshListUI()
                end
            end)
            row:RegisterForClicks("LeftButtonUp", "RightButtonUp")

            row:Show()
            yOffset = yOffset + 23
        end

        content:SetHeight(math.max(yOffset, 300))
    end

    nameBox:SetScript("OnTextChanged", function(_, userInput)
        if userInput and currentTab == "Players" and f:IsShown() then
            RefreshListUI()
        end
    end)

    -- Untere Reiterleiste (Players | Guilds | Stats | Honor | Options)
    local tabNames = { "Players", "Guilds", "Stats", "Honor", "Options" }
    local tabX = 18
    for _, tName in ipairs(tabNames) do
        local tBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
        tBtn:SetSize(136, 26)
        tBtn:SetPoint("BOTTOMLEFT", tabX, 14)
        tBtn:SetText(tName)
        tBtn:SetScript("OnClick", function()
            currentTab = tName
            RefreshListUI()
        end)
        tabButtons[tName] = tBtn
        tabX = tabX + 141
    end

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
-- RECHTSKLICK-MENÜ
-- ============================================================================
local function SetupUnitPopup()
    if Menu and Menu.ModifyMenu then
        local function AddMenuOption(_, rootDescription, contextData)
            local name = contextData and contextData.name
            local unit = contextData and contextData.unit
            if not name and unit and UnitExists(unit) and UnitIsPlayer(unit) and not UnitIsFriend("player", unit) then
                name = UnitName(unit)
            end
            if name and NormalizeName(name) ~= NormalizeName(UnitName("player")) then
                rootDescription:CreateButton("|cffff3333Auf Unchained Hit List setzen|r", function()
                    local classFile, zoneText
                    if unit and UnitExists(unit) and UnitIsPlayer(unit) then
                        _, classFile = UnitClass(unit)
                        zoneText = GetZoneText() or ""
                    end
                    AddTargetToHitList(name, "KoS", classFile, zoneText, time())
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
        btn:SetPoint("CENTER", Minimap, "CENTER", math.cos(angle) * radius, math.sin(angle) * radius)
    end

    btn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    btn:RegisterForDrag("LeftButton")

    btn:SetScript("OnDragStart", function(self)
        self:SetScript("OnUpdate", function()
            local mx, my = Minimap:GetCenter()
            local cx, cy = GetCursorPosition()
            local scale = Minimap:GetEffectiveScale()
            cx, cy = cx / scale, cy / scale
            UnchainedHitListDB.minimapAngle = math.deg(math.atan2(cy - my, cx - mx))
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
            AddCurrentTarget("KoS", "KoS")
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
        if IsInGuild() and not ownLoginSyncPending then
            ownLoginSyncPending = true
            loginSyncStats.added = 0
            loginSyncStats.removed = 0
            loginSyncStats.anyPacket = false
            ownLoginSyncTimer = C_Timer.NewTimer(1.5, EmitOwnLoginSummary)

            C_Timer.After(4, function()
                if IsInGuild() then
                    SendSyncMessage("REQ")
                end
            end)
        end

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
                local cmd, p1, p2, p3, p4, p5, p6, p7 = strsplit("|", chunk)
                if cmd == "A" then
                    ApplyAdd(p1, p2, p3, p4, p5, p6, p7)
                elseif cmd == "D" then
                    ApplyRemove(p1, p2)
                end
            end

        else
            local cmd, p1, p2, p3, p4, p5, p6, p7 = strsplit("|", message)
            if cmd == "ADD" or cmd == "A" then
                ApplyAdd(p1, p2, p3, p4, p5, p6, p7)
            elseif cmd == "DEL" or cmd == "D" then
                ApplyRemove(p1, p2)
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

SLASH_UNCHAINEDHITLIST_TARGET1 = "/uhlt"
SlashCmdList["UNCHAINEDHITLIST_TARGET"] = function(input)
    local reason = strtrim(input or "")
    AddCurrentTarget(reason ~= "" and reason or nil, "KoS")
end

SLASH_UNCHAINEDHITLIST1 = "/uhl"
SlashCmdList["UNCHAINEDHITLIST"] = function(input)
    local cmd, rest = strsplit(" ", strtrim(input), 2)
    cmd = (cmd or ""):lower()

    if cmd == "" or cmd == "ui" or cmd == "show" then
        UHL_ToggleMainWindow()

    elseif cmd == "add" then
        if not rest or rest == "" then
            Print("Nutzung: /uhl add Spielername [Grund]")
            return
        end
        local name, reason = strsplit(" ", strtrim(rest), 2)
        AddTargetToHitList(name, reason)

    elseif cmd == "target" or cmd == "t" then
        AddCurrentTarget(rest, "KoS")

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
            DEFAULT_CHAT_FRAME:AddMessage(string.format(" - %s [%s]: %s",
                ColorizeName(name, info.class),
                FormatLastSeen(info.lastSeen),
                info.reason or "KoS"
            ))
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
        DEFAULT_CHAT_FRAME:AddMessage(" /uhl - Öffnet das Hit-List-Fenster")
        DEFAULT_CHAT_FRAME:AddMessage(" /uhlt [Grund] - Aktuelles Ziel hinzufügen")
        DEFAULT_CHAT_FRAME:AddMessage(" /uhl add <Name> [Grund] - Spieler hinzufügen")
        DEFAULT_CHAT_FRAME:AddMessage(" /uhl remove <Name> - Spieler entfernen")
        DEFAULT_CHAT_FRAME:AddMessage(" /uhl list - Liste im Chat anzeigen")
        DEFAULT_CHAT_FRAME:AddMessage(" /uhl sync - Manuellen Gilden-Abgleich anstoßen")
        DEFAULT_CHAT_FRAME:AddMessage(" /uhl clear - Lokale Liste komplett leeren")
        DEFAULT_CHAT_FRAME:AddMessage(" /uhl debug - Sync-Meldungen ein/aus")
    end
end