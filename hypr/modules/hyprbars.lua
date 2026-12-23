-- =============================================================================
-- modules/hyprbars.lua — Barra de título nativa (hyprbars) sincronizada com Pywal
-- =============================================================================

local M = {}

local function resolveActiveIconFamily(ctx)
    local f = io.open(ctx.userCacheDir .. "/icon_family", "r")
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

function M.setup(ctx)
    if not ctx.isHyprbarsLoaded then
        return
    end

    local activeIconFam = resolveActiveIconFamily(ctx)
    local isWhiteSur = (activeIconFam == "whitesur")
    local isSlot     = (activeIconFam == "slot")

    local barBg     = ctx.windowBarBg
    local barBtnFg  = ctx.windowBarBgSolid
    local barFg     = ctx.makeOpaqueColor(ctx.walColors.foreground, "rgb(cdd6f4)")
    local barMuted  = ctx.walColors.color8     or "rgba(6c7086aa)"
    local barAccent = ctx.walColors.active_border or ctx.walColors.color4 or "rgba(89b4faee)"
    local barDanger = ctx.walColors.color1     or "rgba(f38ba8ee)"
    local barWarn   = ctx.walColors.color3     or "rgba(f9e2afee)"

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

        hl.dispatch(hl.dsp.window.float({ action = "toggle", window = selector }))
    end

    local actClose    = [[hyprctl dispatch 'hl.dsp.window.close()']]
    local actMaximize = ctx.hasPatchedHyprbars and "hyprbars:toggle-tiling" or [[hyprctl eval '_G.hyprbarExpandAction()']]
    local actMinimize = ctx.userBinDir .. "/qs-windows minimize"

    local hyprbarsCfg = {
        enabled                    = true,
        bar_height                 = 29,
        bar_color                  = barBg,
        bar_blur                   = ctx.isTranslucentMode,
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
    if ctx.hasPatchedHyprbars then
        hyprbarsCfg.bar_frame_size               = 5
        hyprbarsCfg.bar_glass_rim_color          = ctx.windowGlassRimActive
        hyprbarsCfg.bar_glass_rim_inactive_color = ctx.windowGlassRimInactive
        hyprbarsCfg.bar_glass_sheen_color        = ctx.windowGlassSheen
        hyprbarsCfg.bar_glass_specular_top       = ctx.windowGlassSpecularTop
        hyprbarsCfg.bar_glass_specular_bottom    = ctx.windowGlassSpecularBottom
        hyprbarsCfg.bar_shadow_contact_color     = ctx.windowShadowContact
        hyprbarsCfg.bar_shadow_diffuse_color     = ctx.windowShadowDiffuse
        hyprbarsCfg.snap_preview_color           = barAccent
    end

    hl.config({
        plugin = {
            hyprbars = hyprbarsCfg,
        },
    })

    if isWhiteSur then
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

return M
