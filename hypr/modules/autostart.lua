-- =============================================================================
-- modules/autostart.lua — Inicialização da sessão e limpeza de banners Hyprland
-- =============================================================================

local M = {}

local function dismissHyprlandNotifications()
    if hl.notification and hl.notification.get then
        local ok, list = pcall(hl.notification.get)
        if ok and type(list) == "table" then
            for _, notif in ipairs(list) do
                pcall(function()
                    if notif and notif.dismiss then
                        notif:dismiss()
                    end
                end)
            end
        end
    end
    hl.exec_cmd("hyprctl dismissnotify -1 >/dev/null 2>&1 || true")
end

function M.setup(ctx)
    hl.on("hyprland.start", function()
        os.remove(ctx.userCacheDir .. "/mirror_mode")
        ctx.isMirrored = false
        hl.exec_cmd("dbus-update-activation-environment --systemd WAYLAND_DISPLAY XDG_CURRENT_DESKTOP XCURSOR_THEME HYPRCURSOR_THEME XCURSOR_SIZE HYPRCURSOR_SIZE LD_LIBRARY_PATH QT_PLUGIN_PATH QT_QPA_PLATFORMTHEME QSG_RHI_BACKEND QML_DISABLE_DISTANCEFIELD MESA_LOADER_DRIVER_OVERRIDE ELECTRON_OZONE_PLATFORM_HINT LIBVA_DRIVER_NAME && systemctl --user start qs-tray.service && env -u QT_QUICK_BACKEND QSG_RHI_BACKEND=opengl QML_DISABLE_DISTANCEFIELD=1 quickshell -d")

        if not ctx.firstExistingPath({ ctx.userBinDir .. "/qs-polkit" }) then
            local polkitAgent = ctx.firstExistingPath({
                "/usr/lib/x86_64-linux-gnu/libexec/polkit-kde-authentication-agent-1",
                "/usr/lib/x86_64-linux-gnu/libexec/polkit-kde-agent-1",
                "/usr/lib/polkit-kde-authentication-agent-1",
                "/usr/libexec/kf6/polkit-kde-authentication-agent-1",
                "/usr/lib/polkit-gnome/polkit-gnome-authentication-agent-1",
            })
            if polkitAgent then
                hl.exec_cmd(polkitAgent)
            end
        end

        hl.exec_cmd("hyprctl setcursor " .. ctx.cursorTheme .. " 24")
        hl.exec_cmd("gsettings set org.gnome.desktop.wm.preferences button-layout ':' 2>/dev/null || true")
        hl.exec_cmd("qs-tray start-hidden")
        hl.exec_cmd(ctx.userBinDir .. "/qs-display apply-layout")
        hl.exec_cmd(ctx.userBinDir .. "/qs-brightness daemon")
        hl.exec_cmd(ctx.userBinDir .. "/qs-calendar daemon")

        dismissHyprlandNotifications()
        hl.timer(dismissHyprlandNotifications, { timeout = 500, type = "oneshot" })
    end)

    hl.on("config.reloaded", function()
        dismissHyprlandNotifications()
    end)
end

return M
