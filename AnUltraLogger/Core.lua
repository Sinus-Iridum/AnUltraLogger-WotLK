-- An Ultra Logger
-- WoW 3.3.5a diagnostic logger
-- Author / Maintainer: Sinus_Iridum

local ADDON_NAME = "AnUltraLogger"
local VERSION = "1.05.002"

AnUltraLogger = AnUltraLogger or {}
local AUL = AnUltraLogger
AUL.version = VERSION
AUL.addonName = ADDON_NAME

local floor = math.floor
local max = math.max
local min = math.min
local abs = math.abs
local format = string.format
local sort = table.sort
local insert = table.insert
local remove = table.remove
local concat = table.concat

local function nowMS()
    if debugprofilestop then
        return debugprofilestop()
    end
    return GetTime() * 1000
end

local function safeDate()
    if date then
        return date("%Y-%m-%d %H:%M:%S")
    end
    return tostring(time and time() or 0)
end

local function trim(s)
    s = tostring(s or "")
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function boolText(v)
    return v and "yes" or "no"
end

local DEFAULTS = {
    recordThreshold = 1.00,
    notifyThreshold = 2.00,
    severeThreshold = 10.00,
    sampleInterval = 3.00,
    memoryInterval = 15.00,
    deepDiagnostics = false,
    transitionWindow = 15.00,
    topCount = 15,
    displayCPUCount = 15,
    displayMemoryCount = 10,
    maxIncidents = 60,
    maxTransitions = 40,
    recentEventLimit = 40,
    incidentEventCount = 14,
    loginCaptureSeconds = 120.00,
    maxLoginCaptures = 10,
    chatNotify = true,
    active = true,
    recordStalls = true,
    recordTransitions = true,
    recordLoginCaptures = true,
    retainCPUHistory = true,
    showSelectableHint = true,
    activeNote = "",
}

AUL.runtime = {
    initialized = false,
    elapsedSample = 0,
    elapsedMemory = 0,
    cpuBaseline = nil,
    memoryBaseline = nil,
    cpuHistory = {},
    profileEpoch = 0,
    memoryStateEpoch = 0,
    recentEvents = {},
    pendingTransitions = {},
    loginCapture = nil,
    lastOnUpdateTime = nil,
    sessionId = nil,
    lastZone = nil,
    lastSubZone = nil,
    lastSnapshotOverheadMS = 0,
    lastMemorySnapshotOverheadMS = nil,
    startupTime = GetTime(),
    lastProfileState = nil,
    addonIndexCache = nil,
    activeNote = "",
    lastKnownZone = nil,
    lastKnownSubZone = nil,
    lastEventTime = nil,
    awaitingFirstWorldEntry = false,
    worldEntryCount = 0,
}

local function copyMap(src)
    if not src then return nil end
    local dst = {}
    for k, v in pairs(src) do
        dst[k] = v
    end
    return dst
end

local function copyArray(src, maxCount)
    local dst = {}
    if not src then return dst end
    local start = 1
    if maxCount and #src > maxCount then
        start = #src - maxCount + 1
    end
    local j = 1
    for i = start, #src do
        local v = src[i]
        if type(v) == "table" then
            local t = {}
            for k2, v2 in pairs(v) do t[k2] = v2 end
            dst[j] = t
        else
            dst[j] = v
        end
        j = j + 1
    end
    return dst
end

local function applyDefaults(target, defaults)
    for k, v in pairs(defaults) do
        if target[k] == nil then target[k] = v end
    end
end

local CPU_HISTORY_SECONDS = 180.0
local CPU_HISTORY_MAX_SAMPLES = 80
local LOGIN_TIMELINE_MAX_EVENTS = 180

function AUL:RecordCPUSnapshot(snapshot, overhead, timestamp, source)
    if not snapshot then return end
    if AnUltraLoggerDB and AnUltraLoggerDB.settings and AnUltraLoggerDB.settings.retainCPUHistory == false then return end
    local rt = self.runtime
    rt.cpuHistory = rt.cpuHistory or {}
    timestamp = timestamp or GetTime()
    local history = rt.cpuHistory
    local last = history[#history]
    if last and timestamp < (last.t or timestamp) then
        -- A client timer reset invalidates this in-memory history.
        history = {}
        rt.cpuHistory = history
    end
    insert(history, {
        t = timestamp,
        data = snapshot,
        overhead = overhead or 0,
        profileEnabled = true,
        profileEpoch = rt.profileEpoch or 0,
        source = source or "snapshot",
    })
    while #history > CPU_HISTORY_MAX_SAMPLES do remove(history, 1) end
    while #history > 0 and timestamp - (history[1].t or timestamp) > CPU_HISTORY_SECONDS do
        remove(history, 1)
    end
end

function AUL:FindCPUHistoryBaseline(stallStart)
    local history = self.runtime.cpuHistory or {}
    for i = #history, 1, -1 do
        local sample = history[i]
        if sample and sample.profileEnabled and (sample.profileEpoch or 0) == (self.runtime.profileEpoch or 0) and sample.data and sample.t and sample.t <= stallStart then
            return sample
        end
    end
    return nil
end

function AUL:AddLoginTimelineEvent(capture, event, detail, timestamp)
    if not capture then return end
    timestamp = timestamp or GetTime()
    capture.timeline = capture.timeline or {}
    local line = capture.timeline[#capture.timeline]
    if line and line.event == event and (line.detail or "") == (detail or "") and timestamp >= (line.lastT or line.t or timestamp) and timestamp - (line.lastT or line.t or timestamp) <= 0.50 then
        line.count = (line.count or 1) + 1
        line.lastT = timestamp
        return
    end
    local entry = {
        t = timestamp,
        lastT = timestamp,
        offset = timestamp - (capture.started or timestamp),
        event = event,
        detail = detail,
        count = 1,
    }
    if line and timestamp < (line.t or timestamp) then
        -- A stall marker may be inserted after recovery with an estimated start
        -- earlier than the latest recorded event; keep the displayed timeline ordered.
        local at = #capture.timeline + 1
        while at > 1 and (capture.timeline[at - 1].t or timestamp) > timestamp do at = at - 1 end
        insert(capture.timeline, at, entry)
    else
        insert(capture.timeline, entry)
    end
    while #capture.timeline > LOGIN_TIMELINE_MAX_EVENTS do
        remove(capture.timeline, 1)
        capture.timelineDropped = (capture.timelineDropped or 0) + 1
    end
end

function AUL:BeginLoginCapture()
    if not AnUltraLoggerDB then return end
    if AnUltraLoggerDB.settings.recordLoginCaptures == false or AnUltraLoggerDB.settings.active == false then return end
    local rt = self.runtime
    if rt.loginCapture then self:FinalizeLoginCapture("replaced by a new PLAYER_LOGIN") end
    local started = GetTime()
    local id = AnUltraLoggerDB.nextLoginCaptureId or 1
    AnUltraLoggerDB.nextLoginCaptureId = id + 1
    local zone, sub = self:GetZoneSnapshot()
    local capture = {
        id = id,
        sessionId = rt.sessionId,
        timestamp = safeDate(),
        started = started,
        deadline = started + (AnUltraLoggerDB.settings.loginCaptureSeconds or DEFAULTS.loginCaptureSeconds),
        windowSeconds = AnUltraLoggerDB.settings.loginCaptureSeconds or DEFAULTS.loginCaptureSeconds,
        zone = zone,
        subZone = sub,
        lastKnownZoneAtStart = rt.lastKnownZone or zone or "",
        lastKnownSubZoneAtStart = rt.lastKnownSubZone or sub or "",
        note = trim(AnUltraLoggerDB.settings.activeNote or ""),
        scriptProfileAtStart = self:IsScriptProfileEnabled(),
        deepDiagnosticsAtStart = not not AnUltraLoggerDB.settings.deepDiagnostics,
        timeline = {},
        timelineDropped = 0,
        relatedIncidents = {},
        active = true,
    }
    -- Seed with recent events before PLAYER_LOGIN so addon loads immediately
    -- preceding the lifecycle event remain visible in the same timeline.
    local seedStart = started - 30.0
    for i = 1, #(rt.recentEvents or {}) do
        local e = rt.recentEvents[i]
        if e.t and e.t >= seedStart and e.t <= started then
            insert(capture.timeline, {
                t = e.t,
                lastT = e.lastT or e.t,
                offset = e.t - started,
                event = e.event,
                detail = e.detail,
                count = e.count or 1,
            })
        end
    end
    while #capture.timeline > LOGIN_TIMELINE_MAX_EVENTS do
        remove(capture.timeline, 1)
        capture.timelineDropped = (capture.timelineDropped or 0) + 1
    end
    rt.loginCapture = capture
end

function AUL:FinalizeLoginCapture(reason, suppressUIRefresh)
    local rt = self.runtime
    local capture = rt and rt.loginCapture
    if not capture or not AnUltraLoggerDB then return end
    local ended = GetTime()
    self:AddLoginTimelineEvent(capture, "AUL_LOGIN_CAPTURE_END", reason or "observation ended", ended)
    capture.ended = ended
    capture.endedTimestamp = safeDate()
    capture.durationSeconds = max(0, ended - (capture.started or ended))
    capture.finishReason = reason or "observation ended"
    capture.active = false
    local saved = {
        id = capture.id,
        sessionId = capture.sessionId,
        timestamp = capture.timestamp,
        started = capture.started,
        ended = capture.ended,
        endedTimestamp = capture.endedTimestamp,
        durationSeconds = capture.durationSeconds,
        windowSeconds = capture.windowSeconds,
        finishReason = capture.finishReason,
        zone = capture.zone,
        subZone = capture.subZone,
        lastKnownZoneAtStart = capture.lastKnownZoneAtStart or "",
        lastKnownSubZoneAtStart = capture.lastKnownSubZoneAtStart or "",
        note = capture.note,
        scriptProfileAtStart = capture.scriptProfileAtStart,
        deepDiagnosticsAtStart = capture.deepDiagnosticsAtStart,
        timeline = copyArray(capture.timeline, LOGIN_TIMELINE_MAX_EVENTS),
        timelineDropped = capture.timelineDropped or 0,
        relatedIncidents = copyArray(capture.relatedIncidents, 30),
    }
    AnUltraLoggerDB.loginCaptures = AnUltraLoggerDB.loginCaptures or {}
    insert(AnUltraLoggerDB.loginCaptures, saved)
    while #AnUltraLoggerDB.loginCaptures > (AnUltraLoggerDB.settings.maxLoginCaptures or DEFAULTS.maxLoginCaptures) do
        remove(AnUltraLoggerDB.loginCaptures, 1)
    end
    rt.lastLoginCapture = saved
    rt.loginCapture = nil
    if not suppressUIRefresh and self.RefreshUI then self:RefreshUI("login") end
end

function AUL:LinkIncidentToLoginCapture(incident, stallStart, stallEnd)
    local capture = self.runtime.loginCapture
    if not capture or not incident then return end
    local captureEnd = capture.deadline or (capture.started + (capture.windowSeconds or DEFAULTS.loginCaptureSeconds))
    local timingValid = incident.timingAnchorValid ~= false
    local relation

    if timingValid then
        if stallEnd < capture.started or stallStart > captureEnd then return end
        relation = "OVERLAPS LOGIN INITIALIZATION"
    else
        -- The reported OnUpdate duration cannot safely place the stall's start.
        -- Link by its detection/resume timestamp only, and never fabricate a
        -- precise AUL_STALL marker in the login timeline.
        if stallEnd < capture.started or stallEnd > captureEnd then return end
        relation = "DETECTED DURING LOGIN CAPTURE; TIMING ANCHOR UNCERTAIN; NOT PLACED ON TIMELINE"
    end

    insert(capture.relatedIncidents, {
        id = incident.id,
        duration = incident.duration,
        timestamp = incident.timestamp,
        relation = relation,
    })
    if timingValid then
        self:AddLoginTimelineEvent(capture, "AUL_STALL", format("Incident #%s %.3fs; %s", tostring(incident.id), incident.duration or 0, relation), stallStart)
    end
end

function AUL:BuildLoginText(capture)
    if not capture then
        local active = self.runtime and self.runtime.loginCapture
        if active then
            capture = active
        else
            local saved = AnUltraLoggerDB and AnUltraLoggerDB.loginCaptures or {}
            capture = saved[#saved]
        end
    end
    if not capture then
        return "No login initialization capture has been recorded yet. AUL starts one at PLAYER_LOGIN; use /aul login after login or /reload."
    end
    local active = capture.active == true
    local now = GetTime()
    local elapsed = active and max(0, now - (capture.started or now)) or (capture.durationSeconds or max(0, (capture.ended or now) - (capture.started or now)))
    local out = {}
    out[#out + 1] = "An Ultra Logger - Login Initialization Capture #" .. tostring(capture.id or "?")
    out[#out + 1] = "============================================================"
    out[#out + 1] = "Status: " .. (active and "ACTIVE - collecting lifecycle events" or "COMPLETE")
    out[#out + 1] = "Started: " .. tostring(capture.timestamp or "unknown")
    out[#out + 1] = format("Observed elapsed time: %.2f sec | configured window: %.2f sec", elapsed, capture.windowSeconds or DEFAULTS.loginCaptureSeconds)
    if active then
        out[#out + 1] = format("Remaining observation time: %.2f sec", max(0, (capture.deadline or now) - now))
    else
        out[#out + 1] = "Ended: " .. tostring(capture.endedTimestamp or "unknown") .. " | reason: " .. tostring(capture.finishReason or "unknown")
    end
    out[#out + 1] = "Session ID: " .. tostring(capture.sessionId or "?")
    out[#out + 1] = "Zone at PLAYER_LOGIN: " .. self:FormatZone(capture.zone, capture.subZone, capture.lastKnownZoneAtStart, capture.lastKnownSubZoneAtStart)
    out[#out + 1] = "scriptProfile at PLAYER_LOGIN: " .. boolText(capture.scriptProfileAtStart)
    out[#out + 1] = "Deep memory diagnostics at PLAYER_LOGIN: " .. boolText(capture.deepDiagnosticsAtStart)
    if capture.note and capture.note ~= "" then out[#out + 1] = "Test note: " .. capture.note end
    out[#out + 1] = ""
    out[#out + 1] = "==================== LOGIN TIMELINE ===================="
    out[#out + 1] = "Login timeline (offset from PLAYER_LOGIN; negative offsets are preceding events):"
    if (capture.timelineDropped or 0) > 0 then out[#out + 1] = format("  (... %d earlier timeline entries dropped ...)", capture.timelineDropped) end
    local uncertainStallIds = {}
    for i = 1, #(capture.relatedIncidents or {}) do
        local incident = capture.relatedIncidents[i]
        if string.lower(tostring(incident.relation or "")):find("timing anchor uncertain", 1, true) and incident.id then
            uncertainStallIds[tostring(incident.id)] = true
        end
    end
    local shownTimelineEntries = 0
    if capture.timeline and #capture.timeline > 0 then
        for i = 1, #capture.timeline do
            local e = capture.timeline[i]
            local markerId = e.event == "AUL_STALL" and e.detail and e.detail:match("Incident #(%d+)") or nil
            -- Older captures may contain a marker inserted by v1.03 even
            -- though its timing anchor was invalid. Hide that false precision
            -- in the report while preserving the underlying SavedVariables.
            if not (markerId and uncertainStallIds[markerId]) then
                local repeatText = (e.count or 1) > 1 and format(" x%d / %.3fs", e.count, max(0, (e.lastT or e.t or 0) - (e.t or 0))) or ""
                local detail = (e.detail and e.detail ~= "") and (" - " .. e.detail) or ""
                out[#out + 1] = format("  %+8.3fs  %s%s%s", e.offset or 0, e.event or "?", repeatText, detail)
                shownTimelineEntries = shownTimelineEntries + 1
            end
        end
        if shownTimelineEntries == 0 then
            out[#out + 1] = "  (no reliable lifecycle timeline entries remain after suppressing uncertain legacy stall markers)"
        elseif shownTimelineEntries < #capture.timeline then
            out[#out + 1] = "  (legacy stall markers with uncertain timing were suppressed; see Related stall incidents below)"
        end
    else
        out[#out + 1] = "  (no lifecycle events captured)"
    end
    if capture.relatedIncidents and #capture.relatedIncidents > 0 then
        out[#out + 1] = ""
        out[#out + 1] = "Related stall incidents:"
        for i = 1, #capture.relatedIncidents do
            local incident = capture.relatedIncidents[i]
            local when = incident.timestamp and (" at " .. tostring(incident.timestamp)) or ""
            out[#out + 1] = format("  Incident #%s %.3fs%s - %s", tostring(incident.id or "?"), incident.duration or 0, when, tostring(incident.relation or "related"))
        end
    end
    out[#out + 1] = ""
    out[#out + 1] = "AUL note: the timeline correlates events with stalls; it does not prove an event or addon caused a stall."
    return concat(out, "\n")
end

function AUL:Print(msg)
    if DEFAULT_CHAT_FRAME then
        DEFAULT_CHAT_FRAME:AddMessage("|cff66ccff[AUL]|r " .. tostring(msg))
    end
end

function AUL:IsScriptProfileEnabled()
    if not GetCVar then return false end
    local value = GetCVar("scriptProfile")
    return tostring(value) == "1"
end

function AUL:GetZoneSnapshot()
    local zone = GetRealZoneText and GetRealZoneText() or ""
    local zoneText = GetZoneText and GetZoneText() or zone
    local sub = GetSubZoneText and GetSubZoneText() or ""
    if zoneText and zoneText ~= "" and zoneText ~= "Unknown" and zoneText ~= "unknown" then zone = zoneText end
    zone, sub = zone or "", sub or ""
    if zone == "Unknown" or zone == "unknown" then zone = "" end
    if zone ~= "" then
        self.runtime.lastKnownZone = zone
        self.runtime.lastKnownSubZone = sub
    end
    return zone, sub
end

function AUL:FormatZone(zone, sub, fallbackZone, fallbackSub)
    zone, sub = zone or "", sub or ""
    if zone ~= "" then
        return zone .. (sub ~= "" and (" / " .. sub) or "")
    end
    local rt = self.runtime or {}
    local lastZone, lastSub
    if fallbackZone ~= nil then
        lastZone, lastSub = fallbackZone, fallbackSub
    else
        lastZone, lastSub = rt.lastKnownZone, rt.lastKnownSubZone
    end
    if lastZone and lastZone ~= "" then
        local last = lastZone .. ((lastSub and lastSub ~= "") and (" / " .. lastSub) or "")
        return "unknown (last known: " .. last .. ")"
    end
    return "unknown"
end

function AUL:AddTimelineEvent(transition, event, detail, timestamp)
    if not transition then return end
    transition.timeline = transition.timeline or {}
    timestamp = timestamp or GetTime()
    local line = transition.timeline[#transition.timeline]
    if line and line.event == event and (line.detail or "") == (detail or "") and timestamp - (line.lastT or line.t or timestamp) <= 0.50 then
        line.count = (line.count or 1) + 1
        line.lastT = timestamp
        return
    end
    insert(transition.timeline, {
        t = timestamp,
        lastT = timestamp,
        offset = max(0, timestamp - (transition.started or timestamp)),
        event = event,
        detail = detail,
        count = 1,
    })
    local cap = 60
    while #transition.timeline > cap do
        remove(transition.timeline, 1)
        transition.timelineDropped = (transition.timelineDropped or 0) + 1
    end
end

function AUL:RefreshAddonIndexCache()
    local rt = self.runtime
    local list = {}
    if not GetNumAddOns or not GetAddOnInfo then
        rt.addonIndexCache = list
        return
    end
    local player = UnitName and UnitName("player") or nil
    for i = 1, GetNumAddOns() do
        local name, title, notes, loadable, reason = GetAddOnInfo(i)
        if name then
            local loaded = IsAddOnLoaded and not not IsAddOnLoaded(name) or false
            local enabledState
            if GetAddOnEnableState and player then
                local ok, state = pcall(GetAddOnEnableState, player, name)
                if ok and type(state) == "number" then enabledState = state end
            end
            -- The per-character enable state is authoritative when available.
            -- An addon disabled in the AddOns panel may remain loaded until a
            -- reload, but it should not remain in the enabled-addon inventory.
            local enabled = enabledState ~= nil and enabledState > 0 or (enabledState == nil and loaded) or false
            list[#list + 1] = {
                index = i,
                name = name,
                title = title,
                notes = notes,
                loaded = loaded,
                enabledState = enabledState,
                enabled = enabled,
                loadable = loadable,
                reason = reason,
            }
        end
    end
    rt.addonIndexCache = list
end

function AUL:MarkAddonLoaded(name)
    if not name or name == "" then return end
    local cache = self.runtime.addonIndexCache
    if not cache then
        self:RefreshAddonIndexCache()
        cache = self.runtime.addonIndexCache
    end
    for i = 1, #(cache or {}) do
        if cache[i].name == name then
            cache[i].loaded = true
            return
        end
    end
    self:RefreshAddonIndexCache()
    cache = self.runtime.addonIndexCache
    for i = 1, #(cache or {}) do
        if cache[i].name == name then cache[i].loaded = true end
    end
end

function AUL:PushRecentEvent(event, detail)
    local rt = self.runtime
    local zone, sub = self:GetZoneSnapshot()
    local timestamp = GetTime()
    local entry = {
        t = timestamp,
        lastT = timestamp,
        wall = safeDate(),
        event = event,
        detail = detail,
        zone = zone,
        subZone = sub,
        count = 1,
    }
    local last = rt.recentEvents[#rt.recentEvents]
    if last and last.event == event and (last.detail or "") == (detail or "") and timestamp - (last.lastT or last.t or timestamp) <= 0.50 then
        last.count = (last.count or 1) + 1
        last.lastT = timestamp
        last.zone = zone ~= "" and zone or last.zone
        last.subZone = sub ~= "" and sub or last.subZone
    else
        insert(rt.recentEvents, entry)
    end
    rt.lastEventTime = timestamp
    local limit = (AnUltraLoggerDB and AnUltraLoggerDB.settings and AnUltraLoggerDB.settings.recentEventLimit) or DEFAULTS.recentEventLimit
    while #rt.recentEvents > limit do remove(rt.recentEvents, 1) end

    for i = 1, #rt.pendingTransitions do
        local transition = rt.pendingTransitions[i]
        local horizon = (AnUltraLoggerDB and AnUltraLoggerDB.settings and AnUltraLoggerDB.settings.transitionWindow or DEFAULTS.transitionWindow) + 5
        if timestamp >= transition.started and timestamp <= transition.started + horizon then
            self:AddTimelineEvent(transition, event, detail, timestamp)
        end
    end

    local loginCapture = rt.loginCapture
    if loginCapture and timestamp <= (loginCapture.deadline or timestamp) then
        self:AddLoginTimelineEvent(loginCapture, event, detail, timestamp)
    end
end

function AUL:TakeCPUSnapshot(source)
    if not self:IsScriptProfileEnabled() then return nil, 0 end
    if not UpdateAddOnCPUUsage or not GetAddOnCPUUsage or not GetNumAddOns or not GetAddOnInfo then
        return nil, 0
    end

    local rt = self.runtime
    if not rt.addonIndexCache then self:RefreshAddonIndexCache() end
    local started = nowMS()
    local okUpdate = pcall(UpdateAddOnCPUUsage)
    if not okUpdate then return nil, max(0, nowMS() - started) end
    -- Timestamp the profiler counters immediately after the API refresh, before
    -- the addon enumeration itself can add measurable overhead.
    local snapshotTime = GetTime()
    local snap = {}
    local cache = rt.addonIndexCache or {}
    for i = 1, #cache do
        local entry = cache[i]
        if entry.loaded then
            local ok, value = pcall(GetAddOnCPUUsage, entry.index)
            if ok and type(value) == "number" then snap[entry.name] = value end
        end
    end
    local overhead = max(0, nowMS() - started)
    rt.lastSnapshotOverheadMS = overhead
    self:RecordCPUSnapshot(snap, overhead, snapshotTime, source or "snapshot")
    return snap, overhead, snapshotTime
end

function AUL:TakeMemorySnapshot()
    -- Per-addon memory enumeration is intentionally opt-in: on large addon sets,
    -- UpdateAddOnMemoryUsage can block the UI thread for hundreds of milliseconds.
    if not (AnUltraLoggerDB and AnUltraLoggerDB.settings and AnUltraLoggerDB.settings.deepDiagnostics) then
        return nil, 0
    end
    if not UpdateAddOnMemoryUsage or not GetAddOnMemoryUsage or not GetNumAddOns or not GetAddOnInfo then
        return nil, 0
    end

    local rt = self.runtime
    if not rt.addonIndexCache then self:RefreshAddonIndexCache() end
    local started = nowMS()
    local okUpdate = pcall(UpdateAddOnMemoryUsage)
    if not okUpdate then return nil, max(0, nowMS() - started) end
    local snapshotTime = GetTime()
    local snap = {}
    local cache = rt.addonIndexCache or {}
    for i = 1, #cache do
        local entry = cache[i]
        if entry.loaded then
            local ok, value = pcall(GetAddOnMemoryUsage, entry.index)
            if ok and type(value) == "number" then snap[entry.name] = value end
        end
    end
    local overhead = max(0, nowMS() - started)
    rt.lastMemorySnapshotOverheadMS = overhead
    return snap, overhead, snapshotTime
end

function AUL:DiffSnapshots(after, before, includeSelf)
    local rows = {}
    local total = 0
    if not after then return rows, total end
    before = before or {}
    for name, afterValue in pairs(after) do
        if includeSelf or name ~= ADDON_NAME then
            local delta = afterValue - (before[name] or 0)
            if delta > 0 then
                total = total + delta
                insert(rows, { name = name, delta = delta, total = afterValue })
            end
        end
    end
    sort(rows, function(a, b)
        if a.delta == b.delta then return a.name < b.name end
        return a.delta > b.delta
    end)
    return rows, total
end

function AUL:TopRows(rows, count)
    local out = {}
    count = count or (AnUltraLoggerDB and AnUltraLoggerDB.settings.topCount) or DEFAULTS.topCount
    for i = 1, min(count, #rows) do
        out[i] = rows[i]
    end
    return out
end

function AUL:ClassifyDuration(seconds)
    local severe = (AnUltraLoggerDB and AnUltraLoggerDB.settings.severeThreshold) or DEFAULTS.severeThreshold
    if seconds >= severe then return "SEVERE FREEZE" end
    if seconds >= 5 then return "FREEZE" end
    if seconds >= 2 then return "NOTICEABLE STALL" end
    return "STALL"
end

function AUL:BuildDiagnosis(stallSeconds, cpuRows, cpuTotal, cpuValid, cpuReason, scriptProfileAtCapture, cpuPreGapAge, cpuPostGapAge, cpuWallComparable)
    if not scriptProfileAtCapture then
        return "CPU attribution unavailable because scriptProfile was disabled at capture time."
    end
    if not cpuValid then
        return "CPU attribution unavailable: " .. tostring(cpuReason or "AUL could not establish a trustworthy, recent baseline.")
    end

    local stallMS = stallSeconds * 1000
    local top = cpuRows and cpuRows[1]
    if cpuPreGapAge and cpuPreGapAge > 0.25 then
        if top then
            return format("Top measured CPU delta: %s (+%.1f ms), but the baseline preceded the stall by %.2f sec. The delta includes pre-stall work, so its percentage of wall-stall duration is not a direct attribution.", top.name, top.delta, cpuPreGapAge)
        end
        return format("CPU baseline preceded the stall by %.2f sec, so a wall-stall coverage ratio would be misleading. No positive addon CPU delta was captured.", cpuPreGapAge)
    end
    if cpuPostGapAge and cpuPostGapAge > 0.25 then
        if top then
            return format("Top measured CPU delta: %s (+%.1f ms), but the post-resume CPU snapshot was delayed by %.2f sec. Raw deltas are available; the wall-time ratio is not directly comparable.", top.name, top.delta, cpuPostGapAge)
        end
        return format("The post-resume CPU snapshot was delayed by %.2f sec, so a wall-stall coverage ratio would be misleading. No positive addon CPU delta was captured.", cpuPostGapAge)
    end
    if cpuWallComparable == false then
        return "CPU deltas were captured, but the baseline/post-snapshot timing is not aligned closely enough for a wall-stall ratio. Treat addon rows as leads only."
    end
    if not top then
        return "No positive per-addon CPU delta was captured. This does not prove addons were uninvolved; the profiler only reports work represented by its counters."
    end

    local topRatio = stallMS > 0 and (top.delta / stallMS) or 0
    local totalRatio = stallMS > 0 and ((cpuTotal or 0) / stallMS) or 0
    if topRatio >= 0.50 and top.delta >= 500 and topRatio <= 1.25 then
        return format("Strong runtime lead: %s accounts for about %.0f%% of the wall-stall duration in measured addon CPU. This is correlation, not proof of causation.", top.name, topRatio * 100)
    elseif totalRatio < 0.15 then
        return format("AUL captured %.1f ms of summed addon CPU during a %.1f ms wall stall (%.1f%%). The remainder is unattributed by this comparison; native client, rendering, loading, disk, server waits, profiler limitations, and unmeasured addon work remain possible.", cpuTotal or 0, stallMS, totalRatio * 100)
    else
        return format("Top measured addon CPU delta: %s (+%.1f ms). Compare repeated incidents and controlled A/B tests before assigning cause.", top.name, top.delta)
    end
end

function AUL:SaveIncident(stallSeconds, cpuAfter, cpuOverhead, memoryAfter, memoryOverhead, timing)
    if not AnUltraLoggerDB then return end
    local rt = self.runtime
    local settings = AnUltraLoggerDB.settings
    timing = timing or {}

    -- Capture the frame-resumption timestamp before diagnostic scans. Expensive
    -- profiler/memory snapshots must not extend or shift the measured wall stall.
    local now = timing.captureTime or GetTime()
    local cpuEndTime = timing.cpuSnapshotTime or now
    local memoryEndTime = timing.memorySnapshotTime or now
    local frameElapsed = timing.frameElapsed or stallSeconds
    local frameClockGap = timing.frameClockGap
    local timebaseDifference = timing.timebaseDifference
    local timebaseConsistent = timing.timebaseConsistent ~= false
    local stallStart = max(0, now - stallSeconds)
    local scriptProfile = self:IsScriptProfileEnabled()

    local cpuBaseline = timebaseConsistent and self:FindCPUHistoryBaseline(stallStart) or nil
    if not cpuBaseline and timebaseConsistent and rt.cpuBaseline and rt.cpuBaseline.data and rt.cpuBaseline.profileEnabled and (rt.cpuBaseline.profileEpoch or 0) == (rt.profileEpoch or 0) and rt.cpuBaseline.t and rt.cpuBaseline.t <= stallStart then
        cpuBaseline = rt.cpuBaseline
    end
    local cpuPreGapAge = cpuBaseline and max(0, stallStart - cpuBaseline.t) or nil
    local cpuPostGapAge = max(0, cpuEndTime - now)
    local cpuFreshLimit = max(settings.sampleInterval * 2.0, 2.0)
    local cpuWindowSeconds = cpuBaseline and max(0, cpuEndTime - cpuBaseline.t) or nil
    local cpuWindowComplete = not not (cpuBaseline and cpuBaseline.t <= stallStart and cpuEndTime >= now - 0.25 and cpuWindowSeconds and cpuWindowSeconds >= stallSeconds - 0.25)
    local cpuValid = not not (scriptProfile and cpuAfter and cpuBaseline and cpuBaseline.data and cpuBaseline.profileEnabled and timebaseConsistent and cpuPreGapAge and cpuPreGapAge <= cpuFreshLimit and cpuWindowComplete)
    local cpuReason
    if not scriptProfile then
        cpuReason = "scriptProfile was disabled at capture time"
    elseif not cpuAfter then
        cpuReason = "the post-stall CPU snapshot was unavailable"
    elseif not timebaseConsistent then
        cpuReason = format("timing anchor is uncertain: OnUpdate elapsed %.2fs disagreed with GetTime gap %.2fs by %.2fs; the pre-stall window cannot be anchored reliably", frameElapsed or stallSeconds, frameClockGap or -1, timebaseDifference or -1)
    elseif not cpuBaseline then
        cpuReason = "no CPU snapshot was recorded at or before the estimated stall start; a post-start sample cannot cover the full stall"
    elseif not cpuBaseline.profileEnabled then
        cpuReason = "the selected pre-stall baseline was captured while scriptProfile was off"
    elseif not cpuPreGapAge or cpuPreGapAge > cpuFreshLimit then
        cpuReason = format("the nearest pre-stall CPU baseline was %.2fs before the estimated stall start (maximum accepted gap %.2fs)", cpuPreGapAge or -1, cpuFreshLimit)
    elseif not cpuWindowComplete then
        cpuReason = format("CPU comparison did not cover the full stall: measured window %.2fs versus wall stall %.2fs", cpuWindowSeconds or 0, stallSeconds)
    end

    local memoryAttributionEnabled = not not settings.deepDiagnostics
    local memoryBaseline = memoryAttributionEnabled and rt.memoryBaseline or nil
    local memoryPreGapAge = memoryBaseline and max(0, stallStart - memoryBaseline.t) or nil
    local memoryPostGapAge = max(0, memoryEndTime - now)
    local memoryFreshLimit = settings.memoryInterval + 5.0
    local memoryStateStable = not not (memoryBaseline and (memoryBaseline.epoch or 0) == (rt.memoryStateEpoch or 0))
    local memoryWindowSeconds = memoryBaseline and max(0, memoryEndTime - memoryBaseline.t) or nil
    local memoryWindowComplete = not not (memoryBaseline and memoryBaseline.t <= stallStart and memoryEndTime >= now - 0.25 and memoryWindowSeconds and memoryWindowSeconds >= stallSeconds - 0.25)
    local memoryValid = not not (memoryAttributionEnabled and memoryAfter and memoryBaseline and memoryBaseline.data and memoryStateStable and timebaseConsistent and memoryPreGapAge and memoryPreGapAge <= memoryFreshLimit and memoryWindowComplete)
    local memoryReason
    if not memoryAttributionEnabled then
        memoryReason = "deep diagnostics is OFF; per-addon memory snapshots were skipped"
    elseif not memoryAfter then
        memoryReason = "the post-stall memory snapshot was unavailable"
    elseif not timebaseConsistent then
        memoryReason = "timing anchor is uncertain because OnUpdate elapsed and GetTime gap disagreed"
    elseif not memoryBaseline or not memoryBaseline.data then
        memoryReason = "there was no pre-stall memory baseline"
    elseif not memoryStateStable then
        memoryReason = "deep-diagnostics state changed after the baseline was captured; memory counters are not comparable"
    elseif not memoryBaseline.t or memoryBaseline.t > stallStart then
        memoryReason = "the available memory baseline was captured after the estimated stall start"
    elseif not memoryPreGapAge or memoryPreGapAge > memoryFreshLimit then
        memoryReason = format("the nearest pre-stall memory baseline was %.2fs before the estimated stall start (maximum accepted gap %.2fs)", memoryPreGapAge or -1, memoryFreshLimit)
    elseif not memoryWindowComplete then
        memoryReason = format("memory comparison did not cover the full stall: measured window %.2fs versus wall stall %.2fs", memoryWindowSeconds or 0, stallSeconds)
    end

    local cpuRows, cpuTotal = {}, nil
    if cpuValid then cpuRows, cpuTotal = self:DiffSnapshots(cpuAfter, cpuBaseline.data, false) end
    local memRows, memTotal = {}, nil
    if memoryValid then memRows, memTotal = self:DiffSnapshots(memoryAfter, memoryBaseline.data, false) end
    local zone, sub = self:GetZoneSnapshot()
    local luaKB = collectgarbage and collectgarbage("count") or nil
    local id = AnUltraLoggerDB.nextIncidentId or 1
    local cpuWallComparable = not not (cpuValid and cpuPreGapAge <= 0.25 and cpuPostGapAge <= 0.25)
    local cpuCoverageStatus
    if not cpuValid then
        cpuCoverageStatus = "UNAVAILABLE"
    elseif cpuWallComparable then
        cpuCoverageStatus = "FULL STALL WINDOW; pre/post samples closely aligned"
    else
        cpuCoverageStatus = "FULL STALL WINDOW CAPTURED, BUT BASELINE OR POST-SNAPSHOT OVERLAP MAKES WALL-TIME RATIO NON-COMPARABLE"
    end

    local incident = {
        id = id,
        sessionId = rt.sessionId,
        timestamp = safeDate(),
        uptime = now,
        startUptime = timebaseConsistent and stallStart or nil,
        endUptime = now,
        duration = stallSeconds,
        classification = self:ClassifyDuration(stallSeconds),
        zone = zone,
        subZone = sub,
        scriptProfile = scriptProfile,
        timingAnchorValid = timebaseConsistent,
        timingAnchorReason = not timebaseConsistent and "OnUpdate elapsed did not agree with the GetTime interval" or nil,
        frameElapsedSeconds = frameElapsed,
        getTimeGapSeconds = frameClockGap,
        timebaseDifferenceSeconds = timebaseDifference,
        cpuComparisonValid = cpuValid,
        cpuComparisonReason = cpuReason,
        cpuCoverageStatus = cpuCoverageStatus,
        cpuWindowSeconds = cpuValid and cpuWindowSeconds or nil,
        cpuBaselinePreGapAgeSeconds = cpuBaseline and cpuPreGapAge or nil,
        cpuPostStallGapSeconds = cpuAfter and cpuPostGapAge or nil,
        cpuBaselineUptime = cpuBaseline and cpuBaseline.t or nil,
        cpuSnapshotUptime = cpuAfter and cpuEndTime or nil,
        cpuBaselineSource = cpuBaseline and (cpuBaseline.source or "rolling history") or nil,
        cpuTotalDeltaMS = cpuTotal,
        cpuWallCoverageComparable = cpuWallComparable,
        cpuCoveragePercent = cpuWallComparable and stallSeconds > 0 and ((cpuTotal or 0) / (stallSeconds * 1000) * 100) or nil,
        unaccountedWallMS = cpuWallComparable and max(0, stallSeconds * 1000 - (cpuTotal or 0)) or nil,
        cpuTop = self:TopRows(cpuRows, settings.topCount),
        cpuSnapshotOverheadMS = cpuOverhead or 0,
        memoryAttributionEnabled = memoryAttributionEnabled,
        memoryComparisonValid = memoryValid,
        memoryComparisonReason = memoryReason,
        memoryWindowSeconds = memoryValid and memoryWindowSeconds or nil,
        memoryBaselinePreGapAgeSeconds = memoryBaseline and memoryPreGapAge or nil,
        memoryPostStallGapSeconds = memoryAfter and memoryPostGapAge or nil,
        memoryBaselineUptime = memoryBaseline and memoryBaseline.t or nil,
        memorySnapshotUptime = memoryAfter and memoryEndTime or nil,
        memoryBaselineOverheadMS = memoryAttributionEnabled and memoryBaseline and (memoryBaseline.overhead or 0) or nil,
        memoryTotalDeltaKB = memTotal,
        memoryTop = self:TopRows(memRows, settings.topCount),
        memorySnapshotOverheadMS = memoryAttributionEnabled and (memoryOverhead or 0) or nil,
        luaMemoryKB = luaKB,
        note = trim(settings.activeNote or ""),
        recentEvents = copyArray(rt.recentEvents, settings.incidentEventCount),
        nearbyAddonLoads = {},
        lastKnownZoneAtCapture = rt.lastKnownZone or "",
        lastKnownSubZoneAtCapture = rt.lastKnownSubZone or "",
    }

    local addonLoadWindowStart = timebaseConsistent and (stallStart - 10) or (now - 10)
    incident.nearbyAddonLoadsWindow = timebaseConsistent and "within 10s before the estimated stall start / immediately after" or "within 10s before detection/resume; stall start timing is uncertain"
    for i = 1, #rt.recentEvents do
        local e = rt.recentEvents[i]
        if e.event == "ADDON_LOADED" and e.t and e.t >= addonLoadWindowStart and e.t <= now + 0.5 then
            insert(incident.nearbyAddonLoads, { name = e.detail or "?", t = e.t, count = e.count or 1 })
        end
    end
    incident.diagnosis = self:BuildDiagnosis(stallSeconds, cpuRows, cpuTotal, cpuValid, cpuReason, scriptProfile, cpuPreGapAge, cpuPostGapAge, cpuWallComparable)
    incident.relatedTransitions = self:LinkIncidentToTransitions(incident, stallStart, now)
    self:LinkIncidentToLoginCapture(incident, stallStart, now)

    AnUltraLoggerDB.nextIncidentId = id + 1
    insert(AnUltraLoggerDB.incidents, incident)
    while #AnUltraLoggerDB.incidents > settings.maxIncidents do remove(AnUltraLoggerDB.incidents, 1) end

    if settings.chatNotify and stallSeconds >= settings.notifyThreshold then
        local top = incident.cpuTop and incident.cpuTop[1]
        local culprit = ""
        if incident.cpuComparisonValid and top then culprit = format(" Top CPU delta: %s +%.0fms.", top.name, top.delta) end
        local zoneText = self:FormatZone(zone, sub)
        local noteText = incident.note ~= "" and (" [" .. incident.note .. "]") or ""
        self:Print(format("%s detected: %.2fs in %s.%s%s /aul last", incident.classification, stallSeconds, zoneText, culprit, noteText))
    end

    if self.RefreshUI then self:RefreshUI("last") end
end

function AUL:ClassifyTransition(event)
    local rt = self.runtime
    if event == "PLAYER_LOGIN" then
        return "LOGIN / UI INITIALIZATION (initial login vs /reload is not distinguishable reliably on 3.3.5a)"
    elseif event == "PLAYER_ENTERING_WORLD" then
        if rt.awaitingFirstWorldEntry then
            rt.awaitingFirstWorldEntry = false
            return "FIRST WORLD ENTRY AFTER PLAYER_LOGIN (login or UI reload)"
        end
        return "WORLD / INSTANCE ENTRY"
    elseif event == "ZONE_CHANGED_NEW_AREA" then
        return "ZONE_CHANGED_NEW_AREA (may accompany a loading transition)"
    elseif event == "ZONE_CHANGED" then
        return "ZONE CHANGE WITHOUT LOADING SCREEN (ZONE_CHANGED)"
    elseif event == "ZONE_CHANGED_INDOORS" then
        return "INDOOR / SUBZONE CHANGE (usually without a loading screen)"
    end
    return tostring(event or "UNKNOWN TRANSITION")
end

function AUL:StartTransition(event, kind)
    if not AnUltraLoggerDB then return end
    local rt = self.runtime
    local settings = AnUltraLoggerDB.settings
    if settings.active == false or settings.recordTransitions == false then return end
    local zone, sub = self:GetZoneSnapshot()
    local started = GetTime()

    local cpuBase, cpuCost, cpuBaseT, cpuBaseSource
    if self:IsScriptProfileEnabled() then
        if rt.cpuBaseline and rt.cpuBaseline.data and rt.cpuBaseline.profileEnabled and (started - rt.cpuBaseline.t) <= (settings.sampleInterval + 1.0) then
            cpuBase = copyMap(rt.cpuBaseline.data)
            cpuBaseT = rt.cpuBaseline.t
            cpuBaseSource = rt.cpuBaseline.source or "periodic baseline"
        else
            cpuBase, cpuCost, cpuBaseT = self:TakeCPUSnapshot("transition-start")
            cpuBaseT = cpuBaseT or GetTime()
            cpuBaseSource = "transition-start"
        end
    end

    local memoryAttributionEnabled = not not settings.deepDiagnostics
    local memBase, memCost, memBaseT
    if memoryAttributionEnabled then
        if rt.memoryBaseline and rt.memoryBaseline.data and (started - rt.memoryBaseline.t) <= 2.0 then
            memBase = copyMap(rt.memoryBaseline.data)
            memBaseT = rt.memoryBaseline.t
        else
            memBase, memCost, memBaseT = self:TakeMemorySnapshot()
            memBaseT = memBaseT or GetTime()
            if memBase then rt.memoryBaseline = { t = memBaseT, data = copyMap(memBase), overhead = memCost, epoch = rt.memoryStateEpoch, source = "transition-start" } end
        end
    end

    local id = AnUltraLoggerDB.nextTransitionId or 1
    AnUltraLoggerDB.nextTransitionId = id + 1
    local transition = {
        id = id,
        event = event,
        kind = kind or self:ClassifyTransition(event),
        started = started,
        timestamp = safeDate(),
        zone = zone,
        subZone = sub,
        lastKnownZoneAtStart = rt.lastKnownZone or "",
        lastKnownSubZoneAtStart = rt.lastKnownSubZone or "",
        cpuBefore = cpuBase,
        cpuBaselineT = cpuBaseT,
        cpuBaselineOffsetSeconds = cpuBaseT and (cpuBaseT - started) or nil,
        cpuBaselineSource = cpuBaseSource,
        profileEpoch = rt.profileEpoch or 0,
        memoryStateEpoch = rt.memoryStateEpoch or 0,
        cpuBaselineOverheadMS = cpuCost or (rt.cpuBaseline and rt.cpuBaseline.overhead) or 0,
        profileAtStart = self:IsScriptProfileEnabled(),
        memoryAttributionEnabled = memoryAttributionEnabled,
        memoryBefore = memBase,
        memoryBaselineT = memBaseT,
        memoryBaselineOffsetSeconds = memBaseT and (memBaseT - started) or nil,
        memoryBaselineOverheadMS = memCost or (rt.memoryBaseline and rt.memoryBaseline.overhead) or 0,
        finishAt = started + settings.transitionWindow,
        targetWindowSeconds = settings.transitionWindow,
        note = trim(settings.activeNote or ""),
        timeline = {},
        relatedIncidents = {},
    }
    self:AddTimelineEvent(transition, event, kind or transition.kind, started)
    insert(rt.pendingTransitions, transition)
    while #rt.pendingTransitions > 8 do remove(rt.pendingTransitions, 1) end
end

function AUL:LinkIncidentToTransitions(incident, stallStart, stallEnd)
    local linked = {}
    local seen = {}
    local timingValid = incident and incident.timingAnchorValid ~= false
    local function consider(t, pending)
        if not t then return end
        local id = t.id
        if id and seen[id] then return end
        local start = t.started or t.startedUptime
        if not start then return end
        local target = t.targetWindowSeconds or t.configuredWindowSeconds or (AnUltraLoggerDB and AnUltraLoggerDB.settings and AnUltraLoggerDB.settings.transitionWindow) or DEFAULTS.transitionWindow
        local finish = t.finishAt or (start + target)
        local relation
        if timingValid then
            if start < stallEnd - 0.05 and finish > stallStart + 0.05 then
                relation = "OVERLAPS STALL WINDOW"
            elseif math.abs(start - stallEnd) <= 2.0 then
                relation = "ADJACENT TO STALL END; event-handler ordering is uncertain"
            elseif math.abs(finish - stallStart) <= 2.0 then
                relation = "ADJACENT TO STALL START; event-handler ordering is uncertain"
            end
        else
            -- Detection/resume time is retained, but the stall start is not
            -- reliable. Record proximity only; do not assert overlap.
            if stallEnd >= start - 2.0 and stallEnd <= finish + 2.0 then
                relation = "RECORDED NEAR TRANSITION WINDOW; TIMING ANCHOR UNCERTAIN (OVERLAP NOT ASSERTED)"
            end
        end
        if not relation then return end
        if id then seen[id] = true end
        insert(linked, { id = id, event = t.event, kind = t.kind, relation = relation })
        t.relatedIncidents = t.relatedIncidents or {}
        insert(t.relatedIncidents, { id = incident.id, duration = incident.duration, timestamp = incident.timestamp, relation = relation })
        if timingValid then
            local markerTime = min(stallEnd, max(start, stallStart))
            local markerDetail = format("Incident #%s %.3fs; %s", tostring(incident.id), incident.duration or 0, relation)
            if pending then
                self:AddTimelineEvent(t, "AUL_STALL", markerDetail, markerTime)
            else
                t.timeline = t.timeline or {}
                insert(t.timeline, { t = markerTime, lastT = markerTime, offset = max(0, markerTime - start), event = "AUL_STALL", detail = markerDetail, count = 1 })
                while #t.timeline > 60 do remove(t.timeline, 1) end
            end
        end
    end
    for i = 1, #(self.runtime.pendingTransitions or {}) do consider(self.runtime.pendingTransitions[i], true) end
    local saved = AnUltraLoggerDB and AnUltraLoggerDB.transitions or {}
    local first = max(1, #saved - 9)
    for i = #saved, first, -1 do consider(saved[i], false) end
    return linked
end

function AUL:FinalizeTransition(t, sharedSnapshot)
    if not AnUltraLoggerDB then return end
    local now, cpuAfter, cpuOverhead, cpuAfterTime, memAfter, memOverhead, memAfterTime
    if sharedSnapshot then
        now = sharedSnapshot.now or GetTime()
        cpuAfter = sharedSnapshot.cpuAfter
        cpuOverhead = sharedSnapshot.cpuOverhead or 0
        cpuAfterTime = sharedSnapshot.cpuSnapshotTime or now
        memAfter = sharedSnapshot.memoryAfter
        memOverhead = sharedSnapshot.memoryOverhead or 0
        memAfterTime = sharedSnapshot.memorySnapshotTime or now
    else
        now = GetTime()
        cpuAfter, cpuOverhead, cpuAfterTime = self:TakeCPUSnapshot("transition-final")
        if AnUltraLoggerDB.settings.deepDiagnostics and t.memoryAttributionEnabled then
            memAfter, memOverhead, memAfterTime = self:TakeMemorySnapshot()
        end
        cpuAfterTime = cpuAfterTime or now
        memAfterTime = memAfterTime or now
    end
    local profileNow = self:IsScriptProfileEnabled()
    local elapsed = max(0, now - t.started)
    local cpuWindow = t.cpuBaselineT and max(0, (cpuAfterTime or now) - t.cpuBaselineT) or nil
    local memWindow = t.memoryBaselineT and max(0, (memAfterTime or now) - t.memoryBaselineT) or nil
    local baselineOffset = t.cpuBaselineOffsetSeconds or 0
    local cpuBaselineAcceptable = baselineOffset >= -(AnUltraLoggerDB.settings.sampleInterval + 1.0) and baselineOffset <= 0.25
    local sharedTimingValid = not (sharedSnapshot and sharedSnapshot.timingAnchorValid == false)
    local profileEpochValid = (t.profileEpoch or 0) == (self.runtime.profileEpoch or 0)
    local cpuWindowComplete = not not (cpuWindow and cpuWindow >= elapsed - 0.25 and (cpuAfterTime or now) >= now - 0.25)
    local cpuValid = not not (t.profileAtStart and profileNow and profileEpochValid and cpuAfter and t.cpuBefore and cpuWindow and cpuBaselineAcceptable and cpuWindowComplete and sharedTimingValid)
    local cpuRows, cpuTotal = {}, nil
    local cpuReason
    if cpuValid then
        cpuRows, cpuTotal = self:DiffSnapshots(cpuAfter, t.cpuBefore, false)
    elseif not t.profileAtStart then
        cpuReason = "scriptProfile was disabled when the transition began"
    elseif not profileNow then
        cpuReason = "scriptProfile was disabled before the transition report was finalized"
    elseif sharedSnapshot and sharedSnapshot.timingAnchorValid == false then
        cpuReason = format("timing anchor is uncertain: OnUpdate elapsed %.2fs disagreed with GetTime gap %.2fs by %.2fs", sharedSnapshot.frameElapsedSeconds or -1, sharedSnapshot.frameClockGap or -1, sharedSnapshot.timebaseDifferenceSeconds or -1)
    elseif not profileEpochValid then
        cpuReason = "scriptProfile changed during the transition; profiler counters are not comparable across that change"
    elseif not t.cpuBefore or not cpuAfter then
        cpuReason = "a valid CPU baseline/snapshot was unavailable"
    elseif baselineOffset > 0.25 then
        cpuReason = format("the CPU baseline was captured %.2fs after the transition trigger; early transition work is omitted", baselineOffset)
    elseif baselineOffset < -(AnUltraLoggerDB.settings.sampleInterval + 1.0) then
        cpuReason = format("the CPU baseline preceded the transition by %.2fs and was stale", -baselineOffset)
    elseif not cpuWindowComplete then
        cpuReason = format("CPU comparison window (%.2fs) did not cover the observed transition window (%.2fs)", cpuWindow or 0, elapsed)
    else
        cpuReason = "the CPU comparison window could not be validated"
    end
    local cpuCoverageStatus
    if not cpuValid then
        cpuCoverageStatus = "UNAVAILABLE"
    elseif baselineOffset < -0.25 then
        cpuCoverageStatus = "VALID WINDOW WITH PRE-TRANSITION OVERLAP"
    elseif baselineOffset > 0.001 then
        cpuCoverageStatus = format("NEAR-COMPLETE WINDOW; baseline starts %.3fs after trigger", baselineOffset)
    else
        cpuCoverageStatus = "FULL TRANSITION WINDOW"
    end

    local memoryAttributionEnabled = not not t.memoryAttributionEnabled
    local memoryStateStable = (t.memoryStateEpoch or 0) == (self.runtime.memoryStateEpoch or 0)
    local memoryBaselineAcceptable = (t.memoryBaselineOffsetSeconds or 0) >= -2.0 and (t.memoryBaselineOffsetSeconds or 0) <= 0.25
    local memoryWindowComplete = not not (memWindow and memWindow >= elapsed - 0.25 and (memAfterTime or now) >= now - 0.25)
    local memValid = not not (memoryAttributionEnabled and AnUltraLoggerDB.settings.deepDiagnostics and memoryStateStable and memAfter and t.memoryBefore and memWindow and memoryBaselineAcceptable and memoryWindowComplete)
    local memoryReason
    if not memoryAttributionEnabled then
        memoryReason = "deep diagnostics was OFF when the transition began; no per-addon memory snapshots were taken"
    elseif not AnUltraLoggerDB.settings.deepDiagnostics then
        memoryReason = "deep diagnostics was turned OFF before the transition report was finalized"
    elseif not memoryStateStable then
        memoryReason = "deep-diagnostics state changed during the transition; memory counters are not comparable"
    elseif not memAfter or not t.memoryBefore then
        memoryReason = "memory snapshot/baseline unavailable"
    elseif (t.memoryBaselineOffsetSeconds or 0) > 0.25 then
        memoryReason = format("memory baseline was captured %.2fs after the transition trigger; early changes are omitted", t.memoryBaselineOffsetSeconds)
    elseif not memoryWindowComplete then
        memoryReason = format("memory comparison window (%.2fs) did not cover the observed transition window (%.2fs)", memWindow or 0, elapsed)
    else
        memoryReason = "memory baseline/snapshot was unavailable or stale"
    end
    local memRows, memTotal = {}, nil
    if memValid then memRows, memTotal = self:DiffSnapshots(memAfter, t.memoryBefore, false) end

    local zone, sub = self:GetZoneSnapshot()
    local report = {
        id = t.id or (AnUltraLoggerDB.nextTransitionId or 1),
        sessionId = self.runtime.sessionId,
        event = t.event,
        kind = t.kind,
        timestamp = t.timestamp,
        startedUptime = t.started,
        windowSeconds = elapsed,
        targetWindowSeconds = t.targetWindowSeconds or AnUltraLoggerDB.settings.transitionWindow,
        finalizedAfterSeconds = elapsed,
        lateFinalization = elapsed > ((t.targetWindowSeconds or AnUltraLoggerDB.settings.transitionWindow) + 1.0),
        zoneBefore = t.zone,
        subZoneBefore = t.subZone,
        lastKnownZoneBefore = t.lastKnownZoneAtStart or "",
        lastKnownSubZoneBefore = t.lastKnownSubZoneAtStart or "",
        zoneAfter = zone,
        subZoneAfter = sub,
        lastKnownZoneAfter = self.runtime.lastKnownZone or "",
        lastKnownSubZoneAfter = self.runtime.lastKnownSubZone or "",
        note = t.note or "",
        scriptProfile = t.profileAtStart,
        scriptProfileAtFinalize = profileNow,
        cpuComparisonValid = cpuValid,
        cpuComparisonReason = cpuReason,
        cpuCoverageStatus = cpuCoverageStatus,
        cpuWindowSeconds = cpuValid and cpuWindow or nil,
        cpuBaselineOffsetSeconds = t.cpuBaselineOffsetSeconds,
        cpuBaselineUptime = t.cpuBaselineT,
        cpuSnapshotUptime = cpuAfter and cpuAfterTime or nil,
        cpuBaselineSource = t.cpuBaselineSource,
        cpuTotalDeltaMS = cpuTotal,
        cpuTop = self:TopRows(cpuRows, AnUltraLoggerDB.settings.topCount),
        cpuSnapshotOverheadMS = cpuOverhead or 0,
        cpuBaselineOverheadMS = t.cpuBaselineOverheadMS or 0,
        memoryAttributionEnabled = memoryAttributionEnabled,
        memoryAttributionEnabledAtFinalize = not not AnUltraLoggerDB.settings.deepDiagnostics,
        memoryComparisonValid = memValid,
        memoryComparisonReason = not memValid and memoryReason or nil,
        memoryWindowSeconds = memValid and memWindow or nil,
        memoryBaselineOffsetSeconds = t.memoryBaselineOffsetSeconds,
        memoryBaselineUptime = t.memoryBaselineT,
        memorySnapshotUptime = memAfter and memAfterTime or nil,
        memoryTotalDeltaKB = memTotal,
        memoryTop = self:TopRows(memRows, AnUltraLoggerDB.settings.topCount),
        memorySnapshotOverheadMS = memoryAttributionEnabled and AnUltraLoggerDB.settings.deepDiagnostics and (memOverhead or 0) or nil,
        memoryBaselineOverheadMS = memoryAttributionEnabled and (t.memoryBaselineOverheadMS or 0) or nil,
        timeline = copyArray(t.timeline, 60),
        timelineDropped = t.timelineDropped or 0,
        relatedIncidents = copyArray(t.relatedIncidents, 20),
        recentEvents = copyArray(self.runtime.recentEvents, AnUltraLoggerDB.settings.incidentEventCount),
    }

    insert(AnUltraLoggerDB.transitions, report)
    while #AnUltraLoggerDB.transitions > AnUltraLoggerDB.settings.maxTransitions do remove(AnUltraLoggerDB.transitions, 1) end
end

function AUL:IsActive()
    return not (AnUltraLoggerDB and AnUltraLoggerDB.settings and AnUltraLoggerDB.settings.active == false)
end

function AUL:SetLoggerActive(enabled)
    if not AnUltraLoggerDB then return end
    local settings = AnUltraLoggerDB.settings
    enabled = not not enabled
    if (settings.active ~= false) == enabled then
        self:Print("AUL is already " .. (enabled and "active." or "soft-disabled."))
        return
    end
    settings.active = enabled
    local rt = self.runtime
    rt.lastOnUpdateTime = GetTime()
    rt.elapsedSample = 0
    rt.elapsedMemory = 0
    rt.cpuBaseline = nil
    rt.memoryBaseline = nil
    rt.cpuHistory = {}
    if not enabled then
        if rt.loginCapture then self:FinalizeLoginCapture("AUL soft-disabled by configuration", true) end
        rt.pendingTransitions = {}
        rt.awaitingFirstWorldEntry = false
        self:Print("AUL soft-disabled. Recording and event capture are paused; use /aul active on or Config to resume.")
    else
        rt.lastProfileState = self:IsScriptProfileEnabled()
        if settings.deepDiagnostics then
            local snap, overhead, snapshotTime = self:TakeMemorySnapshot()
            if snap then rt.memoryBaseline = { t = snapshotTime or GetTime(), data = snap, overhead = overhead, epoch = rt.memoryStateEpoch, source = "soft-enable" } end
        end
        local snap, overhead, snapshotTime = self:TakeCPUSnapshot("soft-enable")
        if snap then rt.cpuBaseline = { t = snapshotTime or GetTime(), data = snap, overhead = overhead, profileEnabled = true, profileEpoch = rt.profileEpoch, source = "soft-enable" } end
        self:Print("AUL active. A fresh diagnostic baseline will be collected; the paused interval will not be logged as a stall.")
    end
    if self.RefreshUI then self:RefreshUI("config") end
end

function AUL:SetDeepDiagnostics(enabled)
    if not AnUltraLoggerDB then return end
    local settings = AnUltraLoggerDB.settings
    enabled = not not enabled
    if settings.deepDiagnostics == enabled then return end
    settings.deepDiagnostics = enabled
    local rt = self.runtime
    rt.memoryStateEpoch = (rt.memoryStateEpoch or 0) + 1
    rt.elapsedMemory = 0
    rt.memoryBaseline = nil
    if enabled then
        if self:IsActive() then
            local snap, overhead, snapshotTime = self:TakeMemorySnapshot()
            if snap then
                rt.memoryBaseline = { t = snapshotTime or GetTime(), data = snap, overhead = overhead, epoch = rt.memoryStateEpoch, source = "manual-deep-enable" }
                self:Print(format("Deep diagnostics ON. Initial memory baseline took %.2fms; subsequent scans may also pause the UI.", overhead or 0))
            else
                self:Print("Deep diagnostics ON, but the memory snapshot API is unavailable; comparisons may be unavailable.")
            end
        else
            self:Print("Deep diagnostics ON. A fresh memory baseline will be collected when AUL is re-enabled.")
        end
    else
        self:Print("Deep diagnostics OFF. Future incidents/transitions will skip per-addon memory snapshots.")
    end
end

function AUL:SetConfigOption(key, value)
    if not AnUltraLoggerDB or not AnUltraLoggerDB.settings then return end
    local settings = AnUltraLoggerDB.settings
    if key == "active" then
        self:SetLoggerActive(value)
        return
    elseif key == "deepDiagnostics" then
        self:SetDeepDiagnostics(value)
        if self.RefreshUI then self:RefreshUI("config") end
        return
    end
    settings[key] = value
    if key == "retainCPUHistory" and value == false then
        self.runtime.cpuHistory = {}
    elseif key == "recordLoginCaptures" and value == false and self.runtime.loginCapture then
        self:FinalizeLoginCapture("login capture disabled in configuration", true)
    end
    if self.RefreshUI then self:RefreshUI("config") end
end

function AUL:ResetConfigToDefaults()
    if not AnUltraLoggerDB then return end
    local settings = {}
    for key, value in pairs(DEFAULTS) do settings[key] = value end
    AnUltraLoggerDB.settings = settings
    self.runtime.activeNote = ""
    self.runtime.elapsedSample = 0
    self.runtime.elapsedMemory = 0
    self.runtime.cpuBaseline = nil
    self.runtime.memoryBaseline = nil
    self.runtime.cpuHistory = {}
    self.runtime.lastOnUpdateTime = GetTime()
    self.runtime.memoryStateEpoch = (self.runtime.memoryStateEpoch or 0) + 1
    self:Print("AUL configuration reset to defaults. Diagnostic history was preserved; scriptProfile was not changed.")
    if self.RefreshUI then self:RefreshUI("config") end
end

function AUL:ClearRecords()
    if not AnUltraLoggerDB then return end
    AnUltraLoggerDB.incidents = {}
    AnUltraLoggerDB.transitions = {}
    AnUltraLoggerDB.loginCaptures = {}
    self.runtime.loginCapture = nil
    self.runtime.lastLoginCapture = nil
    self.runtime.pendingTransitions = {}
    self:Print("Stored incidents, transitions, and login captures cleared.")
    if self.RefreshUI then self:RefreshUI("status") end
end

function AUL:InitializeDB()
    if type(AnUltraLoggerDB) ~= "table" then AnUltraLoggerDB = {} end
    local oldSchema = tonumber(AnUltraLoggerDB.schema) or 0
    AnUltraLoggerDB.settings = AnUltraLoggerDB.settings or {}
    applyDefaults(AnUltraLoggerDB.settings, DEFAULTS)
    if oldSchema < 2 then
        if AnUltraLoggerDB.settings.sampleInterval == 1.00 then AnUltraLoggerDB.settings.sampleInterval = 3.00 end
        if AnUltraLoggerDB.settings.memoryInterval == 10.00 then AnUltraLoggerDB.settings.memoryInterval = 15.00 end
    end
    AnUltraLoggerDB.schema = 5
    AnUltraLoggerDB.addonVersion = VERSION
    AnUltraLoggerDB.incidents = AnUltraLoggerDB.incidents or {}
    AnUltraLoggerDB.transitions = AnUltraLoggerDB.transitions or {}
    AnUltraLoggerDB.sessions = AnUltraLoggerDB.sessions or {}
    AnUltraLoggerDB.loginCaptures = AnUltraLoggerDB.loginCaptures or {}
    AnUltraLoggerDB.nextIncidentId = AnUltraLoggerDB.nextIncidentId or 1
    AnUltraLoggerDB.nextTransitionId = AnUltraLoggerDB.nextTransitionId or 1
    AnUltraLoggerDB.nextSessionId = AnUltraLoggerDB.nextSessionId or 1
    AnUltraLoggerDB.nextLoginCaptureId = AnUltraLoggerDB.nextLoginCaptureId or 1
    AnUltraLoggerDB.settings.activeNote = trim(AnUltraLoggerDB.settings.activeNote or "")

    local rt = self.runtime
    rt.sessionId = AnUltraLoggerDB.nextSessionId
    AnUltraLoggerDB.nextSessionId = rt.sessionId + 1
    rt.lastKnownZone = nil
    rt.lastKnownSubZone = nil
    rt.awaitingFirstWorldEntry = false
    rt.worldEntryCount = 0
    rt.lastProfileState = self:IsScriptProfileEnabled()
    rt.profileEpoch = 0
    rt.memoryStateEpoch = 0
    self:RefreshAddonIndexCache()
    local zone, sub = self:GetZoneSnapshot()
    insert(AnUltraLoggerDB.sessions, {
        id = rt.sessionId,
        timestamp = safeDate(),
        version = VERSION,
        scriptProfile = self:IsScriptProfileEnabled(),
        zone = zone,
        subZone = sub,
        note = trim(AnUltraLoggerDB.settings.activeNote or ""),
    })
    while #AnUltraLoggerDB.sessions > 20 do remove(AnUltraLoggerDB.sessions, 1) end

    rt.initialized = true
    rt.cpuBaseline = nil
    rt.memoryBaseline = nil
    rt.cpuHistory = {}
    rt.loginCapture = nil

    if AnUltraLoggerDB.settings.active ~= false then
        local cpu, cpuCost, cpuTime = self:TakeCPUSnapshot("initialization")
        if cpu then rt.cpuBaseline = { t = cpuTime or GetTime(), data = cpu, overhead = cpuCost, profileEnabled = true, profileEpoch = rt.profileEpoch, source = "initialization" } end
        if AnUltraLoggerDB.settings.deepDiagnostics then
            local mem, memCost, memTime = self:TakeMemorySnapshot()
            if mem then rt.memoryBaseline = { t = memTime or GetTime(), data = mem, overhead = memCost, epoch = rt.memoryStateEpoch, source = "initialization" } end
        end
    end
    rt.lastOnUpdateTime = GetTime()
    rt.activeNote = trim(AnUltraLoggerDB.settings.activeNote or "")
    if AnUltraLoggerDB.settings.active ~= false then self:PushRecentEvent("AUL_INITIALIZED", "v" .. VERSION) end
end

function AUL:CheckProfilerState()
    local rt = self.runtime
    local enabled = self:IsScriptProfileEnabled()
    if rt.lastProfileState == nil then
        rt.lastProfileState = enabled
    elseif enabled ~= rt.lastProfileState then
        rt.lastProfileState = enabled
        rt.profileEpoch = (rt.profileEpoch or 0) + 1
        rt.cpuBaseline = nil
        rt.cpuHistory = {}
        self:PushRecentEvent("SCRIPT_PROFILE_STATE_CHANGED", enabled and "scriptProfile ON; fresh baseline required" or "scriptProfile OFF; CPU baseline/history invalidated")
        if self.RefreshUI then self:RefreshUI() end
    end
    if not enabled then
        rt.cpuBaseline = nil
        rt.cpuHistory = {}
    end
end

function AUL:UpdateBaselines(elapsed)
    local rt = self.runtime
    if not rt.initialized or not AnUltraLoggerDB then return end
    local settings = AnUltraLoggerDB.settings
    rt.elapsedSample = rt.elapsedSample + elapsed
    if settings.deepDiagnostics then
        rt.elapsedMemory = rt.elapsedMemory + elapsed
    else
        rt.elapsedMemory = 0
        rt.memoryBaseline = nil
    end

    if rt.elapsedSample >= settings.sampleInterval then
        rt.elapsedSample = 0
        local snap, overhead, snapshotTime = self:TakeCPUSnapshot("periodic")
        if snap then
            rt.cpuBaseline = { t = snapshotTime or GetTime(), data = snap, overhead = overhead, profileEnabled = true, profileEpoch = rt.profileEpoch, source = "periodic" }
        else
            rt.cpuBaseline = nil
        end
    end

    if settings.deepDiagnostics and rt.elapsedMemory >= settings.memoryInterval then
        rt.elapsedMemory = 0
        local snap, overhead, snapshotTime = self:TakeMemorySnapshot()
        if snap then rt.memoryBaseline = { t = snapshotTime or GetTime(), data = snap, overhead = overhead, epoch = rt.memoryStateEpoch, source = "periodic" } end
    end
end

function AUL:ProcessPendingTransitions(sharedSnapshot, timingInfo)
    local rt = self.runtime
    if #rt.pendingTransitions == 0 then return end
    local now = GetTime()
    local due = {}
    local i = 1
    while i <= #rt.pendingTransitions do
        local t = rt.pendingTransitions[i]
        if now >= t.finishAt then
            insert(due, t)
            remove(rt.pendingTransitions, i)
        else
            i = i + 1
        end
    end
    if #due == 0 then return end

    -- Timestamp the end of the observation window before taking diagnostic
    -- snapshots, so AUL's own snapshot overhead does not extend the window.
    if not sharedSnapshot then
        local finalizationTime = now
        local snapshotStart = GetTime()
        local cpuAfter, cpuOverhead, cpuSnapshotTime
        if rt.cpuBaseline and rt.cpuBaseline.data and rt.cpuBaseline.profileEnabled and snapshotStart - rt.cpuBaseline.t <= 0.10 then
            cpuAfter = copyMap(rt.cpuBaseline.data)
            cpuOverhead = rt.cpuBaseline.overhead or 0
            cpuSnapshotTime = rt.cpuBaseline.t
        else
            cpuAfter, cpuOverhead, cpuSnapshotTime = self:TakeCPUSnapshot("transition-final")
        end
        local memoryAfter, memoryOverhead, memorySnapshotTime
        local needMemory = AnUltraLoggerDB.settings.deepDiagnostics
        if needMemory then
            for j = 1, #due do
                if due[j].memoryAttributionEnabled then
                    if rt.memoryBaseline and rt.memoryBaseline.data and snapshotStart - rt.memoryBaseline.t <= 0.10 then
                        memoryAfter = copyMap(rt.memoryBaseline.data)
                        memoryOverhead = rt.memoryBaseline.overhead or 0
                        memorySnapshotTime = rt.memoryBaseline.t
                    else
                        memoryAfter, memoryOverhead, memorySnapshotTime = self:TakeMemorySnapshot()
                    end
                    break
                end
            end
        end
        sharedSnapshot = {
            cpuAfter = cpuAfter,
            cpuOverhead = cpuOverhead or 0,
            cpuSnapshotTime = cpuSnapshotTime or finalizationTime,
            memoryAfter = memoryAfter,
            memoryOverhead = memoryOverhead or 0,
            memorySnapshotTime = memorySnapshotTime or finalizationTime,
            now = finalizationTime,
            timingAnchorValid = not (timingInfo and timingInfo.timingAnchorValid == false),
            frameElapsedSeconds = timingInfo and timingInfo.frameElapsedSeconds or nil,
            frameClockGap = timingInfo and timingInfo.frameClockGap or nil,
            timebaseDifferenceSeconds = timingInfo and timingInfo.timebaseDifferenceSeconds or nil,
        }
    end
    for j = 1, #due do self:FinalizeTransition(due[j], sharedSnapshot) end
end

function AUL:OnUpdate(elapsed)
    local rt = self.runtime
    if not rt.initialized or not AnUltraLoggerDB then return end
    if AnUltraLoggerDB.settings.active == false then
        rt.lastOnUpdateTime = GetTime()
        return
    end

    -- Compare WoW's elapsed argument with the monotonic GetTime interval. If
    -- they disagree substantially, event/stall timing cannot safely anchor a
    -- pre-stall profiler window and AUL must say so rather than guess.
    local resumeTime = GetTime()
    local previousUpdateTime = rt.lastOnUpdateTime
    local frameClockGap = previousUpdateTime and max(0, resumeTime - previousUpdateTime) or elapsed
    local timebaseDifference = abs((frameClockGap or elapsed) - elapsed)
    local timebaseTolerance = max(0.75, elapsed * 0.05)
    local timebaseConsistent = timebaseDifference <= timebaseTolerance
    rt.lastOnUpdateTime = resumeTime
    self:CheckProfilerState()

    local threshold = AnUltraLoggerDB.settings.recordThreshold
    if elapsed >= threshold then
        if AnUltraLoggerDB.settings.recordStalls ~= false then
            -- Capture wall timing before the profiler/memory APIs can add overhead.
            local cpuAfter, cpuCost, cpuTime = self:TakeCPUSnapshot("post-stall")
            local memAfter, memCost, memTime
            if AnUltraLoggerDB.settings.deepDiagnostics then
                memAfter, memCost, memTime = self:TakeMemorySnapshot()
            end
            self:SaveIncident(elapsed, cpuAfter, cpuCost, memAfter, memCost, {
                captureTime = resumeTime,
                cpuSnapshotTime = cpuTime or resumeTime,
                memorySnapshotTime = memTime or resumeTime,
                frameElapsed = elapsed,
                frameClockGap = frameClockGap,
                timebaseDifference = timebaseDifference,
                timebaseConsistent = timebaseConsistent,
            })
            if cpuAfter and self:IsScriptProfileEnabled() then
                rt.cpuBaseline = { t = cpuTime or GetTime(), data = cpuAfter, overhead = cpuCost, profileEnabled = true, profileEpoch = rt.profileEpoch, source = "post-stall" }
            else
                rt.cpuBaseline = nil
            end
            if memAfter then
                rt.memoryBaseline = { t = memTime or GetTime(), data = memAfter, overhead = memCost, epoch = rt.memoryStateEpoch, source = "post-stall" }
            elseif not AnUltraLoggerDB.settings.deepDiagnostics then
                rt.memoryBaseline = nil
            end
            rt.elapsedSample = 0
            rt.elapsedMemory = 0
            self:ProcessPendingTransitions({
                cpuAfter = cpuAfter,
                cpuOverhead = cpuCost or 0,
                cpuSnapshotTime = cpuTime or resumeTime,
                memoryAfter = memAfter,
                memoryOverhead = memCost or 0,
                memorySnapshotTime = memTime or resumeTime,
                now = resumeTime,
                timingAnchorValid = timebaseConsistent,
                frameElapsedSeconds = elapsed,
                frameClockGap = frameClockGap,
                timebaseDifferenceSeconds = timebaseDifference,
            })
        else
            -- With stall recording disabled, avoid per-stall diagnostic scans.
            -- Pending transitions still take their own final snapshot if due.
            rt.cpuBaseline = nil
            rt.memoryBaseline = nil
            rt.elapsedSample = 0
            rt.elapsedMemory = 0
            self:ProcessPendingTransitions(nil, {
                timingAnchorValid = timebaseConsistent,
                frameElapsedSeconds = elapsed,
                frameClockGap = frameClockGap,
                timebaseDifferenceSeconds = timebaseDifference,
            })
        end
    else
        self:UpdateBaselines(elapsed)
        self:ProcessPendingTransitions(nil, {
            timingAnchorValid = timebaseConsistent,
            frameElapsedSeconds = elapsed,
            frameClockGap = frameClockGap,
            timebaseDifferenceSeconds = timebaseDifference,
        })
    end

    local loginCapture = rt.loginCapture
    if loginCapture and GetTime() >= (loginCapture.deadline or math.huge) then
        self:FinalizeLoginCapture("120-second login initialization observation window completed")
    end
end

function AUL:OnEvent(event, ...)
    local arg1 = ...
    if event == "ADDON_LOADED" then self:MarkAddonLoaded(arg1) end

    if event == "ADDON_LOADED" and arg1 == ADDON_NAME then
        self:InitializeDB()
        return
    end
    if not self.runtime.initialized then return end
    if AnUltraLoggerDB and AnUltraLoggerDB.settings and AnUltraLoggerDB.settings.active == false then
        return
    end

    local detail
    if event == "ADDON_LOADED" then
        detail = tostring(arg1 or "")
    elseif event == "PLAYER_ENTERING_WORLD" or event == "ZONE_CHANGED_NEW_AREA" or event == "ZONE_CHANGED" or event == "ZONE_CHANGED_INDOORS" then
        local z, sub = self:GetZoneSnapshot()
        detail = z
        if sub ~= "" then detail = detail .. " / " .. sub end
    end

    if event == "PLAYER_LOGIN" then
        self.runtime.awaitingFirstWorldEntry = true
        self:BeginLoginCapture()
    end
    self:PushRecentEvent(event, detail)

    if event == "PLAYER_LOGOUT" then
        self:FinalizeLoginCapture("PLAYER_LOGOUT / UI reload or logout")
        return
    end

    if event == "PLAYER_LOGIN" then
        self:StartTransition(event, self:ClassifyTransition(event))
    elseif event == "PLAYER_ENTERING_WORLD" then
        self.runtime.worldEntryCount = (self.runtime.worldEntryCount or 0) + 1
        if AnUltraLoggerDB.settings.recordTransitions == false then
            self.runtime.awaitingFirstWorldEntry = false
        end
        self:StartTransition(event, self:ClassifyTransition(event))
        local z, sub = self:GetZoneSnapshot()
        if z ~= "" then
            self.runtime.lastKnownZone = z
            self.runtime.lastKnownSubZone = sub
        end
    elseif event == "ZONE_CHANGED_NEW_AREA" or event == "ZONE_CHANGED" or event == "ZONE_CHANGED_INDOORS" then
        self:StartTransition(event, self:ClassifyTransition(event))
    end
end

function AUL:GetCurrentTopCPU(count)
    if not self:IsScriptProfileEnabled() then return nil, "scriptProfile is disabled" end
    local snap = self:TakeCPUSnapshot()
    if not snap then return nil, "CPU profiling API unavailable" end
    local rows = {}
    for name, value in pairs(snap) do
        if name ~= ADDON_NAME and value > 0 then
            insert(rows, { name = name, delta = value, total = value })
        end
    end
    sort(rows, function(a, b) return a.total > b.total end)
    return self:TopRows(rows, count or 10)
end

function AUL:FormatCPUList(rows, limit)
    local out = {}
    if not rows or #rows == 0 then
        out[1] = "  (no addon CPU data)"
        return out
    end
    limit = min(limit or #rows, #rows)
    for i = 1, limit do
        local r = rows[i]
        out[#out + 1] = format("  %2d. %-28s +%8.1f ms", i, r.name, r.delta or r.total or 0)
    end
    return out
end

function AUL:FormatMemoryList(rows, limit)
    local out = {}
    if not rows or #rows == 0 then
        out[1] = "  (no addon memory delta)"
        return out
    end
    limit = min(limit or #rows, #rows)
    for i = 1, limit do
        local r = rows[i]
        out[#out + 1] = format("  %2d. %-28s %+8.1f KB", i, r.name, r.delta or 0)
    end
    return out
end

function AUL:BuildIncidentText(incident)
    if not incident then return "No stall incidents have been recorded yet." end
    local out = {}
    out[#out + 1] = "An Ultra Logger - Stall Incident #" .. tostring(incident.id)
    out[#out + 1] = "============================================================"
    out[#out + 1] = "Time: " .. tostring(incident.timestamp)
    out[#out + 1] = format("Duration: %.3f sec  (%s)", incident.duration or 0, incident.classification or "")
    out[#out + 1] = "Zone: " .. self:FormatZone(incident.zone, incident.subZone, incident.lastKnownZoneAtCapture, incident.lastKnownSubZoneAtCapture)
    if incident.note and incident.note ~= "" then out[#out + 1] = "Test note: " .. incident.note end
    out[#out + 1] = "scriptProfile at capture: " .. boolText(incident.scriptProfile)
    if incident.timingAnchorValid == nil then
        out[#out + 1] = "Timing anchor: not recorded in this legacy incident"
    elseif incident.timingAnchorValid then
        out[#out + 1] = format("Timing anchor: VALID (OnUpdate elapsed %.3fs; GetTime gap %.3fs; difference %.3fs)", incident.frameElapsedSeconds or incident.duration or 0, incident.getTimeGapSeconds or incident.duration or 0, incident.timebaseDifferenceSeconds or 0)
    else
        out[#out + 1] = format("Timing anchor: UNCERTAIN (OnUpdate elapsed %.3fs; GetTime gap %.3fs; difference %.3fs)", incident.frameElapsedSeconds or incident.duration or 0, incident.getTimeGapSeconds or -1, incident.timebaseDifferenceSeconds or -1)
    end
    local incidentCPUValid = incident.cpuComparisonValid
    local legacyCPU = incidentCPUValid == nil and incident.scriptProfile and incident.cpuTotalDeltaMS ~= nil
    if legacyCPU then
        out[#out + 1] = "CPU comparison: LEGACY (v1.00.000; baseline freshness was not recorded)"
    else
        out[#out + 1] = "CPU comparison: " .. (incidentCPUValid and "VALID" or ("UNAVAILABLE - " .. tostring(incident.cpuComparisonReason or "no valid baseline")))
    end
    if incident.cpuWindowSeconds then
        out[#out + 1] = format("CPU comparison window: %.2f sec (pre-stall baseline gap: %.2f sec; post-resume snapshot gap: %.2f sec)", incident.cpuWindowSeconds, incident.cpuBaselinePreGapAgeSeconds or 0, incident.cpuPostStallGapSeconds or 0)
        if incident.cpuBaselineUptime and incident.cpuSnapshotUptime then out[#out + 1] = format("CPU sample uptime: baseline %.3f -> post-resume snapshot %.3f", incident.cpuBaselineUptime, incident.cpuSnapshotUptime) end
        if incident.cpuBaselineSource then out[#out + 1] = "Selected CPU baseline source: " .. tostring(incident.cpuBaselineSource) end
        if incident.cpuCoverageStatus then out[#out + 1] = "CPU window quality: " .. tostring(incident.cpuCoverageStatus) end
        out[#out + 1] = format("Total addon CPU delta: %.1f ms", incident.cpuTotalDeltaMS or 0)
        if incident.cpuWallCoverageComparable then
            out[#out + 1] = format("Wall stall: %.1f ms | addon CPU coverage: %.1f%% | unaccounted difference: %.1f ms", (incident.duration or 0) * 1000, incident.cpuCoveragePercent or 0, incident.unaccountedWallMS or 0)
        else
            out[#out + 1] = format("Wall stall: %.1f ms | CPU delta includes work outside the exact stall boundaries; wall-time ratio is not comparable", (incident.duration or 0) * 1000)
        end
    elseif legacyCPU then
        out[#out + 1] = "Total addon CPU delta: " .. format("%.1f ms (legacy comparison; exact baseline window/freshness not recorded)", incident.cpuTotalDeltaMS or 0)
        out[#out + 1] = format("Wall stall: %.1f ms | legacy CPU coverage cannot be validated", (incident.duration or 0) * 1000)
    else
        out[#out + 1] = "Total addon CPU delta: unavailable (not reported as zero)"
    end
    out[#out + 1] = ""
    out[#out + 1] = "==================== DIAGNOSIS ===================="
    out[#out + 1] = "Diagnosis: " .. tostring(incident.diagnosis or "")
    out[#out + 1] = ""
    out[#out + 1] = "==================== CPU ATTRIBUTION ===================="
    out[#out + 1] = "Top addon CPU deltas:"
    local cpu = self:FormatCPUList(incident.cpuTop, (AnUltraLoggerDB and AnUltraLoggerDB.settings and AnUltraLoggerDB.settings.displayCPUCount) or 15)
    for i = 1, #cpu do out[#out + 1] = cpu[i] end
    out[#out + 1] = ""
    out[#out + 1] = "==================== MEMORY ATTRIBUTION ===================="
    out[#out + 1] = "Top addon memory deltas:"
    local incidentMemoryValid = incident.memoryComparisonValid
    if incidentMemoryValid == nil and incident.memoryTop ~= nil then
        out[#out + 1] = "  (legacy v1.00.000 memory comparison; baseline freshness was not recorded)"
        local legacyMem = self:FormatMemoryList(incident.memoryTop, (AnUltraLoggerDB and AnUltraLoggerDB.settings and AnUltraLoggerDB.settings.displayMemoryCount) or 10)
        for i = 1, #legacyMem do out[#out + 1] = legacyMem[i] end
    elseif not incidentMemoryValid then
        out[#out + 1] = "  (comparison unavailable: " .. tostring(incident.memoryComparisonReason or "no valid baseline") .. ")"
    else
        out[#out + 1] = format("  Comparison window: %.2f sec (pre-stall baseline gap: %.2f sec; post-resume sample gap: %.2f sec)", incident.memoryWindowSeconds or 0, incident.memoryBaselinePreGapAgeSeconds or 0, incident.memoryPostStallGapSeconds or 0)
        if incident.memoryBaselineUptime and incident.memorySnapshotUptime then out[#out + 1] = format("  Memory sample uptime: baseline %.3f -> post-resume snapshot %.3f", incident.memoryBaselineUptime, incident.memorySnapshotUptime) end
        local mem = self:FormatMemoryList(incident.memoryTop, (AnUltraLoggerDB and AnUltraLoggerDB.settings and AnUltraLoggerDB.settings.displayMemoryCount) or 10)
        for i = 1, #mem do out[#out + 1] = mem[i] end
    end
    out[#out + 1] = format("CPU snapshot overhead at detection: %.2fms", incident.cpuSnapshotOverheadMS or 0)
    if incident.memoryAttributionEnabled == false then
        out[#out + 1] = "Deep memory snapshot overhead: not sampled (deep diagnostics OFF)"
    elseif incident.memoryAttributionEnabled == true then
        local memBaseCost = incident.memoryBaselineOverheadMS
        local memFinalCost = incident.memorySnapshotOverheadMS
        if memBaseCost ~= nil or memFinalCost ~= nil then
            memBaseCost = memBaseCost or 0
            memFinalCost = memFinalCost or 0
            out[#out + 1] = format("Deep memory snapshot overhead: baseline %.2fms + post-stall %.2fms = %.2fms total", memBaseCost, memFinalCost, memBaseCost + memFinalCost)
        else
            out[#out + 1] = "Deep memory snapshot overhead: unavailable"
        end
    elseif incident.memorySnapshotOverheadMS ~= nil then
        out[#out + 1] = format("Memory snapshot overhead (legacy record; baseline cost not recorded): post-stall %.2fms", incident.memorySnapshotOverheadMS)
    else
        out[#out + 1] = "Memory snapshot overhead: not recorded in this legacy record"
    end
    if incident.luaMemoryKB then out[#out + 1] = format("Lua heap at detection: %.1f KB", incident.luaMemoryKB) end
    if incident.nearbyAddonLoads and #incident.nearbyAddonLoads > 0 then
        out[#out + 1] = ""
        out[#out + 1] = "==================== NEARBY ADDON LOADS ===================="
        out[#out + 1] = "Nearby ADDON_LOADED events (" .. tostring(incident.nearbyAddonLoadsWindow or "within 10s before stall / immediately after") .. "):"
        for i = 1, #incident.nearbyAddonLoads do
            local a = incident.nearbyAddonLoads[i]
            out[#out + 1] = format("  %.3f  %s%s", a.t or 0, tostring(a.name or "?"), (a.count or 1) > 1 and format(" x%d", a.count) or "")
        end
    end
    if incident.relatedTransitions and #incident.relatedTransitions > 0 then
        out[#out + 1] = ""
        out[#out + 1] = "==================== RELATED TRANSITIONS ===================="
        out[#out + 1] = "Related transition(s):"
        for i = 1, #incident.relatedTransitions do
            local t = incident.relatedTransitions[i]
            out[#out + 1] = format("  Transition #%s %s - %s", tostring(t.id or "?"), tostring(t.event or "?"), tostring(t.relation or "related"))
        end
    end
    out[#out + 1] = ""
    out[#out + 1] = "==================== RECENT TRACKED EVENTS ===================="
    out[#out + 1] = "Recent tracked events (repeats compressed):"
    if incident.recentEvents and #incident.recentEvents > 0 then
        for i = 1, #incident.recentEvents do
            local e = incident.recentEvents[i]
            local detail = (e.detail and e.detail ~= "") and (" - " .. e.detail) or ""
            local repeatText = (e.count or 1) > 1 and format(" x%d (span %.3fs)", e.count, max(0, (e.lastT or e.t or 0) - (e.t or 0))) or ""
            out[#out + 1] = format("  %.3f  %s%s%s", e.t or 0, e.event or "?", repeatText, detail)
        end
    else
        out[#out + 1] = "  (none)"
    end
    return concat(out, "\n")
end

function AUL:BuildTransitionText(report)
    if not report then return "No transition reports have completed yet." end
    local out = {}
    out[#out + 1] = "An Ultra Logger - Transition #" .. tostring(report.id)
    out[#out + 1] = "============================================================"
    out[#out + 1] = "Trigger: " .. tostring(report.event)
    out[#out + 1] = "Type: " .. tostring(report.kind or "unclassified transition")
    out[#out + 1] = "Time: " .. tostring(report.timestamp)
    if report.targetWindowSeconds then
        out[#out + 1] = format("Target observation window: %.2f sec | actual time until finalization: %.2f sec", report.targetWindowSeconds, report.finalizedAfterSeconds or report.windowSeconds or 0)
    else
        out[#out + 1] = "Target observation window: not recorded in this legacy report | actual window: " .. format("%.2f sec", report.finalizedAfterSeconds or report.windowSeconds or 0)
    end
    if report.lateFinalization then
        out[#out + 1] = "WARNING: transition report finalized late; profiler deltas cover the actual measurement window, not just the target window."
    end
    out[#out + 1] = "From: " .. self:FormatZone(report.zoneBefore, report.subZoneBefore, report.lastKnownZoneBefore, report.lastKnownSubZoneBefore)
    out[#out + 1] = "To:   " .. self:FormatZone(report.zoneAfter, report.subZoneAfter, report.lastKnownZoneAfter, report.lastKnownSubZoneAfter)
    if report.note and report.note ~= "" then out[#out + 1] = "Test note: " .. report.note end
    local finalProfileText = report.scriptProfileAtFinalize ~= nil and boolText(report.scriptProfileAtFinalize) or "not recorded"
    out[#out + 1] = "scriptProfile at trigger: " .. boolText(report.scriptProfile) .. " | at finalization: " .. finalProfileText
    local reportCPUValid = report.cpuComparisonValid
    local legacyCPU = reportCPUValid == nil and report.scriptProfile and report.cpuTotalDeltaMS ~= nil
    if legacyCPU then
        out[#out + 1] = "CPU comparison: LEGACY (v1.00.000; baseline freshness was not recorded)"
    else
        out[#out + 1] = "CPU comparison: " .. (reportCPUValid and "VALID" or ("UNAVAILABLE - " .. tostring(report.cpuComparisonReason or "no valid baseline")))
    end
    if reportCPUValid or legacyCPU then
        out[#out + 1] = format("CPU comparison window: %.2f sec | baseline offset from trigger: %+.2f sec", report.cpuWindowSeconds or report.windowSeconds or 0, report.cpuBaselineOffsetSeconds or 0)
        if report.cpuCoverageStatus then out[#out + 1] = "CPU window quality: " .. tostring(report.cpuCoverageStatus) end
        if report.cpuBaselineSource then out[#out + 1] = "CPU baseline source: " .. tostring(report.cpuBaselineSource) end
        if report.cpuBaselineUptime and report.cpuSnapshotUptime then out[#out + 1] = format("CPU sample uptime: baseline %.3f -> final snapshot %.3f", report.cpuBaselineUptime, report.cpuSnapshotUptime) end
        out[#out + 1] = format("Total addon CPU delta: %.1f ms", report.cpuTotalDeltaMS or 0)
    else
        out[#out + 1] = "Total addon CPU delta: unavailable (not reported as zero)"
    end
    out[#out + 1] = ""
    out[#out + 1] = "==================== CPU ATTRIBUTION ===================="
    out[#out + 1] = "Top addon CPU deltas:"
    local cpu = self:FormatCPUList(report.cpuTop, (AnUltraLoggerDB and AnUltraLoggerDB.settings and AnUltraLoggerDB.settings.displayCPUCount) or 15)
    for i = 1, #cpu do out[#out + 1] = cpu[i] end
    out[#out + 1] = ""
    out[#out + 1] = "==================== MEMORY ATTRIBUTION ===================="
    out[#out + 1] = "Top addon memory deltas:"
    local reportMemoryValid = report.memoryComparisonValid
    if reportMemoryValid == nil and report.memoryTop ~= nil then
        out[#out + 1] = "  (legacy v1.00.000 memory comparison; baseline freshness was not recorded)"
        local legacyMem = self:FormatMemoryList(report.memoryTop, (AnUltraLoggerDB and AnUltraLoggerDB.settings and AnUltraLoggerDB.settings.displayMemoryCount) or 10)
        for i = 1, #legacyMem do out[#out + 1] = legacyMem[i] end
    elseif not reportMemoryValid then
        out[#out + 1] = "  (comparison unavailable: " .. tostring(report.memoryComparisonReason or "no valid baseline") .. ")"
    else
        out[#out + 1] = format("  Comparison window: %.2f sec | baseline offset from trigger: %+.2f sec", report.memoryWindowSeconds or 0, report.memoryBaselineOffsetSeconds or 0)
        if report.memoryBaselineUptime and report.memorySnapshotUptime then out[#out + 1] = format("  Memory sample uptime: baseline %.3f -> final snapshot %.3f", report.memoryBaselineUptime, report.memorySnapshotUptime) end
        local mem = self:FormatMemoryList(report.memoryTop, (AnUltraLoggerDB and AnUltraLoggerDB.settings and AnUltraLoggerDB.settings.displayMemoryCount) or 10)
        for i = 1, #mem do out[#out + 1] = mem[i] end
    end
    out[#out + 1] = format("CPU snapshot overhead: baseline %.2fms + final %.2fms", report.cpuBaselineOverheadMS or 0, report.cpuSnapshotOverheadMS or 0)
    if report.memoryAttributionEnabled == false then
        out[#out + 1] = "Deep memory snapshot overhead: not sampled (deep diagnostics OFF at transition start)"
    elseif report.memoryAttributionEnabled == true and report.memoryAttributionEnabledAtFinalize == false then
        if report.memoryBaselineOverheadMS ~= nil then
            out[#out + 1] = format("Deep memory snapshot overhead: baseline %.2fms; final snapshot skipped because deep diagnostics was turned OFF", report.memoryBaselineOverheadMS)
        else
            out[#out + 1] = "Deep memory snapshot overhead: final snapshot skipped because deep diagnostics was turned OFF"
        end
    elseif report.memoryAttributionEnabled == true then
        if report.memoryBaselineOverheadMS ~= nil or report.memorySnapshotOverheadMS ~= nil then
            local memBaseCost = report.memoryBaselineOverheadMS or 0
            local memFinalCost = report.memorySnapshotOverheadMS or 0
            out[#out + 1] = format("Deep memory snapshot overhead: baseline %.2fms + final %.2fms = %.2fms total", memBaseCost, memFinalCost, memBaseCost + memFinalCost)
        else
            out[#out + 1] = "Deep memory snapshot overhead: unavailable"
        end
    elseif report.memoryBaselineOverheadMS ~= nil or report.memorySnapshotOverheadMS ~= nil then
        out[#out + 1] = format("Memory snapshot overhead (legacy report; deep-mode state not recorded): baseline %.2fms + final %.2fms", report.memoryBaselineOverheadMS or 0, report.memorySnapshotOverheadMS or 0)
    else
        out[#out + 1] = "Memory snapshot overhead: not recorded in this legacy report"
    end
    out[#out + 1] = ""
    out[#out + 1] = "==================== TRANSITION TIMELINE ===================="
    out[#out + 1] = "Transition timeline:"
    local uncertainStallIds = {}
    for i = 1, #(report.relatedIncidents or {}) do
        local incident = report.relatedIncidents[i]
        if string.lower(tostring(incident.relation or "")):find("timing anchor uncertain", 1, true) and incident.id then
            uncertainStallIds[tostring(incident.id)] = true
        end
    end
    local shownTimelineEntries = 0
    if report.timeline and #report.timeline > 0 then
        if (report.timelineDropped or 0) > 0 then out[#out + 1] = format("  (... %d earlier timeline entries dropped ...)", report.timelineDropped) end
        for i = 1, #report.timeline do
            local e = report.timeline[i]
            local markerId = e.event == "AUL_STALL" and e.detail and e.detail:match("Incident #(%d+)") or nil
            if not (markerId and uncertainStallIds[markerId]) then
                local repeatText = (e.count or 1) > 1 and format(" x%d / %.3fs", e.count, max(0, (e.lastT or e.t or 0) - (e.t or 0))) or ""
                local detail = (e.detail and e.detail ~= "") and (" - " .. e.detail) or ""
                out[#out + 1] = format("  +%7.3fs  %s%s%s", e.offset or 0, e.event or "?", repeatText, detail)
                shownTimelineEntries = shownTimelineEntries + 1
            end
        end
        if shownTimelineEntries == 0 then
            out[#out + 1] = "  (no reliable timeline entries remain after suppressing uncertain legacy stall markers)"
        elseif shownTimelineEntries < #report.timeline then
            out[#out + 1] = "  (legacy stall markers with uncertain timing were suppressed; see Related stall incidents below)"
        end
    else
        out[#out + 1] = "  (no timeline entries captured)"
    end
    if report.relatedIncidents and #report.relatedIncidents > 0 then
        out[#out + 1] = ""
        out[#out + 1] = "Related stall incidents:"
        for i = 1, #report.relatedIncidents do
            local incident = report.relatedIncidents[i]
            local when = incident.timestamp and (" at " .. tostring(incident.timestamp)) or ""
            out[#out + 1] = format("  Incident #%s %.3fs%s - %s", tostring(incident.id or "?"), incident.duration or 0, when, tostring(incident.relation or "related"))
        end
    end
    return concat(out, "\n")
end

function AUL:BuildStatusText()
    if not AnUltraLoggerDB then return "AnUltraLoggerDB is not initialized." end
    local zone, sub = self:GetZoneSnapshot()
    local settings = AnUltraLoggerDB.settings
    local out = {}
    out[#out + 1] = "An Ultra Logger v" .. VERSION
    out[#out + 1] = "============================================================"
    out[#out + 1] = "==================== SESSION ===================="
    out[#out + 1] = "WoW target: 3.3.5a / Interface 30300"
    out[#out + 1] = "Session ID: " .. tostring(self.runtime.sessionId or "?")
    out[#out + 1] = "Zone: " .. self:FormatZone(zone, sub)
    out[#out + 1] = "AUL Active: " .. (settings.active == false and "NO (soft-disabled)" or "YES")
    out[#out + 1] = ""
    out[#out + 1] = "==================== RECORDING SETTINGS ===================="
    out[#out + 1] = "Record stall incidents: " .. (settings.recordStalls == false and "OFF" or "ON")
    out[#out + 1] = "Record transitions: " .. (settings.recordTransitions == false and "OFF" or "ON")
    out[#out + 1] = "Record login captures: " .. (settings.recordLoginCaptures == false and "OFF" or "ON")
    out[#out + 1] = "Chat warnings: " .. (settings.chatNotify == false and "OFF" or "ON")
    out[#out + 1] = format("Record threshold: %.2fs", settings.recordThreshold)
    out[#out + 1] = format("Chat notify threshold: %.2fs", settings.notifyThreshold)
    out[#out + 1] = format("Transition target window: %.1fs", settings.transitionWindow)
    out[#out + 1] = format("Login capture window: %.1fs", settings.loginCaptureSeconds)
    out[#out + 1] = ""
    out[#out + 1] = "==================== DIAGNOSTICS ===================="
    out[#out + 1] = "scriptProfile NOW: " .. boolText(self:IsScriptProfileEnabled())
    out[#out + 1] = format("CPU snapshot interval: %.2fs", settings.sampleInterval)
    out[#out + 1] = "Deep per-addon memory attribution: " .. (settings.deepDiagnostics and "ON" or "OFF (lightweight default)")
    out[#out + 1] = format("Memory snapshot interval when enabled: %.2fs", settings.memoryInterval)
    out[#out + 1] = "Rolling CPU history: " .. (settings.retainCPUHistory == false and "OFF" or "ON (up to 180s / 80 samples)")
    out[#out + 1] = ""
    out[#out + 1] = "==================== SAVED DATA ===================="
    out[#out + 1] = "Saved incidents: " .. tostring(#AnUltraLoggerDB.incidents)
    out[#out + 1] = "Saved transitions: " .. tostring(#AnUltraLoggerDB.transitions)
    out[#out + 1] = "Saved login captures: " .. tostring(#(AnUltraLoggerDB.loginCaptures or {}))
    out[#out + 1] = "CPU history samples retained: " .. tostring(#(self.runtime.cpuHistory or {}))
    if self.runtime.loginCapture then
        out[#out + 1] = format("Login capture: ACTIVE (%.1fs / %.1fs)", max(0, GetTime() - self.runtime.loginCapture.started), self.runtime.loginCapture.windowSeconds or DEFAULTS.loginCaptureSeconds)
    else
        out[#out + 1] = "Login capture: inactive (use /aul login to inspect the latest capture)"
    end
    out[#out + 1] = ""
    out[#out + 1] = "==================== SNAPSHOT OVERHEAD ===================="
    out[#out + 1] = format("Last CPU profiler snapshot overhead: %.2fms", self.runtime.lastSnapshotOverheadMS or 0)
    if self.runtime.lastMemorySnapshotOverheadMS ~= nil then
        out[#out + 1] = format("Last deep memory snapshot overhead: %.2fms%s", self.runtime.lastMemorySnapshotOverheadMS, settings.deepDiagnostics and "" or " (historical; no scan while OFF)")
    else
        out[#out + 1] = "Last deep memory snapshot overhead: not sampled this session"
    end
    out[#out + 1] = "Cached addon entries: " .. tostring(#(self.runtime.addonIndexCache or {}))
    out[#out + 1] = "Active test note: " .. ((settings.activeNote and settings.activeNote ~= "") and settings.activeNote or "(none; use /aul note <label>)")
    out[#out + 1] = ""
    out[#out + 1] = "==================== INTERPRETATION ===================="
    if settings.active == false then
        out[#out + 1] = "AUL is soft-disabled. Recording and event capture are paused; open Config or use /aul active on to resume."
    elseif self:IsScriptProfileEnabled() then
        out[#out + 1] = "CPU profiling is ON. Comparisons are only shown when AUL has a fresh baseline. Profiling may reduce FPS."
    else
        out[#out + 1] = "CPU profiling is OFF. Stall timing/event logging still works; per-addon CPU deltas are unavailable."
        out[#out + 1] = "For per-addon CPU: /console scriptProfile 1 then /reload, or use Config."
    end
    out[#out + 1] = "Login capture tracks PLAYER_LOGIN separately from PLAYER_ENTERING_WORLD. Use /aul login."
    out[#out + 1] = "Repeated identical events are compressed; transitions and login captures include nearby stall links."
    if settings.deepDiagnostics then
        out[#out + 1] = "Deep diagnostics is ON: per-addon memory scans may cause measurable UI pauses. Use /aul deep off to disable."
    else
        out[#out + 1] = "Deep diagnostics is OFF: no per-addon memory snapshots are taken. Use /aul deep on only when needed."
    end
    out[#out + 1] = "============================================================"
    return concat(out, "\n")
end

function AUL:BuildCompareText()
    local db = AnUltraLoggerDB
    if not db then return "AnUltraLoggerDB is not initialized." end
    local out = {}
    out[#out + 1] = "An Ultra Logger - A/B Comparison"
    out[#out + 1] = "============================================================"
    out[#out + 1] = "Groups use the exact note captured at incident/transition time. Use /aul note <label> before each test run."
    out[#out + 1] = ""

    local function summarize(collection, durationField, heading)
        out[#out + 1] = heading
        local groups = {}
        for i = 1, #collection do
            local item = collection[i]
            local key = item.note and item.note ~= "" and item.note or "(unannotated)"
            groups[key] = groups[key] or { values = {}, count = 0, maxValue = 0, cpuValues = {} }
            local g = groups[key]
            local value = tonumber(item[durationField])
            if not value and durationField == "finalizedAfterSeconds" then value = tonumber(item.windowSeconds) end
            if value then
                insert(g.values, value)
                g.count = g.count + 1
                if value > g.maxValue then g.maxValue = value end
            end
            if item.cpuComparisonValid and item.cpuTotalDeltaMS then insert(g.cpuValues, item.cpuTotalDeltaMS) end
        end
        local rows = {}
        for key, g in pairs(groups) do
            sort(g.values)
            local median = 0
            if #g.values > 0 then
                local mid = floor((#g.values + 1) / 2)
                if #g.values % 2 == 1 then median = g.values[mid] else median = (g.values[mid] + g.values[mid + 1]) / 2 end
            end
            local total = 0
            for i = 1, #g.values do total = total + g.values[i] end
            insert(rows, { note = key, count = #g.values, median = median, average = #g.values > 0 and total / #g.values or 0, maxValue = g.maxValue, cpuSamples = #g.cpuValues })
        end
        sort(rows, function(a, b)
            if a.count == b.count then return a.note < b.note end
            return a.count > b.count
        end)
        if #rows == 0 then out[#out + 1] = "  (no samples)" end
        for i = 1, #rows do
            local r = rows[i]
            out[#out + 1] = format("  %-28s samples=%d median=%.3fs average=%.3fs max=%.3fs CPU-valid=%d", r.note, r.count, r.median, r.average, r.maxValue, r.cpuSamples)
        end
        out[#out + 1] = ""
    end

    summarize(db.incidents or {}, "duration", "STALL INCIDENTS (median/average/max wall duration)")
    summarize(db.transitions or {}, "finalizedAfterSeconds", "TRANSITIONS (time until report finalized; late freezes can extend this)")
    out[#out + 1] = "Caution: notes group observations; keep route, character, settings, and cache conditions consistent for useful A/B comparisons."
    return concat(out, "\n")
end

function AUL:BuildWatchText()
    local out = {}
    out[#out + 1] = "Current enabled addon inventory"
    out[#out + 1] = "============================================================"
    out[#out + 1] = "Read from WoW's addon registry when this view opens; no addon names are bundled in AUL."
    out[#out + 1] = "Only addons enabled for this character are listed. Disabled addons are omitted even if still loaded until /reload."
    out[#out + 1] = "This is an inventory, NOT a culprit list. Use /aul top and valid incident CPU deltas for runtime evidence."
    out[#out + 1] = ""

    self:RefreshAddonIndexCache()
    local rows = {}
    local player = UnitName and UnitName("player") or nil
    local canCheckEnabled = not not (GetAddOnEnableState and player)
    local cache = self.runtime.addonIndexCache or {}
    for i = 1, #cache do
        local entry = cache[i]
        local state = entry.enabledState
        local loaded = not not entry.loaded
        local enabled
        if canCheckEnabled and state ~= nil then
            enabled = state > 0
        else
            enabled = loaded
        end
        if enabled then
            local status
            if loaded then
                status = "LOADED"
            elseif entry.loadable == false then
                status = "ENABLED, BLOCKED"
            else
                status = "ENABLED, NOT LOADED"
            end
            insert(rows, { name = entry.name, title = entry.title, status = status, reason = entry.reason })
        end
    end
    sort(rows, function(a, b) return string.lower(a.name or "") < string.lower(b.name or "") end)

    if not canCheckEnabled then
        out[#out + 1] = "Note: enable-state API unavailable; only currently loaded addons can be confirmed and are shown."
        out[#out + 1] = ""
    end
    out[#out + 1] = format("Enabled/loaded addons found: %d", #rows)
    if #rows == 0 then
        out[#out + 1] = "  (no enabled or loaded addons could be confirmed)"
    else
        out[#out + 1] = ""
        for i = 1, #rows do
            local r = rows[i]
            out[#out + 1] = format("%3d. %-32s %s", i, tostring(r.name or "?"), r.status)
            if r.status == "ENABLED, BLOCKED" and r.reason then
                out[#out + 1] = "     Load status: " .. tostring(r.reason)
            end
        end
    end
    out[#out + 1] = ""
    out[#out + 1] = "Tip: addons disabled in the AddOns panel disappear here immediately; WoW may keep them running until /reload."
    out[#out + 1] = "Historical incident/export records are intentionally preserved and may still mention addons observed in the past."
    return concat(out, "\n")
end

function AUL:BuildExportText()
    local out = {}
    out[#out + 1] = self:BuildStatusText()
    out[#out + 1] = ""
    out[#out + 1] = "==================== RECENT INCIDENTS ===================="
    local incidents = AnUltraLoggerDB and AnUltraLoggerDB.incidents or {}
    local start = max(1, #incidents - 9)
    if #incidents == 0 then
        out[#out + 1] = "No incidents."
    else
        for i = start, #incidents do
            out[#out + 1] = ""
            out[#out + 1] = self:BuildIncidentText(incidents[i])
        end
    end
    out[#out + 1] = ""
    out[#out + 1] = "=================== RECENT TRANSITIONS ==================="
    local transitions = AnUltraLoggerDB and AnUltraLoggerDB.transitions or {}
    local tstart = max(1, #transitions - 4)
    if #transitions == 0 then
        out[#out + 1] = "No completed transitions."
    else
        for i = tstart, #transitions do
            out[#out + 1] = ""
            out[#out + 1] = self:BuildTransitionText(transitions[i])
        end
    end
    out[#out + 1] = ""
    out[#out + 1] = "=================== LATEST LOGIN CAPTURE ==================="
    out[#out + 1] = self:BuildLoginText()
    return concat(out, "\n")
end

function AUL:PrintIncident(incident)
    if not incident then
        self:Print("No stall incidents recorded yet.")
        return
    end
    self:Print(format("Incident #%d: %.3fs %s - %s", incident.id or 0, incident.duration or 0, incident.classification or "", incident.zone or ""))
    if incident.cpuTop and incident.cpuTop[1] then
        local r = incident.cpuTop[1]
        self:Print(format("Top CPU delta: %s +%.1fms", r.name, r.delta or 0))
    end
    self:Print(tostring(incident.diagnosis or ""))
end

function AUL:PrintHelp()
    self:Print("Commands:")
    self:Print("/aul - open/close the report window")
    self:Print("/aul config - open the unified configuration page")
    self:Print("/aul active on|off - enable/soft-disable AUL without unloading it")
    self:Print("/aul chat on|off - toggle chat warnings without stopping recording")
    self:Print("/aul reset - reset configuration to defaults (confirmation required)")
    self:Print("/aul last - summarize the last recorded stall")
    self:Print("/aul top - current cumulative addon CPU leaders")
    self:Print("/aul status - profiler/logger status")
    self:Print("/aul transitions - show the latest transition timeline/report")
    self:Print("/aul login - show the active/latest login initialization timeline")
    self:Print("/aul addons - show the current enabled-addon inventory (dynamic; disabled addons omitted)")
    self:Print("/aul suspects - legacy alias for /aul addons; not a culprit list")
    self:Print("/aul export - open a copyable multi-incident report")
    self:Print("/aul note <label> - annotate subsequent incidents/transitions; /aul note clear removes it")
    self:Print("/aul deep on|off - enable/disable expensive per-addon memory attribution (default OFF)")
    self:Print("/aul compare - summarize incidents/transitions grouped by test note")
    self:Print("/aul sample <1-10 seconds> - change CPU profiler snapshot interval (lower is more precise but heavier)")
    self:Print("/aul threshold <seconds> - set stall recording threshold")
    self:Print("/aul notify <seconds> - set chat notification threshold")
    self:Print("/aul profile on|off - change scriptProfile CVar (confirmation and reload required)")
    self:Print("/aul clear - clear stored incidents, transitions, and login captures (confirmation required)")
end

function AUL:HandleSlash(msg)
    msg = trim(msg)
    local cmd, rest = msg:match("^(%S+)%s*(.-)$")
    cmd = cmd and cmd:lower() or ""
    rest = trim(rest)

    if cmd == "" or cmd == "gui" then
        if self.ToggleUI then self:ToggleUI() else self:PrintHelp() end
        return
    elseif cmd == "config" or cmd == "settings" then
        if self.ShowUI then self:ShowUI("config") else self:Print("Config UI is unavailable.") end
        return
    elseif cmd == "active" then
        if rest == "on" or rest == "1" then
            self:SetLoggerActive(true)
        elseif rest == "off" or rest == "0" then
            self:SetLoggerActive(false)
        else
            self:Print("AUL is " .. (self:IsActive() and "active." or "soft-disabled.") .. " Usage: /aul active on|off")
        end
        return
    elseif cmd == "chat" or cmd == "warnings" then
        if not AnUltraLoggerDB then return end
        if rest == "on" or rest == "1" then
            AnUltraLoggerDB.settings.chatNotify = true
            self:Print("Chat warnings enabled; recording continues normally.")
        elseif rest == "off" or rest == "0" then
            AnUltraLoggerDB.settings.chatNotify = false
            self:Print("Chat warnings disabled; recording continues normally.")
        else
            self:Print("Chat warnings are " .. (AnUltraLoggerDB.settings.chatNotify and "ON" or "OFF") .. ". Usage: /aul chat on|off")
        end
        if self.RefreshUI then self:RefreshUI("config") end
        return
    elseif cmd == "reset" then
        if StaticPopup_Show then StaticPopup_Show("AUL_RESET_CONFIRM") else self:Print("Open Config and use Reset to Defaults.") end
        return
    elseif cmd == "help" then
        self:PrintHelp()
        return
    elseif cmd == "last" then
        local incidents = AnUltraLoggerDB and AnUltraLoggerDB.incidents
        local incident = incidents and incidents[#incidents]
        self:PrintIncident(incident)
        if self.ShowUI then self:ShowUI("last") end
        return
    elseif cmd == "status" then
        self:Print("v" .. VERSION .. ", scriptProfile=" .. (self:IsScriptProfileEnabled() and "ON" or "OFF") .. ", deepMemory=" .. (AnUltraLoggerDB and AnUltraLoggerDB.settings.deepDiagnostics and "ON" or "OFF") .. ", incidents=" .. tostring(AnUltraLoggerDB and #AnUltraLoggerDB.incidents or 0))
        if not self:IsScriptProfileEnabled() then self:Print("Enable per-addon CPU with: /console scriptProfile 1 then /reload") end
        if self.ShowUI then self:ShowUI("status") end
        return
    elseif cmd == "transitions" or cmd == "transition" or cmd == "timeline" then
        if self.ShowUI then self:ShowUI("transition") end
        local t = AnUltraLoggerDB and AnUltraLoggerDB.transitions and AnUltraLoggerDB.transitions[#AnUltraLoggerDB.transitions]
        if t then
            local top = t.cpuTop and t.cpuTop[1]
            self:Print(format("Transition #%d %s, observed %.1fs (target %.1fs)%s", t.id or 0, t.event or "", t.finalizedAfterSeconds or t.windowSeconds or 0, t.targetWindowSeconds or 0, top and (", top CPU " .. top.name .. " +" .. format("%.0f", top.delta) .. "ms") or ""))
        else
            self:Print("No completed transition report yet.")
        end
        return
    elseif cmd == "login" or cmd == "logintimeline" then
        if self.ShowUI then self:ShowUI("login") else self:Print(self:BuildLoginText()) end
        return
    elseif cmd == "suspects" or cmd == "watch" or cmd == "addons" or cmd == "addon" then
        if self.ShowUI then self:ShowUI("watch") else self:Print(self:BuildWatchText()) end
        self:Print("Current enabled-addon inventory opened. Disabled addons are omitted; this is not a culprit list.")
        return
    elseif cmd == "export" or cmd == "report" then
        if self.ShowUI then self:ShowUI("export") end
        self:Print("Copyable report opened. Click the text, Ctrl+A, Ctrl+C.")
        return
    elseif cmd == "compare" or cmd == "ab" then
        if self.ShowUI then self:ShowUI("compare") end
        self:Print("A/B comparison opened. Use /aul note <label> before each test condition.")
        return
    elseif cmd == "deep" or cmd == "memory" then
        if not AnUltraLoggerDB then self:Print("SavedVariables are not initialized yet."); return end
        local mode = rest:lower()
        if mode == "" or mode == "status" then
            self:Print("Deep per-addon memory attribution is " .. (AnUltraLoggerDB.settings.deepDiagnostics and "ON" or "OFF") .. ".")
            self:Print("Use /aul deep on|off. ON can cause measurable pauses on large addon sets.")
        elseif mode == "on" or mode == "1" then
            if AnUltraLoggerDB.settings.deepDiagnostics then
                self:Print("Deep diagnostics is already ON.")
            else
                self:SetDeepDiagnostics(true)
            end
        elseif mode == "off" or mode == "0" then
            if AnUltraLoggerDB.settings.deepDiagnostics then
                self:SetDeepDiagnostics(false)
            else
                self:Print("Deep diagnostics is already OFF.")
            end
        else
            self:Print("Usage: /aul deep on|off (or /aul deep status)")
        end
        if self.RefreshUI then self:RefreshUI("config") end
        return
    elseif cmd == "note" then
        if not AnUltraLoggerDB then self:Print("SavedVariables are not initialized yet."); return end
        if rest == "" then
            local current = AnUltraLoggerDB.settings.activeNote or ""
            self:Print("Active test note: " .. (current ~= "" and current or "(none)"))
        elseif rest:lower() == "clear" or rest:lower() == "off" then
            AnUltraLoggerDB.settings.activeNote = ""
            self.runtime.activeNote = ""
            self:Print("Active test note cleared. New incidents will be unannotated.")
        else
            if #rest > 120 then rest = string.sub(rest, 1, 120) end
            AnUltraLoggerDB.settings.activeNote = rest
            self.runtime.activeNote = rest
            self:Print("Active test note set to: " .. rest)
        end
        if self.RefreshUI then self:RefreshUI("status") end
        return
    elseif cmd == "top" then
        local rows, err = self:GetCurrentTopCPU(10)
        if not rows then
            self:Print(err or "CPU data unavailable.")
            self:Print("Use /console scriptProfile 1 and /reload")
            return
        end
        self:Print("Current cumulative addon CPU since UI load:")
        for i = 1, #rows do
            local r = rows[i]
            self:Print(format("%d. %s %.1fms", i, r.name, r.total or 0))
        end
        return
    elseif cmd == "sample" then
        local n = tonumber(rest)
        if not n or n < 1 or n > 10 then
            self:Print("Usage: /aul sample <1-10 seconds>")
            return
        end
        AnUltraLoggerDB.settings.sampleInterval = n
        self.runtime.elapsedSample = 0
        self.runtime.cpuBaseline = nil
        self:Print(format("CPU snapshot interval set to %.2fs. A fresh baseline will be collected; lower values add more profiler overhead.", n))
        return
    elseif cmd == "threshold" then
        local n = tonumber(rest)
        if not n or n < 0.25 or n > 60 then
            self:Print("Usage: /aul threshold <0.25-60 seconds>")
            return
        end
        AnUltraLoggerDB.settings.recordThreshold = n
        self:Print(format("Stall record threshold set to %.2fs.", n))
        return
    elseif cmd == "notify" then
        local n = tonumber(rest)
        if not n or n < 0.25 or n > 60 then
            self:Print("Usage: /aul notify <0.25-60 seconds>")
            return
        end
        AnUltraLoggerDB.settings.notifyThreshold = n
        self:Print(format("Chat notify threshold set to %.2fs.", n))
        return
    elseif cmd == "profile" then
        local mode = rest:lower()
        if mode == "on" or mode == "1" then
            if StaticPopup_Show then StaticPopup_Show("AUL_PROFILE_ON_CONFIRM") else self:Print("Use Config to change CPU profiling safely.") end
        elseif mode == "off" or mode == "0" then
            if StaticPopup_Show then StaticPopup_Show("AUL_PROFILE_OFF_CONFIRM") else self:Print("Use Config to change CPU profiling safely.") end
        else
            self:Print("Usage: /aul profile on|off (confirmation and reload required)")
        end
        return
    elseif cmd == "clear" then
        if StaticPopup_Show then
            StaticPopup_Show("AUL_CLEAR_CONFIRM")
        else
            self:Print("Open Config and use Clear Records.")
        end
        return
    end
    self:PrintHelp()
end

local frame = CreateFrame("Frame", "AnUltraLoggerEventFrame", UIParent)
AUL.eventFrame = frame
frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("PLAYER_LOGIN")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:RegisterEvent("PLAYER_LEAVING_WORLD")
frame:RegisterEvent("PLAYER_LOGOUT")
frame:RegisterEvent("ZONE_CHANGED")
frame:RegisterEvent("ZONE_CHANGED_INDOORS")
frame:RegisterEvent("ZONE_CHANGED_NEW_AREA")
frame:RegisterEvent("WORLD_MAP_UPDATE")
frame:RegisterEvent("PLAYER_REGEN_DISABLED")
frame:RegisterEvent("PLAYER_REGEN_ENABLED")
frame:SetScript("OnEvent", function(self, event, ...)
    AUL:OnEvent(event, ...)
end)
frame:SetScript("OnUpdate", function(self, elapsed)
    AUL:OnUpdate(elapsed)
end)

SLASH_ANULTRALOGGER1 = "/aul"
SLASH_ANULTRALOGGER2 = "/AUL"
SlashCmdList["ANULTRALOGGER"] = function(msg)
    AUL:HandleSlash(msg)
end
