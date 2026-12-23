#pragma once

#include <hyprland/src/plugins/PluginAPI.hpp>
#include <hyprland/src/render/Texture.hpp>
#include <hyprland/src/config/values/types/BoolValue.hpp>
#include <hyprland/src/config/values/types/IntValue.hpp>
#include <hyprland/src/config/values/types/StringValue.hpp>
#include <hyprland/src/config/values/types/ColorValue.hpp>
#include <hyprland/src/config/values/types/FontWeightValue.hpp>

#include <optional>

inline HANDLE PHANDLE = nullptr;

struct SHyprButton {
    std::string          cmd     = "";
    bool                 userfg  = false;
    CHyprColor           fgcol   = CHyprColor(0, 0, 0, 0);
    CHyprColor           bgcol   = CHyprColor(0, 0, 0, 0);
    float                size    = 10;
    std::string          icon    = "";
    SP<Render::ITexture> iconTex;
    std::optional<float> m_fIconScale;
};

class CHyprBar;
class CHyprBarShadow;
class CSnapPreviewController;

struct SGlobalState {
    std::vector<SHyprButton>        buttons;
    std::vector<WP<CHyprBar>>       bars;
    std::vector<WP<CHyprBarShadow>> shadows;
    UP<CSnapPreviewController>      snapPreview;
    CHyprSignalListener             floatRaiseMouseListener;
    CHyprSignalListener             outerResizeMoveListener;
    CHyprSignalListener             windowActiveZOrderListener;
    CFunctionHook*                  renderWorkspaceWindowsHook = nullptr;
    CFunctionHook*                  renderWindowHook           = nullptr;
    CFunctionHook*                  windowAtHook               = nullptr;
    bool                            outerResizeDragging      = false;
    bool                            outerResizeCursorActive  = false;
    std::string                     outerResizeCursorName;

    // Cache escalar de alta frequência (evita dereferenciar SP<CConfigValue> em loops de mouse/render)
    bool                            cachedEnabled        = true;
    bool                            cachedIconOnHover    = false;
    bool                            cachedButtonsOnHover = false;
    bool                            cachedButtonsRight   = true;
    int                             cachedBarHeight      = 29;
    int                             cachedBarFrameSize   = 5;
    uint32_t                  nobarRuleIdx      = 0;
    uint32_t                  barColorRuleIdx   = 0;
    uint32_t                  titleColorRuleIdx = 0;

    struct {
        SP<Render::ITexture> specTopTex;
        SP<Render::ITexture> specBotTex;
        uint64_t             specTopKey = 0;
        uint64_t             specBotKey = 0;
    } glassCache;

    struct {
        SP<Config::Values::CColorValue>      barColor, textColor, inactiveButtonColor;
        SP<Config::Values::CColorValue>      barGlassRimColor, barGlassRimInactiveColor, barGlassSheenColor, barGlassSpecularTop, barGlassSpecularBottom;
        SP<Config::Values::CColorValue>      barShadowContactColor, barShadowDiffuseColor;
        SP<Config::Values::CColorValue>      snapPreviewColor;
        SP<Config::Values::CIntValue>        barHeight;
        SP<Config::Values::CIntValue>        barFrameSize;
        SP<Config::Values::CIntValue>        barTextSize;
        SP<Config::Values::CFontWeightValue> barTextWeight;
        SP<Config::Values::CIntValue>        barPadding;
        SP<Config::Values::CIntValue>        barButtonPadding;
        SP<Config::Values::CBoolValue>       barBlur, barTitleEnabled, barPartOfWindow, barPrecedenceOverBorder, enabled, iconOnHover, buttonsOnHover;
        SP<Config::Values::CStringValue>     barTextFont, barTextAlign, barButtonsAlignment, onDoubleClick;
    } config;
};

inline UP<SGlobalState> g_pGlobalState;
