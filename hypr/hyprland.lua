-- =============================================================================
-- hyprland.lua — Ponto de entrada modular da configuração Hyprland (Lua ABI)
-- =============================================================================

local function resolveConfigDir()
    local info = debug and debug.getinfo and debug.getinfo(1, "S")
    local src = info and info.source
    if type(src) == "string" and src:sub(1, 1) == "@" then
        local dir = src:sub(2):match("^(.*)/[^/]+$")
        if dir and dir ~= "" then
            return dir
        end
    end
    return (os.getenv("HOME") or "") .. "/.config/hypr"
end

local modulesDir = resolveConfigDir() .. "/modules"

local function importModule(name)
    return dofile(modulesDir .. "/" .. name .. ".lua")
end

local ctx = importModule("context").new()

local loadOrder = {
    "monitors",
    "env",
    "autostart",
    "appearance",
    "hyprbars",
    "animations",
    "misc",
    "input",
    "workspaces",
    "keybindings",
    "lid",
    "rules",
}

for _, modName in ipairs(loadOrder) do
    importModule(modName).setup(ctx)
end
