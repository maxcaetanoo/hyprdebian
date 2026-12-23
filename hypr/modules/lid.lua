-- =============================================================================
-- modules/lid.lua — Gerenciamento da tampa do notebook (Lid Switch) e DPMS
-- =============================================================================

local M = {}

local function checkLidClosed()
    local f = io.open("/proc/acpi/button/lid/LID/state", "r")
    if f then
        local content = f:read("*all") or ""
        f:close()
        return content:find("closed") ~= nil
    end
    return false
end

function M.setup(ctx)
    ctx.isLidClosed = checkLidClosed()

    hl.bind("switch:on:Lid Switch", function()
        ctx.isLidClosed = true
        hl.dispatch(hl.dsp.exec_cmd("quickshell ipc call bar setLidClosed true 2>/dev/null || true"))

        local externals = ctx.getConnectedExternalMonitors()
        if #externals > 0 then
            hl.dispatch(hl.dsp.dpms({ action = "off", monitor = "eDP-1" }))

            local firstName = (type(externals[1]) == "table") and externals[1].name or externals[1]
            for _, mon in ipairs(externals) do
                local monName = (type(mon) == "table") and mon.name or mon
                hl.dispatch(hl.dsp.dpms({ action = "on", monitor = monName }))
            end

            ctx.setPrimaryScreen(firstName)
            ctx.applyWorkspaceMonitorRules()
            hl.dispatch(hl.dsp.focus({ monitor = firstName }))
        else
            hl.dispatch(hl.dsp.dpms({ action = "off", monitor = "eDP-1" }))
        end
    end, { locked = true })

    hl.bind("switch:off:Lid Switch", function()
        ctx.isLidClosed = false
        hl.dispatch(hl.dsp.exec_cmd("quickshell ipc call bar setLidClosed false 2>/dev/null || true"))

        hl.dispatch(hl.dsp.dpms({ action = "on", monitor = "eDP-1" }))
        hl.dispatch(hl.dsp.dpms({ action = "on" }))
        hl.dispatch(hl.dsp.exec_cmd("hyprctl setcursor " .. ctx.resolveActiveCursorTheme() .. " 24"))

        ctx.applyWorkspaceMonitorRules()
        ctx.scheduleApplyDisplayLayout(350)
    end, { locked = true })
end

return M
