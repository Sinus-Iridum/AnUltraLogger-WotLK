-- An Ultra Logger - copyable reports and unified configuration UI for WoW 3.3.5a
local AUL = AnUltraLogger
if not AUL then return end

local frame
local editBox
local statusText
local hintText
local scroll
local configFrame
local profileEnableButton
local profileDisableButton
local currentMode = "status"
local configChecks = {}
local numericFields = {}

local function makeButton(parent, label, width, x, y, callback, blue)
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetWidth(width)
    b:SetHeight(22)
    b:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
    b:SetText(label)
    b:SetScript("OnClick", callback)
    if blue then
        b:SetNormalTexture("Interface\\Buttons\\WHITE8X8")
        b:SetPushedTexture("Interface\\Buttons\\WHITE8X8")
        b:SetHighlightTexture("Interface\\Buttons\\WHITE8X8")
        local normal = b:GetNormalTexture()
        local pushed = b:GetPushedTexture()
        local highlight = b:GetHighlightTexture()
        if normal then normal:SetAllPoints(b); normal:SetVertexColor(0.05, 0.24, 0.68, 1) end
        if pushed then pushed:SetAllPoints(b); pushed:SetVertexColor(0.02, 0.12, 0.38, 1) end
        if highlight then highlight:SetAllPoints(b); highlight:SetVertexColor(0.18, 0.42, 0.95, 0.65) end
        local text = b:GetFontString()
        if text then text:SetTextColor(1, 1, 1) end
    end
    return b
end

local function addHeading(parent, label, y)
    local fs = parent:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    fs:SetPoint("TOPLEFT", parent, "TOPLEFT", 8, y)
    fs:SetText("==================== " .. label .. " ====================")
    fs:SetTextColor(1, 0.82, 0.05)
    return fs
end

local function addCheckbox(parent, key, label, x, y, tooltip)
    local name = "AnUltraLoggerConfigCheck_" .. key
    local check = CreateFrame("CheckButton", name, parent, "UICheckButtonTemplate")
    check:SetWidth(22)
    check:SetHeight(22)
    check:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
    local labelText = getglobal and getglobal(name .. "Text")
    if labelText then
        labelText:SetText(label)
        labelText:SetJustifyH("LEFT")
    end
    check.settingKey = key
    check:SetScript("OnClick", function(self)
        if AUL.SetConfigOption then
            AUL:SetConfigOption(self.settingKey, not not self:GetChecked())
        elseif AnUltraLoggerDB and AnUltraLoggerDB.settings then
            AnUltraLoggerDB.settings[self.settingKey] = not not self:GetChecked()
        end
    end)
    if tooltip then
        check:SetScript("OnEnter", function(self)
            if not GameTooltip then return end
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetText(tooltip, 1, 1, 1, 1, true)
            GameTooltip:Show()
        end)
        check:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
    end
    configChecks[key] = check
    return check
end

local function addNumberField(parent, key, label, xLabel, xInput, y, minValue, maxValue, integer)
    local fs = parent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    fs:SetPoint("TOPLEFT", parent, "TOPLEFT", xLabel, y - 4)
    fs:SetText(label)
    local eb = CreateFrame("EditBox", "AnUltraLoggerConfigNumber_" .. key, parent, "InputBoxTemplate")
    eb:SetWidth(72)
    eb:SetHeight(22)
    eb:SetPoint("TOPLEFT", parent, "TOPLEFT", xInput, y)
    eb:SetAutoFocus(false)
    eb:SetMaxLetters(8)
    eb:SetJustifyH("CENTER")
    eb:SetScript("OnEnterPressed", function(self)
        self:ClearFocus()
        if AUL.ApplyNumericConfig then AUL:ApplyNumericConfig() end
    end)
    eb:SetScript("OnEscapePressed", function(self)
        self:ClearFocus()
        if AUL.RefreshUI then AUL:RefreshUI("config") end
    end)
    eb.configKey = key
    numericFields[key] = { edit = eb, min = minValue, max = maxValue, integer = integer }
    return eb
end

local function refreshConfigControls()
    if not AnUltraLoggerDB or not AnUltraLoggerDB.settings then return end
    local settings = AnUltraLoggerDB.settings
    for key, check in pairs(configChecks) do
        check:SetChecked(settings[key] ~= false and not not settings[key])
    end
    for key, row in pairs(numericFields) do
        if not row.edit:HasFocus() then
            local value = settings[key]
            if value == nil then value = row.min end
            if row.integer then
                row.edit:SetText(tostring(math.floor(tonumber(value) or row.min)))
            else
                row.edit:SetText(string.format("%.2f", tonumber(value) or row.min))
            end
        end
    end
    local profilingEnabled = AUL:IsScriptProfileEnabled()
    if profileEnableButton then
        if profilingEnabled then profileEnableButton:Disable() else profileEnableButton:Enable() end
    end
    if profileDisableButton then
        if profilingEnabled then profileDisableButton:Enable() else profileDisableButton:Disable() end
    end
end

local function createConfigPanel()
    if configFrame then return end
    configFrame = CreateFrame("Frame", "AnUltraLoggerConfigContent", scroll)
    configFrame:SetWidth(710)
    configFrame:SetHeight(790)

    local y = -8
    addHeading(configFrame, "GENERAL", y)
    y = y - 24
    addCheckbox(configFrame, "active", "AUL Active (OFF pauses logging; /aul still works)", 8, y,
        "Soft-disables AUL without unloading it. Diagnostic history is preserved.")
    y = y - 24
    addCheckbox(configFrame, "chatNotify", "Chat warnings", 8, y,
        "Turn chat messages on/off independently of incident recording.")
    y = y - 24
    addCheckbox(configFrame, "recordStalls", "Record stall incidents", 8, y,
        "When off, AUL still tracks transitions but does not save new stall incident records.")
    y = y - 24
    addCheckbox(configFrame, "recordTransitions", "Record transitions and timelines", 8, y,
        "Stops new transition captures. Existing pending captures may finish.")
    y = y - 24
    addCheckbox(configFrame, "recordLoginCaptures", "Record login initialization captures", 8, y,
        "Stops new login captures. An active capture is finalized if this is turned off.")
    y = y - 24
    addCheckbox(configFrame, "showSelectableHint", "Show selectable-report helper in the header", 8, y,
        "Controls the small Ctrl+A / Ctrl+C hint at the top-left of the window.")

    y = y - 34
    addHeading(configFrame, "DIAGNOSTICS", y)
    y = y - 24
    addCheckbox(configFrame, "deepDiagnostics", "Deep per-addon memory diagnostics (may pause the UI)", 8, y,
        "Opt-in memory snapshots can be expensive on large addon sets.")
    y = y - 24
    addCheckbox(configFrame, "retainCPUHistory", "Retain rolling CPU history (up to 180 seconds / 80 samples)", 8, y,
        "Turning this off can make pre-stall CPU comparisons unavailable.")
    y = y - 30
    profileEnableButton = makeButton(configFrame, "Enable CPU Profiling (reload)", 190, 8, y, function()
        if AUL:IsScriptProfileEnabled() then
            if AUL.Print then AUL:Print("CPU profiling is already ON.") end
            refreshConfigControls()
        elseif StaticPopup_Show then
            StaticPopup_Show("AUL_PROFILE_ON_CONFIRM")
        end
    end)
    profileDisableButton = makeButton(configFrame, "Disable CPU Profiling (reload)", 190, 205, y, function()
        if not AUL:IsScriptProfileEnabled() then
            if AUL.Print then AUL:Print("CPU profiling is already OFF.") end
            refreshConfigControls()
        elseif StaticPopup_Show then
            StaticPopup_Show("AUL_PROFILE_OFF_CONFIRM")
        end
    end)
    local profileHint = configFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    profileHint:SetPoint("TOPLEFT", configFrame, "TOPLEFT", 405, y - 5)
    profileHint:SetWidth(290)
    profileHint:SetJustifyH("LEFT")
    profileHint:SetText("Both actions require confirmation and reload; profiling may reduce FPS.")

    y = y - 36
    addHeading(configFrame, "RECORDING THRESHOLDS AND RETENTION", y)
    y = y - 29
    addNumberField(configFrame, "recordThreshold", "Stall threshold (s)", 10, 185, y, 0.25, 60, false)
    addNumberField(configFrame, "notifyThreshold", "Chat warning threshold (s)", 360, 555, y, 0.25, 60, false)
    y = y - 30
    addNumberField(configFrame, "sampleInterval", "CPU snapshot interval (s)", 10, 185, y, 1, 10, false)
    addNumberField(configFrame, "memoryInterval", "Memory snapshot interval (s)", 360, 555, y, 1, 60, false)
    y = y - 30
    addNumberField(configFrame, "transitionWindow", "Transition window (s)", 10, 185, y, 1, 120, false)
    addNumberField(configFrame, "loginCaptureSeconds", "Login capture window (s)", 360, 555, y, 15, 600, false)
    y = y - 30
    addNumberField(configFrame, "severeThreshold", "Severe-stall threshold (s)", 10, 185, y, 1, 600, false)
    addNumberField(configFrame, "topCount", "Rows retained per snapshot", 360, 555, y, 1, 50, true)
    y = y - 30
    addNumberField(configFrame, "displayCPUCount", "CPU rows displayed", 10, 185, y, 1, 50, true)
    addNumberField(configFrame, "displayMemoryCount", "Memory rows displayed", 360, 555, y, 1, 50, true)
    y = y - 30
    addNumberField(configFrame, "maxIncidents", "Retained incidents", 10, 185, y, 1, 200, true)
    addNumberField(configFrame, "maxTransitions", "Retained transitions", 360, 555, y, 1, 200, true)
    y = y - 30
    addNumberField(configFrame, "maxLoginCaptures", "Retained login captures", 10, 185, y, 1, 50, true)
    addNumberField(configFrame, "recentEventLimit", "Recent event limit", 360, 555, y, 10, 200, true)
    y = y - 30
    addNumberField(configFrame, "incidentEventCount", "Events shown per incident", 10, 185, y, 1, 40, true)

    y = y - 31
    makeButton(configFrame, "Apply Numeric Settings", 160, 8, y, function()
        if AUL.ApplyNumericConfig then AUL:ApplyNumericConfig() end
    end, true)
    local ranges = configFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    ranges:SetPoint("TOPLEFT", configFrame, "TOPLEFT", 180, y - 5)
    ranges:SetText("Changes apply immediately; invalid values are rejected.")

    y = y - 39
    addHeading(configFrame, "DATA AND SYSTEM", y)
    y = y - 29
    makeButton(configFrame, "Clear Records", 112, 8, y, function()
        if StaticPopup_Show then StaticPopup_Show("AUL_CLEAR_CONFIRM") end
    end)
    makeButton(configFrame, "Reset to Defaults", 126, 128, y, function()
        if StaticPopup_Show then StaticPopup_Show("AUL_RESET_CONFIRM") end
    end, true)
    makeButton(configFrame, "Reload UI", 90, 262, y, function()
        if StaticPopup_Show then StaticPopup_Show("AUL_RELOAD_CONFIRM") end
    end)
    local note = configFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    note:SetPoint("TOPLEFT", configFrame, "TOPLEFT", 8, y - 31)
    note:SetWidth(680)
    note:SetJustifyH("LEFT")
    note:SetText("Reset to Defaults restores configuration only. It does not delete incidents, transitions, login captures, or change WoW's scriptProfile CVar.")

    configFrame:SetHeight(math.abs(y) + 80)
    configFrame:Hide()
    refreshConfigControls()
end

local function definePopups()
    if not StaticPopupDialogs then return end
    StaticPopupDialogs["AUL_CLEAR_CONFIRM"] = {
        text = "Clear all saved AUL incidents, transitions, and login captures? This cannot be undone.",
        button1 = "Clear Records", button2 = "Cancel",
        OnAccept = function() if AUL.ClearRecords then AUL:ClearRecords() end end,
        timeout = 0, whileDead = 1, hideOnEscape = 1, preferredIndex = 3,
    }
    StaticPopupDialogs["AUL_RESET_CONFIRM"] = {
        text = "Reset AUL configuration to its original defaults? Diagnostic history will be preserved and scriptProfile will not be changed.",
        button1 = "Reset Defaults", button2 = "Cancel",
        OnAccept = function() if AUL.ResetConfigToDefaults then AUL:ResetConfigToDefaults() end end,
        timeout = 0, whileDead = 1, hideOnEscape = 1, preferredIndex = 3,
    }
    StaticPopupDialogs["AUL_RELOAD_CONFIRM"] = {
        text = "Reload the user interface now? The game UI will briefly reload.",
        button1 = "Reload UI", button2 = "Cancel",
        OnAccept = function() if ReloadUI then ReloadUI() end end,
        timeout = 0, whileDead = 1, hideOnEscape = 1, preferredIndex = 3,
    }
    StaticPopupDialogs["AUL_PROFILE_ON_CONFIRM"] = {
        text = "Enable CPU profiling? This can reduce FPS and adds overhead. A UI reload is required for reliable per-addon CPU measurements.",
        button1 = "Enable and Reload", button2 = "Cancel",
        OnAccept = function()
            if SetCVar then SetCVar("scriptProfile", "1") end
            if ReloadUI then ReloadUI() elseif AUL.Print then AUL:Print("scriptProfile set to ON; reload the UI before relying on CPU attribution.") end
        end,
        timeout = 0, whileDead = 1, hideOnEscape = 1, preferredIndex = 3,
    }
    StaticPopupDialogs["AUL_PROFILE_OFF_CONFIRM"] = {
        text = "Disable CPU profiling? This will stop per-addon CPU attribution after the UI reload. Stall timing and event logging will continue.",
        button1 = "Disable and Reload", button2 = "Cancel",
        OnAccept = function()
            if SetCVar then SetCVar("scriptProfile", "0") end
            if ReloadUI then ReloadUI() elseif AUL.Print then AUL:Print("scriptProfile set to OFF; reload the UI to apply it cleanly.") end
        end,
        timeout = 0, whileDead = 1, hideOnEscape = 1, preferredIndex = 3,
    }
end

definePopups()

local function ensureUI()
    if frame then return end

    frame = CreateFrame("Frame", "AnUltraLoggerMainFrame", UIParent)
    frame:SetWidth(780)
    frame:SetHeight(540)
    frame:SetPoint("CENTER", UIParent, "CENTER", 0, 20)
    frame:SetFrameStrata("DIALOG")
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", function(self) self:StartMoving() end)
    frame:SetScript("OnDragStop", function(self) self:StopMovingOrSizing() end)
    frame:SetClampedToScreen(true)
    frame:SetBackdrop({
        bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
        tile = true, tileSize = 32, edgeSize = 32,
        insets = { left = 11, right = 12, top = 12, bottom = 11 },
    })
    frame:Hide()

    hintText = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    hintText:SetPoint("TOPLEFT", frame, "TOPLEFT", 18, -18)
    hintText:SetText("Report text is selectable: Ctrl+A, Ctrl+C")

    local title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOP", frame, "TOP", 0, -16)
    title:SetText("An Ultra Logger v" .. tostring(AUL.version or "?"))
    title:SetJustifyH("CENTER")

    statusText = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    statusText:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -42, -20)
    statusText:SetJustifyH("RIGHT")

    local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -5, -5)

    makeButton(frame, "Status", 64, 18, -48, function() AUL:RefreshUI("status") end)
    makeButton(frame, "Last Stall", 75, 86, -48, function() AUL:RefreshUI("last") end)
    makeButton(frame, "Login", 58, 165, -48, function() AUL:RefreshUI("login") end)
    makeButton(frame, "Transition", 75, 227, -48, function() AUL:RefreshUI("transition") end)
    makeButton(frame, "Addons", 75, 306, -48, function() AUL:RefreshUI("watch") end)
    makeButton(frame, "Export", 58, 385, -48, function() AUL:RefreshUI("export") end)
    makeButton(frame, "Compare", 65, 447, -48, function() AUL:RefreshUI("compare") end)
    makeButton(frame, "Clear", 55, 516, -48, function()
        if StaticPopup_Show then StaticPopup_Show("AUL_CLEAR_CONFIRM") end
    end)
    makeButton(frame, "Config", 72, 590, -48, function() AUL:RefreshUI("config") end, true)

    scroll = CreateFrame("ScrollFrame", "AnUltraLoggerScrollFrame", frame, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", frame, "TOPLEFT", 20, -80)
    scroll:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -34, 20)

    editBox = CreateFrame("EditBox", "AnUltraLoggerReportEditBox", scroll)
    editBox:SetMultiLine(true)
    editBox:SetAutoFocus(false)
    editBox:EnableMouse(true)
    editBox:SetFontObject(ChatFontNormal)
    editBox:SetWidth(710)
    editBox:SetTextInsets(4, 4, 4, 4)
    editBox:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    editBox:SetScript("OnTextChanged", function() scroll:UpdateScrollChildRect() end)
    scroll:SetScrollChild(editBox)

    createConfigPanel()
end

local NUMERIC_KEYS = {
    "recordThreshold", "notifyThreshold", "sampleInterval", "memoryInterval",
    "transitionWindow", "loginCaptureSeconds", "severeThreshold", "topCount",
    "displayCPUCount", "displayMemoryCount", "maxIncidents", "maxTransitions",
    "maxLoginCaptures", "recentEventLimit", "incidentEventCount",
}

function AUL:ApplyNumericConfig()
    if not AnUltraLoggerDB or not AnUltraLoggerDB.settings then return end
    local values = {}
    for i = 1, #NUMERIC_KEYS do
        local key = NUMERIC_KEYS[i]
        local row = numericFields[key]
        if row then
            local value = tonumber(row.edit:GetText())
            if not value or value < row.min or value > row.max then
                self:Print(string.format("Invalid %s value. Allowed range: %s to %s.", key, tostring(row.min), tostring(row.max)))
                row.edit:SetFocus()
                return
            end
            if row.integer then value = math.floor(value + 0.5) end
            values[key] = value
        end
    end
    local settings = AnUltraLoggerDB.settings
    for key, value in pairs(values) do settings[key] = value end
    local rt = self.runtime
    rt.elapsedSample = 0
    rt.elapsedMemory = 0
    rt.cpuBaseline = nil
    rt.memoryBaseline = nil
    while #AnUltraLoggerDB.incidents > settings.maxIncidents do table.remove(AnUltraLoggerDB.incidents, 1) end
    while #AnUltraLoggerDB.transitions > settings.maxTransitions do table.remove(AnUltraLoggerDB.transitions, 1) end
    while #(AnUltraLoggerDB.loginCaptures or {}) > settings.maxLoginCaptures do table.remove(AnUltraLoggerDB.loginCaptures, 1) end
    while #rt.recentEvents > settings.recentEventLimit do table.remove(rt.recentEvents, 1) end
    self:Print("Numeric configuration applied. A fresh profiler baseline will be collected where available.")
    self:RefreshUI("config")
end

function AUL:RefreshUI(mode)
    if not frame or not frame:IsShown() then return end
    currentMode = mode or currentMode or "status"
    if currentMode == "config" then
        editBox:Hide()
        configFrame:Show()
        scroll:SetScrollChild(configFrame)
        refreshConfigControls()
        scroll:UpdateScrollChildRect()
        if scroll.SetVerticalScroll then scroll:SetVerticalScroll(0) end
    else
        configFrame:Hide()
        editBox:Show()
        scroll:SetScrollChild(editBox)
        local text
        if currentMode == "last" then
            local incidents = AnUltraLoggerDB and AnUltraLoggerDB.incidents or {}
            text = self:BuildIncidentText(incidents[#incidents])
        elseif currentMode == "transition" then
            local transitions = AnUltraLoggerDB and AnUltraLoggerDB.transitions or {}
            text = self:BuildTransitionText(transitions[#transitions])
        elseif currentMode == "login" then
            text = self:BuildLoginText()
        elseif currentMode == "watch" then
            text = self:BuildWatchText()
        elseif currentMode == "export" then
            text = self:BuildExportText()
        elseif currentMode == "compare" then
            text = self:BuildCompareText()
        else
            currentMode = "status"
            text = self:BuildStatusText()
        end
        editBox:SetText(text or "")
        editBox:SetCursorPosition(0)
        scroll:UpdateScrollChildRect()
        if scroll.SetVerticalScroll then scroll:SetVerticalScroll(0) end
    end
    local enabled = self:IsScriptProfileEnabled()
    statusText:SetText(enabled and "CPU profiling ON" or "CPU profiling OFF")
    if enabled then statusText:SetTextColor(0.20, 1.00, 0.20) else statusText:SetTextColor(1.00, 0.20, 0.20) end
    if hintText then
        local showHint = not (AnUltraLoggerDB and AnUltraLoggerDB.settings and AnUltraLoggerDB.settings.showSelectableHint == false)
        if showHint then hintText:Show() else hintText:Hide() end
    end
end

function AUL:ShowUI(mode)
    ensureUI()
    frame:Show()
    self:RefreshUI(mode or currentMode)
end

function AUL:ToggleUI()
    ensureUI()
    if frame:IsShown() then
        frame:Hide()
    else
        self:ShowUI(currentMode)
    end
end
