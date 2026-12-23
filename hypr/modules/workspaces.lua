-- =============================================================================
-- modules/workspaces.lua — Regras exclusivas por monitor e navegação protegida
-- =============================================================================

local M = {}

function M.setup(ctx)
    local workspaceMonitorsFile = ctx.userCacheDir .. "/workspace_monitors.json"
    local workspaceMonitorMap = {}
    local workspaceRuleCache = {}

    local function getConnectedMonitorsSet()
        local connected = {}
        if ctx.isMirrored then
            connected["eDP-1"] = true
            return connected
        end
        local ok, monitors = pcall(hl.get_monitors)
        if not ok or type(monitors) ~= "table" then
            return connected
        end
        for _, m in ipairs(monitors) do
            if m and m.name and m.name ~= "" and not m.name:match("^HEADLESS") and not m.disabled then
                connected[m.name] = true
            end
        end
        return connected
    end

    local function loadWorkspaceMonitorAssignments()
        local map = {}
        local f = io.open(workspaceMonitorsFile, "r")
        if not f then
            return map
        end
        local raw = f:read("*a") or ""
        f:close()

        for wsStr, monName in raw:gmatch('"(%d+)"%s*:%s*"([%w%-_]+)"') do
            local wsNum = tonumber(wsStr)
            if wsNum and wsNum >= 1 and wsNum <= 10 and monName ~= "" then
                map[wsNum] = monName
            end
        end

        local specialMon = raw:match('"special"%s*:%s*"([%w%-_]+)"')
        if specialMon and specialMon ~= "" then
            map["special"] = specialMon
        end

        return map
    end

    local enforcingWorkspaceOwnership = false
    local workspaceRulesTimer = nil
    local closeOpenSpecialOnMonitor = nil
    local stableMultiFocusMon = nil
    local stableMultiFocusWsId = nil
    local candidateMultiFocusMon = nil
    local candidatePromoteTimer = nil
    local multiCursorPollTimer = nil
    local pendingDisconnectRestoreWs = nil

    local function stopCandidatePromoteTimer()
        if candidatePromoteTimer then
            pcall(function() candidatePromoteTimer:set_enabled(false) end)
            candidatePromoteTimer = nil
        end
        candidateMultiFocusMon = nil
    end

    local function stopMultiCursorPollTimer()
        if multiCursorPollTimer then
            pcall(function() multiCursorPollTimer:set_enabled(false) end)
            multiCursorPollTimer = nil
        end
    end

    local function readMultiMonitorCursorSnapshot()
        if ctx.isMirrored then
            return nil, nil, 0
        end
        local ok, monitors = pcall(hl.get_monitors)
        if not ok or type(monitors) ~= "table" then
            return nil, nil, 0
        end
        local activeCount = 0
        local wsByMon = {}
        local focusedMonName = nil
        for _, m in ipairs(monitors) do
            if m and m.name and m.name ~= "" and not m.name:match("^HEADLESS") and not m.disabled then
                activeCount = activeCount + 1
                if m.active_workspace and m.active_workspace.id and m.active_workspace.id > 0 then
                    wsByMon[m.name] = m.active_workspace.id
                end
                if m.focused then
                    focusedMonName = m.name
                end
            end
        end
        if activeCount < 2 then
            return nil, nil, activeCount
        end
        local cursorMon = nil
        local okCur, cm = pcall(hl.get_monitor_at_cursor)
        if okCur and cm and cm.name and wsByMon[cm.name] then
            cursorMon = cm.name
        elseif focusedMonName and wsByMon[focusedMonName] then
            cursorMon = focusedMonName
        end
        return cursorMon, wsByMon, activeCount
    end

    local function captureMultiMonitorCursorState()
        local cursorMon, wsByMon, activeCount = readMultiMonitorCursorSnapshot()
        if activeCount < 2 or not cursorMon or not wsByMon then
            stopMultiCursorPollTimer()
            return
        end
        if not multiCursorPollTimer then
            local okT, t = pcall(hl.timer, function()
                captureMultiMonitorCursorState()
            end, {
                timeout = 180,
                type    = "repeat",
            })
            if okT and t then
                multiCursorPollTimer = t
            end
        end

        if not stableMultiFocusMon then
            stableMultiFocusMon = cursorMon
            stableMultiFocusWsId = wsByMon[cursorMon]
            stopCandidatePromoteTimer()
            return
        end

        if cursorMon == stableMultiFocusMon then
            stopCandidatePromoteTimer()
            stableMultiFocusWsId = wsByMon[cursorMon]
            return
        end

        if candidateMultiFocusMon ~= cursorMon then
            stopCandidatePromoteTimer()
            candidateMultiFocusMon = cursorMon
            local targetCandidate = cursorMon
            local okP, pt = pcall(hl.timer, function()
                candidatePromoteTimer = nil
                local curNow, wsNow, cntNow = readMultiMonitorCursorSnapshot()
                if cntNow >= 2 and curNow == targetCandidate and wsNow and wsNow[curNow] then
                    stableMultiFocusMon = curNow
                    stableMultiFocusWsId = wsNow[curNow]
                    candidateMultiFocusMon = nil
                end
            end, {
                timeout = 300,
                type    = "oneshot",
            })
            if okP and pt then
                candidatePromoteTimer = pt
            end
        end
    end

    local function getConnectedMonitorsList()
        local list = {}
        local set = {}
        if ctx.isMirrored then
            set["eDP-1"] = true
            table.insert(list, "eDP-1")
            return list, set
        end
        local ok, monitors = pcall(hl.get_monitors)
        if not ok or type(monitors) ~= "table" then
            return list, set
        end
        for _, m in ipairs(monitors) do
            if m and m.name and m.name ~= "" and not m.name:match("^HEADLESS") and not m.disabled then
                if not set[m.name] then
                    set[m.name] = true
                    table.insert(list, m.name)
                end
            end
        end
        return list, set
    end

    local function applyWorkspaceMonitorRules()
        if enforcingWorkspaceOwnership then
            return
        end
        enforcingWorkspaceOwnership = true

        pcall(function()
            workspaceMonitorMap = loadWorkspaceMonitorAssignments()

            for _, handle in pairs(workspaceRuleCache) do
                pcall(function() handle:set_enabled(false) end)
            end

            local connectedList, connected = getConnectedMonitorsList()
            local connectedCount = #connectedList
            if connectedCount == 0 then
                return
            end

            local fallbackMon = connected["eDP-1"] and "eDP-1" or connectedList[1]

            local existingWs = {}
            local existingSpecialMon = nil
            local allExistingNormalIds = {}
            local okWs, workspaces = pcall(hl.get_workspaces)
            if okWs and type(workspaces) == "table" then
                for _, ws in ipairs(workspaces) do
                    if ws then
                        local mon = ws.monitor
                        if ws.id and ws.id > 0 then
                            existingWs[ws.id] = mon
                            table.insert(allExistingNormalIds, ws.id)
                        elseif ws.name == "special:magic" then
                            existingSpecialMon = mon
                        end
                    end
                end
            end

            if connectedCount == 1 then
                local onlyMon = connectedList[1]

                for wsNum = 1, 10 do
                    local ruleKey = "single:" .. tostring(wsNum) .. ":" .. onlyMon
                    local cached = workspaceRuleCache[ruleKey]
                    if cached then
                        pcall(function() cached:set_enabled(true) end)
                    else
                        local okRule, handle = pcall(hl.workspace_rule, {
                            workspace = tostring(wsNum),
                            monitor   = onlyMon,
                        })
                        if okRule and handle then
                            workspaceRuleCache[ruleKey] = handle
                        end
                    end
                end

                local spKey = "single:special:" .. onlyMon
                local spCached = workspaceRuleCache[spKey]
                if spCached then
                    pcall(function() spCached:set_enabled(true) end)
                else
                    local okRule, handle = pcall(hl.workspace_rule, {
                        workspace = "special:magic",
                        monitor   = onlyMon,
                    })
                    if okRule and handle then
                        workspaceRuleCache[spKey] = handle
                    end
                end

                for _, wsId in ipairs(allExistingNormalIds) do
                    local mon = existingWs[wsId]
                    if not mon or mon ~= onlyMon then
                        pcall(function()
                            hl.dispatch(hl.dsp.workspace.move({
                                workspace = wsId,
                                monitor   = onlyMon,
                            }))
                        end)
                    end
                end

                if existingSpecialMon and existingSpecialMon ~= onlyMon then
                    pcall(function()
                        hl.dispatch(hl.dsp.workspace.move({
                            workspace = "special:magic",
                            monitor   = onlyMon,
                        }))
                    end)
                end

                if pendingDisconnectRestoreWs and pendingDisconnectRestoreWs >= 1 and pendingDisconnectRestoreWs <= 10 then
                    local restoreWs = pendingDisconnectRestoreWs
                    pendingDisconnectRestoreWs = nil
                    if closeOpenSpecialOnMonitor then
                        closeOpenSpecialOnMonitor(onlyMon)
                    end
                    pcall(function()
                        hl.dispatch(hl.dsp.focus({ monitor = onlyMon }))
                        hl.dispatch(hl.dsp.focus({ workspace = restoreWs, on_current_monitor = true }))
                    end)
                end
                return
            end

            pendingDisconnectRestoreWs = nil

            for _, wsId in ipairs(allExistingNormalIds) do
                local mon = existingWs[wsId]
                local isOrphan = (not mon or mon == "" or mon == "?" or not connected[mon])
                if isOrphan then
                    local assigned = workspaceMonitorMap[wsId]
                    local targetMon = (assigned and connected[assigned]) and assigned or fallbackMon
                    pcall(function()
                        hl.dispatch(hl.dsp.workspace.move({
                            workspace = wsId,
                            monitor   = targetMon,
                        }))
                    end)
                    existingWs[wsId] = targetMon
                end
            end

            if existingSpecialMon then
                local isSpOrphan = (existingSpecialMon == "" or existingSpecialMon == "?" or not connected[existingSpecialMon])
                if isSpOrphan then
                    local assigned = workspaceMonitorMap["special"]
                    local targetMon = (assigned and connected[assigned]) and assigned or fallbackMon
                    pcall(function()
                        hl.dispatch(hl.dsp.workspace.move({
                            workspace = "special:magic",
                            monitor   = targetMon,
                        }))
                    end)
                    existingSpecialMon = targetMon
                end
            end

            for wsNum = 1, 10 do
                local targetMon = workspaceMonitorMap[wsNum]
                if targetMon and connected[targetMon] then
                    local ruleKey = tostring(wsNum) .. ":" .. targetMon
                    local cached = workspaceRuleCache[ruleKey]
                    if cached then
                        pcall(function() cached:set_enabled(true) end)
                    else
                        local okRule, handle = pcall(hl.workspace_rule, {
                            workspace  = tostring(wsNum),
                            monitor    = targetMon,
                            persistent = true,
                        })
                        if okRule and handle then
                            workspaceRuleCache[ruleKey] = handle
                        end
                    end

                    if existingWs[wsNum] and existingWs[wsNum] ~= targetMon then
                        pcall(function()
                            hl.dispatch(hl.dsp.workspace.move({
                                workspace = wsNum,
                                monitor   = targetMon,
                            }))
                        end)
                    end
                end
            end

            local specialTarget = workspaceMonitorMap["special"]
            if specialTarget and connected[specialTarget] then
                local ruleKey = "special:" .. specialTarget
                local cached = workspaceRuleCache[ruleKey]
                if cached then
                    pcall(function() cached:set_enabled(true) end)
                else
                    local okRule, handle = pcall(hl.workspace_rule, {
                        workspace = "special:magic",
                        monitor   = specialTarget,
                    })
                    if okRule and handle then
                        workspaceRuleCache[ruleKey] = handle
                    end
                end

                if existingSpecialMon and existingSpecialMon ~= specialTarget then
                    pcall(function()
                        hl.dispatch(hl.dsp.workspace.move({
                            workspace = "special:magic",
                            monitor   = specialTarget,
                        }))
                    end)
                end
            end
        end)

        enforcingWorkspaceOwnership = false
        captureMultiMonitorCursorState()
    end

    local function scheduleReloadWorkspaceRules(delayMs)
        if workspaceRulesTimer then
            pcall(function() workspaceRulesTimer:set_enabled(false) end)
            workspaceRulesTimer = nil
        end
        local ok, t = pcall(hl.timer, function()
            workspaceRulesTimer = nil
            applyWorkspaceMonitorRules()
        end, {
            timeout = delayMs or 180,
            type    = "oneshot",
        })
        if ok and t then
            workspaceRulesTimer = t
        else
            applyWorkspaceMonitorRules()
        end
    end

    ctx.applyWorkspaceMonitorRules   = applyWorkspaceMonitorRules
    ctx.scheduleReloadWorkspaceRules = scheduleReloadWorkspaceRules
    _G.scheduleReloadWorkspaceRules  = scheduleReloadWorkspaceRules
    _G.reloadWorkspaceMonitorRules   = applyWorkspaceMonitorRules
    applyWorkspaceMonitorRules()

    local displayLayoutTimer = nil

    local function scheduleApplyDisplayLayout(delayMs)
        if displayLayoutTimer then
            pcall(function() displayLayoutTimer:set_enabled(false) end)
            displayLayoutTimer = nil
        end
        local ok, t = pcall(hl.timer, function()
            displayLayoutTimer = nil
            hl.exec_cmd(ctx.userBinDir .. "/qs-display apply-layout")
        end, {
            timeout = delayMs or 400,
            type    = "oneshot",
        })
        if ok and t then
            displayLayoutTimer = t
        else
            hl.exec_cmd(ctx.userBinDir .. "/qs-display apply-layout")
        end
    end

    local ensureWsFocusTimer = nil

    local function getCurrentMonitorTargetWorkspace()
        local okM, mon = pcall(hl.get_active_monitor)
        if not okM or not mon then
            return nil, nil
        end
        local okSw, sw = pcall(function() return mon.active_special_workspace end)
        if okSw and sw and sw.name and sw.name ~= "" then
            return nil, sw.name
        end
        local aw = mon.active_workspace
        if aw and aw.id and aw.id > 0 then
            return aw.id, nil
        end
        return nil, nil
    end

    local function windowMatchesTargetWorkspace(win, targetWsId, targetWsName)
        if not win or not win.workspace then
            return false
        end
        if targetWsName and targetWsName ~= "" then
            return win.workspace.name == targetWsName
        end
        if targetWsId and targetWsId > 0 then
            return win.workspace.id == targetWsId
        end
        return false
    end

    local function getActiveWindowInCurrentWorkspace()
        local targetWsId, targetWsName = getCurrentMonitorTargetWorkspace()
        if not targetWsId and not targetWsName then
            return hl.get_active_window()
        end

        local okAct, activeWin = pcall(hl.get_active_window)
        if okAct and activeWin and activeWin.address and activeWin.mapped and not activeWin.hidden
            and windowMatchesTargetWorkspace(activeWin, targetWsId, targetWsName) then
            return activeWin
        end

        local okWins, windows = pcall(hl.get_windows)
        if not okWins or type(windows) ~= "table" then
            return nil
        end

        local bestWin = nil
        local bestHist = math.huge
        for _, w in ipairs(windows) do
            if w and w.address and w.mapped and not w.hidden
                and windowMatchesTargetWorkspace(w, targetWsId, targetWsName) then
                local okHist, hist = pcall(function() return w.focus_history_id end)
                local rank = (okHist and type(hist) == "number") and hist or math.huge
                if not bestWin or rank < bestHist then
                    bestWin = w
                    bestHist = rank
                end
            end
        end
        return bestWin
    end

    ctx.getActiveWindowInCurrentWorkspace = getActiveWindowInCurrentWorkspace

    local function scheduleEnsureCurrentWorkspaceWindowFocus(delayMs)
        if ensureWsFocusTimer then
            pcall(function() ensureWsFocusTimer:set_enabled(false) end)
            ensureWsFocusTimer = nil
        end
        local ok, t = pcall(hl.timer, function()
            ensureWsFocusTimer = nil
            local targetWsId, targetWsName = getCurrentMonitorTargetWorkspace()
            if not targetWsId and not targetWsName then
                return
            end
            local okAct, activeWin = pcall(hl.get_active_window)
            if okAct and activeWin and activeWin.address
                and windowMatchesTargetWorkspace(activeWin, targetWsId, targetWsName) then
                return
            end
            local targetWin = getActiveWindowInCurrentWorkspace()
            if targetWin and targetWin.address then
                pcall(function()
                    hl.dispatch(hl.dsp.focus({ window = "address:" .. tostring(targetWin.address) }))
                end)
            end
        end, {
            timeout = delayMs or 85,
            type    = "oneshot",
        })
        if ok and t then
            ensureWsFocusTimer = t
        end
    end

    ctx.scheduleApplyDisplayLayout = scheduleApplyDisplayLayout
    _G.scheduleApplyDisplayLayout  = scheduleApplyDisplayLayout
    scheduleApplyDisplayLayout(450)
    captureMultiMonitorCursorState()

    hl.on("monitor.focused", function()
        captureMultiMonitorCursorState()
    end)

    hl.on("workspace.active", function()
        captureMultiMonitorCursorState()
        scheduleEnsureCurrentWorkspaceWindowFocus(85)
    end)

    hl.on("workspace.created", function()
        captureMultiMonitorCursorState()
    end)

    hl.on("window.active", function()
        captureMultiMonitorCursorState()
    end)

    hl.on("monitor.layout_changed", function()
        captureMultiMonitorCursorState()
    end)

    hl.on("monitor.added", function()
        pendingDisconnectRestoreWs = nil
        stopCandidatePromoteTimer()
        scheduleReloadWorkspaceRules(200)
        scheduleApplyDisplayLayout(320)
    end)

    hl.on("monitor.removed", function(removedMon)
        if ctx.isMirrored and #ctx.getConnectedExternalMonitors() == 0 then
            ctx.isMirrored = false
            ctx.writeMirrorState(false)
        end
        stopCandidatePromoteTimer()
        stopMultiCursorPollTimer()
        local _, connected = getConnectedMonitorsList()
        local removedName = (type(removedMon) == "table" and removedMon.name)
            or (type(removedMon) == "string" and removedMon)
            or nil
        if stableMultiFocusMon and stableMultiFocusWsId then
            local lostCursorMonitor = (removedName and removedName == stableMultiFocusMon)
                or (not connected[stableMultiFocusMon])
            if lostCursorMonitor then
                pendingDisconnectRestoreWs = stableMultiFocusWsId
            end
        end
        stableMultiFocusMon = nil
        stableMultiFocusWsId = nil
        scheduleReloadWorkspaceRules(80)
        scheduleApplyDisplayLayout(220)
    end)

    local function enforceAssignedWorkspaceOwnership()
        if enforcingWorkspaceOwnership then
            return
        end
        local connectedList, connected = getConnectedMonitorsList()
        if #connectedList <= 1 then
            return
        end
        local okWs, workspaces = pcall(hl.get_workspaces)
        if not okWs or type(workspaces) ~= "table" then
            return
        end

        enforcingWorkspaceOwnership = true
        pcall(function()
            for _, ws in ipairs(workspaces) do
                if ws and ws.monitor then
                    local targetMon = nil
                    if ws.name == "special:magic" then
                        targetMon = workspaceMonitorMap["special"]
                    elseif ws.id and ws.id >= 1 and ws.id <= 10 then
                        targetMon = workspaceMonitorMap[ws.id]
                    end
                    if targetMon and connected[targetMon] and ws.monitor ~= targetMon then
                        local moveTarget = (ws.name == "special:magic") and "special:magic" or ws.id
                        pcall(function()
                            hl.dispatch(hl.dsp.workspace.move({
                                workspace = moveTarget,
                                monitor   = targetMon,
                            }))
                        end)
                    end
                end
            end
        end)
        enforcingWorkspaceOwnership = false
        captureMultiMonitorCursorState()
    end

    hl.on("workspace.move_to_monitor", function()
        enforceAssignedWorkspaceOwnership()
    end)

    local function pickFallbackWorkspaceForMonitor(monName, excludeWsNum, connected)
        for wsId = 1, 10 do
            if wsId ~= excludeWsNum and workspaceMonitorMap[wsId] == monName then
                return wsId
            end
        end

        local okWs, workspaces = pcall(hl.get_workspaces)
        if okWs and type(workspaces) == "table" then
            for _, ws in ipairs(workspaces) do
                if ws and ws.id and ws.id > 0 and ws.id ~= excludeWsNum and ws.monitor == monName then
                    local owner = workspaceMonitorMap[ws.id]
                    if not owner or not connected[owner] or owner == monName then
                        return ws.id
                    end
                end
            end
        end

        local activeElsewhere = {}
        local okMons, monitors = pcall(hl.get_monitors)
        if okMons and type(monitors) == "table" then
            for _, m in ipairs(monitors) do
                if m and m.name and not m.disabled and m.name ~= monName and m.active_workspace and m.active_workspace.id then
                    activeElsewhere[m.active_workspace.id] = true
                end
            end
        end

        for wsId = 1, 10 do
            if wsId ~= excludeWsNum and not activeElsewhere[wsId] then
                local owner = workspaceMonitorMap[wsId]
                if not owner or not connected[owner] or owner == monName then
                    return wsId
                end
            end
        end

        return nil
    end

    closeOpenSpecialOnMonitor = function(monName)
        if not monName or monName == "" then
            return
        end
        local okMons, monitors = pcall(hl.get_monitors)
        if not okMons or type(monitors) ~= "table" then
            return
        end
        for _, m in ipairs(monitors) do
            if m and m.name == monName and not m.disabled then
                local okSw, sw = pcall(function() return m.active_special_workspace end)
                if okSw and sw and sw.name and sw.name ~= "" then
                    local specialShort = sw.name:gsub("^special:", "")
                    if specialShort ~= "" then
                        local curMon = hl.get_active_monitor()
                        if not curMon or curMon.name ~= monName then
                            hl.dispatch(hl.dsp.focus({ monitor = monName }))
                        end
                        hl.dispatch(hl.dsp.workspace.toggle_special(specialShort))
                    end
                end
                return
            end
        end
    end

    function ctx.focusWorkspaceGuarded(wsNum)
        local connected = getConnectedMonitorsSet()
        local assignedMon = workspaceMonitorMap[wsNum]
        if assignedMon and connected[assignedMon] then
            closeOpenSpecialOnMonitor(assignedMon)
            hl.dispatch(hl.dsp.focus({ workspace = wsNum }))
            return
        end

        local curMon = hl.get_active_monitor()
        local curMonName = (curMon and curMon.name) or nil
        if not curMonName then
            hl.dispatch(hl.dsp.focus({ workspace = wsNum, on_current_monitor = true }))
            return
        end

        closeOpenSpecialOnMonitor(curMonName)

        local okWsCheck, allWs = pcall(hl.get_workspaces)
        if okWsCheck and type(allWs) == "table" then
            for _, ws in ipairs(allWs) do
                if ws and ws.id == wsNum then
                    local mon = ws.monitor
                    if not mon or mon == "" or mon == "?" or not connected[mon] then
                        pcall(function()
                            hl.dispatch(hl.dsp.workspace.move({
                                workspace = wsNum,
                                monitor   = curMonName,
                            }))
                        end)
                    end
                    break
                end
            end
        end

        local otherMonWithWs = nil
        local okMons, monitors = pcall(hl.get_monitors)
        if okMons and type(monitors) == "table" then
            for _, m in ipairs(monitors) do
                if m and m.name and not m.disabled and m.name ~= curMonName then
                    local aw = m.active_workspace
                    if aw and aw.id == wsNum then
                        otherMonWithWs = m.name
                        break
                    end
                end
            end
        end

        if otherMonWithWs then
            local fallbackWs = pickFallbackWorkspaceForMonitor(otherMonWithWs, wsNum, connected)
            if fallbackWs then
                hl.dispatch(hl.dsp.focus({ monitor = otherMonWithWs }))
                hl.dispatch(hl.dsp.focus({ workspace = fallbackWs, on_current_monitor = true }))
                hl.dispatch(hl.dsp.focus({ monitor = curMonName }))
            end
            local okWs, workspaces = pcall(hl.get_workspaces)
            local stillExistsOnOther = false
            if okWs and type(workspaces) == "table" then
                for _, ws in ipairs(workspaces) do
                    if ws and ws.id == wsNum and ws.monitor ~= curMonName then
                        stillExistsOnOther = true
                        break
                    end
                end
            end
            if stillExistsOnOther then
                hl.dispatch(hl.dsp.workspace.move({ workspace = wsNum, monitor = curMonName }))
            end
            hl.dispatch(hl.dsp.focus({ workspace = wsNum, on_current_monitor = true }))
            enforceAssignedWorkspaceOwnership()
            return
        end

        hl.dispatch(hl.dsp.focus({ workspace = wsNum, on_current_monitor = true }))
        enforceAssignedWorkspaceOwnership()
    end
    _G.focusWorkspaceGuarded = ctx.focusWorkspaceGuarded

    function ctx.moveWindowToWorkspaceGuarded(wsNum)
        hl.dispatch(hl.dsp.window.move({ workspace = wsNum }))
    end

    function ctx.cycleMonitorWorkspace(delta)
        local curMon = hl.get_active_monitor()
        if not curMon or not curMon.name then
            return
        end
        local curWs = hl.get_active_workspace()
        local curWsId = (curWs and curWs.id) or 1
        local connected = getConnectedMonitorsSet()

        local allowedIds = {}
        local seen = {}
        local okWs, workspaces = pcall(hl.get_workspaces)
        if okWs and type(workspaces) == "table" then
            for _, ws in ipairs(workspaces) do
                if ws and ws.id and ws.id > 0 then
                    local assignedMon = workspaceMonitorMap[ws.id]
                    local isBlocked = assignedMon and connected[assignedMon] and (assignedMon ~= curMon.name)
                    if not isBlocked and not seen[ws.id] then
                        seen[ws.id] = true
                        table.insert(allowedIds, ws.id)
                    end
                end
            end
        end

        if #allowedIds <= 1 then
            return
        end

        table.sort(allowedIds)
        local curIdx = 1
        for idx, id in ipairs(allowedIds) do
            if id == curWsId then
                curIdx = idx
                break
            end
        end

        local nextIdx = ((curIdx - 1 + delta) % #allowedIds) + 1
        ctx.focusWorkspaceGuarded(allowedIds[nextIdx])
    end

    function ctx.focusNextPopulatedWorkspace(delta)
        delta = delta or 1

        local populatedSet = {}
        local populatedIds = {}
        local okWins, windows = pcall(hl.get_windows)
        if okWins and type(windows) == "table" then
            for _, win in ipairs(windows) do
                if win and win.mapped and not win.hidden and win.workspace and win.workspace.id and win.workspace.id > 0 then
                    local wid = win.workspace.id
                    if not populatedSet[wid] then
                        populatedSet[wid] = true
                        table.insert(populatedIds, wid)
                    end
                end
            end
        end

        if #populatedIds == 0 then
            return
        end

        table.sort(populatedIds)

        local curMon = hl.get_active_monitor()
        local curMonName = curMon and curMon.name or nil
        local inSpecial = false
        if curMon then
            local okSw, sw = pcall(function() return curMon.active_special_workspace end)
            if okSw and sw and sw.name and sw.name ~= "" then
                inSpecial = true
            end
        end

        local curWs = hl.get_active_workspace()
        local curWsId = (curWs and curWs.id) or 0
        if curWsId <= 0 and curMon and curMon.active_workspace and curMon.active_workspace.id then
            curWsId = curMon.active_workspace.id
        end

        local targetId = nil
        if delta >= 0 then
            for _, id in ipairs(populatedIds) do
                if id > curWsId then
                    targetId = id
                    break
                end
            end
            if not targetId then
                targetId = populatedIds[1]
            end
        else
            for i = #populatedIds, 1, -1 do
                if populatedIds[i] < curWsId then
                    targetId = populatedIds[i]
                    break
                end
            end
            if not targetId then
                targetId = populatedIds[#populatedIds]
            end
        end

        if not targetId then
            return
        end

        if targetId == curWsId and not inSpecial then
            return
        end

        local connected = getConnectedMonitorsSet()
        local wsMonitor = nil
        local okWs, workspaces = pcall(hl.get_workspaces)
        if okWs and type(workspaces) == "table" then
            for _, ws in ipairs(workspaces) do
                if ws and ws.id == targetId then
                    wsMonitor = ws.monitor
                    break
                end
            end
        end

        if wsMonitor and connected[wsMonitor] then
            if curMonName and inSpecial then
                closeOpenSpecialOnMonitor(curMonName)
            end
            closeOpenSpecialOnMonitor(wsMonitor)
            hl.dispatch(hl.dsp.focus({ workspace = targetId }))
            return
        end

        ctx.focusWorkspaceGuarded(targetId)
    end
    _G.focusNextPopulatedWorkspace = ctx.focusNextPopulatedWorkspace

    local function findOpenSpecialMagicMonitor()
        local ok, monitors = pcall(hl.get_monitors)
        if not ok or type(monitors) ~= "table" then
            return nil
        end
        for _, m in ipairs(monitors) do
            if m and m.name and not m.disabled then
                local okSw, sw = pcall(function() return m.active_special_workspace end)
                if okSw and sw and sw.name == "special:magic" then
                    return m.name
                end
            end
        end
        return nil
    end

    function ctx.toggleOrFocusSpecialMagic()
        local curMon = hl.get_active_monitor()
        local curMonName = (curMon and curMon.name) or nil
        local openMon = findOpenSpecialMagicMonitor()

        if openMon then
            if curMonName and curMonName == openMon then
                hl.dispatch(hl.dsp.workspace.toggle_special("magic"))
                return
            end

            hl.dispatch(hl.dsp.focus({ monitor = openMon }))
            local okW, wins = pcall(hl.get_windows)
            if okW and type(wins) == "table" then
                for _, w in ipairs(wins) do
                    if w and w.workspace and w.workspace.name == "special:magic" and w.address then
                        pcall(function()
                            hl.dispatch(hl.dsp.focus({ window = "address:" .. tostring(w.address) }))
                        end)
                        break
                    end
                end
            end
            return
        end

        local assignedMon = workspaceMonitorMap["special"]
        if assignedMon then
            local connected = getConnectedMonitorsSet()
            if connected[assignedMon] and curMonName ~= assignedMon then
                hl.dispatch(hl.dsp.focus({ monitor = assignedMon }))
            end
        end
        hl.dispatch(hl.dsp.workspace.toggle_special("magic"))
    end
    _G.toggleOrFocusSpecialMagic = ctx.toggleOrFocusSpecialMagic
end

return M
