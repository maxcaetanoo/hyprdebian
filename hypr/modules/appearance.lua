-- =============================================================================
-- modules/appearance.lua — Cores Pywal, Liquid Glass, decoração, blur e layouts
-- =============================================================================

local M = {}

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

local function isLightThemeActive(ctx)
    local modeFile = io.open(ctx.userCacheDir .. "/mode", "r")
        or io.open(ctx.userHome .. "/.cache/wal/current_mode", "r")
    if not modeFile then
        return false
    end
    local mode = (modeFile:read("*l") or "dark"):gsub("%s+", "")
    modeFile:close()
    return mode == "light"
end

local function isPowerSaverActive(ctx)
    local f = io.open(ctx.userCacheDir .. "/power_profile", "r")
    if not f then
        return false
    end
    local val = (f:read("*l") or "1"):gsub("%s+", "")
    f:close()
    return val == "0"
end

local function isTranslucentModeActive(ctx, powerSaver)
    -- No perfil Economia de Energia (0), o modo Translucent é bloqueado para poupar GPU/bateria (zero blur)
    if powerSaver then
        return false
    end
    local f = io.open(ctx.userCacheDir .. "/bar_translucent", "r")
    if not f then
        return true
    end
    local val = (f:read("*l") or "1"):gsub("%s+", ""):lower()
    f:close()
    return (val == "1" or val == "true")
end

function M.setup(ctx)
    local walColorsFile = ctx.userHome .. "/.cache/wal/colors-hyprland.lua"
    local walColors = {
        active_border   = "rgba(89b4faee)",
        inactive_border = "rgba(595959aa)",
        shadow_color    = "rgba(00000066)",
    }

    local accentKey = "color4"
    local af = io.open(ctx.userCacheDir .. "/accent", "r")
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
        local selectedBorder = walColors[accentKey] or walColors.color4
        if selectedBorder then
            walColors.active_border = selectedBorder
        end
    end

    local isLightMode       = isLightThemeActive(ctx)
    local isPowerSaver      = isPowerSaverActive(ctx)
    local isTranslucentMode = isTranslucentModeActive(ctx, isPowerSaver)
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
    local windowShadowContact = isTranslucentMode
        and (isLightMode and "rgba(00000047)" or "rgba(00000066)")
        or "rgba(00000085)"
    local windowShadowDiffuse = isTranslucentMode
        and (isLightMode and "rgba(00000033)" or "rgba(00000047)")
        or "rgba(0000005c)"

    local userHyprbarsPath = ctx.userHome .. "/.local/lib/hyprland/plugins/libhyprbars.so"
    local hyprbarsSrcMakefile = ctx.userBinDir .. "/src/hyprbars/Makefile"
    local hyprbarsPath = ctx.firstExistingPath({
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

    if not isHyprbarsLoaded and ctx.firstExistingPath({ hyprbarsSrcMakefile }) then
        hl.exec_cmd(
            "flock -n " .. ctx.userCacheDir .. "/hyprbars-rebuild.lock sh -c '"
            .. "hyprctl dismissnotify -1 >/dev/null 2>&1 || true; "
            .. "make -j4 -B -C \"" .. ctx.userBinDir .. "/src/hyprbars\" >/dev/null 2>&1 && "
            .. "hyprctl dismissnotify -1 >/dev/null 2>&1 && "
            .. "hyprctl plugin load \"" .. userHyprbarsPath .. "\" >/dev/null 2>&1 && "
            .. "hyprctl reload >/dev/null 2>&1'"
        )
    end

    ctx.walColors                 = walColors
    ctx.makeOpaqueColor           = makeOpaqueColor
    ctx.isLightMode               = isLightMode
    ctx.isPowerSaver              = isPowerSaver
    ctx.isTranslucentMode         = isTranslucentMode
    ctx.windowBarBgSolid          = windowBarBgSolid
    ctx.windowBarBg               = windowBarBg
    ctx.windowGlassRimActive      = windowGlassRimActive
    ctx.windowGlassRimInactive    = windowGlassRimInactive
    ctx.windowGlassSheen          = windowGlassSheen
    ctx.windowGlassSpecularTop    = windowGlassSpecularTop
    ctx.windowGlassSpecularBottom = windowGlassSpecularBottom
    ctx.windowShadowContact       = windowShadowContact
    ctx.windowShadowDiffuse       = windowShadowDiffuse
    ctx.isHyprbarsLoaded          = isHyprbarsLoaded
    ctx.hasPatchedHyprbars        = hasPatchedHyprbars

    hl.config({
        general = {
            gaps_in  = 5,
            gaps_out = 20,

            border_size = hasPatchedHyprbars and 0 or 1,

            col = {
                active_border   = windowGlassBorderActive,
                inactive_border = windowGlassBorderInactive,
            },

            resize_on_border        = not hasPatchedHyprbars,
            extend_border_grab_area = 15,
            hover_icon_on_border    = not hasPatchedHyprbars,
            resize_corner           = 0,

            allow_tearing = false,
            layout        = "dwindle",
        },

        decoration = {
            rounding       = 10,
            rounding_power = 2,

            active_opacity   = 1.0,
            inactive_opacity = 1.0,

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
                proportional      = true,
                noise             = 0.0,
                contrast          = 1.04,
                brightness        = isLightMode and 1.04 or 0.94,
                vibrancy          = 0.18,
                vibrancy_darkness = isLightMode and 0.08 or 0.12,
            },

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

        dwindle = {
            preserve_split = true,
        },

        master = {
            new_status = "master",
        },

        scrolling = {
            fullscreen_on_one_column = true,
        },
    })
end

return M
