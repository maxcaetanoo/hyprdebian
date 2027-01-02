-- =============================================================================
-- modules/rules.lua — Regras de janelas (Window Rules) e camadas (Layer Rules)
-- =============================================================================

local M = {}

local function isFirefoxBitwardenOrPip(title)
    local t = (title or ""):lower()
    if t:find("picture%-in%-picture", 1, false) then
        return true
    end
    if (t:find("extension:", 1, true) or t:find("extensão:", 1, true)) and t:find("bitwarden", 1, true) then
        return true
    end
    if t:find("bitwarden password manager", 1, true) or t:find("bitwarden %- gerenciador de senhas", 1, false) then
        return true
    end
    return false
end

function M.setup(ctx)
    local _suppressMaximizeRule = hl.window_rule({
        name           = "suppress-maximize-events",
        match          = { class = ".*" },
        suppress_event = "maximize",
    })

    hl.window_rule({
        name  = "fix-xwayland-drags",
        match = {
            class      = "^$",
            title      = "^$",
            xwayland   = true,
            float      = true,
            fullscreen = false,
            pin        = false,
        },
        no_focus = true,
    })

    hl.window_rule({
        name   = "default-floating-windows",
        match  = {
            class      = "^.+$",
            fullscreen = false,
            pin        = false,
        },
        float  = true,
        center = true,
    })

    hl.window_rule({
        name  = "default-floating-size",
        match = {
            initial_class = "negative:^(firefox(-esr)?|chrome-nngceckbapebfimnlniiiahkandclblb-.*|)$",
            class         = "negative:^(firefox(-esr)?|chrome-nngceckbapebfimnlniiiahkandclblb-.*|)$",
            initial_title = "negative:^(_crx_nngceckbapebfimnlniiiahkandclblb|.*nngceckbapebfimnlniiiahkandclblb.*)$",
            fullscreen    = false,
            pin           = false,
        },
        size  = { "min(1100, monitor_w - 80)", "min(600, monitor_h - 100)" },
    })

    hl.on("window.open", function(win)
        if not win or not win.address then
            return
        end
        local cls = (win.class or win.initial_class or ""):lower()
        if cls ~= "firefox-esr" and cls ~= "firefox" then
            return
        end

        local addr = win.address
        hl.timer(function()
            local target = nil
            for _, w in ipairs(hl.get_windows()) do
                if w and w.address == addr then
                    target = w
                    break
                end
            end
            if not target or not target.mapped or not target.floating or target.pinned then
                return
            end
            if target.fullscreen and target.fullscreen ~= 0 then
                return
            end
            if isFirefoxBitwardenOrPip(target.title) or isFirefoxBitwardenOrPip(target.initial_title) then
                return
            end

            local monW, monH = 1920, 1080
            local okM, mons = pcall(hl.get_monitors)
            if okM and type(mons) == "table" then
                for _, m in ipairs(mons) do
                    if m and target.monitor and (m.id == target.monitor or m.name == target.monitor) then
                        local sc = (m.scale and m.scale > 0) and m.scale or 1
                        monW = math.floor((m.width or 1920) / sc)
                        monH = math.floor((m.height or 1080) / sc)
                        break
                    end
                end
            end

            local targetW = math.max(480, math.min(1100, monW - 80))
            local targetH = math.max(360, math.min(600, monH - 100))
            local selector = "address:" .. addr
            hl.dispatch(hl.dsp.window.resize({ x = targetW, y = targetH, window = selector }))
            hl.dispatch(hl.dsp.window.center({ window = selector }))
        end, { timeout = 120, type = "oneshot" })
    end)

    hl.window_rule({
        name  = "picture-picture",
        match = {
            class         = "firefox-esr",
            initial_title = "Picture-in-Picture",
        },
        float = true,
        size  = "978 549",
        move  = { "monitor_w - window_w - 8", "monitor_h - window_h - 8" },
    })

    hl.layer_rule({
        name    = "qs-gamebar-no-anim",
        match   = { namespace = "^qs-gamebar$" },
        no_anim = true,
    })

    hl.layer_rule({
        name    = "qs-gamebar-backdrop-no-anim",
        match   = { namespace = "^qs-gamebar-backdrop$" },
        no_anim = true,
    })

    hl.layer_rule({
        name    = "qs-quick-access-lightweight",
        match   = { namespace = "^qs-quick-access$" },
        no_anim = true,
        blur    = false,
    })

    hl.layer_rule({
        name    = "qs-wallpaper-no-anim",
        match   = { namespace = "^qs-wallpaper$" },
        no_anim = true,
    })

    hl.layer_rule({
        name    = "qs-lockscreen-no-anim",
        match   = { namespace = "^qs-lockscreen$" },
        no_anim = true,
    })

    hl.layer_rule({
        name    = "qs-startup-transition-no-anim",
        match   = { namespace = "^qs-startup-transition$" },
        no_anim = true,
    })

    hl.layer_rule({
        name    = "qs-widget-reveal-backdrop-no-anim",
        match   = { namespace = "^qs-widget-reveal-backdrop$" },
        no_anim = true,
    })

    hl.layer_rule({
        name    = "qs-tray-menu-no-anim",
        match   = { namespace = "^qs-tray-menu$" },
        no_anim = true,
    })

    hl.layer_rule({
        name    = "qs-calendar-backdrop-no-anim",
        match   = { namespace = "^qs-calendar-backdrop$" },
        no_anim = true,
    })

    hl.layer_rule({
        name    = "qs-osd-no-anim",
        match   = { namespace = "^qs-osd$" },
        no_anim = true,
    })

    hl.layer_rule({
        name    = "qs-notification-no-anim",
        match   = { namespace = "^qs-notification$" },
        no_anim = true,
    })

    hl.layer_rule({
        name    = "qs-colorpicker-no-anim",
        match   = { namespace = "^qs-colorpicker$" },
        no_anim = true,
    })

    local glassIgnoreAlpha = ctx.isLightMode and 0.025 or 0.03
    hl.layer_rule({
        name         = "qs-glass-surfaces-blur",
        match        = { namespace = "^(qs-dynamicbar|qs-notification|qs-osd|qs-polkit|qs-widget)$" },
        blur         = ctx.isTranslucentMode,
        ignore_alpha = glassIgnoreAlpha,
    })

    hl.layer_rule({
        name         = "qs-gamebar-blur",
        match        = { namespace = "^qs-gamebar$" },
        blur         = ctx.isTranslucentMode,
        ignore_alpha = glassIgnoreAlpha,
    })

    hl.window_rule({
        name  = "move-hyprland-run",
        match = { class = "hyprland-run" },
        move  = "20 monitor_h-120",
        float = true,
    })

    hl.window_rule({
        name      = "native-games-performance",
        match     = { class = "^(smw|Hercules_Recompiled|steam_app_.*)$" },
        no_blur   = true,
        no_shadow = true,
        no_anim   = true,
        rounding  = 0,
        opaque    = true,
    })
end

return M
