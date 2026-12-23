-- =============================================================================
-- modules/input.lua — Teclado, mouse, gestos e dispositivos de entrada
-- =============================================================================

local M = {}

local function isTouchpadEnabled(ctx)
    local f = io.open(ctx.userCacheDir .. "/touchpad_enabled", "r")
    if not f then
        return true
    end
    local val = (f:read("*l") or ""):match("^%s*(.-)%s*$")
    f:close()
    return val ~= "0"
end

function M.setup(ctx)
    hl.config({
        input = {
            kb_layout  = "br",
            kb_variant = "thinkpad",
            kb_model   = "",
            kb_options = "",
            kb_rules   = "",

            follow_mouse                = 1,
            float_switch_override_focus = 0,

            sensitivity = 0,

            touchpad = {
                natural_scroll = false,
            },
        },
    })

    hl.gesture({
        fingers   = 3,
        direction = "horizontal",
        action    = "workspace",
    })

    hl.device({
        name    = "synaptics-tm3276-022",
        enabled = isTouchpadEnabled(ctx),
    })

    hl.device({
        name        = "epic-mouse-v1",
        sensitivity = -0.5,
    })
end

return M
