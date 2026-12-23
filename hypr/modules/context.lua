-- =============================================================================
-- modules/context.lua — Estado compartilhado, caminhos portáveis e utilitários
-- =============================================================================

local M = {}

function M.new()
    local userHome = os.getenv("HOME") or ""

    local ctx = {
        userHome              = userHome,
        userBinDir            = userHome .. "/.local/bin",
        userCacheDir          = userHome .. "/.cache/quickshell",
        terminal              = "kitty",
        fileManager           = "dolphin",
        mainMod               = "SUPER",
        hyprMod               = "SUPER + CTRL",
        cursorTheme           = "Bibata-Modern-Ice",
        isMirrored            = false,
        isLidClosed           = false,
        primaryScreenOverride = "",
        walColors             = {
            active_border   = "rgba(89b4faee)",
            inactive_border = "rgba(595959aa)",
            shadow_color    = "rgba(00000066)",
        },
        isLightMode               = false,
        isPowerSaver              = false,
        isTranslucentMode         = true,
        windowBarBgSolid          = "rgb(1e1e2e)",
        windowBarBgGlass          = "rgba(1e1e2e57)",
        windowBarBg               = "rgba(1e1e2e57)",
        windowGlassBorderActive   = "rgba(cdd6f42e)",
        windowGlassBorderInactive = "rgba(cdd6f41a)",
        windowGlassRimActive      = "rgba(cdd6f42e)",
        windowGlassRimInactive    = "rgba(cdd6f41a)",
        windowGlassSheen          = "rgba(cdd6f424)",
        windowGlassSpecularTop    = "rgba(cdd6f412)",
        windowGlassSpecularBottom = "rgba(89b4fa0d)",
        neutralShadowColor        = "rgba(00000066)",
        windowShadowContact       = "rgba(00000066)",
        windowShadowDiffuse       = "rgba(00000047)",
        isHyprbarsLoaded          = false,
        hasPatchedHyprbars        = false,
    }

    function ctx.firstExistingPath(candidates)
        for _, p in ipairs(candidates) do
            local f = io.open(p, "r")
            if f then
                f:close()
                return p
            end
        end
        return nil
    end

    function ctx.resolveActiveCursorTheme()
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

    return ctx
end

return M
