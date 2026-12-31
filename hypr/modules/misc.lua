-- =============================================================================
-- modules/misc.lua — Comportamento geral, debug, ecossistema, cursor e render
-- =============================================================================

local M = {}

function M.setup(_ctx)
    hl.config({
        misc = {
            force_default_wallpaper         = -1,
            disable_hyprland_logo           = true,
            disable_splash_rendering        = true,
            disable_watchdog_warning        = true,
            disable_scale_notification      = true,
            disable_xdg_env_checks          = true,
            disable_hyprland_guiutils_check = true,
            enable_anr_dialog               = false,
            animate_manual_resizes          = true,
            animate_mouse_windowdragging    = true,
            mouse_move_enables_dpms         = true,
            key_press_enables_dpms          = true,
            focus_on_activate               = true,
        },

        debug = {
            suppress_errors = true,
            error_limit     = 0,
        },

        ecosystem = {
            no_update_news  = true,
            no_donation_nag = true,
        },

        cursor = {
            no_hardware_cursors = 1,
        },

        render = {
            direct_scanout = 2,
            cm_enabled     = false,
        },

        xwayland = {
            force_zero_scaling = true,
        },
    })
end

return M
