-- =============================================================================
-- modules/autostart.lua — Inicialização exclusiva do Quickshell e autostart
-- diferido até Quickshell + OverviewWorkspacesScreen.qml carregarem por completo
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

local function isQuickshellOpen()
    local handle = io.popen("pgrep -x quickshell >/dev/null 2>&1 && echo 1 || echo 0")
    if not handle then
        return false
    end
    local out = (handle:read("*l") or ""):gsub("%s+", "")
    handle:close()
    return out == "1"
end

local function setPendingFlag(pendingFile, enabled)
    if enabled then
        local f = io.open(pendingFile, "w")
        if f then
            f:write("1\n")
            f:close()
        end
    else
        os.remove(pendingFile)
    end
end

local function isPendingFlagSet(pendingFile)
    local f = io.open(pendingFile, "r")
    if not f then
        return false
    end
    local val = (f:read("*l") or ""):gsub("%s+", "")
    f:close()
    return val == "1"
end

local function runDeferredAutostart(ctx)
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
    hl.exec_cmd("systemctl --user start qs-tray.service && qs-tray start-hidden")
    hl.exec_cmd(ctx.userBinDir .. "/qs-display apply-layout")
    hl.exec_cmd(ctx.userBinDir .. "/qs-brightness daemon")
    hl.exec_cmd(ctx.userBinDir .. "/qs-battery daemon")
    hl.exec_cmd(ctx.userBinDir .. "/qs-calendar daemon")

    -- Aplicativos pessoais em segundo plano (portáveis: só executam se presentes)
    hl.exec_cmd([[sh -c 'command -v openrgb >/dev/null 2>&1 && (pgrep -x openrgb >/dev/null 2>&1 || openrgb --startminimized -p No-light >/dev/null 2>&1 &)']])
    hl.exec_cmd([[sh -c '[ -f "$HOME/.config/plex-docker/docker-compose.yml" ] && command -v docker >/dev/null 2>&1 && docker compose -f "$HOME/.config/plex-docker/docker-compose.yml" up -d >/dev/null 2>&1 &']])
    hl.exec_cmd([[sh -c 'command -v input-remapper-control >/dev/null 2>&1 && input-remapper-control --command autoload >/dev/null 2>&1 &']])

    dismissHyprlandNotifications()
    hl.timer(dismissHyprlandNotifications, { timeout = 500, type = "oneshot" })
end

local function launchQuickshell()
    hl.exec_cmd("PATH=\"$HOME/.local/bin:$PATH\" dbus-update-activation-environment --systemd PATH WAYLAND_DISPLAY XDG_CURRENT_DESKTOP XCURSOR_THEME HYPRCURSOR_THEME XCURSOR_SIZE HYPRCURSOR_SIZE LD_LIBRARY_PATH QT_PLUGIN_PATH QT_QPA_PLATFORMTHEME QSG_RHI_BACKEND QML_DISABLE_DISTANCEFIELD MESA_LOADER_DRIVER_OVERRIDE ELECTRON_OZONE_PLATFORM_HINT LIBVA_DRIVER_NAME __GLX_VENDOR_LIBRARY_NAME GBM_BACKEND NVD_BACKEND __EGL_VENDOR_LIBRARY_FILENAMES >/dev/null 2>&1 || true; env -u QT_QUICK_BACKEND PATH=\"$HOME/.local/bin:$PATH\" QSG_RHI_BACKEND=opengl QML_DISABLE_DISTANCEFIELD=1 quickshell -d")
end

function M.setup(ctx)
    local pendingFile = ctx.userCacheDir .. "/autostart_pending"
    local bootWatchdogChecks = 0

    local function ensureQuickshellRunningDuringBoot()
        if _G.__qsHyprAutostartDone or not isPendingFlagSet(pendingFile) then
            return
        end
        bootWatchdogChecks = bootWatchdogChecks + 1
        if bootWatchdogChecks > 20 then
            return
        end
        if not isQuickshellOpen() then
            launchQuickshell()
        end
        hl.timer(ensureQuickshellRunningDuringBoot, { timeout = 1500, type = "oneshot" })
    end

    _G.onQuickshellOverviewReady = function()
        if _G.__qsHyprAutostartDone or not isPendingFlagSet(pendingFile) then
            return
        end
        if not isQuickshellOpen() then
            return
        end
        setPendingFlag(pendingFile, false)
        _G.__qsHyprAutostartDone = true
        runDeferredAutostart(ctx)
    end

    -- Única exceção iniciada diretamente no boot do Hyprland: o próprio Quickshell.
    -- Todo o restante do autostart aguarda Quickshell aberto + OverviewWorkspacesScreen.qml pronto,
    -- com watchdog garantindo que o sistema não prossiga sem o Quickshell em execução.
    hl.on("hyprland.start", function()
        os.remove(ctx.userCacheDir .. "/mirror_mode")
        ctx.isMirrored = false
        _G.__qsHyprAutostartDone = false
        bootWatchdogChecks = 0
        setPendingFlag(pendingFile, true)

        launchQuickshell()
        hl.timer(ensureQuickshellRunningDuringBoot, { timeout = 1500, type = "oneshot" })
    end)

    hl.on("config.reloaded", function()
        dismissHyprlandNotifications()
    end)
end

return M
