-- =============================================================================
-- modules/animations.lua — Curvas Bezier, Spring Physics e animações Jelly
-- =============================================================================

local M = {}

function M.setup(_ctx)
    -- 1. Curvas Bezier com Overshoot e Suavização
    hl.curve("jellyBezier",   { type = "bezier", points = { {0.175, 0.885}, {0.32, 1.25} } })
    hl.curve("jellySoft",     { type = "bezier", points = { {0.16, 1},      {0.3, 1.15}  } })
    hl.curve("outCubic",      { type = "bezier", points = { {0.33, 1},      {0.68, 1}    } })
    hl.curve("quick",         { type = "bezier", points = { {0.15, 0},      {0.1, 1}     } })
    hl.curve("almostLinear",  { type = "bezier", points = { {0.5, 0.5},     {0.75, 1}    } })

    -- 2. Molas Dinâmicas (Spring Physics calibradas para consistência fluida com a DynamicBar)
    hl.curve("jellySpring",     { type = "spring", mass = 1.0,  stiffness = 100.0, dampening = 9.2  })
    hl.curve("jellyMove",       { type = "spring", mass = 1.0,  stiffness = 105.0, dampening = 9.8  })
    hl.curve("workspaceJelly",  { type = "spring", mass = 1.0,  stiffness = 130.0, dampening = 11.2 })

    hl.animation({ leaf = "global",            enabled = true,  speed = 10,   bezier = "outCubic" })

    -- 1. Ao Surgir, Fechar e Mover Janelas
    hl.animation({ leaf = "windows",           enabled = true,  speed = 5.0,  spring = "jellySpring", style = "popin 82%" })
    hl.animation({ leaf = "windowsIn",         enabled = true,  speed = 5.2,  spring = "jellySpring", style = "popin 78%" })
    hl.animation({ leaf = "windowsOut",        enabled = true,  speed = 3.2,  bezier = "outCubic",    style = "popin 86%" })
    hl.animation({ leaf = "windowsMove",       enabled = true,  speed = 4.6,  spring = "jellyMove" })

    -- 2. Efeitos de Transparência e Bordas
    hl.animation({ leaf = "border",            enabled = true,  speed = 5.5,  bezier = "jellySoft" })
    hl.animation({ leaf = "fade",              enabled = true,  speed = 4.0,  bezier = "outCubic" })
    hl.animation({ leaf = "fadeIn",            enabled = true,  speed = 3.0,  bezier = "almostLinear" })
    hl.animation({ leaf = "fadeOut",           enabled = true,  speed = 2.8,  bezier = "almostLinear" })
    hl.animation({ leaf = "fadeSwitch",        enabled = true,  speed = 4.5,  bezier = "outCubic" })

    -- 3. Camadas de Interface (LayerShell: Quickshell, Barras e Menus)
    hl.animation({ leaf = "layers",            enabled = true,  speed = 5.0,  bezier = "jellySoft" })
    hl.animation({ leaf = "layersIn",          enabled = true,  speed = 5.8,  spring = "jellySpring", style = "popin 80%" })
    hl.animation({ leaf = "layersOut",         enabled = true,  speed = 3.4,  bezier = "outCubic",    style = "popin 85%" })

    -- 4. Ao Alternar Workspaces
    hl.animation({ leaf = "workspaces",        enabled = true,  speed = 6.2,  spring = "workspaceJelly", style = "slide" })
    hl.animation({ leaf = "workspacesIn",      enabled = true,  speed = 6.2,  spring = "workspaceJelly", style = "slide" })
    hl.animation({ leaf = "workspacesOut",     enabled = true,  speed = 5.2,  bezier = "outCubic",       style = "slide" })
    hl.animation({ leaf = "specialWorkspace",  enabled = true,  speed = 5.5,  spring = "workspaceJelly", style = "slidevert" })

    hl.animation({ leaf = "zoomFactor",        enabled = true,  speed = 7.0,  bezier = "quick" })
end

return M
