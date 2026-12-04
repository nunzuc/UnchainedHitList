local ADDON_NAME = "UnchainedHitList"
local PREFIX = "UHL_V1"
local CUSTOM_ICON_PATH = "Interface\\AddOns\\UnchainedHitList\\UHLIcon"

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
local loginSyncStats = { added = 0, removed = 0 }

local CLASS_ORDER = {
    "", "WARRIOR", "PALADIN", "HUNTER", "ROGUE", "PRIEST",
    "SHAMAN", "MAGE", "WARLOCK", "DRUID", "DEATHKNIGHT", "MONK", "DEMONHUNTER", "EVOKER"
}

local CLASS_LABELS = {
    [""] = "Klasse: Auto",
    WARRIOR = "Krieger",
    PALADIN = "Paladin",
    HUNTER = "Jäger",
    ROGUE = "Schurke",
    PRIEST = "Priester",
    SHAMAN = "Schamane",
    MAGE = "Magier",
    WARLOCK = "Hexenmeister",
    DRUID = "Druide",
    DEATHKNIGHT = "Todesritter",
    MONK = "Mönch",
    DEMONHUNTER = "Dämonenjäger",
    EVOKER = "Rufer",
}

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

local function EnsureDB()
    if type(UnchainedHitListDB) ~= "table" then
        UnchainedHitListDB = {}
    end
    if type(UnchainedHitListDB.list) ~= "table" then
        UnchainedHitListDB.list = {}
    end
    if type(UnchainedHitListDB.removed) ~= "table" then
        UnchainedHitListDB.removed = {}
    end
    if type(UnchainedHitListDB.minimapAngle) ~= "number" then
        UnchainedHitListDB.minimapAngle = 220
    end
end

local function ApplyAddonIcon(textureWidget, fallbackTexture)
    if not textureWidget then return end
    textureWidget:SetTexture(CUSTOM_ICON_PATH)
    if not textureWidget:GetTexture() then
        textureWidget:SetTexture(fallbackTexture or "Interface\\TargetingFrame\\UI-RaidTargetingIcon_8")
    end
end

local function GetClassHex(classFile)
    if classFile and classFile ~= "" then
        if RAID_CLASS_COLORS and RAID_CLASS_COLORS[classFile] and RAID_CLASS_COLORS[classFile].colorStr then
            return RAID_CLASS_COLORS[classFile].colorStr:sub(3)
        end
        if CLASS_COLORS[classFile] then
            return CLASS_COLORS[classFile]
        end
    end
    return "FFD100"
end

local function GetClassRGB(classFile)
    if classFile and classFile ~= "" then
        if RAID_CLASS_COLORS and RAID_CLASS_COLORS[classFile] then
            local c = RAID_CLASS_COLORS[classFile]
            return c.r, c.g, c.b
        end
        local hex = CLASS_COLORS[classFile]
        if hex then
            local r = tonumber(hex:sub(1, 2), 16) / 255
            local g = tonumber(hex:sub(3, 4), 16) / 255
            local b = tonumber(hex:sub(5, 6), 16) / 255
            return r, g, b
        end
    end
    return 1, 0.82, 0
end

local function ColorizeName(name, classFile)
    return string.format("|cff%s%s|r", GetClassHex(classFile), name)
end

-- Realm-Suffix abtrennen, vollständigen UTF-8-Namen (inkl. Kyrillisch) erhalten
local function NormalizeName(rawName)
    if type(rawName) ~= "string" or rawName == "" then return nil end
    local dashPos = rawName:find("-", 1, true)
    local shortName = dashPos and rawName:sub(1, dashPos - 1) or rawName
    shortName = strtrim(shortName)
    if shortName == "" then return nil end
    return shortName
end

local function FindMatchingDBKey(rawName)
    EnsureDB()
    if type(rawName) ~= "string" or rawName == "" then return nil end
    if UnchainedHitListDB.list[rawName] ~= nil then
        return rawName
    end
    local norm = NormalizeName(rawName)
    if norm and UnchainedHitListDB.list[norm] ~= nil then
        return norm
    end
    if norm then
        for k in pairs(UnchainedHitListDB.list) do
            if type(k) == "string" and (k == norm or NormalizeName(k) == norm) then
                return k
            end
        end
    end
    return nil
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
end

local function ScheduleOwnLoginSummary(deltaAdded, deltaRemoved)
    if not ownLoginSyncPending then return end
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
    EnsureDB()
    local name = NormalizeName(rawName)
    if not name then
        Print("Bitte einen gültigen Spielernamen angeben.")
        return
    end
    if name == NormalizeName(UnitName("player")) then
        Print("Du kannst dich nicht selbst auf die Hit List setzen.")
        return
    end

    local existingKey = FindMatchingDBKey(name)
    local prev = existingKey and UnchainedHitListDB.list[existingKey] or nil
    local targetKey = existingKey or name

    local reason = (rawReason and strtrim(rawReason) ~= "") and strtrim(rawReason)
        or (prev and prev.reason)
        or "KoS"
    local now = time()
    local me = NormalizeName(UnitName("player")) or "?"
    local resolvedClass = (classFile and classFile ~= "") and classFile or (prev and prev.class) or ""

    UnchainedHitListDB.removed[targetKey] = nil
    UnchainedHitListDB.removed[name] = nil
    UnchainedHitListDB.list[targetKey] = {
        type = "KoS",
        reason = reason,
        by = me,
        ts = now,
        lastSeen = lastSeenTs or (prev and prev.lastSeen) or 0,
        zone = (zoneName and zoneName ~= "") and zoneName or (prev and prev.zone) or "",
        class = resolvedClass,
    }

    Print(string.format("%s auf die Hit List gesetzt (%s).", ColorizeName(targetKey, resolvedClass), reason))
    SendSyncMessage(SerializeEntry(targetKey, UnchainedHitListDB.list[targetKey]))

    if RefreshListUI then RefreshListUI() end
end

local function AddCurrentTarget(customReason, sourceLabel)
    if not UnitExists("target") or not UnitIsPlayer("target") then
        Print("Kein gültiger Spieler im Ziel.")
        return
    end
    if UnitIsUnit("player", "target") then
        Print("Du kannst dich nicht selbst hinzufügen.")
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

-- Nur löschen und Nachricht/Sync senden, wenn der Eintrag wirklich existiert
local function RemoveTargetFromHitList(rawName)
    EnsureDB()
    local matchedKey = FindMatchingDBKey(rawName)
    if not matchedKey then
        return false
    end

    local prev = UnchainedHitListDB.list[matchedKey]
    local now = time()

    UnchainedHitListDB.list[matchedKey] = nil
    local normName = NormalizeName(matchedKey)
    if normName and normName ~= matchedKey then
        UnchainedHitListDB.list[normName] = nil
        UnchainedHitListDB.removed[normName] = now
    end
    UnchainedHitListDB.removed[matchedKey] = now

    Print(string.format("%s von der Hit List entfernt.", ColorizeName(matchedKey, prev and prev.class)))
    SendSyncMessage(string.format("DEL|%s|%d", matchedKey, now))

    if RefreshListUI then RefreshListUI() end
    return true
end

local function ApplyAdd(name, reason, addedBy, timestamp, lastSeenTs, zoneName, classFile)
    EnsureDB()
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

    local existingKey = FindMatchingDBKey(name)
    local existing = existingKey and UnchainedHitListDB.list[existingKey] or nil
    local isNew = (existing == nil)
    local targetKey = existingKey or name

    if existing and existing.ts and existing.ts > (timestamp + 60) then
        if lastSeenTs > (existing.lastSeen or 0) then
            existing.lastSeen = lastSeenTs
            if zoneName ~= "" then existing.zone = zoneName end
            if classFile ~= "" then existing.class = classFile end
            if RefreshListUI then RefreshListUI() end
        end
        return false
    end

    UnchainedHitListDB.list[targetKey] = {
        type = "KoS",
        reason = reason,
        by = addedBy,
        ts = timestamp,
        lastSeen = math.max(lastSeenTs, (existing and existing.lastSeen) or 0),
        zone = (zoneName ~= "") and zoneName or ((existing and existing.zone) or ""),
        class = (classFile ~= "") and classFile or ((existing and existing.class) or ""),
    }
    UnchainedHitListDB.removed[targetKey] = nil
    UnchainedHitListDB.removed[name] = nil

    if isNew then
        ScheduleOwnLoginSummary(1, 0)
    end
    if RefreshListUI then RefreshListUI() end
    return true
end

local function ApplyRemove(name, timestamp)
    EnsureDB()
    local matchedKey = FindMatchingDBKey(name)
    local cleanName = matchedKey or NormalizeName(name)
    if not cleanName then return false end

    timestamp = tonumber(timestamp) or time()
    local existing = matchedKey and UnchainedHitListDB.list[matchedKey] or nil
    if existing and existing.ts and existing.ts > (timestamp + 60) then
        return false
    end

    local hadEntry = (existing ~= nil)
    if matchedKey then
        UnchainedHitListDB.list[matchedKey] = nil
        UnchainedHitListDB.removed[matchedKey] = math.max(timestamp, UnchainedHitListDB.removed[matchedKey] or 0)
    end
    UnchainedHitListDB.list[cleanName] = nil
    UnchainedHitListDB.removed[cleanName] = math.max(timestamp, UnchainedHitListDB.removed[cleanName] or 0)

    if hadEntry then
        ScheduleOwnLoginSummary(0, 1)
    end
    if RefreshListUI then RefreshListUI() end
    return true
end

local function BroadcastFullSync()
    EnsureDB()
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
    local key = FindMatchingDBKey(name) or name
    local entry = UnchainedHitListDB.list[key]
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
    EnsureDB()
    if not UnitExists(unit) or not UnitIsPlayer(unit) then return end
    if UnitIsUnit("player", unit) then return end

    local name = NormalizeName(UnitName(unit))
    local key = name and FindMatchingDBKey(name)
    if not key or not UnchainedHitListDB.list[key] then return end

    UpdateSightingInfo(key, unit)

    local now = GetTime()
    if lastAlert[key] and (now - lastAlert[key]) < ALERT_COOLDOWN then
        return
    end
    lastAlert[key] = now

    local info = UnchainedHitListDB.list[key]
    local warningText = string.format("HIT LIST: %s (%s)", key, info.reason)

    RaidNotice_AddMessage(RaidWarningFrame, warningText, ChatTypeInfo["RAID_WARNING"])
    PlaySound(SOUNDKIT.RAID_WARNING, "Master")
    Print(string.format("|cffff0000ALARM!|r %s gesichtet! Grund: |cffffcc00%s|r", ColorizeName(key, info.class), info.reason))
end

-- ============================================================================
-- HAUPTFENSTER (LEANER KOS-STIL)
-- ============================================================================
local function CreateMainWindow()
    if mainWindow then return mainWindow end
    EnsureDB()

    local f = CreateFrame("Frame", "UnchainedHitListMainFrame", UIParent, "BackdropTemplate")
    f:SetSize(616, 404)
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
        bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Gold-Border",
        tile = true,
        tileSize = 32,
        edgeSize = 26,
        insets = { left = 8, right = 8, top = 8, bottom = 8 },
    })
    f:SetBackdropColor(0.14, 0.13, 0.12, 0.96)

    local emblemFrame = CreateFrame("Frame", nil, f)
    emblemFrame:SetSize(52, 52)
    emblemFrame:SetPoint("TOPLEFT", -6, 6)
    emblemFrame:SetFrameLevel(f:GetFrameLevel() + 4)

    local skullIcon = emblemFrame:CreateTexture(nil, "ARTWORK")
    skullIcon:SetSize(32, 32)
    skullIcon:SetPoint("CENTER", 0, 0)
    ApplyAddonIcon(skullIcon, "Interface\\TargetingFrame\\UI-RaidTargetingIcon_8")

    local wreath = emblemFrame:CreateTexture(nil, "OVERLAY")
    wreath:SetSize(52, 52)
    wreath:SetPoint("CENTER", 0, 0)
    wreath:SetTexture("Interface\\AchievementFrame\\UI-Achievement-IconFrame")

    local titleText = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    titleText:SetPoint("TOP", 0, -13)
    titleText:SetFont(titleText:GetFont(), 16, "OUTLINE")
    titleText:SetTextColor(1, 0.82, 0)
    titleText:SetText("Unchained Hit List")

    local closeBtn = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    closeBtn:SetSize(24, 24)
    closeBtn:SetPoint("TOPRIGHT", -3, -3)
    closeBtn:SetScript("OnClick", function() f:Hide() end)

    local nameBox = CreateFrame("EditBox", nil, f, "InputBoxTemplate")
    nameBox:SetSize(148, 22)
    nameBox:SetPoint("TOPLEFT", 52, -39)
    nameBox:SetAutoFocus(false)
    nameBox:SetFontObject("ChatFontNormal")

    local placeholder = nameBox:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    placeholder:SetPoint("LEFT", 4, 0)
    placeholder:SetText("Name...")

    local selectedClassIdx = 1
    local selectedKey = nil
    local filterActive = false

    local classCycleBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    classCycleBtn:SetSize(98, 22)
    classCycleBtn:SetPoint("LEFT", nameBox, "RIGHT", 6, 0)
    classCycleBtn:SetText(CLASS_LABELS[""])
    classCycleBtn:SetScript("OnClick", function(self)
        selectedClassIdx = (selectedClassIdx % #CLASS_ORDER) + 1
        local cls = CLASS_ORDER[selectedClassIdx]
        self:SetText(CLASS_LABELS[cls])
        local r, g, b = GetClassRGB(cls)
        self:GetFontString():SetTextColor(r, g, b)
    end)

    local function MakeTopButton(text, anchor, xOffset, onClick)
        local btn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
        btn:SetSize(92, 22)
        btn:SetPoint("LEFT", anchor, "RIGHT", xOffset, 0)
        btn:SetText(text)
        btn:SetScript("OnClick", onClick)
        return btn
    end

    local addBtn = MakeTopButton("Add", classCycleBtn, 8, function()
        local raw = strtrim(nameBox:GetText() or "")
        local chosenClass = CLASS_ORDER[selectedClassIdx]
        if raw ~= "" then
            AddTargetToHitList(raw, "KoS", chosenClass)
            selectedKey = FindMatchingDBKey(raw) or NormalizeName(raw)
            filterActive = false
            nameBox:SetText("")
            nameBox:ClearFocus()
        elseif UnitExists("target") and UnitIsPlayer("target") and not UnitIsUnit("player", "target") then
            AddCurrentTarget("KoS", "KoS")
            selectedKey = FindMatchingDBKey(UnitName("target")) or NormalizeName(UnitName("target"))
        else
            Print("Namen eingeben oder Spieler anvisieren.")
        end
    end)

    local shareBtn = MakeTopButton("Share", addBtn, 6, function()
        BroadcastFullSync()
        SendSyncMessage("REQ")
        Print("Liste mit der Gilde synchronisiert.")
    end)

    MakeTopButton("Remove", shareBtn, 6, function()
        local raw = strtrim(nameBox:GetText() or "")
        local targetToRemove = selectedKey or (raw ~= "" and raw)
        if not targetToRemove then return end

        if RemoveTargetFromHitList(targetToRemove) then
            selectedKey = nil
            filterActive = false
            nameBox:SetText("")
            nameBox:ClearFocus()
        end
    end)

    nameBox:SetScript("OnEnterPressed", function() addBtn:Click() end)

    local headerBar = CreateFrame("Frame", nil, f)
    headerBar:SetSize(584, 20)
    headerBar:SetPoint("TOPLEFT", 16, -68)

    local function AddColHeader(label, x, width, align)
        local fs = headerBar:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        fs:SetPoint("LEFT", x, 0)
        fs:SetWidth(width)
        fs:SetJustifyH(align or "LEFT")
        fs:SetTextColor(1, 0.82, 0)
        fs:SetText(label)
        return fs
    end

    AddColHeader("Name", 8, 210, "LEFT")
    AddColHeader("Last seen", 224, 140, "LEFT")
    AddColHeader("Zone", 368, 150, "LEFT")
    AddColHeader("Notes", 518, 42, "CENTER")

    local currentTab = "Players"
    local tabPanels = {}
    local tabButtons = {}

    local playersPanel = CreateFrame("Frame", nil, f, "BackdropTemplate")
    playersPanel:SetSize(584, 270)
    playersPanel:SetPoint("TOPLEFT", 16, -90)
    playersPanel:SetBackdrop({
        bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        tile = true,
        tileSize = 16,
        edgeSize = 12,
        insets = { left = 4, right = 4, top = 4, bottom = 4 },
    })
    playersPanel:SetBackdropColor(0.04, 0.04, 0.05, 0.88)
    playersPanel:SetBackdropBorderColor(0.55, 0.45, 0.20, 0.85)
    tabPanels["Players"] = playersPanel

    local scrollFrame = CreateFrame("ScrollFrame", nil, playersPanel, "UIPanelScrollFrameTemplate")
    scrollFrame:SetPoint("TOPLEFT", 6, -6)
    scrollFrame:SetPoint("BOTTOMRIGHT", -26, 6)

    local content = CreateFrame("Frame", nil, scrollFrame)
    content:SetSize(546, 256)
    scrollFrame:SetScrollChild(content)

    local rowPool = {}

    local function CreateInfoPanel(tabName, title)
        local panel = CreateFrame("Frame", nil, f, "BackdropTemplate")
        panel:SetSize(584, 270)
        panel:SetPoint("TOPLEFT", 16, -90)
        panel:SetBackdrop({
            bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            tile = true,
            tileSize = 16,
            edgeSize = 12,
            insets = { left = 4, right = 4, top = 4, bottom = 4 },
        })
        panel:SetBackdropColor(0.04, 0.04, 0.05, 0.88)
        panel:SetBackdropBorderColor(0.55, 0.45, 0.20, 0.85)
        panel:Hide()

        panel.heading = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
        panel.heading:SetPoint("TOPLEFT", 16, -16)
        panel.heading:SetText(title)

        panel.body = panel:CreateFontString(nil, "OVERLAY", "ChatFontNormal")
        panel.body:SetPoint("TOPLEFT", 16, -44)
        panel.body:SetWidth(548)
        panel.body:SetJustifyH("LEFT")
        panel.body:SetJustifyV("TOP")

        tabPanels[tabName] = panel
        return panel
    end

    local guildInfoPanel = CreateInfoPanel("Gildeninfo", "Gildeninfo & Synchronisation")
    local statsPanel = CreateInfoPanel("Stats", "Statistik & Letzte Sichtungen")
    local optionsPanel = CreateInfoPanel("Options", "Optionen")

    local optDebugBtn = CreateFrame("Button", nil, optionsPanel, "UIPanelButtonTemplate")
    optDebugBtn:SetSize(155, 24)
    optDebugBtn:SetPoint("TOPLEFT", 16, -105)
    optDebugBtn:SetText("Debug-Log: AUS")
    optDebugBtn:SetScript("OnClick", function(self)
        debugMode = not debugMode
        self:SetText("Debug-Log: " .. (debugMode and "AN" or "AUS"))
    end)

    local optClearBtn = CreateFrame("Button", nil, optionsPanel, "UIPanelButtonTemplate")
    optClearBtn:SetSize(165, 24)
    optClearBtn:SetPoint("LEFT", optDebugBtn, "RIGHT", 10, 0)
    optClearBtn:SetText("Lokale Liste leeren")
    optClearBtn:SetScript("OnClick", function()
        StaticPopupDialogs["UHL_CONFIRM_CLEAR"] = {
            text = "Nur deine lokale Hit List komplett leeren?",
            button1 = "Ja, leeren",
            button2 = "Abbrechen",
            OnAccept = function()
                EnsureDB()
                UnchainedHitListDB.list = {}
                UnchainedHitListDB.removed = {}
                selectedKey = nil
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
        EnsureDB()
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

        guildInfoPanel.body:SetText(string.format(
            "Gildenstatus: %s\nSync-Kanal: Gilde (automatisch beim Login & in Echtzeit)\nAktive Ziele auf der Liste: %d\nBeteiligte Gildenmitglieder: %s",
            IsInGuild() and "|cff00ff00Verbunden|r" or "|cffff6666Keine Gilde|r",
            total,
            (#contribNames > 0) and table.concat(contribNames, ", ") or "-"
        ))

        local lines = {
            string.format("Einträge gesamt: %d   |   Gesichtet: %d   |   Ungesehen: %d", total, seenCount, total - seenCount),
            " ",
            "|cffffd100Letzte Sichtungen:|r",
        }
        if #recentList == 0 then
            table.insert(lines, "Noch keine Sichtungen protokolliert.")
        else
            for i = 1, math.min(7, #recentList) do
                local item = recentList[i]
                table.insert(lines, string.format("%s — %s (%s)",
                    FormatLastSeen(item.info.lastSeen),
                    ColorizeName(item.name, item.info.class),
                    (item.info.zone ~= "" and item.info.zone or "-")
                ))
            end
        end
        statsPanel.body:SetText(table.concat(lines, "\n"))

        optionsPanel.body:SetText("Befehle: /uhl (Menü), /uhlt [Grund] (Ziel hinzufügen), /uhl remove <Name>, /uhl sync\nTipp: Klicke in der Liste auf das Klassen-Icon, um die Klasse & Farbe manuell durchzuschalten.")
        optDebugBtn:SetText("Debug-Log: " .. (debugMode and "AN" or "AUS"))
    end

    RefreshListUI = function()
        if not f:IsShown() then return end
        EnsureDB()

        local currentInput = strtrim(nameBox:GetText() or "")
        placeholder:SetShown(currentInput == "")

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

        local filterText = filterActive and currentInput or ""
        local sortedEntries = {}
        for dbKey, info in pairs(UnchainedHitListDB.list) do
            if type(dbKey) == "string" and dbKey ~= "" and type(info) == "table" then
                if filterText == "" or dbKey:find(filterText, 1, true) then
                    table.insert(sortedEntries, { key = dbKey, info = info })
                end
            end
        end

        table.sort(sortedEntries, function(a, b)
            local aSeen = a.info.lastSeen or 0
            local bSeen = b.info.lastSeen or 0
            if aSeen ~= bSeen then
                return aSeen > bSeen
            end
            return a.key < b.key
        end)

        local yOffset = 0
        for idx, item in ipairs(sortedEntries) do
            local dbKey = item.key
            local info = item.info
            local row = rowPool[idx]

            if not row then
                row = CreateFrame("Button", nil, content)
                row:SetSize(546, 22)
                row:RegisterForClicks("LeftButtonUp", "RightButtonUp")

                row.highlight = row:CreateTexture(nil, "HIGHLIGHT")
                row.highlight:SetAllPoints()
                row.highlight:SetColorTexture(1, 1, 1, 0.08)

                row.selectedTex = row:CreateTexture(nil, "BACKGROUND")
                row.selectedTex:SetAllPoints()
                row.selectedTex:SetColorTexture(0.75, 0.58, 0.08, 0.24)
                row.selectedTex:Hide()

                row.stripeTex = row:CreateTexture(nil, "BACKGROUND")
                row.stripeTex:SetAllPoints()
                row.stripeTex:SetColorTexture(1, 1, 1, (idx % 2 == 0) and 0.04 or 0.01)

                row.classBtn = CreateFrame("Button", nil, row)
                row.classBtn:SetSize(18, 18)
                row.classBtn:SetPoint("LEFT", 4, 0)
                row.classBtn:SetFrameLevel(row:GetFrameLevel() + 2)

                row.icon = row.classBtn:CreateTexture(nil, "ARTWORK")
                row.icon:SetAllPoints()

                row.nameText = row:CreateFontString(nil, "OVERLAY", "ChatFontNormal")
                row.nameText:SetPoint("LEFT", row.classBtn, "RIGHT", 6, 0)
                row.nameText:SetWidth(182)
                row.nameText:SetJustifyH("LEFT")

                row.seenText = row:CreateFontString(nil, "OVERLAY", "ChatFontNormal")
                row.seenText:SetPoint("LEFT", 216, 0)
                row.seenText:SetWidth(140)
                row.seenText:SetJustifyH("LEFT")
                row.seenText:SetTextColor(0.92, 0.92, 0.92)

                row.zoneText = row:CreateFontString(nil, "OVERLAY", "ChatFontNormal")
                row.zoneText:SetPoint("LEFT", 360, 0)
                row.zoneText:SetWidth(142)
                row.zoneText:SetJustifyH("LEFT")
                row.zoneText:SetTextColor(0.92, 0.92, 0.92)

                row.noteBtn = CreateFrame("Button", nil, row)
                row.noteBtn:SetSize(18, 18)
                row.noteBtn:SetPoint("LEFT", 506, 0)
                row.noteBtn:SetFrameLevel(row:GetFrameLevel() + 2)

                row.noteIcon = row.noteBtn:CreateTexture(nil, "ARTWORK")
                row.noteIcon:SetAllPoints()
                row.noteIcon:SetTexture("Interface\\Buttons\\UI-GuildButton-PublicNote-Up")

                row.quickDelBtn = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
                row.quickDelBtn:SetSize(18, 18)
                row.quickDelBtn:SetPoint("LEFT", 526, 0)
                row.quickDelBtn:SetFrameLevel(row:GetFrameLevel() + 2)
                row.quickDelBtn:SetText("X")

                rowPool[idx] = row
            end

            row.entryKey = dbKey
            row:SetPoint("TOPLEFT", 0, -yOffset)
            row.selectedTex:SetShown(dbKey == selectedKey)

            if info.class and info.class ~= "" and CLASS_ICON_TCOORDS and CLASS_ICON_TCOORDS[info.class] then
                row.icon:SetTexture("Interface\\Glues\\CharacterCreate\\UI-CharacterCreate-Classes")
                row.icon:SetTexCoord(unpack(CLASS_ICON_TCOORDS[info.class]))
            else
                row.icon:SetTexture("Interface\\TargetingFrame\\UI-RaidTargetingIcon_8")
                row.icon:SetTexCoord(0, 1, 0, 1)
            end

            row.nameText:SetText(ColorizeName(dbKey, info.class))
            row.seenText:SetText(FormatLastSeen(info.lastSeen))
            row.zoneText:SetText((info.zone and info.zone ~= "") and info.zone or "-")

            row.classBtn:SetScript("OnClick", function()
                local targetKey = row.entryKey
                local entry = targetKey and UnchainedHitListDB.list[targetKey]
                if not entry then return end
                local curIdx = 1
                for i, c in ipairs(CLASS_ORDER) do
                    if c == (entry.class or "") then
                        curIdx = i
                        break
                    end
                end
                local nextClass = CLASS_ORDER[(curIdx % #CLASS_ORDER) + 1]
                AddTargetToHitList(targetKey, entry.reason, nextClass, entry.zone, entry.lastSeen)
            end)

            row.noteBtn:SetScript("OnEnter", function(self)
                local targetKey = row.entryKey
                local entry = targetKey and UnchainedHitListDB.list[targetKey]
                if not entry then return end
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                GameTooltip:AddLine(ColorizeName(targetKey, entry.class))
                GameTooltip:AddLine("Grund / Notiz: " .. (entry.reason or "-"), 1, 1, 1, true)
                if entry.by and entry.by ~= "?" then
                    GameTooltip:AddLine("Eingetragen von: " .. entry.by, 0.7, 0.7, 0.7)
                end
                GameTooltip:AddLine("Klicken zum Bearbeiten", 0.5, 0.8, 1)
                GameTooltip:Show()
            end)
            row.noteBtn:SetScript("OnLeave", function()
                GameTooltip:Hide()
            end)
            row.noteBtn:SetScript("OnClick", function()
                local targetKey = row.entryKey
                if not targetKey then return end
                selectedKey = targetKey
                StaticPopup_Show("UHL_EDIT_NOTE", targetKey, nil, targetKey)
            end)

            row.quickDelBtn:SetScript("OnClick", function()
                local targetKey = row.entryKey
                if not targetKey then return end
                if RemoveTargetFromHitList(targetKey) and selectedKey == targetKey then
                    selectedKey = nil
                end
            end)

            row:SetScript("OnClick", function(_, button)
                local targetKey = row.entryKey
                if not targetKey then return end
                if button == "RightButton" then
                    if RemoveTargetFromHitList(targetKey) and selectedKey == targetKey then
                        selectedKey = nil
                    end
                else
                    selectedKey = targetKey
                    filterActive = false
                    nameBox:SetText(targetKey)
                    RefreshListUI()
                end
            end)

            row:Show()
            yOffset = yOffset + 23
        end

        content:SetHeight(math.max(yOffset, 256))
    end

    nameBox:SetScript("OnTextChanged", function(_, userInput)
        if userInput then
            filterActive = true
            selectedKey = nil
            if currentTab == "Players" and f:IsShown() then
                RefreshListUI()
            end
        end
    end)

    local tabNames = { "Players", "Gildeninfo", "Stats", "Options" }
    local tabX = 16
    for _, tName in ipairs(tabNames) do
        local tBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
        tBtn:SetSize(141, 24)
        tBtn:SetPoint("BOTTOMLEFT", tabX, 12)
        tBtn:SetText(tName)
        tBtn:SetScript("OnClick", function()
            currentTab = tName
            RefreshListUI()
        end)
        tabButtons[tName] = tBtn
        tabX = tabX + 147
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
            if not name and unit and UnitExists(unit) and UnitIsPlayer(unit) and not UnitIsUnit("player", unit) then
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

        for _, menuTag in ipairs({ "MENU_UNIT_PLAYER", "MENU_UNIT_ENEMY_PLAYER", "MENU_CHAT_ROSTER", "MENU_UNIT_FRIEND", "MENU_UNIT_PARTY", "MENU_UNIT_RAID" }) do
            pcall(Menu.ModifyMenu, menuTag, AddMenuOption)
        end
    end
end

-- ============================================================================
-- MINIMAP BUTTON
-- ============================================================================
local function CreateMinimapButton()
    if _G["UnchainedHitListMinimapButton"] then return end
    EnsureDB()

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
    icon:SetSize(22, 22)
    icon:SetPoint("CENTER", 0, 1)
    ApplyAddonIcon(icon, "Interface\\TargetingFrame\\UI-RaidTargetingIcon_8")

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
        EnsureDB()
        CreateMinimapButton()
        SetupUnitPopup()

    elseif event == "PLAYER_ENTERING_WORLD" then
        EnsureDB()
        CreateMinimapButton()
        if IsInGuild() and not ownLoginSyncPending then
            ownLoginSyncPending = true
            loginSyncStats.added = 0
            loginSyncStats.removed = 0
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
                if cmd == "A" and p1 and p1 ~= "" then
                    ApplyAdd(p1, p2, p3, p4, p5, p6, p7)
                elseif cmd == "D" and p1 and p1 ~= "" then
                    ApplyRemove(p1, p2)
                end
            end

        else
            local cmd, p1, p2, p3, p4, p5, p6, p7 = strsplit("|", message)
            if (cmd == "ADD" or cmd == "A") and p1 and p1 ~= "" then
                ApplyAdd(p1, p2, p3, p4, p5, p6, p7)
            elseif (cmd == "DEL" or cmd == "D") and p1 and p1 ~= "" then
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
    EnsureDB()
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
