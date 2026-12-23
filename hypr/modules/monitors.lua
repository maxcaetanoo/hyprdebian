-- =============================================================================
-- modules/monitors.lua — Cache de monitores (EDID), espelhamento e tela primária
-- =============================================================================

local M = {}

local function applyCachedMonitorsSync(ctx)
    hl.monitor({
        output   = "",
        mode     = "preferred",
        position = "auto",
        scale    = "auto",
    })

    local mirrorFlag = false
    do
        local mf = io.open(ctx.userCacheDir .. "/mirror_mode", "r")
        if mf then
            mirrorFlag = ((mf:read("*l") or ""):gsub("%s+", "") == "1")
            mf:close()
        end
    end

    if mirrorFlag then
        local okM, activeM = pcall(hl.get_monitors)
        local hasExt = false
        if okM and type(activeM) == "table" then
            hl.monitor({ output = "eDP-1", mode = "preferred", position = "0x0", scale = "1" })
            for _, m in ipairs(activeM) do
                if m and m.name and m.name ~= "eDP-1" and not m.name:match("^HEADLESS") and not m.disabled then
                    hasExt = true
                    local sel = (m.description and m.description ~= "") and ("desc:" .. m.description) or m.name
                    local curMode = (m.width and m.height and m.refresh_rate and m.width > 0 and m.height > 0 and m.refresh_rate > 1)
                        and string.format("%dx%d@%.2fHz", m.width, m.height, m.refresh_rate)
                        or "preferred"
                    hl.monitor({ output = sel, mode = curMode, position = "auto", scale = "1", mirror = "eDP-1" })
                end
            end
        end
        if hasExt then
            return
        end
    end

    local f = io.open(ctx.userCacheDir .. "/monitors_cache.json", "r")
    if not f then
        return
    end
    local raw = f:read("*a") or ""
    f:close()

    local connectedByDesc = {}
    local connectedDescs = {}
    local connectedCount = 0
    local okMon, activeMons = pcall(hl.get_monitors)
    if okMon and type(activeMons) == "table" then
        for _, m in ipairs(activeMons) do
            if m and m.name and m.name ~= "" and not m.name:match("^HEADLESS") and not m.disabled then
                connectedCount = connectedCount + 1
                if m.description and m.description ~= "" then
                    connectedByDesc[m.description] = true
                    table.insert(connectedDescs, m.description)
                end
            end
        end
    end

    local entries = {}
    local cachedByDesc = {}
    for block in raw:gmatch("{(.-)}") do
        local name  = block:match('"name"%s*:%s*"([^"]+)"')
        local desc  = block:match('"description"%s*:%s*"([^"]*)"')
        local mode  = block:match('"preferred_mode"%s*:%s*"([^"]+)"')
        local scale = block:match('"scale"%s*:%s*([%d%.]+)')
        local x     = block:match('"x"%s*:%s*(%-?%d+)')
        local y     = block:match('"y"%s*:%s*(%-?%d+)')

        if name and not name:match("^HEADLESS") and desc and desc ~= "" then
            local entry = {
                name  = name,
                desc  = desc,
                mode  = (mode and mode ~= "") and mode or "preferred",
                scale = (scale and scale ~= "") and scale or "auto",
                x     = x,
                y     = y,
            }
            table.insert(entries, entry)
            cachedByDesc[desc] = true
        end
    end

    -- Só reutiliza coordenadas x/y salvas quando TODAS as telas atualmente conectadas
    -- forem conhecidas no cache; se houver uma tela nova (ex.: TV 4K), usa "auto"
    -- e deixa o qs-display apply-layout encaixar sem sobreposição.
    local allConnectedKnown = (connectedCount > 0 and #connectedDescs == connectedCount)
    if allConnectedKnown then
        for _, d in ipairs(connectedDescs) do
            if not cachedByDesc[d] then
                allConnectedKnown = false
                break
            end
        end
    end

    for _, e in ipairs(entries) do
        if connectedCount == 0 or connectedByDesc[e.desc] then
            local pos = "auto"
            if connectedCount == 1 then
                pos = "0x0"
            elseif (connectedCount == 0 or allConnectedKnown) and e.x and e.y then
                pos = e.x .. "x" .. e.y
            end
            hl.monitor({
                output   = "desc:" .. e.desc,
                mode     = e.mode,
                position = pos,
                scale    = e.scale,
            })
        end
    end
end

function M.setup(ctx)
    applyCachedMonitorsSync(ctx)

    local mirrorStateFile = ctx.userCacheDir .. "/mirror_mode"

    function ctx.getConnectedExternalMonitors()
        local externals = {}
        local seen = {}

        local ok, mons = pcall(hl.get_monitors)
        if ok and type(mons) == "table" then
            for _, m in ipairs(mons) do
                if m and m.name and m.name ~= "eDP-1" and not m.name:match("^HEADLESS") and not seen[m.name] then
                    seen[m.name] = true
                    table.insert(externals, {
                        name = m.name,
                        desc = (m.description and m.description ~= "") and m.description or nil,
                        mode = (m.width and m.height and m.refresh_rate and m.width > 0 and m.height > 0 and m.refresh_rate > 1)
                            and string.format("%dx%d@%.2fHz", m.width, m.height, m.refresh_rate)
                            or "preferred",
                    })
                end
            end
        end

        local drmConnectors = {
            { path = "/sys/class/drm/card0-HDMI-A-1/status", name = "HDMI-A-1" },
            { path = "/sys/class/drm/card0-HDMI-A-2/status", name = "HDMI-A-2" },
            { path = "/sys/class/drm/card0-DP-1/status",     name = "DP-1" },
            { path = "/sys/class/drm/card0-DP-2/status",     name = "DP-2" },
        }

        for _, conn in ipairs(drmConnectors) do
            local f = io.open(conn.path, "r")
            if f then
                local status = f:read("*line")
                f:close()
                if status == "connected" and not seen[conn.name] then
                    seen[conn.name] = true
                    table.insert(externals, {
                        name = conn.name,
                        desc = nil,
                    })
                end
            end
        end

        return externals
    end

    function ctx.monitorOutputSelector(mon)
        if type(mon) == "table" then
            if mon.desc and mon.desc ~= "" then
                return "desc:" .. mon.desc
            end
            return mon.name
        end
        return tostring(mon)
    end

    function ctx.writeMirrorState(enabled)
        local f = io.open(mirrorStateFile, "w")
        if f then
            f:write(enabled and "1\n" or "0\n")
            f:close()
        end
    end

    function ctx.readMirrorState()
        local f = io.open(mirrorStateFile, "r")
        if not f then
            return false
        end
        local val = (f:read("*l") or ""):gsub("%s+", "")
        f:close()
        return val == "1"
    end

    ctx.isMirrored = ctx.readMirrorState()

    local function getSavedPrimaryMonitor()
        local f = io.open(ctx.userCacheDir .. "/primary_monitor", "r")
        if f then
            local content = f:read("*line")
            f:close()
            if content and content ~= "" then
                return content:gsub("%s+", "")
            end
        end
        return ""
    end

    ctx.primaryScreenOverride = getSavedPrimaryMonitor()

    function ctx.setPrimaryScreen(name)
        ctx.primaryScreenOverride = name or ""
    end
    _G.setPrimaryScreen = ctx.setPrimaryScreen

    function ctx.toggleMirror()
        local externals = ctx.getConnectedExternalMonitors()
        if #externals == 0 then
            if ctx.isMirrored then
                ctx.isMirrored = false
                ctx.writeMirrorState(false)
            end
            return
        end

        if not ctx.isMirrored then
            ctx.isMirrored = true
            ctx.writeMirrorState(true)

            -- Garante tela-fonte eDP-1 estável na origem e preserva o modo/Hz ativo do monitor externo
            hl.monitor({ output = "eDP-1", mode = "preferred", position = "0x0", scale = "1" })
            for _, mon in ipairs(externals) do
                local sel = ctx.monitorOutputSelector(mon)
                local keepMode = (type(mon) == "table" and mon.mode and mon.mode ~= "") and mon.mode or "preferred"
                hl.monitor({ output = sel, mode = keepMode, position = "auto", scale = "1", mirror = "eDP-1" })
            end

            if _G.scheduleReloadWorkspaceRules then
                _G.scheduleReloadWorkspaceRules(150)
            end
            hl.dispatch(hl.dsp.exec_cmd("quickshell ipc call bar setPrimaryScreen eDP-1 2>/dev/null || true"))
            hl.dispatch(hl.dsp.exec_cmd("quickshell ipc call osd displayMode true 2>/dev/null || true"))
        else
            ctx.isMirrored = false
            ctx.writeMirrorState(false)

            for _, mon in ipairs(externals) do
                local sel = ctx.monitorOutputSelector(mon)
                hl.monitor({ output = sel, mode = "preferred", position = "auto", scale = "auto", mirror = "" })
            end
            hl.dispatch(hl.dsp.exec_cmd("hyprctl reload"))
            hl.dispatch(hl.dsp.exec_cmd("quickshell ipc call osd displayMode false 2>/dev/null || true"))
        end
    end
    _G.toggleMirror = ctx.toggleMirror
end

return M
