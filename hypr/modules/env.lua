-- =============================================================================
-- modules/env.lua — Variáveis de ambiente Wayland, Qt6, Cursores e GPU (Intel/NVIDIA/AMD)
-- =============================================================================

local M = {}

local function hasGpuVendor(targetVendor)
    for idx = 0, 3 do
        local f = io.open("/sys/class/drm/card" .. idx .. "/device/vendor", "r")
        if f then
            local vendor = (f:read("*l") or ""):lower()
            f:close()
            if vendor:find(targetVendor, 1, true) then
                return true
            end
        end
    end
    return false
end

function M.setup(ctx)
    local cursorTheme = ctx.resolveActiveCursorTheme()
    ctx.cursorTheme = cursorTheme

    local currentPath = os.getenv("PATH") or "/usr/local/bin:/usr/bin:/bin"
    local userBin = ctx.userHome .. "/.local/bin"
    if not (":" .. currentPath .. ":"):find(":" .. userBin .. ":", 1, true) then
        hl.env("PATH", userBin .. ":" .. currentPath)
    end
    hl.env("XCURSOR_THEME", cursorTheme)
    hl.env("HYPRCURSOR_THEME", cursorTheme)
    hl.env("XCURSOR_SIZE", "24")
    hl.env("HYPRCURSOR_SIZE", "24")
    hl.env("XDG_DATA_DIRS", ctx.userHome .. "/.local/share:/usr/local/share:/usr/share")
    hl.env("LD_LIBRARY_PATH", ctx.userHome .. "/.local/lib")
    hl.env("QT_PLUGIN_PATH", ctx.userHome .. "/.local/lib/qt6/plugins:/usr/lib/x86_64-linux-gnu/qt6/plugins:/usr/lib/qt6/plugins:/usr/lib64/qt6/plugins")
    hl.env("QT_QPA_PLATFORM", "wayland;xcb")
    hl.env("QT_WAYLAND_DISABLE_WINDOWDECORATION", "1")
    hl.env("QT_QPA_PLATFORMTHEME", "kde")
    hl.env("QSG_RHI_BACKEND", "opengl")
    hl.env("QML_DISABLE_DISTANCEFIELD", "1")
    hl.env("ELECTRON_OZONE_PLATFORM_HINT", "auto")

    local hasIntel  = hasGpuVendor("0x8086")
    local hasAmd    = hasGpuVendor("0x1002")
    local hasNvidia = hasGpuVendor("0x10de")

    if hasNvidia and not hasIntel and not hasAmd then
        hl.env("LIBVA_DRIVER_NAME", "nvidia")
        hl.env("__GLX_VENDOR_LIBRARY_NAME", "nvidia")
        hl.env("GBM_BACKEND", "nvidia-drm")
        hl.env("NVD_BACKEND", "direct")
        local nvidiaEgl = ctx.firstExistingPath({
            "/usr/share/glvnd/egl_vendor.d/10_nvidia.json",
        })
        if nvidiaEgl then
            hl.env("__EGL_VENDOR_LIBRARY_FILENAMES", nvidiaEgl)
        end
    elseif hasIntel and not hasNvidia then
        hl.env("MESA_LOADER_DRIVER_OVERRIDE", "iris")
        if ctx.firstExistingPath({
            "/usr/lib/x86_64-linux-gnu/dri/iHD_drv_video.so",
            "/usr/lib/dri/iHD_drv_video.so",
            "/usr/lib64/dri/iHD_drv_video.so",
        }) then
            hl.env("LIBVA_DRIVER_NAME", "iHD")
        end
    elseif hasAmd and not hasNvidia then
        if ctx.firstExistingPath({
            "/usr/lib/x86_64-linux-gnu/dri/radeonsi_drv_video.so",
            "/usr/lib/dri/radeonsi_drv_video.so",
            "/usr/lib64/dri/radeonsi_drv_video.so",
        }) then
            hl.env("LIBVA_DRIVER_NAME", "radeonsi")
        end
    end
end

return M
