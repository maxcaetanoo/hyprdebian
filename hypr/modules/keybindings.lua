-- =============================================================================
-- modules/keybindings.lua — Atalhos globais, gestos de tecla, janelas e mídia
-- =============================================================================

local M = {}

local function isCtrlKey(kc)
    return kc == 37 or kc == 105
end

function M.setup(ctx)
    local mainMod = ctx.mainMod
    local hyprMod = ctx.hyprMod

    -- Controle do Hyprland + Quickshell (Regra 10.3 do GEMINI.md)
    hl.bind(mainMod .. " + R",        hl.dsp.exec_cmd(ctx.userBinDir .. "/qs-session reload"))
    hl.bind(mainMod .. " + CTRL + R", hl.dsp.exec_cmd(ctx.userBinDir .. "/qs-session kill-quickshell"))

    -- Atalhos Globais do Quickshell
    hl.bind("ALT + F4",                hl.dsp.event("qs:power_menu_toggle"))
    hl.bind(mainMod .. " + BackSpace", hl.dsp.event("qs:power_menu_toggle"))
    hl.bind(mainMod .. " + A",         hl.dsp.event("qs:search_menu_toggle"))
    hl.bind(mainMod .. " + N",         hl.dsp.event("qs:notification_menu_toggle"))
    hl.bind(mainMod .. " + V",         hl.dsp.event("qs:clipboard_menu_toggle"))
    hl.bind(mainMod .. " + C",         hl.dsp.event("qs:control_center_toggle"))
    hl.bind(mainMod .. " + W",         hl.dsp.event("qs:wallpaper_menu_toggle"))
    hl.bind(mainMod .. " + T",         hl.dsp.event("qs:timer_menu_toggle"))
    hl.bind(hyprMod .. " + C",         hl.dsp.event("qs:calendar_menu_toggle"))
    hl.bind(mainMod .. " + D",         hl.dsp.event("qs:widget_overlay_toggle"))
    hl.bind("ALT + SPACE",             hl.dsp.event("qs:widget_overlay_reveal_pinned"))

    -- Menu de Jogos e Modo Jogo (Super + G)
    local superGHeld = false
    local superGHoldTriggered = false
    local superGHoldGen = 0

    local function finishSuperGPress()
        if not superGHeld then
            return
        end
        superGHeld = false
        superGHoldGen = superGHoldGen + 1
        if not superGHoldTriggered then
            hl.dispatch(hl.dsp.event("qs:games_menu_toggle"))
        end
        superGHoldTriggered = false
    end

    hl.bind(mainMod .. " + G", function()
        if superGHeld then
            return
        end
        superGHeld = true
        superGHoldTriggered = false
        superGHoldGen = superGHoldGen + 1
        local currentGen = superGHoldGen

        hl.timer(function()
            if superGHeld and superGHoldGen == currentGen then
                superGHoldTriggered = true
                superGHeld = false
                hl.dispatch(hl.dsp.event("qs:game_mode_toggle"))
            end
        end, { timeout = 400, type = "oneshot" })
    end)

    hl.bind(mainMod .. " + G", finishSuperGPress, { release = true })

    -- Controlador de Mídia (Spotify + Navegadores)
    local mediaSpaceHeld = false
    local mediaSpaceHoldTriggered = false
    local mediaSpaceHoldGen = 0

    local browserMediaSpaceHeld = false
    local browserMediaSpaceHoldTriggered = false
    local browserMediaSpaceHoldGen = 0

    local function finishBrowserMediaSpacePress()
        if not browserMediaSpaceHeld then
            return
        end
        browserMediaSpaceHeld = false
        browserMediaSpaceHoldGen = browserMediaSpaceHoldGen + 1
        if not browserMediaSpaceHoldTriggered then
            hl.dispatch(hl.dsp.exec_cmd(ctx.userBinDir .. "/qs-media browser-play-pause"))
        end
        browserMediaSpaceHoldTriggered = false
    end

    local function finishMediaSpacePress()
        if browserMediaSpaceHeld then
            finishBrowserMediaSpacePress()
            return
        end
        if not mediaSpaceHeld then
            return
        end
        mediaSpaceHeld = false
        mediaSpaceHoldGen = mediaSpaceHoldGen + 1
        if not mediaSpaceHoldTriggered then
            hl.dispatch(hl.dsp.exec_cmd(ctx.userBinDir .. "/qs-media play-pause"))
        end
        mediaSpaceHoldTriggered = false
    end

    hl.bind(mainMod .. " + SPACE", function()
        if mediaSpaceHeld then
            return
        end
        mediaSpaceHeld = true
        mediaSpaceHoldTriggered = false
        mediaSpaceHoldGen = mediaSpaceHoldGen + 1
        local currentGen = mediaSpaceHoldGen

        hl.timer(function()
            if mediaSpaceHeld and mediaSpaceHoldGen == currentGen then
                mediaSpaceHoldTriggered = true
                mediaSpaceHeld = false
                hl.dispatch(hl.dsp.event("qs:media_menu_toggle"))
            end
        end, { timeout = 300, type = "oneshot" })
    end)

    hl.bind(mainMod .. " + SPACE", finishMediaSpacePress, { release = true })

    hl.bind(mainMod .. " + SHIFT + SPACE", function()
        if browserMediaSpaceHeld then
            return
        end
        browserMediaSpaceHeld = true
        browserMediaSpaceHoldTriggered = false
        browserMediaSpaceHoldGen = browserMediaSpaceHoldGen + 1
        local currentGen = browserMediaSpaceHoldGen

        hl.timer(function()
            if browserMediaSpaceHeld and browserMediaSpaceHoldGen == currentGen then
                browserMediaSpaceHoldTriggered = true
                browserMediaSpaceHeld = false
                hl.dispatch(hl.dsp.event("qs:browser_media_menu_toggle"))
            end
        end, { timeout = 400, type = "oneshot" })
    end)

    hl.bind(mainMod .. " + SHIFT + SPACE", finishBrowserMediaSpacePress, { release = true })

    -- Modo Auto-Ocultar e Peek da DynamicBar (Super + B)
    local barAutoHideHeld = false
    local barAutoHideHoldTriggered = false
    local barAutoHideHoldGen = 0

    local function finishBarAutoHidePress()
        if not barAutoHideHeld then
            return
        end
        barAutoHideHeld = false
        barAutoHideHoldGen = barAutoHideHoldGen + 1
        if not barAutoHideHoldTriggered then
            hl.dispatch(hl.dsp.event("qs:bar_peek"))
        end
        barAutoHideHoldTriggered = false
    end

    hl.bind(mainMod .. " + B", function()
        if barAutoHideHeld then
            return
        end
        barAutoHideHeld = true
        barAutoHideHoldTriggered = false
        barAutoHideHoldGen = barAutoHideHoldGen + 1
        local currentGen = barAutoHideHoldGen

        hl.timer(function()
            if barAutoHideHeld and barAutoHideHoldGen == currentGen then
                barAutoHideHoldTriggered = true
                barAutoHideHeld = false
                hl.dispatch(hl.dsp.event("qs:bar_autohide_toggle"))
            end
        end, { timeout = 400, type = "oneshot" })
    end)

    hl.bind(mainMod .. " + B", finishBarAutoHidePress, { release = true })

    -- Duplo Ctrl isolado para revelar widgets pinados
    local heldNonCtrlKeys = {}
    local activeCtrlKey = nil
    local ctrlPressTime = 0
    local cancelledByOtherKey = false
    local lastCtrlReleaseTime = 0

    -- Navegação de Espaços de Trabalho e Visão Geral (Super + Tab / Super + Shift + Tab)
    local superTabHeld = false
    local superTabHoldTriggered = false
    local superTabHoldGen = 0
    local superTabHoldDir = 1

    local function finishSuperTabPress()
        if not superTabHeld then
            return
        end
        superTabHeld = false
        superTabHoldGen = superTabHoldGen + 1
        if not superTabHoldTriggered and _G.focusNextPopulatedWorkspace then
            _G.focusNextPopulatedWorkspace(superTabHoldDir)
        end
        superTabHoldTriggered = false
    end

    local function handleSuperTabPress(dir)
        if superTabHeld then
            return
        end
        superTabHeld = true
        superTabHoldTriggered = false
        superTabHoldDir = dir or 1
        superTabHoldGen = superTabHoldGen + 1
        local currentGen = superTabHoldGen

        hl.timer(function()
            if superTabHeld and superTabHoldGen == currentGen then
                superTabHoldTriggered = true
                superTabHeld = false
                hl.dispatch(hl.dsp.event("qs:overview_workspaces_toggle"))
            end
        end, { timeout = 400, type = "oneshot" })
    end

    -- Seletor Horizontal de Janelas Global (ALT + Tab / ALT + SHIFT + Tab)
    local altTabMenuOpen = false
    local altTabHoldPending = false
    local altTabHoldTriggered = false
    local altTabHoldGen = 0
    local altTabHoldDir = 1

    local function setAltTabMenuOpen(state)
        altTabMenuOpen = (state == true)
    end
    _G.setAltTabMenuOpen = setAltTabMenuOpen

    local function finishAltTabPress()
        if not altTabHoldPending then
            return
        end
        altTabHoldPending = false
        altTabHoldGen = altTabHoldGen + 1
        if not altTabHoldTriggered then
            if altTabHoldDir < 0 then
                hl.dispatch(hl.dsp.window.cycle_next({ next = false }))
            else
                hl.dispatch(hl.dsp.window.cycle_next())
            end
        end
        altTabHoldTriggered = false
    end

    local function handleAltTabPress(dir)
        if altTabMenuOpen then
            hl.dispatch(hl.dsp.event("qs:window_switcher_step:" .. tostring(dir)))
            return
        end
        if altTabHoldPending then
            return
        end
        altTabHoldPending = true
        altTabHoldTriggered = false
        altTabHoldDir = dir
        altTabHoldGen = altTabHoldGen + 1
        local currentGen = altTabHoldGen

        hl.timer(function()
            if altTabHoldPending and altTabHoldGen == currentGen then
                altTabHoldTriggered = true
                altTabHoldPending = false
                altTabMenuOpen = true
                hl.dispatch(hl.dsp.event("qs:window_switcher_step:" .. tostring(dir)))
            end
        end, { timeout = 300, type = "oneshot" })
    end

    hl.on("input.keyboard.key", function(keycode, timestamp, state)
        if hl.get_current_submap() == "tutorial" then
            return
        end

        if mediaSpaceHeld and state == 0 and (keycode == 65 or keycode == 133 or keycode == 134) then
            finishMediaSpacePress()
        end

        if browserMediaSpaceHeld and state == 0 and (keycode == 65 or keycode == 50 or keycode == 62 or keycode == 133 or keycode == 134) then
            finishBrowserMediaSpacePress()
        end

        if superGHeld and state == 0 and (keycode == 42 or keycode == 133 or keycode == 134) then
            finishSuperGPress()
        end

        if barAutoHideHeld and state == 0 and (keycode == 56 or keycode == 133 or keycode == 134) then
            finishBarAutoHidePress()
        end

        if superTabHeld and state == 0 and (keycode == 23 or keycode == 133 or keycode == 134) then
            finishSuperTabPress()
        end

        if altTabHoldPending and state == 0 and (keycode == 23 or keycode == 64 or keycode == 108) then
            finishAltTabPress()
        end

        if altTabMenuOpen and state == 1 and (keycode == 9 or keycode == 36 or keycode == 104) then
            altTabMenuOpen = false
        end

        if state == 1 and keycode == 9 then
            hl.dispatch(hl.dsp.event("qs:widget_overlay_escape"))
        end

        local now = (type(timestamp) == "number" and timestamp > 0) and timestamp or (os.time() * 1000)

        if not isCtrlKey(keycode) then
            if state == 1 then
                heldNonCtrlKeys[keycode] = true
                cancelledByOtherKey = true
                lastCtrlReleaseTime = 0
            elseif state == 0 then
                heldNonCtrlKeys[keycode] = nil
            elseif state == 2 then
                heldNonCtrlKeys[keycode] = true
                cancelledByOtherKey = true
                lastCtrlReleaseTime = 0
            end
            return
        end

        if state == 1 then
            if activeCtrlKey == nil then
                activeCtrlKey = keycode
                ctrlPressTime = now
                if next(heldNonCtrlKeys) ~= nil then
                    cancelledByOtherKey = true
                    lastCtrlReleaseTime = 0
                else
                    cancelledByOtherKey = false
                end
            else
                cancelledByOtherKey = true
                lastCtrlReleaseTime = 0
            end
        elseif state == 0 then
            if keycode == activeCtrlKey then
                activeCtrlKey = nil
                local holdDuration = now - ctrlPressTime
                local hasOtherKeys = (next(heldNonCtrlKeys) ~= nil)

                if not cancelledByOtherKey and not hasOtherKeys and holdDuration <= 380 then
                    local diff = now - lastCtrlReleaseTime
                    if diff > 40 and diff <= 550 then
                        lastCtrlReleaseTime = 0
                        hl.dispatch(hl.dsp.event("qs:quick_access_toggle"))
                    else
                        lastCtrlReleaseTime = now
                    end
                else
                    lastCtrlReleaseTime = 0
                end
                cancelledByOtherKey = false
            end
        end
    end)

    hl.bind(mainMod .. " + Tab", function()
        handleSuperTabPress(1)
    end)
    hl.bind(mainMod .. " + Tab", finishSuperTabPress, { release = true })

    hl.bind(mainMod .. " + SHIFT + Tab", function()
        handleSuperTabPress(-1)
    end)
    hl.bind(mainMod .. " + SHIFT + Tab", finishSuperTabPress, { release = true })

    hl.bind("Print",               hl.dsp.event("qs:capture_open"))
    hl.bind(mainMod .. " + Print", hl.dsp.event("qs:capture_open"))
    hl.bind(mainMod .. " + L",     hl.dsp.event("qs:lock_screen"))

    local function bindHardwareAndMediaControls()
        local baseOpts = { locked = true }
        local repeatOpts = { locked = true, repeating = true }

        hl.bind("XF86AudioRaiseVolume",        hl.dsp.exec_cmd(ctx.userBinDir .. "/qs-control volume-up; quickshell ipc call osd volumeSync"), repeatOpts)
        hl.bind("XF86AudioLowerVolume",        hl.dsp.exec_cmd(ctx.userBinDir .. "/qs-control volume-down; quickshell ipc call osd volumeSync"), repeatOpts)
        hl.bind("CTRL + XF86AudioRaiseVolume", hl.dsp.exec_cmd(ctx.userBinDir .. "/qs-control mic-up; quickshell ipc call osd micVolumeSync"), repeatOpts)
        hl.bind("CTRL + XF86AudioLowerVolume", hl.dsp.exec_cmd(ctx.userBinDir .. "/qs-control mic-down; quickshell ipc call osd micVolumeSync"), repeatOpts)
        hl.bind("XF86AudioMute",               hl.dsp.exec_cmd(ctx.userBinDir .. "/qs-control toggle-mute; quickshell ipc call osd volumeSync"), repeatOpts)
        hl.bind("XF86AudioMicMute",            hl.dsp.exec_cmd(ctx.userBinDir .. "/qs-control toggle-mic-mute; quickshell ipc call osd micSync"), repeatOpts)
        hl.bind("XF86MonBrightnessUp",  hl.dsp.exec_cmd(ctx.userBinDir .. "/qs-control brightness-up; quickshell ipc call osd brightnessSync"), repeatOpts)
        hl.bind("XF86MonBrightnessDown",hl.dsp.exec_cmd(ctx.userBinDir .. "/qs-control brightness-down; quickshell ipc call osd brightnessSync"), repeatOpts)

        hl.bind("XF86AudioNext",  hl.dsp.exec_cmd("qs-tray next; quickshell ipc call osd mediaAction next"),       baseOpts)
        hl.bind("XF86AudioPause", hl.dsp.exec_cmd("qs-tray play-pause; quickshell ipc call osd mediaAction toggle"), baseOpts)
        hl.bind("XF86AudioPlay",  hl.dsp.exec_cmd("qs-tray play-pause; quickshell ipc call osd mediaAction toggle"), baseOpts)
        hl.bind("XF86AudioPrev",  hl.dsp.exec_cmd("qs-tray prev; quickshell ipc call osd mediaAction prev"),       baseOpts)
    end

    hl.define_submap("lock", function()
        bindHardwareAndMediaControls()
        hl.bind("mouse:275", hl.dsp.exec_cmd(ctx.userBinDir .. "/qs-media prev; quickshell ipc call osd mediaAction prev"), { mouse = true })
        hl.bind("mouse:276", hl.dsp.exec_cmd(ctx.userBinDir .. "/qs-media next; quickshell ipc call osd mediaAction next"), { mouse = true })
        hl.bind("catchall", function() end, { non_consuming = true })
    end)

    -- Submap de passthrough total para o tutorial interativo: desativa binds do Hyprland enquanto
    -- a aba [QS-CAPTURE] estiver em foco com o cursor dentro da janela.
    hl.define_submap("tutorial", function()
        hl.bind(mainMod .. " + SHIFT + Escape", function()
            hl.dispatch(hl.dsp.submap("reset"))
        end)
        hl.bind("catchall", function() end, { non_consuming = true })
    end)

    local tutorialWatchGen = 0

    local function readVec2(v)
        if type(v) ~= "table" then
            return nil, nil
        end
        local x = v.x or v[1]
        local y = v.y or v[2]
        if type(x) ~= "number" or type(y) ~= "number" then
            return nil, nil
        end
        return x, y
    end

    local function isTutorialCaptureActiveWindow()
        local okW, win = pcall(hl.get_active_window)
        if not okW or not win then
            return false
        end
        local title = win.title or ""
        if not title:find("[QS-CAPTURE]", 1, true) then
            return false
        end
        local okC, cur = pcall(hl.get_cursor_pos)
        local wx, wy = readVec2(win.at)
        local ww, wh = readVec2(win.size)
        if okC and cur and wx and wy and ww and wh and ww > 0 and wh > 0 then
            local cx, cy = readVec2(cur)
            if cx and cy then
                if cx < wx or cx > (wx + ww) or cy < wy or cy > (wy + wh) then
                    return false
                end
            end
        end
        return true
    end

    local function scheduleTutorialWatchdog()
        tutorialWatchGen = tutorialWatchGen + 1
        local gen = tutorialWatchGen
        hl.timer(function()
            if tutorialWatchGen ~= gen then
                return
            end
            if hl.get_current_submap() ~= "tutorial" then
                return
            end
            if not isTutorialCaptureActiveWindow() then
                hl.dispatch(hl.dsp.submap("reset"))
                return
            end
            scheduleTutorialWatchdog()
        end, { timeout = 250, type = "oneshot" })
    end

    local function syncTutorialSubmap()
        local okS, curSubmap = pcall(hl.get_current_submap)
        if not okS then
            return
        end
        if curSubmap == "lock" then
            return
        end
        if isTutorialCaptureActiveWindow() then
            if curSubmap ~= "tutorial" then
                hl.dispatch(hl.dsp.submap("tutorial"))
            end
            scheduleTutorialWatchdog()
        elseif curSubmap == "tutorial" then
            tutorialWatchGen = tutorialWatchGen + 1
            hl.dispatch(hl.dsp.submap("reset"))
        end
    end

    hl.on("window.title", syncTutorialSubmap)
    hl.on("window.active", syncTutorialSubmap)
    hl.on("window.close", syncTutorialSubmap)
    hl.on("window.destroy", syncTutorialSubmap)
    hl.on("layer.opened", syncTutorialSubmap)

    local closeWindowBind = hl.bind(mainMod .. " + Q", function()
        local win = ctx.getActiveWindowInCurrentWorkspace
            and ctx.getActiveWindowInCurrentWorkspace()
            or hl.get_active_window()
        if not win or not win.address then
            return
        end
        if win.class == "Spotify" or win.initial_class == "Spotify" then
            hl.dispatch(hl.dsp.exec_cmd("qs-tray hide"))
            return
        end
        hl.dispatch(hl.dsp.window.close({ window = "address:" .. tostring(win.address) }))
    end)
    local _ = closeWindowBind

    hl.bind("ALT + Tab", function()
        handleAltTabPress(1)
    end)
    hl.bind("ALT + Tab", finishAltTabPress, { release = true })

    hl.bind("ALT + SHIFT + Tab", function()
        handleAltTabPress(-1)
    end)
    hl.bind("ALT + SHIFT + Tab", finishAltTabPress, { release = true })

    -- Programas do Usuário
    hl.bind(mainMod .. " + Return", hl.dsp.exec_cmd(ctx.terminal))
    hl.bind(mainMod .. " + E",      hl.dsp.exec_cmd(ctx.fileManager))

    -- Workspaces (Super + [0-9] / Super + Shift + [0-9])
    for i = 1, 10 do
        local key = i % 10
        local wsId = i
        hl.bind(mainMod .. " + " .. key, function()
            ctx.focusWorkspaceGuarded(wsId)
        end)
        hl.bind(mainMod .. " + SHIFT + " .. key, function()
            ctx.moveWindowToWorkspaceGuarded(wsId)
        end)
    end

    -- Special workspace (scratchpad)
    hl.bind(mainMod .. " + S",         ctx.toggleOrFocusSpecialMagic)
    hl.bind(mainMod .. " + SHIFT + S", hl.dsp.window.move({ workspace = "special:magic" }))

    -- Controles de Janelas, Layout e Display (SUPER + CTRL)
    hl.bind(hyprMod .. " + V",         hl.dsp.window.float({ action = "toggle" }))
    hl.bind(hyprMod .. " + SHIFT + M", ctx.toggleMirror)
    hl.bind("XF86Display",             ctx.toggleMirror, { locked = true })
    hl.bind(hyprMod .. " + P",         hl.dsp.window.pseudo())
    hl.bind(hyprMod .. " + J",         hl.dsp.layout("togglesplit"))

    hl.bind(hyprMod .. " + SHIFT + left",  hl.dsp.window.swap({ direction = "left" }))
    hl.bind(hyprMod .. " + SHIFT + right", hl.dsp.window.swap({ direction = "right" }))
    hl.bind(hyprMod .. " + SHIFT + up",    hl.dsp.window.swap({ direction = "up" }))
    hl.bind(hyprMod .. " + SHIFT + down",  hl.dsp.window.swap({ direction = "down" }))

    hl.bind(hyprMod .. " + left",  hl.dsp.focus({ direction = "left" }))
    hl.bind(hyprMod .. " + right", hl.dsp.focus({ direction = "right" }))
    hl.bind(hyprMod .. " + up",    hl.dsp.focus({ direction = "up" }))
    hl.bind(hyprMod .. " + down",  hl.dsp.focus({ direction = "down" }))

    hl.bind(hyprMod .. " + mouse_down", function()
        ctx.cycleMonitorWorkspace(1)
    end)
    hl.bind(hyprMod .. " + mouse_up", function()
        ctx.cycleMonitorWorkspace(-1)
    end)

    -- Mover/redimensionar janelas com Super + Botões do Mouse
    hl.bind(mainMod .. " + mouse:272", hl.dsp.window.drag(),   { mouse = true })
    hl.bind(mainMod .. " + mouse:273", hl.dsp.window.resize(), { mouse = true })

    -- Áudio, Brilho, Alternância de Tema (XF86Tools/Fn+F11) e Mídia
    bindHardwareAndMediaControls()

    hl.bind("XF86Tools",            hl.dsp.exec_cmd(ctx.userBinDir .. "/qs-theme toggle"), { locked = true })
    hl.bind("code:452",             hl.dsp.exec_cmd(ctx.userBinDir .. "/qs-theme toggle"), { locked = true })
    hl.bind("F24",                  hl.dsp.exec_cmd(ctx.userBinDir .. "/qs-theme toggle"), { locked = true })

    hl.bind("CTRL + XF86Tools",     hl.dsp.event("qs:bar_translucent_toggle"), { locked = true })
    hl.bind("CTRL + code:452",      hl.dsp.event("qs:bar_translucent_toggle"), { locked = true })
    hl.bind("CTRL + F24",           hl.dsp.event("qs:bar_translucent_toggle"), { locked = true })
end

return M
