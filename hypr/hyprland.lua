------------------
---- MONITORS ----
------------------

local userHome = os.getenv("HOME") or ""
local userBinDir = userHome .. "/.local/bin"
local userCacheDir = userHome .. "/.cache/quickshell"

local function firstExistingPath(candidates)
    for _, p in ipairs(candidates) do
        local f = io.open(p, "r")
        if f then
            f:close()
            return p
        end
    end
    return nil
end

-- Aplica as regras de monitores salvas em cache de forma síncrona no reload/boot
-- Usa identificação física por EDID (desc:<description>) para que qualquer tela nova
-- (TV 4K, projetor, outro monitor HDMI/DP) use automaticamente o fallback universal
-- sem herdar modo/taxa incompatível de outro monitor conectado anteriormente na mesma porta.
local function applyCachedMonitorsSync()
    hl.monitor({
        output   = "",
        mode     = "preferred",
        position = "auto",
        scale    = "auto",
    })

    local mirrorFlag = false
    do
        local mf = io.open(userCacheDir .. "/mirror_mode", "r")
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

    local f = io.open(userHome .. "/.cache/quickshell/monitors_cache.json", "r")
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

applyCachedMonitorsSync()


---------------------
---- MY PROGRAMS ----
---------------------

-- Set programs that you use
local terminal    = "kitty"
local fileManager = "dolphin"


-------------------------------
---- ENVIRONMENT VARIABLES ----
-------------------------------

-- See https://wiki.hypr.land/Configuring/Advanced-and-Cool/Environment-variables/

local function resolveActiveCursorTheme()
    local mode = "dark"
    local modeFile = io.open(userHome .. "/.cache/quickshell/mode", "r")
        or io.open(userHome .. "/.cache/wal/current_mode", "r")
    if modeFile then
        mode = (modeFile:read("*l") or "dark"):gsub("%s+", "")
        modeFile:close()
    end

    local family = "bibata-modern"
    local famFile = io.open(userHome .. "/.cache/quickshell/cursor_family", "r")
    if famFile then
        family = (famFile:read("*l") or "bibata-modern"):gsub("%s+", "")
        famFile:close()
    end

    if family == "macos" then
        return (mode == "light") and "macOS" or "macOS-White"
    elseif family == "bibata-original" then
        return (mode == "light") and "Bibata-Original-Classic" or "Bibata-Original-Ice"
    end
    return (mode == "light") and "Bibata-Modern-Classic" or "Bibata-Modern-Ice"
end

local cursorTheme = resolveActiveCursorTheme()

hl.env("XCURSOR_THEME", cursorTheme)
hl.env("HYPRCURSOR_THEME", cursorTheme)
hl.env("XCURSOR_SIZE", "24")
hl.env("HYPRCURSOR_SIZE", "24")
hl.env("XDG_DATA_DIRS", userHome .. "/.local/share:/usr/local/share:/usr/share")
hl.env("LD_LIBRARY_PATH", userHome .. "/.local/lib")
hl.env("QT_PLUGIN_PATH", userHome .. "/.local/lib/qt6/plugins:/usr/lib/x86_64-linux-gnu/qt6/plugins:/usr/lib/qt6/plugins:/usr/lib64/qt6/plugins")
hl.env("QT_QPA_PLATFORM", "wayland;xcb")
hl.env("QT_WAYLAND_DISABLE_WINDOWDECORATION", "1")
hl.env("QT_QPA_PLATFORMTHEME", "kde")
local function hasIntelGpu()
    for idx = 0, 3 do
        local f = io.open("/sys/class/drm/card" .. idx .. "/device/vendor", "r")
        if f then
            local vendor = (f:read("*l") or ""):lower()
            f:close()
            if vendor:find("0x8086", 1, true) then
                return true
            end
        end
    end
    return false
end

hl.env("QSG_RHI_BACKEND", "opengl")
hl.env("QML_DISABLE_DISTANCEFIELD", "1")
hl.env("ELECTRON_OZONE_PLATFORM_HINT", "auto")
if hasIntelGpu() then
    hl.env("MESA_LOADER_DRIVER_OVERRIDE", "iris")
    if firstExistingPath({
        "/usr/lib/x86_64-linux-gnu/dri/iHD_drv_video.so",
        "/usr/lib/dri/iHD_drv_video.so",
        "/usr/lib64/dri/iHD_drv_video.so",
    }) then
        hl.env("LIBVA_DRIVER_NAME", "iHD")
    end
end


-------------------
---- AUTOSTART ----
-------------------

-- See https://wiki.hypr.land/Configuring/Basics/Autostart/

-- Autostart necessary processes (like notifications daemons, status bars, etc.)
-- Or execute your favorite apps at launch like this:
--
-- Autostart do Quickshell (Regra 8 do GEMINI.md)
hl.on("hyprland.start", function () 
    os.remove(userCacheDir .. "/mirror_mode")
    isMirrored = false
    hl.exec_cmd("dbus-update-activation-environment --systemd WAYLAND_DISPLAY XDG_CURRENT_DESKTOP XCURSOR_THEME HYPRCURSOR_THEME XCURSOR_SIZE HYPRCURSOR_SIZE LD_LIBRARY_PATH QT_PLUGIN_PATH QT_QPA_PLATFORMTHEME QSG_RHI_BACKEND QML_DISABLE_DISTANCEFIELD MESA_LOADER_DRIVER_OVERRIDE ELECTRON_OZONE_PLATFORM_HINT LIBVA_DRIVER_NAME && systemctl --user start qs-tray.service && env -u QT_QUICK_BACKEND QSG_RHI_BACKEND=opengl QML_DISABLE_DISTANCEFIELD=1 quickshell -d")
    -- hl.exec_cmd("gnome-keyring-daemon --start --components=secrets,pkcs11,ssh")
    -- O Quickshell provê o agente Polkit nativo (qs-polkit); usa agente KDE/GNOME apenas como fallback
    if not firstExistingPath({ userBinDir .. "/qs-polkit" }) then
        local polkitAgent = firstExistingPath({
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
    hl.exec_cmd("hyprctl setcursor " .. cursorTheme .. " 24")
    hl.exec_cmd("gsettings set org.gnome.desktop.wm.preferences button-layout ':' 2>/dev/null || true")
    hl.exec_cmd("qs-tray start-hidden")
    hl.exec_cmd(userBinDir .. "/qs-display apply-layout")
    hl.exec_cmd(userBinDir .. "/qs-brightness daemon")
    hl.exec_cmd(userBinDir .. "/qs-calendar daemon")

    -- Limpa qualquer notificação/banner residual gerado pelo próprio Hyprland no overlay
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

    dismissHyprlandNotifications()
    hl.timer(dismissHyprlandNotifications, { timeout = 500, type = "oneshot" })
end)

-- Garante que recargas de configuração também não deixem mensagens/notificações do Hyprland na tela
hl.on("config.reloaded", function()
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
end)


-----------------------
----- PERMISSIONS -----
-----------------------

-- See https://wiki.hypr.land/Configuring/Advanced-and-Cool/Permissions/
-- Please note permission changes here require a Hyprland restart and are not applied on-the-fly
-- for security reasons

-- hl.config({
--   ecosystem = {
--     enforce_permissions = true,
--   },
-- })

-- hl.permission("/usr/(bin|local/bin)/grim", "screencopy", "allow")
-- hl.permission("/usr/(lib|libexec|lib64)/xdg-desktop-portal-hyprland", "screencopy", "allow")
-- hl.permission("/usr/(bin|local/bin)/hyprpm", "plugin", "allow")


-----------------------
---- LOOK AND FEEL ----
-----------------------

-- Carregamento de Cores Dinâmicas do Pywal
local home = os.getenv("HOME")
local walColorsFile = home .. "/.cache/wal/colors-hyprland.lua"
local walColors = {
    active_border   = "rgba(89b4faee)",
    inactive_border = "rgba(595959aa)",
    shadow_color    = "rgba(00000066)",
}

local accentKey = "color4"
local accentFile = home .. "/.cache/quickshell/accent"
local af = io.open(accentFile, "r")
if af then
    local savedAccent = af:read("*line")
    af:close()
    if savedAccent then
        savedAccent = savedAccent:gsub("%s+", "")
        if savedAccent ~= "" then
            accentKey = savedAccent
        end
    end
end

local ok, loaded = pcall(dofile, walColorsFile)
if ok and type(loaded) == "table" then
    walColors = loaded
    -- Garante que a borda ativa utilize exclusivamente a cor de destaque selecionada no ThemeScreen (sólida)
    local selectedBorder = walColors[accentKey] or walColors.color4
    if selectedBorder then
        walColors.active_border = selectedBorder
    end
end

local function makeOpaqueColor(colorStr, fallback)
    if type(colorStr) ~= "string" then
        return fallback
    end
    local hex6 = colorStr:match("^rgba%((%x%x%x%x%x%x)%x%x%)$")
    if hex6 then
        return "rgb(" .. hex6 .. ")"
    end
    return colorStr
end

local function withAlphaHex(colorStr, alphaHex, fallback)
    if type(colorStr) ~= "string" then
        return fallback
    end
    local hex6 = colorStr:match("^rgba%((%x%x%x%x%x%x)%x%x%)$")
        or colorStr:match("^rgb%((%x%x%x%x%x%x)%)$")
    if hex6 then
        return "rgba(" .. hex6 .. alphaHex .. ")"
    end
    return fallback
end

local function isLightThemeActive()
    local modeFile = io.open(userHome .. "/.cache/quickshell/mode", "r")
        or io.open(userHome .. "/.cache/wal/current_mode", "r")
    if not modeFile then
        return false
    end
    local mode = (modeFile:read("*l") or "dark"):gsub("%s+", "")
    modeFile:close()
    return mode == "light"
end

local function isPowerSaverActive()
    local f = io.open(userHome .. "/.cache/quickshell/power_profile", "r")
    if not f then
        return false
    end
    local val = (f:read("*l") or "1"):gsub("%s+", "")
    f:close()
    return val == "0"
end

local function isTranslucentModeActive(powerSaver)
    -- No perfil Economia de Energia (0), o modo Translucent é bloqueado para poupar GPU/bateria (zero blur)
    if powerSaver then
        return false
    end
    local f = io.open(userHome .. "/.cache/quickshell/bar_translucent", "r")
    if not f then
        return true
    end
    local val = (f:read("*l") or "1"):gsub("%s+", ""):lower()
    f:close()
    return (val == "1" or val == "true")
end

-- Padrão Liquid Glass / Sólido sincronizado 1:1 com o modo Translucent e o Perfil de Energia do Quickshell
local isLightMode       = isLightThemeActive()
local isPowerSaver      = isPowerSaverActive()
local isTranslucentMode = isTranslucentModeActive(isPowerSaver)
local windowBarBgSolid  = makeOpaqueColor(walColors.background, "rgb(1e1e2e)")
local windowBarBgGlass  = isLightMode
    and withAlphaHex(walColors.background, "42", "rgba(f5f6f842)")
    or withAlphaHex(walColors.background, "57", "rgba(1e1e2e57)")
local windowBarBg = isTranslucentMode and windowBarBgGlass or windowBarBgSolid
local windowGlassBorderActive = isTranslucentMode
    and (isLightMode and "rgba(ffffff85)" or withAlphaHex(walColors.foreground, "2e", "rgba(cdd6f42e)"))
    or windowBarBgSolid
local windowGlassBorderInactive = isTranslucentMode
    and (isLightMode and "rgba(ffffff52)" or withAlphaHex(walColors.foreground, "1a", "rgba(cdd6f41a)"))
    or windowBarBgSolid
local windowGlassRimActive = isTranslucentMode
    and (isLightMode and "rgba(ffffff85)" or withAlphaHex(walColors.foreground, "2e", "rgba(cdd6f42e)"))
    or "rgba(00000000)"
local windowGlassRimInactive = isTranslucentMode
    and (isLightMode and "rgba(ffffff52)" or withAlphaHex(walColors.foreground, "1a", "rgba(cdd6f41a)"))
    or "rgba(00000000)"
local windowGlassSheen = isTranslucentMode
    and (isLightMode and "rgba(ffffff90)" or withAlphaHex(walColors.foreground, "24", "rgba(cdd6f424)"))
    or "rgba(00000000)"
local windowGlassSpecularTop = isTranslucentMode
    and (isLightMode and "rgba(ffffff3d)" or withAlphaHex(walColors.foreground, "12", "rgba(cdd6f412)"))
    or "rgba(00000000)"
local windowGlassSpecularBottom = isTranslucentMode
    and (isLightMode and "rgba(ffffff1f)" or withAlphaHex(walColors.active_border or walColors.color4, "0d", "rgba(89b4fa0d)"))
    or "rgba(00000000)"
local neutralShadowColor = isLightMode and "rgba(00000033)" or "rgba(00000066)"
-- Sombra de 2 camadas idêntica à DynamicBar.qml (contato offset 0,5 + difusa a 45° offset 0,12) ao redor da hyprbars
local windowShadowContact = isTranslucentMode
    and (isLightMode and "rgba(00000047)" or "rgba(00000066)")
    or "rgba(00000085)"
local windowShadowDiffuse = isTranslucentMode
    and (isLightMode and "rgba(00000033)" or "rgba(00000047)")
    or "rgba(0000005c)"

local userHyprbarsPath = userHome .. "/.local/lib/hyprland/plugins/libhyprbars.so"
local hyprbarsSrcMakefile = userHome .. "/.local/bin/src/hyprbars/Makefile"
local hyprbarsPath = firstExistingPath({
    userHyprbarsPath,
    "/usr/lib/x86_64-linux-gnu/hyprland/plugins/libhyprbars.so",
    "/usr/lib/hyprland/plugins/libhyprbars.so",
    "/usr/lib64/hyprland/plugins/libhyprbars.so",
})

if hyprbarsPath then
    pcall(hl.plugin.load, hyprbarsPath)
end

local isHyprbarsLoaded = (hl.plugin and hl.plugin.hyprbars and hl.plugin.hyprbars.add_button) ~= nil
local hasPatchedHyprbars = isHyprbarsLoaded and (hyprbarsPath == userHyprbarsPath)

-- Autorrecompilação automática em segundo plano caso o Hyprland seja atualizado via apt (mudança de ABI)
if not isHyprbarsLoaded and firstExistingPath({ hyprbarsSrcMakefile }) then
    hl.exec_cmd(
        "flock -n " .. userCacheDir .. "/hyprbars-rebuild.lock sh -c '"
        .. "hyprctl dismissnotify -1 >/dev/null 2>&1 || true; "
        .. "make -j4 -B -C \"" .. userHome .. "/.local/bin/src/hyprbars\" >/dev/null 2>&1 && "
        .. "hyprctl dismissnotify -1 >/dev/null 2>&1 && "
        .. "hyprctl plugin load \"" .. userHyprbarsPath .. "\" >/dev/null 2>&1 && "
        .. "hyprctl reload >/dev/null 2>&1'"
    )
end

-- Refer to https://wiki.hypr.land/Configuring/Basics/Variables/
hl.config({
    general = {
        gaps_in  = 5,
        gaps_out = 20,

        -- Com nosso libhyprbars.so compilado (~/.local/lib), a borda interna fica em 0 e a borda fina Liquid Glass de 1px
        -- é renderizada no perímetro externo da moldura de 5px; sem o plugin local, usa fallback de 1px nativo
        border_size = hasPatchedHyprbars and 0 or 1,

        col = {
            active_border   = windowGlassBorderActive,
            inactive_border = windowGlassBorderInactive,
        },

        -- Com o plugin hyprbars local, o redimensionamento pelas bordas acontece estritamente na área mais externa
        -- da moldura Liquid Glass (sem invadir os botões ou a barra de título); sem o plugin local, usa fallback nativo
        resize_on_border        = not hasPatchedHyprbars,
        extend_border_grab_area = 15,
        hover_icon_on_border    = not hasPatchedHyprbars,
        resize_corner           = 0,

        -- Please see https://wiki.hypr.land/Configuring/Advanced-and-Cool/Tearing/ before you turn this on
        allow_tearing = false,

        layout = "dwindle",
    },

    decoration = {
        rounding       = 10,
        rounding_power = 2,

        -- Change transparency of focused and unfocused windows
        active_opacity   = 1.0,
        inactive_opacity = 1.0,

        -- Com o plugin hyprbars local, a sombra de 2 camadas estilo DynamicBar é desenhada pelo próprio hyprbars
        -- ao redor do perímetro completo (29px topo + 5px laterais/base) com stencil protegendo o vidro translúcido
        shadow = {
            enabled      = not hasPatchedHyprbars,
            range        = 20,
            render_power = 3,
            offset       = { 0, 8 },
            color        = neutralShadowColor,
        },

        blur = {
            enabled           = not isPowerSaver,
            size              = 6,
            passes            = 3,
            new_optimizations = true,
            xray              = false,
            noise             = 0.0,
            contrast          = 1.04,
            brightness        = isLightMode and 1.04 or 0.94,
            vibrancy          = 0.18,
            vibrancy_darkness = isLightMode and 0.08 or 0.12,
        },

        -- Deformação elástica orgânica nas janelas ao mover e trocar de workspaces (Compiz/Jelly Wobble)
        -- Malha 8x8 reduz 56% dos triângulos na Intel UHD 620 preservando a fluidez elástica
        wobble = {
            enabled   = true,
            mesh      = 8,
            stiffness = 95,
            damping   = 7.0,
            mass      = 1.0,
            intensity = 0.95,
        },
    },

    animations = {
        enabled = true,
    },
})

-- =============================================================================
-- Barra de Título Nativa nas Janelas (hyprbars) sincronizada com Pywal + Tema de Ícones
-- =============================================================================
local function resolveActiveIconFamily()
    local famFile = home .. "/.cache/quickshell/icon_family"
    local f = io.open(famFile, "r")
    if f then
        local fam = f:read("*line")
        f:close()
        if fam then
            fam = fam:gsub("%s+", ""):lower()
            if fam == "whitesur" or fam == "papirus" or fam == "slot" then
                return fam
            end
        end
    end
    return "papirus"
end

if isHyprbarsLoaded then
    do
        local activeIconFam = resolveActiveIconFamily()
        local isWhiteSur = (activeIconFam == "whitesur")
        local isSlot     = (activeIconFam == "slot")

        local barBg        = windowBarBg
        local barBtnFg     = windowBarBgSolid
        local barFg        = makeOpaqueColor(walColors.foreground, "rgb(cdd6f4)")
        local barMuted     = walColors.color8     or "rgba(6c7086aa)"
        local barAccent    = walColors.active_border or walColors.color4 or "rgba(89b4faee)"
        local barDanger    = walColors.color1     or "rgba(f38ba8ee)"
        local barWarn      = walColors.color3     or "rgba(f9e2afee)"

        _G.hyprbarExpandAction = function()
            local w = hl.get_active_window()
            if not w then
                return
            end

            local selector = "address:" .. w.address
            if w.fullscreen and w.fullscreen ~= 0 then
                local fsMode = (w.fullscreen == 1) and "maximized" or "fullscreen"
                hl.dispatch(hl.dsp.window.fullscreen({ mode = fsMode, action = "toggle" }))
            end

            -- Alterna diretamente entre Tiling (expandida) e Flutuante (restaurada),
            -- mantendo janelas flutuantes interativas acima das janelas em tiling (padrão Windows)
            hl.dispatch(hl.dsp.window.float({ action = "toggle", window = selector }))
        end

        local actClose    = [[hyprctl dispatch 'hl.dsp.window.close()']]
        local actMaximize = hasPatchedHyprbars and "hyprbars:toggle-tiling" or [[hyprctl eval '_G.hyprbarExpandAction()']]
        local actMinimize = userBinDir .. "/qs-windows minimize"

        local hyprbarsCfg = {
            enabled                    = true,
            bar_height                 = 29,
            bar_color                  = barBg,
            bar_blur                   = isTranslucentMode,
            ["col.text"]               = barFg,
            bar_title_enabled          = true,
            bar_text_size              = 10,
            bar_text_weight            = "bold",
            bar_text_font              = "JetBrainsMono Nerd Font",
            bar_text_align             = "right",
            bar_buttons_alignment      = isWhiteSur and "left" or "right",
            bar_part_of_window         = true,
            bar_precedence_over_border = false,
            bar_padding                = 10,
            bar_button_padding         = isWhiteSur and 8 or 7,
            icon_on_hover              = isWhiteSur,
            buttons_on_hover           = false,
            inactive_button_color      = isWhiteSur and barMuted or "rgba(00000000)",
            on_double_click            = actMaximize,
        }
        if hasPatchedHyprbars then
            hyprbarsCfg.bar_frame_size               = 5
            hyprbarsCfg.bar_glass_rim_color          = windowGlassRimActive
            hyprbarsCfg.bar_glass_rim_inactive_color = windowGlassRimInactive
            hyprbarsCfg.bar_glass_sheen_color        = windowGlassSheen
            hyprbarsCfg.bar_glass_specular_top       = windowGlassSpecularTop
            hyprbarsCfg.bar_glass_specular_bottom    = windowGlassSpecularBottom
            hyprbarsCfg.bar_shadow_contact_color     = windowShadowContact
            hyprbarsCfg.bar_shadow_diffuse_color     = windowShadowDiffuse
            hyprbarsCfg.snap_preview_color           = barAccent
        end

        hl.config({
            plugin = {
                hyprbars = hyprbarsCfg,
            },
        })

        if isWhiteSur then
            -- Padrão WhiteSur (macOS): semáforo à esquerda (Fechar, Minimizar, Maximizar) com ícones no hover
            hl.plugin.hyprbars.add_button({
                bg_color = "rgb(ff5f56)",
                fg_color = "rgb(4d0000)",
                size     = 13,
                icon     = "󰅖",
                action   = actClose,
            })
            hl.plugin.hyprbars.add_button({
                bg_color = "rgb(ffbd2e)",
                fg_color = "rgb(664000)",
                size     = 13,
                icon     = "󰖰",
                action   = actMinimize,
            })
            hl.plugin.hyprbars.add_button({
                bg_color = "rgb(27c93f)",
                fg_color = "rgb(004d00)",
                size     = 13,
                icon     = "󰊓",
                action   = actMaximize,
            })
        elseif isSlot then
            -- Padrão Slot (KDE/Plasma): botões circulares à direita com cores da paleta Pywal (Fechar, Maximizar, Minimizar)
            hl.plugin.hyprbars.add_button({
                bg_color = barDanger,
                fg_color = barBtnFg,
                size     = 15,
                icon     = "󰅖",
                action   = actClose,
            })
            hl.plugin.hyprbars.add_button({
                bg_color = barAccent,
                fg_color = barBtnFg,
                size     = 15,
                icon     = "󰖯",
                action   = actMaximize,
            })
            hl.plugin.hyprbars.add_button({
                bg_color = barWarn,
                fg_color = barBtnFg,
                size     = 15,
                icon     = "󰖰",
                action   = actMinimize,
            })
        else
            -- Padrão Papirus (Material / Linux GTK): glifos limpos à direita (Fechar, Maximizar, Minimizar)
            hl.plugin.hyprbars.add_button({
                bg_color = barDanger,
                fg_color = barBtnFg,
                size     = 15,
                icon     = "󰅖",
                action   = actClose,
            })
            hl.plugin.hyprbars.add_button({
                bg_color = "rgba(00000000)",
                fg_color = barFg,
                size     = 16,
                icon     = "󰖯",
                action   = actMaximize,
            })
            hl.plugin.hyprbars.add_button({
                bg_color = "rgba(00000000)",
                fg_color = barFg,
                size     = 16,
                icon     = "󰖰",
                action   = actMinimize,
            })
        end
    end
end

-- -----------------------------------------------------------
-- CURVAS DE FÍSICA JELLY & AMORTECIMENTO ELÁSTICO (Quickshell Aesthetic)
-- -----------------------------------------------------------

-- 1. Curvas Bezier com Overshoot e Suavização
hl.curve("jellyBezier",   { type = "bezier", points = { {0.175, 0.885}, {0.32, 1.25} } })
hl.curve("jellySoft",     { type = "bezier", points = { {0.16, 1},      {0.3, 1.15}  } })
hl.curve("outCubic",      { type = "bezier", points = { {0.33, 1},      {0.68, 1}    } })
hl.curve("quick",         { type = "bezier", points = { {0.15, 0},      {0.1, 1}     } })
hl.curve("almostLinear",  { type = "bezier", points = { {0.5, 0.5},     {0.75, 1}    } })

-- 2. Molas Dinâmicas (Spring Physics calibradas para consistência fluida com a DynamicBar)
-- jellySpring: Mola com amortecimento subcrítico mais cadenciado e ricochete visível
hl.curve("jellySpring",     { type = "spring", mass = 1.0,  stiffness = 100.0, dampening = 9.2  })
-- jellyMove: Mola elástica com overshoot e retorno para movimentação, arrasto e retiling
hl.curve("jellyMove",       { type = "spring", mass = 1.0,  stiffness = 105.0, dampening = 9.8  })
-- workspaceJelly: Mola esteira rápida com ricochete e ressonância harmonizada com a barra
hl.curve("workspaceJelly",  { type = "spring", mass = 1.0,  stiffness = 130.0, dampening = 11.2 })

-- -----------------------------------------------------------
-- CONFIGURAÇÃO DOS EVENTOS DE ANIMAÇÃO (Ritmo suave com ricochete)
-- -----------------------------------------------------------
hl.animation({ leaf = "global",            enabled = true,  speed = 10,   bezier = "outCubic" })

-- 1. Ao Surgir, Fechar e Mover Janelas
hl.animation({ leaf = "windows",           enabled = true,  speed = 6.2,  spring = "jellyMove" })
hl.animation({ leaf = "windowsIn",         enabled = true,  speed = 6.4,  spring = "jellySpring",  style = "popin 70%" })
hl.animation({ leaf = "windowsOut",        enabled = true,  speed = 4.2,  bezier = "outCubic",    style = "popin 75%" })
hl.animation({ leaf = "windowsMove",       enabled = true,  speed = 6.0,  spring = "jellyMove" })

-- 2. Ao Alternar Foco e Transições de Janela
hl.animation({ leaf = "border",            enabled = true,  speed = 5.5,  bezier = "jellySoft" })
hl.animation({ leaf = "fade",              enabled = true,  speed = 4.0,  bezier = "outCubic" })
hl.animation({ leaf = "fadeIn",            enabled = true,  speed = 3.0,  bezier = "almostLinear" })
hl.animation({ leaf = "fadeOut",           enabled = true,  speed = 2.8,  bezier = "almostLinear" })
hl.animation({ leaf = "fadeSwitch",        enabled = true,  speed = 4.5,  bezier = "outCubic" })

-- 3. Camadas de Interface (LayerShell: Quickshell, Barras e Menus)
hl.animation({ leaf = "layers",            enabled = true,  speed = 5.0,  bezier = "jellySoft" })
hl.animation({ leaf = "layersIn",          enabled = true,  speed = 5.8,  spring = "jellySpring",  style = "popin 80%" })
hl.animation({ leaf = "layersOut",         enabled = true,  speed = 3.4,  bezier = "outCubic",    style = "popin 85%" })

-- 4. Ao Alternar Workspaces (Efeito de Esteira Rápida e Chacoalho de Gelatina no Prato)
hl.animation({ leaf = "workspaces",        enabled = true,  speed = 6.2,  spring = "workspaceJelly", style = "slide" })
hl.animation({ leaf = "workspacesIn",      enabled = true,  speed = 6.2,  spring = "workspaceJelly", style = "slide" })
hl.animation({ leaf = "workspacesOut",     enabled = true,  speed = 5.2,  bezier = "outCubic",       style = "slide" })
hl.animation({ leaf = "specialWorkspace",  enabled = true,  speed = 5.5,  spring = "workspaceJelly", style = "slidevert" })

hl.animation({ leaf = "zoomFactor",        enabled = true,  speed = 7.0,  bezier = "quick" })

-- Ref https://wiki.hypr.land/Configuring/Basics/Workspace-Rules/
-- "Smart gaps" / "No gaps when only"
-- uncomment all if you wish to use that.
-- hl.workspace_rule({ workspace = "w[tv1]", gaps_out = 0, gaps_in = 0 })
-- hl.workspace_rule({ workspace = "f[1]",   gaps_out = 0, gaps_in = 0 })
-- hl.window_rule({
--     name  = "no-gaps-wtv1",
--     match = { float = false, workspace = "w[tv1]" },
--     border_size = 0,
--     rounding    = 0,
-- })
-- hl.window_rule({
--     name  = "no-gaps-f1",
--     match = { float = false, workspace = "f[1]" },
--     border_size = 0,
--     rounding    = 0,
-- })

-- See https://wiki.hypr.land/Configuring/Layouts/Dwindle-Layout/ for more
hl.config({
    dwindle = {
        preserve_split = true, -- You probably want this
    },
})

-- See https://wiki.hypr.land/Configuring/Layouts/Master-Layout/ for more
hl.config({
    master = {
        new_status = "master",
    },
})

-- See https://wiki.hypr.land/Configuring/Layouts/Scrolling-Layout/ for more
hl.config({
    scrolling = {
        fullscreen_on_one_column = true,
    },
})

----------------
----  MISC  ----
----------------

hl.config({
    misc = {
        force_default_wallpaper          = -1,
        disable_hyprland_logo            = true,  -- Remove logo/mascote do Hyprland
        disable_splash_rendering         = true,  -- Remove mensagens splash geradas pelo Hyprland
        disable_watchdog_warning         = true,  -- Remove banner de aviso de watchdog na tela
        disable_scale_notification       = true,  -- Remove aviso de escala na tela
        disable_xdg_env_checks           = true,  -- Remove avisos de variáveis XDG na tela
        disable_hyprland_guiutils_check  = true,  -- Remove aviso de hyprland-guiutils na tela
        enable_anr_dialog                = false, -- Remove diálogo ANR da tela
        animate_manual_resizes           = true,  -- Anima redimensionamentos manuais com física de mola
        animate_mouse_windowdragging     = true,  -- Anima janelas continuamente ao arrastar com o mouse (efeito Jelly fluído)
        mouse_move_enables_dpms          = true,  -- Movimento do mouse reativa as telas automaticamente
        key_press_enables_dpms           = true,  -- Qualquer tecla pressionada reativa as telas imediatamente
        focus_on_activate                = true,  -- Ativações de janela trazem foco normalmente (padrão Windows)
    },

    debug = {
        suppress_errors = true, -- Suprime a barra de erros/avisos na tela gerada pelo Hyprland
        error_limit     = 0,    -- Zero mensagens de erro desenhadas no overlay
    },

    ecosystem = {
        no_update_news  = true, -- Desativa avisos de novidades de atualização na tela
        no_donation_nag = true, -- Desativa avisos de doação na tela
    },

    -- Evita o desaparecimento do cursor após ciclos DPMS off/on no driver Intel i915 (DRM atomic + Aquamarine)
    cursor = {
        no_hardware_cursors = 1,
    },

    -- Envia jogos e apps em tela cheia direto para a GPU sem cópia extra no compositor
    render = {
        direct_scanout = 2,
        cm_enabled     = false,
    },
})


---------------
---- INPUT ----
---------------

hl.config({
    input = {
        kb_layout  = "br",
        kb_variant = "thinkpad",
        kb_model   = "",
        kb_options = "",
        kb_rules   = "",

        -- Foco acompanha o cursor nas janelas visíveis (sem elevar Z-order no hover; janelas flutuantes ocultas atrás de tiles ficam bloqueadas no hit-test)
        follow_mouse                = 1,
        float_switch_override_focus = 0,

        sensitivity = 0, -- -1.0 - 1.0, 0 means no modification.

        touchpad = {
            natural_scroll = false,
        },
    },
})

hl.gesture({
    fingers = 3,
    direction = "horizontal",
    action = "workspace"
})

-- Estado persistente do touchpad interno (alternável pela Central de Controle via qs-control)
local function isTouchpadEnabled()
    local f = io.open(userHome .. "/.cache/quickshell/touchpad_enabled", "r")
    if not f then
        return true
    end
    local val = (f:read("*l") or ""):match("^%s*(.-)%s*$")
    f:close()
    return val ~= "0"
end

hl.device({
    name    = "synaptics-tm3276-022",
    enabled = isTouchpadEnabled(),
})

-- Example per-device config
-- See https://wiki.hypr.land/Configuring/Advanced-and-Cool/Devices/ for more
hl.device({
    name        = "epic-mouse-v1",
    sensitivity = -0.5,
})


---------------------
---- KEYBINDINGS ----
---------------------

local mainMod = "SUPER" -- Sets "Windows" key as main modifier

-- =============================================================================
-- Gerenciamento de Monitores, Tampa (Lid) e Modo Espelhado (Clone)
-- =============================================================================
local isMirrored = false

local function checkLidClosed()
    local f = io.open("/proc/acpi/button/lid/LID/state", "r")
    if f then
        local content = f:read("*all") or ""
        f:close()
        return content:find("closed") ~= nil
    end
    return false
end

local isLidClosed = checkLidClosed()

local function getConnectedExternalMonitors()
    local externals = {}
    local seen = {}

    -- 1. Verifica monitores ativos registrados no Hyprland (preservando EDID description quando disponível)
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

    -- 2. Sondagem direta no subsistema DRM do kernel (/sys/class/drm)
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

local function monitorOutputSelector(mon)
    if type(mon) == "table" then
        if mon.desc and mon.desc ~= "" then
            return "desc:" .. mon.desc
        end
        return mon.name
    end
    return tostring(mon)
end

local mirrorStateFile = userCacheDir .. "/mirror_mode"
local function writeMirrorState(enabled)
    local f = io.open(mirrorStateFile, "w")
    if f then
        f:write(enabled and "1\n" or "0\n")
        f:close()
    end
end

local function readMirrorState()
    local f = io.open(mirrorStateFile, "r")
    if not f then
        return false
    end
    local val = (f:read("*l") or ""):gsub("%s+", "")
    f:close()
    return val == "1"
end

isMirrored = readMirrorState()

local primaryScreenOverride = ""
local function getSavedPrimaryMonitor()
    local f = io.open(userCacheDir .. "/primary_monitor", "r")
    if f then
        local content = f:read("*line")
        f:close()
        if content and content ~= "" then
            return content:gsub("%s+", "")
        end
    end
    return ""
end
primaryScreenOverride = getSavedPrimaryMonitor()

local function setPrimaryScreen(name)
    primaryScreenOverride = name or ""
end
_G.setPrimaryScreen = setPrimaryScreen

local function toggleMirror()
    local externals = getConnectedExternalMonitors()
    if #externals == 0 then
        if isMirrored then
            isMirrored = false
            writeMirrorState(false)
        end
        return
    end

    if not isMirrored then
        isMirrored = true
        writeMirrorState(true)

        -- Garante tela-fonte eDP-1 estável na origem e preserva o modo/Hz ativo do monitor externo
        -- (evita queda do HDMI para modo CEA 60Hz Limited RGB 16-235 / aspecto esbranquiçado)
        hl.monitor({ output = "eDP-1", mode = "preferred", position = "0x0", scale = "1" })
        for _, mon in ipairs(externals) do
            local sel = monitorOutputSelector(mon)
            local keepMode = (type(mon) == "table" and mon.mode and mon.mode ~= "") and mon.mode or "preferred"
            hl.monitor({ output = sel, mode = keepMode, position = "auto", scale = "1", mirror = "eDP-1" })
        end

        -- Centraliza workspaces e DynamicBar na tela-fonte eDP-1 (impede ping-pong de workspaces e loop de recriação)
        if _G.scheduleReloadWorkspaceRules then
            _G.scheduleReloadWorkspaceRules(150)
        end
        hl.dispatch(hl.dsp.exec_cmd("quickshell ipc call bar setPrimaryScreen eDP-1 2>/dev/null || true"))
        hl.dispatch(hl.dsp.exec_cmd("quickshell ipc call osd displayMode true 2>/dev/null || true"))
    else
        isMirrored = false
        writeMirrorState(false)

        for _, mon in ipairs(externals) do
            local sel = monitorOutputSelector(mon)
            hl.monitor({ output = sel, mode = "preferred", position = "auto", scale = "auto", mirror = "" })
        end
        hl.dispatch(hl.dsp.exec_cmd("hyprctl reload"))
        hl.dispatch(hl.dsp.exec_cmd("quickshell ipc call osd displayMode false 2>/dev/null || true"))
    end
end

_G.toggleMirror = toggleMirror

local hyprMod = mainMod .. " + CTRL"

-- =============================================================================
-- Atalhos do Quickshell (SUPER + Tecla / Emergência)
-- =============================================================================
-- Controle do Hyprland + Quickshell (Regra 10.3 do GEMINI.md - limpeza segura de órfãos preservando qs-timer)
hl.bind(mainMod .. " + R",        hl.dsp.exec_cmd(userBinDir .. "/qs-session reload"))
hl.bind(mainMod .. " + CTRL + R", hl.dsp.exec_cmd(userBinDir .. "/qs-session kill-quickshell"))

-- =============================================================================
-- Atalhos Globais do Quickshell (Eventos Diretos via Socket < 0.5ms, Zero Process Forks)
-- =============================================================================
-- Menu Liga/Desliga do Quickshell (Alt + F4 e Super + BackSpace - navegação por teclado)
hl.bind("ALT + F4",                hl.dsp.event("qs:power_menu_toggle"))
hl.bind(mainMod .. " + BackSpace", hl.dsp.event("qs:power_menu_toggle"))

-- Menu de Busca do Sistema Spotlight/iPhone (Super + A - navegação por teclado)
hl.bind(mainMod .. " + A",         hl.dsp.event("qs:search_menu_toggle"))

-- Menu de Jogos e Modo Jogo (Super + G):
-- Clique rápido (< 400ms): Abre/alterna o GamesMenuScreen.qml
-- Segurar Super + G juntos por 400ms: Ativa/desativa o Modo Jogo (Game Mode)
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

-- Menu de Histórico de Notificações do Quickshell (Super + N - navegação por teclado)
hl.bind(mainMod .. " + N",         hl.dsp.event("qs:notification_menu_toggle"))

-- Menu de Histórico do Clipboard (Imagens e Textos - Super + V - navegação por teclado)
hl.bind(mainMod .. " + V",         hl.dsp.event("qs:clipboard_menu_toggle"))

-- Central de Controle do Quickshell estilo macOS (Super + C - global em qualquer tela)
hl.bind(mainMod .. " + C",         hl.dsp.event("qs:control_center_toggle"))

-- Menu de Papel de Parede do Wallhaven (Super + W - global em qualquer tela)
hl.bind(mainMod .. " + W",         hl.dsp.event("qs:wallpaper_menu_toggle"))

-- Sistema de Timer de Tarefas, Cronômetro e Alarmes do Quickshell (Super + T - global em qualquer tela)
hl.bind(mainMod .. " + T",         hl.dsp.event("qs:timer_menu_toggle"))

-- Calendário e Agenda Integrada do Quickshell (Super + Ctrl + C - global em qualquer tela; fecha apenas com Esc ou clique fora)
hl.bind(hyprMod .. " + C",         hl.dsp.event("qs:calendar_menu_toggle"))

-- Controlador de Mídia Exclusivo do Spotify (Super + Space):
-- Clique rápido (< 300ms): Play/Pause imediato no Spotify via qs-media
-- Segurar por 300ms: Abre/alterna o MediaScreen.qml em qualquer tela (navegação por teclado)
local mediaSpaceHeld = false
local mediaSpaceHoldTriggered = false
local mediaSpaceHoldGen = 0

-- Controlador de Mídias de Navegadores ignorando Spotify (Super + Shift + Space):
-- Clique rápido (< 400ms): Play/Pause imediato na mídia mais recente de navegadores via qs-media
-- Segurar todos os botões por 400ms: Abre/alterna o BrowserMediaScreen.qml (lista de players navegável por scroll e ↑/↓)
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
        hl.dispatch(hl.dsp.exec_cmd(userBinDir .. "/qs-media browser-play-pause"))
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
        hl.dispatch(hl.dsp.exec_cmd(userBinDir .. "/qs-media play-pause"))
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

-- Game Bar de Widgets sobre as janelas (Super + D - global em qualquer tela, evento direto < 1ms)
hl.bind(mainMod .. " + D", hl.dsp.event("qs:widget_overlay_toggle"))

-- Modo Auto-Ocultar e Peek da DynamicBar (Super + B):
-- Clique rápido (< 400ms): Exibe temporariamente a DynamicBar por 2s quando em modo Auto-Ocultar
-- Segurar Super + B juntos por 400ms: Ativa/desativa o modo Auto-Ocultar da DynamicBar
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

-- Detecção de duplo Ctrl isolado (< 550ms, sem outras teclas combinadas ou intermediárias)
-- Reexibe os widgets pinados sobre as janelas via Quickshell IPC
local heldNonCtrlKeys = {}
local activeCtrlKey = nil
local ctrlPressTime = 0
local cancelledByOtherKey = false
local lastCtrlReleaseTime = 0

local function isCtrlKey(kc)
    return kc == 37 or kc == 105
end

-- Navegação de Espaços de Trabalho e Visão Geral (Super + Tab / Super + Shift + Tab):
-- Clique rápido (< 400ms): Muda para o próximo (ou anterior com Shift) espaço de trabalho com janelas
-- Segurar Super + Tab juntos por 400ms: Abre/alterna o OverviewWorkspacesScreen.qml (workspaces, janelas e bandeja/tray)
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

-- Seletor Horizontal de Janelas Global (ALT + Tab / ALT + SHIFT + Tab):
-- Clique rápido (< 300ms): Alterna direto para a próxima/anterior janela do espaço atual
-- Segurar por 300ms: Abre o WindowSwitcherScreen.qml (todas as janelas de todos os espaços)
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
    -- Garante detecção de soltura de Super+Space mesmo se Super for liberado antes de Space
    if mediaSpaceHeld and state == 0 and (keycode == 65 or keycode == 133 or keycode == 134) then
        finishMediaSpacePress()
    end

    -- Garante detecção de soltura de Super+Shift+Space se qualquer uma das teclas (Space, Shift ou Super) for liberada antes de 400ms
    if browserMediaSpaceHeld and state == 0 and (keycode == 65 or keycode == 50 or keycode == 62 or keycode == 133 or keycode == 134) then
        finishBrowserMediaSpacePress()
    end

    -- Garante detecção de soltura de Super+G se G (42) ou Super (133/134) for liberado antes de 400ms
    if superGHeld and state == 0 and (keycode == 42 or keycode == 133 or keycode == 134) then
        finishSuperGPress()
    end

    -- Garante detecção de soltura de Super+B se B (56) ou Super (133/134) for liberado antes de 400ms
    if barAutoHideHeld and state == 0 and (keycode == 56 or keycode == 133 or keycode == 134) then
        finishBarAutoHidePress()
    end

    -- Garante detecção de soltura de Super+Tab se Tab (23) ou Super (133/134) for liberado antes de 400ms
    if superTabHeld and state == 0 and (keycode == 23 or keycode == 133 or keycode == 134) then
        finishSuperTabPress()
    end

    -- Garante detecção de soltura de Alt+Tab mesmo se Alt for liberado antes de Tab
    if altTabHoldPending and state == 0 and (keycode == 23 or keycode == 64 or keycode == 108) then
        finishAltTabPress()
    end

    -- Resiliência: limpa estado local caso Escape ou Enter fechem o WindowSwitcherScreen
    if altTabMenuOpen and state == 1 and (keycode == 9 or keycode == 36 or keycode == 104) then
        altTabMenuOpen = false
    end

    -- Esc global: o Quickshell oculta os widgets revelados pelo duplo Ctrl se o cursor estiver sobre um deles
    if state == 1 and keycode == 9 then
        hl.dispatch(hl.dsp.event("qs:widget_overlay_escape"))
    end

    local now = (type(timestamp) == "number" and timestamp > 0) and timestamp or (os.time() * 1000)

    if not isCtrlKey(keycode) then
        if state == 1 then
            -- Tecla não-Ctrl pressionada
            heldNonCtrlKeys[keycode] = true
            cancelledByOtherKey = true
            lastCtrlReleaseTime = 0
        elseif state == 0 then
            -- Tecla não-Ctrl liberada
            heldNonCtrlKeys[keycode] = nil
        elseif state == 2 then
            -- Repetição de tecla não-Ctrl
            heldNonCtrlKeys[keycode] = true
            cancelledByOtherKey = true
            lastCtrlReleaseTime = 0
        end
        return
    end

    -- Eventos de tecla Ctrl (Control_L ou Control_R)
    if state == 1 then
        -- Ctrl pressionado
        if activeCtrlKey == nil then
            activeCtrlKey = keycode
            ctrlPressTime = now
            -- Se há qualquer outra tecla já pressionada no teclado, cancela
            if next(heldNonCtrlKeys) ~= nil then
                cancelledByOtherKey = true
                lastCtrlReleaseTime = 0
            else
                cancelledByOtherKey = false
            end
        else
            -- Ambos os Ctrls pressionados simultaneamente: cancela
            cancelledByOtherKey = true
            lastCtrlReleaseTime = 0
        end
    elseif state == 0 then
        -- Ctrl liberado
        if keycode == activeCtrlKey then
            activeCtrlKey = nil
            local holdDuration = now - ctrlPressTime
            local hasOtherKeys = (next(heldNonCtrlKeys) ~= nil)

            if not cancelledByOtherKey and not hasOtherKeys and holdDuration <= 380 then
                -- Foi um clique (tap) isolado e rápido do Ctrl!
                local diff = now - lastCtrlReleaseTime
                if diff > 40 and diff <= 550 then
                    -- Duplo Ctrl concluído com sucesso e sem nenhuma outra tecla!
                    lastCtrlReleaseTime = 0
                    hl.dispatch(hl.dsp.event("qs:widget_overlay_reveal_pinned"))
                else
                    -- Primeiro clique isolado do Ctrl: aguarda o segundo
                    lastCtrlReleaseTime = now
                end
            else
                -- Tecla combinada (ex: Ctrl+C, Ctrl+V) ou pressão prolongada: ignora e reseta
                lastCtrlReleaseTime = 0
            end
            cancelledByOtherKey = false
        end
    end
end)

-- Navegação de Espaços de Trabalho com Janelas (clique rápido) e Visão Geral + Bandeja (segurar 400ms)
hl.bind(mainMod .. " + Tab", function()
    handleSuperTabPress(1)
end)
hl.bind(mainMod .. " + Tab", finishSuperTabPress, { release = true })

hl.bind(mainMod .. " + SHIFT + Tab", function()
    handleSuperTabPress(-1)
end)
hl.bind(mainMod .. " + SHIFT + Tab", finishSuperTabPress, { release = true })

-- Menu de Seleção de Captura e Gravação de Tela (Print e Super + Print - global em qualquer tela)
hl.bind("Print",                   hl.dsp.event("qs:capture_open"))
hl.bind(mainMod .. " + Print",     hl.dsp.event("qs:capture_open"))


-- Tela de Bloqueio do Quickshell (Super + L)
hl.bind(mainMod .. " + L",         hl.dsp.event("qs:lock_screen"))

-- Submap de Bloqueio: desativa todos os atalhos globais e comandos Super enquanto a tela estiver bloqueada
hl.define_submap("lock", function()
    hl.bind("catchall", function() end, { non_consuming = true })
end)

-- =============================================================================
-- Programas do Usuário, Workspaces e Janelas
-- =============================================================================
-- Atalhos diretos de janela (SUPER + Q e ALT + Tab)
local closeWindowBind = hl.bind(mainMod .. " + Q", function()
    local win = hl.get_active_window()
    if win and (win.class == "Spotify" or win.initial_class == "Spotify") then
        hl.dispatch(hl.dsp.exec_cmd("qs-tray hide"))
        return
    end
    hl.dispatch(hl.dsp.window.close())
end)
-- Seletor Horizontal de Janelas Global (ALT + Tab / ALT + SHIFT + Tab)
hl.bind("ALT + Tab", function()
    handleAltTabPress(1)
end)
hl.bind("ALT + Tab", finishAltTabPress, { release = true })

hl.bind("ALT + SHIFT + Tab", function()
    handleAltTabPress(-1)
end)
hl.bind("ALT + SHIFT + Tab", finishAltTabPress, { release = true })

-- Programas do Usuário (SUPER + Tecla)
hl.bind(mainMod .. " + Return", hl.dsp.exec_cmd(terminal))
hl.bind(mainMod .. " + E",      hl.dsp.exec_cmd(fileManager))

-- =============================================================================
-- Atribuição Exclusiva de Espaços de Trabalho por Monitor (~/.cache/quickshell/workspace_monitors.json)
-- =============================================================================
local workspaceMonitorsFile = userHome .. "/.cache/quickshell/workspace_monitors.json"
local workspaceMonitorMap = {}
local workspaceRuleCache = {}

local function getConnectedMonitorsSet()
    local connected = {}
    if isMirrored then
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
    if isMirrored then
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
    if isMirrored then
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

        -- Estratégia de tela única: se houver apenas 1 monitor conectado, TODOS os espaços (1..10 e special:magic)
        -- são automaticamente atribuídos a ele (sem sobrescrever workspace_monitors.json em disco)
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

            -- Resgata qualquer espaço existente (órfão ou anteriormente em outra tela) para o único monitor ativo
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

        -- Modo multi-monitor (2+ telas): resgata eventuais espaços órfãos e aplica o mapa exclusivo salvo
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

_G.scheduleReloadWorkspaceRules = scheduleReloadWorkspaceRules
_G.reloadWorkspaceMonitorRules = applyWorkspaceMonitorRules
applyWorkspaceMonitorRules()

-- =============================================================================
-- Restauração Automática da Disposição de Monitores em Cache (~/.cache/quickshell/display_layouts.json)
-- =============================================================================
local displayLayoutTimer = nil

local function scheduleApplyDisplayLayout(delayMs)
    if displayLayoutTimer then
        pcall(function() displayLayoutTimer:set_enabled(false) end)
        displayLayoutTimer = nil
    end
    local ok, t = pcall(hl.timer, function()
        displayLayoutTimer = nil
        hl.exec_cmd(userBinDir .. "/qs-display apply-layout")
    end, {
        timeout = delayMs or 400,
        type    = "oneshot",
    })
    if ok and t then
        displayLayoutTimer = t
    else
        hl.exec_cmd(userBinDir .. "/qs-display apply-layout")
    end
end

_G.scheduleApplyDisplayLayout = scheduleApplyDisplayLayout
scheduleApplyDisplayLayout(450)
captureMultiMonitorCursorState()

hl.on("monitor.focused", function()
    captureMultiMonitorCursorState()
end)

hl.on("workspace.active", function()
    captureMultiMonitorCursorState()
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

-- Adia a realocação de espaços após monitor.added/removed para o Hyprland concluir o init/teardown do output sem erros
hl.on("monitor.added", function()
    pendingDisconnectRestoreWs = nil
    stopCandidatePromoteTimer()
    scheduleReloadWorkspaceRules(200)
    scheduleApplyDisplayLayout(320)
end)

hl.on("monitor.removed", function(removedMon)
    if isMirrored and #getConnectedExternalMonitors() == 0 then
        isMirrored = false
        writeMirrorState(false)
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
    -- 1. Prioriza um espaço exclusivamente atribuído a este monitor
    for wsId = 1, 10 do
        if wsId ~= excludeWsNum and workspaceMonitorMap[wsId] == monName then
            return wsId
        end
    end

    -- 2. Reutiliza outro espaço já existente neste monitor que não pertença a outra tela conectada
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

    -- 3. Seleciona um espaço livre (1..10) que não pertença nem esteja ativo em outra tela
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

-- Fecha o special workspace aberto em um monitor específico caso esteja encobrindo o espaço normal solicitado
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

local function focusWorkspaceGuarded(wsNum)
    local connected = getConnectedMonitorsSet()
    local assignedMon = workspaceMonitorMap[wsNum]
    if assignedMon and connected[assignedMon] then
        -- Espaço fixo em uma tela conectada: se houver special workspace cobrindo ESSA tela, fecha-o para revelar o espaço normal
        -- (se o special estiver aberto em OUTRA tela, permanece intacto!)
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

    -- Fecha eventual special workspace aberto no monitor atual (ex.: HDMI desconectado, tudo no eDP-1)
    -- para que o espaço normal solicitado fique realmente visível e focado
    closeOpenSpecialOnMonitor(curMonName)

    -- Resgata wsNum caso tenha ficado órfão (monitor == "?" / desconectado) antes de tentar focar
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

    -- Se wsNum já estiver visível como espaço ativo em OUTRO monitor, libera-o primeiro mudando o outro monitor
    -- para o espaço seguro dele, impedindo que focusworkspaceoncurrentmonitor faça swap de espaços atribuídos!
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
        -- Agora wsNum não está mais ativo em otherMonWithWs: move (se ainda existir com janelas) ou cria em curMon sem swap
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
_G.focusWorkspaceGuarded = focusWorkspaceGuarded

local function moveWindowToWorkspaceGuarded(wsNum)
    hl.dispatch(hl.dsp.window.move({ workspace = wsNum }))
end

local function cycleMonitorWorkspace(delta)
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
    focusWorkspaceGuarded(allowedIds[nextIdx])
end

-- Alterna diretamente para o próximo (delta >= 0) ou anterior (delta < 0) espaço de trabalho que contenha janelas abertas
local function focusNextPopulatedWorkspace(delta)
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

    focusWorkspaceGuarded(targetId)
end
_G.focusNextPopulatedWorkspace = focusNextPopulatedWorkspace

-- Troca e envio para Workspaces com Super + [0-9]
-- Respeita bloqueio exclusivo por monitor quando atribuído; livre no monitor atual caso contrário
for i = 1, 10 do
    local key = i % 10 -- 10 maps to key 0
    local wsId = i
    hl.bind(mainMod .. " + " .. key, function()
        focusWorkspaceGuarded(wsId)
    end)
    hl.bind(mainMod .. " + SHIFT + " .. key, function()
        moveWindowToWorkspaceGuarded(wsId)
    end)
end

-- Special workspace (scratchpad) com Super + S / Super + Shift + S (clique simples):
-- Se o special:magic não estiver em foco: abre (ou apenas foca, se já estiver visível em outra tela)
-- Se já estiver aberto e em foco: sai/oculta o special:magic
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

local function toggleOrFocusSpecialMagic()
    local curMon = hl.get_active_monitor()
    local curMonName = (curMon and curMon.name) or nil
    local openMon = findOpenSpecialMagicMonitor()

    if openMon then
        if curMonName and curMonName == openMon then
            -- Já está aberto e em foco neste monitor: sai/oculta o special:magic
            hl.dispatch(hl.dsp.workspace.toggle_special("magic"))
            return
        end

        -- Já está visível em outro monitor (fora de foco): apenas leva o foco até lá sem ocultar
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

    -- Está oculto: abre na tela dona (se atribuída e conectada) ou na tela atual
    local assignedMon = workspaceMonitorMap["special"]
    if assignedMon then
        local connected = getConnectedMonitorsSet()
        if connected[assignedMon] and curMonName ~= assignedMon then
            hl.dispatch(hl.dsp.focus({ monitor = assignedMon }))
        end
    end
    hl.dispatch(hl.dsp.workspace.toggle_special("magic"))
end
_G.toggleOrFocusSpecialMagic = toggleOrFocusSpecialMagic

hl.bind(mainMod .. " + S",         toggleOrFocusSpecialMagic)
hl.bind(mainMod .. " + SHIFT + S", hl.dsp.window.move({ workspace = "special:magic" }))

-- Controles de Janelas, Layout e Display do Hyprland (SUPER + CTRL)
hl.bind(hyprMod .. " + V",         hl.dsp.window.float({ action = "toggle" }))
hl.bind(hyprMod .. " + SHIFT + M", toggleMirror)
hl.bind("XF86Display",             toggleMirror, { locked = true })
hl.bind(hyprMod .. " + P",         hl.dsp.window.pseudo())
hl.bind(hyprMod .. " + J",         hl.dsp.layout("togglesplit")) -- dwindle only

-- Troca Direcional de Janelas com Efeito Wobbly (Super + Ctrl + Shift + Setas)
hl.bind(hyprMod .. " + SHIFT + left",  hl.dsp.window.swap({ direction = "left" }))
hl.bind(hyprMod .. " + SHIFT + right", hl.dsp.window.swap({ direction = "right" }))
hl.bind(hyprMod .. " + SHIFT + up",    hl.dsp.window.swap({ direction = "up" }))
hl.bind(hyprMod .. " + SHIFT + down",  hl.dsp.window.swap({ direction = "down" }))

-- Move focus with Super + Ctrl + arrow keys
hl.bind(hyprMod .. " + left",  hl.dsp.focus({ direction = "left" }))
hl.bind(hyprMod .. " + right", hl.dsp.focus({ direction = "right" }))
hl.bind(hyprMod .. " + up",    hl.dsp.focus({ direction = "up" }))
hl.bind(hyprMod .. " + down",  hl.dsp.focus({ direction = "down" }))

-- Scroll through existing workspaces with Super + Ctrl + scroll no monitor atual (respeitando exclusividade)
hl.bind(hyprMod .. " + mouse_down", function()
    cycleMonitorWorkspace(1)
end)
hl.bind(hyprMod .. " + mouse_up", function()
    cycleMonitorWorkspace(-1)
end)

-- Move/resize windows with Super + LMB/RMB and dragging
hl.bind(mainMod .. " + mouse:272", hl.dsp.window.drag(),   { mouse = true })
hl.bind(mainMod .. " + mouse:273", hl.dsp.window.resize(), { mouse = true })

-- Laptop multimedia keys for volume and LCD brightness (integrados nativamente ao Quickshell OSD)
hl.bind("XF86AudioRaiseVolume", hl.dsp.exec_cmd(userBinDir .. "/qs-control volume-up; quickshell ipc call osd volumeSync"), { locked = true, repeating = true })
hl.bind("XF86AudioLowerVolume", hl.dsp.exec_cmd(userBinDir .. "/qs-control volume-down; quickshell ipc call osd volumeSync"), { locked = true, repeating = true })
hl.bind("XF86AudioMute",        hl.dsp.exec_cmd(userBinDir .. "/qs-control toggle-mute; quickshell ipc call osd volumeSync"), { locked = true, repeating = true })
hl.bind("XF86AudioMicMute",     hl.dsp.exec_cmd(userBinDir .. "/qs-control toggle-mic-mute; quickshell ipc call osd micSync"),   { locked = true, repeating = true })
hl.bind("XF86MonBrightnessUp",  hl.dsp.exec_cmd(userBinDir .. "/qs-control brightness-up; quickshell ipc call osd brightnessSync"), { locked = true, repeating = true })
hl.bind("XF86MonBrightnessDown",hl.dsp.exec_cmd(userBinDir .. "/qs-control brightness-down; quickshell ipc call osd brightnessSync"), { locked = true, repeating = true })

-- Alternância entre Modo Escuro e Claro via Fn + F9 no ThinkPad (XF86Tools / KEY_NOTIFICATION_CENTER / F24)
hl.bind("XF86Tools",            hl.dsp.exec_cmd(userBinDir .. "/qs-theme toggle"), { locked = true })
hl.bind("code:452",             hl.dsp.exec_cmd(userBinDir .. "/qs-theme toggle"), { locked = true })
hl.bind("F24",                  hl.dsp.exec_cmd(userBinDir .. "/qs-theme toggle"), { locked = true })

-- Alternância entre Modo Translucent e Sólido via Ctrl + Fn + F9 no ThinkPad (XF86Tools / code:452 / F24)
hl.bind("CTRL + XF86Tools",     hl.dsp.event("qs:bar_translucent_toggle"), { locked = true })
hl.bind("CTRL + code:452",      hl.dsp.event("qs:bar_translucent_toggle"), { locked = true })
hl.bind("CTRL + F24",           hl.dsp.event("qs:bar_translucent_toggle"), { locked = true })

-- Media playback controls (nativos via DBus MPRIS / qs-tray)
hl.bind("XF86AudioNext",  hl.dsp.exec_cmd("qs-tray next"),       { locked = true })
hl.bind("XF86AudioPause", hl.dsp.exec_cmd("qs-tray play-pause"), { locked = true })
hl.bind("XF86AudioPlay",  hl.dsp.exec_cmd("qs-tray play-pause"), { locked = true })
hl.bind("XF86AudioPrev",  hl.dsp.exec_cmd("qs-tray prev"),       { locked = true })

-- =============================================================================
-- Gerenciamento Inteligente da Tampa do Laptop (Lid Switch & Proteção de Telas HDMI)
-- =============================================================================
-- Ao fechar a tampa (Lid Closed)
hl.bind("switch:on:Lid Switch", function()
    isLidClosed = true
    hl.dispatch(hl.dsp.exec_cmd("quickshell ipc call bar setLidClosed true 2>/dev/null || true"))

    local externals = getConnectedExternalMonitors()
    if #externals > 0 then
        -- Monitor externo (HDMI/DP) detectado:
        -- Desliga estritamente a tela interna do laptop (eDP-1)
        hl.dispatch(hl.dsp.dpms({ action = "off", monitor = "eDP-1" }))

        -- Garante categoricamente que NENHUMA tela conectada via HDMI ou DisplayPort seja apagada
        for _, monName in ipairs(externals) do
            hl.dispatch(hl.dsp.dpms({ action = "on", monitor = monName }))
        end

        -- Move o foco para o primeiro monitor externo ativo e sincroniza principal/espaços (independe do Quickshell)
        setPrimaryScreen(externals[1])
        applyWorkspaceMonitorRules()
        hl.dispatch(hl.dsp.focus({ monitor = externals[1] }))
    else
        -- Caso não haja monitor externo conectado, desliga a tela interna para economia de energia
        hl.dispatch(hl.dsp.dpms({ action = "off", monitor = "eDP-1" }))
    end
end, { locked = true })

-- Ao abrir a tampa (Lid Opened)
hl.bind("switch:off:Lid Switch", function()
    isLidClosed = false
    hl.dispatch(hl.dsp.exec_cmd("quickshell ipc call bar setLidClosed false 2>/dev/null || true"))

    -- Religa com certeza absoluta a tela interna do laptop (eDP-1)
    hl.dispatch(hl.dsp.dpms({ action = "on", monitor = "eDP-1" }))

    -- Garante que todas as telas externas permaneçam ativas
    hl.dispatch(hl.dsp.dpms({ action = "on" }))

    -- Restaura o cursor ativo após reativação DPMS ao abrir a tampa
    hl.dispatch(hl.dsp.exec_cmd("hyprctl setcursor " .. resolveActiveCursorTheme() .. " 24"))

    -- Reaplica disposição em cache, monitor principal e espaços de trabalho (independe do Quickshell)
    applyWorkspaceMonitorRules()
    scheduleApplyDisplayLayout(350)
end, { locked = true })



--------------------------------
---- WINDOWS AND WORKSPACES ----
--------------------------------

-- See https://wiki.hypr.land/Configuring/Basics/Window-Rules/
-- and https://wiki.hypr.land/Configuring/Basics/Workspace-Rules/

-- Example window rules that are useful

local suppressMaximizeRule = hl.window_rule({
    -- Ignore maximize requests from all apps. You'll probably like this.
    name  = "suppress-maximize-events",
    match = { class = ".*" },

    suppress_event = "maximize",
})
-- suppressMaximizeRule:set_enabled(false)

hl.window_rule({
    -- Fix some dragging issues with XWayland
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

-- Por padrão, todas as janelas abrem em modo flutuante centralizadas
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

-- Tamanho flutuante padrão (~1100x600) para aplicativos e Google Chrome normal.
-- Em RE2 (FullMatch), usa .*$ para excluir com exatidão a extensão Bitwarden do Chrome
-- (ex.: chrome-nngceckbapebfimnlniiiahkandclblb-Profile_1 / -Default) e delega o Firefox
-- ao handler abaixo (pois o Firefox só define o título da extensão após mapear a janela).
hl.window_rule({
    name   = "default-floating-size",
    match  = {
        initial_class = "negative:^(firefox(-esr)?|chrome-nngceckbapebfimnlniiiahkandclblb-.*|)$",
        class         = "negative:^(firefox(-esr)?|chrome-nngceckbapebfimnlniiiahkandclblb-.*|)$",
        initial_title = "negative:^(_crx_nngceckbapebfimnlniiiahkandclblb|.*nngceckbapebfimnlniiiahkandclblb.*)$",
        fullscreen    = false,
        pin           = false,
    },
    size   = { "min(1100, monitor_w - 80)", "min(600, monitor_h - 100)" },
})

-- Firefox: aguarda brevemente a atualização do título pós-map para distinguir janelas normais
-- dos pop-outs da extensão Bitwarden (que abrem inicialmente com initialTitle="Mozilla Firefox")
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
    name = "picture-picture",
    match = {
        class = "firefox-esr",
        initial_title = "Picture-in-Picture",
    },

    float = true,
    size = "978 549",
    move = { "monitor_w - window_w - 8", "monitor_h - window_h - 8" },
})
-- Desativa animação layersIn (580ms) do Hyprland nos overlays da Game Bar de Widgets;
-- o Quickshell controla a transição própria em 140ms OutCubic para abertura instantânea (< 200ms).
hl.layer_rule({
    name    = "qs-gamebar-no-anim",
    match   = { namespace = "^qs-gamebar$" },
    no_anim = true,
})

-- Backdrop escuro do Widget Game Bar (sem animação nativa e sem blur fullscreen para poupar a iGPU)
hl.layer_rule({
    name    = "qs-gamebar-backdrop-no-anim",
    match   = { namespace = "^qs-gamebar-backdrop$" },
    no_anim = true,
})

-- Superfície da tela de bloqueio (sem animação do compositor; transição fluida controlada pelo QML)
hl.layer_rule({
    name    = "qs-lockscreen-no-anim",
    match   = { namespace = "^qs-lockscreen$" },
    no_anim = true,
})

-- Backdrop transparente de captura de clique fora dos widgets revelados pelo duplo Ctrl (sem animação)
hl.layer_rule({
    name    = "qs-widget-reveal-backdrop-no-anim",
    match   = { namespace = "^qs-widget-reveal-backdrop$" },
    no_anim = true,
})

-- Backdrop transparente de captura de clique fora do Calendário (sem animação de compositor)
hl.layer_rule({
    name    = "qs-calendar-backdrop-no-anim",
    match   = { namespace = "^qs-calendar-backdrop$" },
    no_anim = true,
})

-- Blur nativo da DynamicBar, NotificationPopup, OsdWindow e PolkitScreen (0 custo de GPU no modo sólido)
local glassIgnoreAlpha = isLightMode and 0.11 or 0.15
hl.layer_rule({
    name         = "qs-glass-surfaces-blur",
    match        = { namespace = "^(qs-dynamicbar|qs-notification|qs-osd|qs-polkit)$" },
    blur         = isTranslucentMode,
    ignore_alpha = glassIgnoreAlpha,
})

-- Blur próprio do Game Bar de widgets (sempre ativo ao abrir Super+D)
hl.layer_rule({
    name         = "qs-gamebar-blur",
    match        = { namespace = "^qs-gamebar$" },
    blur         = true,
    ignore_alpha = glassIgnoreAlpha,
})

-- Widgets do desktop usam xray = true (reaproveita 100% o cache de blur do papel de parede; 0 custo no modo sólido)
hl.layer_rule({
    name         = "qs-widget-blur",
    match        = { namespace = "^qs-widget$" },
    blur         = isTranslucentMode,
    xray         = true,
    ignore_alpha = glassIgnoreAlpha,
})

-- Hyprland-run windowrule
hl.window_rule({
    name  = "move-hyprland-run",
    match = { class = "hyprland-run" },

    move  = "20 monitor_h-120",
    float = true,
})

-- Jogos nativos: desativa blur, sombra, animações e arredondamento na janela do jogo para 60 FPS estáveis inclusive em telas 4K
hl.window_rule({
    name      = "native-games-performance",
    match     = { class = "^(smw|Hercules_Recompiled|steam_app_.*)$" },
    no_blur   = true,
    no_shadow = true,
    no_anim   = true,
    rounding  = 0,
    opaque    = true,
})
