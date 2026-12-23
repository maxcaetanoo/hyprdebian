#define WLR_USE_UNSTABLE

#include <unistd.h>

#include <any>
#include <hyprland/src/Compositor.hpp>
#include <hyprland/src/desktop/view/window/Window.hpp>
#include <hyprland/src/desktop/view/window/WindowPresentation.hpp>
#include <hyprland/src/desktop/state/FocusState.hpp>
#include <hyprland/src/desktop/state/ViewHitTester.hpp>
#include <hyprland/src/desktop/state/WindowState.hpp>
#include <hyprland/src/managers/SeatManager.hpp>
#include <hyprland/src/managers/fullscreen/FullscreenController.hpp>
#include <hyprland/src/managers/input/InputManager.hpp>
#include <hyprland/src/layout/LayoutManager.hpp>
#include <hyprland/src/pointer/cursor/CursorShapeOverrideController.hpp>
#include <hyprland/src/protocols/LayerShell.hpp>
#include <hyprland/src/config/ConfigManager.hpp>
#include <linux/input-event-codes.h>
#include <hyprland/src/render/Renderer.hpp>
#include <hyprland/src/render/WindowRenderPresentation.hpp>
#include <hyprland/src/render/scene/SceneSelection.hpp>
#include <hyprland/src/event/EventBus.hpp>
#include <hyprland/src/desktop/rule/windowRule/WindowRuleEffectContainer.hpp>
#include <hyprland/src/config/lua/bindings/LuaBindingsInternal.hpp>
#include <hyprland/src/config/lua/types/LuaConfigColor.hpp>
#include <hyprland/src/state/MonitorState.hpp>

#include <algorithm>

#include "barDeco.hpp"
#include "globals.hpp"
#include "snapPreview.hpp"

extern "C" {
#include <lua.h>
#include <lauxlib.h>
}

// Do NOT change this function.
APICALL EXPORT std::string PLUGIN_API_VERSION() {
    return HYPRLAND_API_VERSION;
}

static void onNewWindow(PHLWINDOW window) {
    if (true) {
        if (std::ranges::any_of(window->presentation().decorations(), [](const auto& d) { return d->getDisplayName() == "Hyprbar"; }))
            return;

        auto bar = Hyprutils::Memory::makeShared<CHyprBar>(window);
        g_pGlobalState->bars.emplace_back(bar);
        bar->m_self = bar;

        auto shadow = Hyprutils::Memory::makeShared<CHyprBarShadow>(window, bar);
        g_pGlobalState->shadows.emplace_back(shadow);
        shadow->m_self = shadow;

        HyprlandAPI::addWindowDecoration(PHANDLE, window, std::move(shadow));
        HyprlandAPI::addWindowDecoration(PHANDLE, window, std::move(bar));
    }
}

static void onPreConfigReload() {
    g_pGlobalState->buttons.clear();
    g_pGlobalState->glassCache.specTopTex = nullptr;
    g_pGlobalState->glassCache.specBotTex = nullptr;
    g_pGlobalState->glassCache.specTopKey = 0;
    g_pGlobalState->glassCache.specBotKey = 0;
}

static void refreshScalarConfigCache() {
    if (!g_pGlobalState)
        return;
    g_pGlobalState->cachedEnabled        = g_pGlobalState->config.enabled ? g_pGlobalState->config.enabled->value() : true;
    g_pGlobalState->cachedIconOnHover    = g_pGlobalState->config.iconOnHover ? g_pGlobalState->config.iconOnHover->value() : false;
    g_pGlobalState->cachedButtonsOnHover = g_pGlobalState->config.buttonsOnHover ? g_pGlobalState->config.buttonsOnHover->value() : false;
    g_pGlobalState->cachedButtonsRight   = g_pGlobalState->config.barButtonsAlignment ? (g_pGlobalState->config.barButtonsAlignment->value() != "left") : true;
    g_pGlobalState->cachedBarHeight      = g_pGlobalState->config.barHeight ? sc<int>(std::max<int64_t>(0, g_pGlobalState->config.barHeight->value())) : 29;
    g_pGlobalState->cachedBarFrameSize   = g_pGlobalState->config.barFrameSize ? sc<int>(std::max<int64_t>(0, g_pGlobalState->config.barFrameSize->value())) : 5;
}

static void onConfigReloaded() {
    refreshScalarConfigCache();
    for (auto& b : g_pGlobalState->bars) {
        if (!b)
            continue;

        b->onConfigReloaded();
    }
    for (auto& s : g_pGlobalState->shadows) {
        if (!s)
            continue;

        s->onConfigReloaded();
    }
}

static void onUpdateWindowRules(PHLWINDOW window) {
    const auto BARIT = std::find_if(g_pGlobalState->bars.begin(), g_pGlobalState->bars.end(), [window](const auto& bar) { return bar && bar->getOwner() == window; });

    if (BARIT == g_pGlobalState->bars.end())
        return;

    (*BARIT)->updateRules();

    const auto SHADIT = std::find_if(g_pGlobalState->shadows.begin(), g_pGlobalState->shadows.end(), [window](const auto& sh) { return sh && sh->getOwner() == window; });
    if (SHADIT != g_pGlobalState->shadows.end())
        (*SHADIT)->updateRules();

    window->updateWindowData();
}

int newLuaButton(lua_State* L) {
    if (!lua_istable(L, 1))
        return Config::Lua::Bindings::Internal::configError(L, "add_button: expected a table { bg_color, fg_color, size, icon, action }");

    SHyprButton button;

    {
        Hyprutils::Utils::CScopeGuard x([L] { lua_pop(L, 1); });

        lua_getfield(L, 1, "bg_color");

        Config::Lua::CLuaConfigColor parser(0);
        auto                         err = parser.parse(L);
        if (err.errorCode != Config::Lua::PARSE_ERROR_OK)
            return Config::Lua::Bindings::Internal::configError(L, "add_button: failed to parse bg_color");

        button.bgcol = parser.parsed();
    }

    {
        Hyprutils::Utils::CScopeGuard x([L] { lua_pop(L, 1); });

        lua_getfield(L, 1, "fg_color");

        Config::Lua::CLuaConfigColor parser(0);
        auto                         err = parser.parse(L);
        if (err.errorCode != Config::Lua::PARSE_ERROR_OK)
            return Config::Lua::Bindings::Internal::configError(L, "add_button: failed to parse fg_color");

        button.userfg = true;
        button.fgcol = parser.parsed();
    }

    {
        Hyprutils::Utils::CScopeGuard x([L] { lua_pop(L, 1); });

        lua_getfield(L, 1, "size");

        if (!lua_isnumber(L, -1))
            return Config::Lua::Bindings::Internal::configError(L, "add_button: size must be an integer");

        button.size = lua_tointeger(L, -1);
    }

    {
        Hyprutils::Utils::CScopeGuard x([L] { lua_pop(L, 1); });

        lua_getfield(L, 1, "icon");

        if (!lua_isstring(L, -1))
            return Config::Lua::Bindings::Internal::configError(L, "add_button: icon must be a string");

        button.icon = lua_tostring(L, -1);
    }

    {
        Hyprutils::Utils::CScopeGuard x([L] { lua_pop(L, 1); });

        lua_getfield(L, 1, "action");

        if (!lua_isstring(L, -1))
            return Config::Lua::Bindings::Internal::configError(L, "add_button: action must be a string");

        button.cmd = lua_tostring(L, -1);
    }

    g_pGlobalState->buttons.push_back(std::move(button));

    for (auto& b : g_pGlobalState->bars) {
        b->m_bButtonsDirty = true;
    }

    return 0;
}

int setLuaTitle(lua_State* L) {
    const auto WINDOW = Config::Lua::Bindings::Internal::windowFromLuaSelectorOrObject(L, 1, "hl.plugin.hyprbars.set_title");
    if (!WINDOW)
        return Config::Lua::Bindings::Internal::configError(L, "hl.plugin.hyprbars.set_title: expected a window");

    const auto BARIT = std::ranges::find_if(g_pGlobalState->bars, [&WINDOW](const auto& bar) { return bar && bar->getOwner() == WINDOW; });
    if (BARIT == g_pGlobalState->bars.end())
        return Config::Lua::Bindings::Internal::configError(L, "hl.plugin.hyprbars.set_title: the window has no bar");

    (*BARIT)->setTitle(lua_isnoneornil(L, 2) ? std::nullopt : std::optional<std::string>{luaL_checkstring(L, 2)});
    return 0;
}

struct SOuterRimHit {
    PHLWINDOW           window;
    Layout::eRectCorner corner = Layout::CORNER_NONE;
};

static std::string cursorNameForCorner(Layout::eRectCorner c) {
    switch (c) {
        case Layout::CORNER_TOPLEFT: return "nw-resize";
        case Layout::CORNER_TOPRIGHT: return "ne-resize";
        case Layout::CORNER_BOTTOMLEFT: return "sw-resize";
        case Layout::CORNER_BOTTOMRIGHT: return "se-resize";
        case Layout::CORNER_TOP: return "n-resize";
        case Layout::CORNER_BOTTOM: return "s-resize";
        case Layout::CORNER_LEFT: return "w-resize";
        case Layout::CORNER_RIGHT: return "e-resize";
        default: return "";
    }
}

static void setOuterResizeCursor(const std::string& shape) {
    if (!g_pGlobalState || !Pointer::Cursor::overrideController)
        return;

    if (shape.empty()) {
        if (g_pGlobalState->outerResizeCursorActive) {
            Pointer::Cursor::overrideController->unsetOverride(Pointer::Cursor::CURSOR_OVERRIDE_WINDOW_EDGE);
            g_pGlobalState->outerResizeCursorActive = false;
            g_pGlobalState->outerResizeCursorName.clear();
        }
        return;
    }

    if (!g_pGlobalState->outerResizeCursorActive || g_pGlobalState->outerResizeCursorName != shape) {
        Pointer::Cursor::overrideController->setOverride(shape, Pointer::Cursor::CURSOR_OVERRIDE_WINDOW_EDGE);
        g_pGlobalState->outerResizeCursorActive = true;
        g_pGlobalState->outerResizeCursorName   = shape;
    }
}

static bool hasVisibleHyprbar(const PHLWINDOW& w) {
    if (!g_pGlobalState || !g_pGlobalState->config.enabled->value())
        return false;
    for (const auto& weakBar : g_pGlobalState->bars) {
        const auto bar = weakBar.lock();
        if (bar && bar->getOwner() == w)
            return !bar->isHidden();
    }
    return false;
}

static PHLMONITOR monitorAtPoint(const Vector2D& p) {
    if (State::monitorState()) {
        for (const auto& m : State::monitorState()->monitors()) {
            if (!m)
                continue;
            if (p.x >= m->m_position.x && p.x < m->m_position.x + m->m_size.x &&
                p.y >= m->m_position.y && p.y < m->m_position.y + m->m_size.y) {
                return m;
            }
        }
    }
    return Desktop::focusState() ? Desktop::focusState()->monitor() : nullptr;
}

static SOuterRimHit findOuterRimHit(const Vector2D& mouse) {
    if (!g_pGlobalState || !Desktop::viewState() || !Desktop::windowState())
        return {};

    const auto PMONITOR = monitorAtPoint(mouse);
    if (!PMONITOR)
        return {};

    const auto activeWs = PMONITOR->m_activeSpecialWorkspace ? PMONITOR->m_activeSpecialWorkspace : PMONITOR->m_activeWorkspace;
    if (!activeWs)
        return {};

    const auto& allWins    = Desktop::windowState()->windows();
    int         tiledCount = 0;
    for (const auto& w : allWins) {
        if (w && validMapped(w) && !w->isHidden() && w->m_workspace == activeWs && !w->isFloating())
            tiledCount++;
    }

    const bool   barsEnabled = g_pGlobalState->cachedEnabled;
    const double cfgBarH     = barsEnabled ? sc<double>(g_pGlobalState->cachedBarHeight) : 0.0;
    const double cfgFrame    = barsEnabled ? sc<double>(g_pGlobalState->cachedBarFrameSize) : 0.0;

    constexpr double kOuterPad   = 6.0;
    constexpr double kTopRimIn   = 5.0;  // Estritamente acima dos botões (y = 6..22) e da área de arraste da barra
    constexpr double kCornerSpan = 16.0;

    auto inspectWindow = [&](const PHLWINDOW& w, Layout::eRectCorner& outCorner) -> int {
        if (!w || !validMapped(w) || w->isHidden())
            return 0;

        const bool isPinned = (w->m_state & Desktop::View::WINDOW_STATE_PINNED) != Desktop::View::WINDOW_STATE_NONE;
        if (isPinned) {
            if (w->m_monitor.lock() != PMONITOR)
                return 0;
        } else if (w->m_workspace != activeWs) {
            return 0;
        }

        const Vector2D wsOff    = (w->m_workspace && !isPinned) ? w->m_workspace->m_renderOffset->value() : Vector2D{};
        const Vector2D floatOff = w->presentation().floatingOffset();
        const Vector2D winPos   = w->position(Desktop::View::IGeometric::GEOMETRIC_CURRENT) + wsOff + floatOff;
        const Vector2D winSize  = w->size(Desktop::View::IGeometric::GEOMETRIC_CURRENT);

        if (winSize.x < 40.0 || winSize.y < 40.0)
            return 0;

        // Rejeição aritmética ultrarrápida (< 5ns) usando o limite externo máximo antes de consultar regras/barras
        if (mouse.x < winPos.x - cfgFrame - kOuterPad || mouse.x > winPos.x + winSize.x + cfgFrame + kOuterPad ||
            mouse.y < winPos.y - cfgBarH - kOuterPad || mouse.y > winPos.y + winSize.y + cfgFrame + kOuterPad) {
            return 0;
        }

        const bool   barVisible  = barsEnabled && hasVisibleHyprbar(w);
        const double barH        = barVisible ? cfgBarH : 0.0;
        const double frame       = barVisible ? cfgFrame : 0.0;
        const double outerLeft   = winPos.x - frame;
        const double outerTop    = winPos.y - barH;
        const double outerRight  = winPos.x + winSize.x + frame;
        const double outerBottom = winPos.y + winSize.y + frame;

        if (Fullscreen::controller() && Fullscreen::controller()->isFullscreen(w)) {
            if (mouse.x >= outerLeft && mouse.x <= outerRight && mouse.y >= outerTop && mouse.y <= outerBottom)
                return 1;
            return 0;
        }

        // Interior da janela + corpo seguro da barra de título (botões e arraste): nunca captura resize e bloqueia janelas abaixo
        const double safeTop = outerTop + (barH > 0.0 ? kTopRimIn : 0.0);
        if (mouse.x > winPos.x && mouse.x < winPos.x + winSize.x && mouse.y > safeTop && mouse.y < winPos.y + winSize.y)
            return 1;

        // Janela única em tiling ocupa a tela toda: evita cursor de resize inútil nas margens externas do monitor
        if (!w->isFloating() && tiledCount < 2) {
            if (mouse.x >= outerLeft && mouse.x <= outerRight && mouse.y >= outerTop && mouse.y <= outerBottom)
                return 1;
            return 0;
        }

        if (mouse.x < outerLeft - kOuterPad || mouse.x > outerRight + kOuterPad || mouse.y < outerTop - kOuterPad || mouse.y > outerBottom + kOuterPad)
            return 0;

        const double sideIn    = std::max(5.0, frame);
        const bool   hitTop    = (mouse.y >= outerTop - kOuterPad && mouse.y <= outerTop + kTopRimIn);
        const bool   hitBottom = (mouse.y >= outerBottom - sideIn && mouse.y <= outerBottom + kOuterPad);
        const bool   hitLeft   = (mouse.x >= outerLeft - kOuterPad && mouse.x <= outerLeft + sideIn);
        const bool   hitRight  = (mouse.x >= outerRight - sideIn && mouse.x <= outerRight + kOuterPad);

        if (!(hitTop || hitBottom || hitLeft || hitRight))
            return 1;

        const bool nearTop    = (mouse.y <= outerTop + kCornerSpan);
        const bool nearBottom = (mouse.y >= outerBottom - kCornerSpan);
        const bool nearLeft   = (mouse.x <= outerLeft + kCornerSpan);
        const bool nearRight  = (mouse.x >= outerRight - kCornerSpan);

        uint8_t mask = 0;
        if (hitTop || ((hitLeft || hitRight) && nearTop))
            mask |= Layout::CORNER_TOP;
        if (hitBottom || ((hitLeft || hitRight) && nearBottom))
            mask |= Layout::CORNER_BOTTOM;
        if (hitLeft || ((hitTop || hitBottom) && nearLeft))
            mask |= Layout::CORNER_LEFT;
        if (hitRight || ((hitTop || hitBottom) && nearRight))
            mask |= Layout::CORNER_RIGHT;

        if (mask == 0)
            return 1;

        outCorner = sc<Layout::eRectCorner>(mask);
        return 2;
    };

    // Ordem visual real (Z-order unificado): fixadas (PiP) primeiro, depois janelas normais (tiling + flutuantes) do topo para baixo
    for (int pass = 0; pass < 2; ++pass) {
        const bool wantPinned = (pass == 0);
        for (auto it = allWins.rbegin(); it != allWins.rend(); ++it) {
            const auto& w = *it;
            if (!w)
                continue;

            const bool isPinned = (w->m_state & Desktop::View::WINDOW_STATE_PINNED) != Desktop::View::WINDOW_STATE_NONE;
            if (isPinned != wantPinned)
                continue;

            Layout::eRectCorner corner = Layout::CORNER_NONE;
            const int           res    = inspectWindow(w, corner);
            if (res == 1)
                return {};
            if (res == 2) {
                // Só consulta superfícies layer-shell (Top/Overlay) no raro caso (<1%) em que o cursor está na borda externa
                Desktop::CViewHitTester hitTester{*Desktop::viewState()};
                PHLLS                   foundSurface = nullptr;
                Vector2D                surfaceCoords;
                hitTester.layerSurfaceAt(mouse, &PMONITOR->m_layerSurfaceLayers[ZWLR_LAYER_SHELL_V1_LAYER_TOP], &surfaceCoords, &foundSurface);
                if (foundSurface)
                    return {};
                hitTester.layerSurfaceAt(mouse, &PMONITOR->m_layerSurfaceLayers[ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY], &surfaceCoords, &foundSurface);
                if (foundSurface)
                    return {};
                return {w, corner};
            }
        }
    }

    return {};
}

// =============================================================================
// Z-Order Unificado Estilo Windows (Janelas em Tiling podem ficar ACIMA de Flutuantes)
// =============================================================================

static bool isWindowPinned(const PHLWINDOW& w) {
    return w && (w->m_state & Desktop::View::WINDOW_STATE_PINNED) != Desktop::View::WINDOW_STATE_NONE;
}

static size_t windowZIndex(const PHLWINDOW& target) {
    if (!target || !Desktop::windowState())
        return 0;

    const auto& wins = Desktop::windowState()->windows();
    for (size_t i = 0; i < wins.size(); ++i) {
        if (wins[i] == target)
            return i + 1;
    }
    return 0;
}

static void raiseWindowInUnifiedZOrder(const PHLWINDOW& w) {
    if (!w || !validMapped(w) || isWindowPinned(w) || !Desktop::windowState())
        return;

    const auto& wins          = Desktop::windowState()->windows();
    bool        alreadyAtTop  = false;
    for (auto it = wins.rbegin(); it != wins.rend(); ++it) {
        const auto& cand = *it;
        if (!cand || !validMapped(cand) || cand->isHidden() || isWindowPinned(cand))
            continue;
        if (cand->m_workspace != w->m_workspace)
            continue;
        alreadyAtTop = (cand == w);
        break;
    }

    if (!alreadyAtTop) {
        Desktop::windowState()->raise(w);
        if (const auto PMONITOR = w->m_monitor.lock(); PMONITOR && g_pHyprRenderer)
            g_pHyprRenderer->damageMonitor(PMONITOR);
    }
}

struct SDeferredRenderCall {
    PHLWINDOW                         window;
    PHLMONITOR                        monitor;
    Render::SWindowRenderPresentation presentation;
    bool                              decoration     = true;
    Render::eRenderPassMode           passMode       = Render::RENDER_PASS_ALL;
    bool                              ignorePosition = false;
    bool                              standalone     = false;
    bool                              isPinned       = false;
    bool                              isPopupPass    = false;
    size_t                            zIndex         = 0;
};

static bool                                   g_deferRenderActive = false;
static std::vector<Desktop::View::CWindow*>   g_deferredWindowSet;
static std::vector<SDeferredRenderCall>       g_deferredRenderCalls;

using origRenderWorkspaceWindowsFn = void (*)(Render::IHyprRenderer*, Render::CRenderContext&, PHLMONITOR, PHLWORKSPACE, const Time::steady_tp&, Render::eSceneMode);
using origRenderWindowFn = void (*)(Render::IHyprRenderer*, Render::CRenderContext&, PHLWINDOW, PHLMONITOR, const Render::SWindowRenderPresentation&, const Time::steady_tp&, bool,
                                    Render::eRenderPassMode, bool, bool);
using origWindowAtInternalFn = PHLWINDOW (*)(const Desktop::CViewHitTester*, const Vector2D&, uint16_t, PHLWINDOW, PHLWORKSPACE);

static void hkRenderWindow(Render::IHyprRenderer* thisptr, Render::CRenderContext& ctx, PHLWINDOW pWindow, PHLMONITOR pMonitor,
                           const Render::SWindowRenderPresentation& presentation, const Time::steady_tp& now, bool decoration, Render::eRenderPassMode passMode,
                           bool ignorePosition, bool standalone) {
    if (g_deferRenderActive && pWindow && std::ranges::find(g_deferredWindowSet, pWindow.get()) != g_deferredWindowSet.end()) {
        g_deferredRenderCalls.push_back(SDeferredRenderCall{
            .window         = pWindow,
            .monitor        = pMonitor,
            .presentation   = presentation,
            .decoration     = decoration,
            .passMode       = passMode,
            .ignorePosition = ignorePosition,
            .standalone     = standalone,
            .isPinned       = isWindowPinned(pWindow),
            .isPopupPass    = (passMode == Render::RENDER_PASS_POPUP),
            .zIndex         = windowZIndex(pWindow),
        });
        return;
    }

    auto orig = reinterpret_cast<origRenderWindowFn>(g_pGlobalState->renderWindowHook->m_original);
    orig(thisptr, ctx, pWindow, pMonitor, presentation, now, decoration, passMode, ignorePosition, standalone);
}

static void hkRenderWorkspaceWindows(Render::IHyprRenderer* thisptr, Render::CRenderContext& ctx, PHLMONITOR pMonitor, PHLWORKSPACE pWorkspace, const Time::steady_tp& now,
                                     Render::eSceneMode mode) {
    auto origWs = reinterpret_cast<origRenderWorkspaceWindowsFn>(g_pGlobalState->renderWorkspaceWindowsHook->m_original);

    if (g_deferRenderActive || !g_pGlobalState || !pMonitor || !pWorkspace || pWorkspace->type() == Workspace::eWorkspaceType::SPECIAL || !Desktop::windowState() ||
        !g_pGlobalState->renderWindowHook) {
        origWs(thisptr, ctx, pMonitor, pWorkspace, now, mode);
        return;
    }

    if (Fullscreen::controller() && Fullscreen::controller()->hasFullscreen(pWorkspace)) {
        origWs(thisptr, ctx, pMonitor, pWorkspace, now, mode);
        return;
    }

    const auto& wins                  = Desktop::windowState()->windows();
    bool        seenNormalFloat       = false;
    size_t      firstElevatedTiledIdx = wins.size();

    for (size_t i = 0; i < wins.size(); ++i) {
        const auto& w = wins[i];
        if (!w || !validMapped(w) || w->isHidden() || isWindowPinned(w) || w->m_workspace != pWorkspace)
            continue;
        if (w->isFloating()) {
            seenNormalFloat = true;
        } else if (seenNormalFloat) {
            firstElevatedTiledIdx = i;
            break;
        }
    }

    if (firstElevatedTiledIdx >= wins.size()) {
        origWs(thisptr, ctx, pMonitor, pWorkspace, now, mode);
        return;
    }

    g_deferredWindowSet.clear();
    g_deferredRenderCalls.clear();
    if (g_deferredWindowSet.capacity() < 16)
        g_deferredWindowSet.reserve(16);
    if (g_deferredRenderCalls.capacity() < 16)
        g_deferredRenderCalls.reserve(16);

    for (size_t i = firstElevatedTiledIdx; i < wins.size(); ++i) {
        const auto& w = wins[i];
        if (!w || !validMapped(w) || w->isHidden() || isWindowPinned(w))
            continue;
        if (w->m_workspace == pWorkspace)
            g_deferredWindowSet.push_back(w.get());
    }
    for (const auto& w : wins) {
        if (w && validMapped(w) && !w->isHidden() && isWindowPinned(w) && w->m_monitor.lock() == pMonitor)
            g_deferredWindowSet.push_back(w.get());
    }

    g_deferRenderActive = true;
    Hyprutils::Utils::CScopeGuard guard([] {
        g_deferRenderActive = false;
        g_deferredWindowSet.clear();
        g_deferredRenderCalls.clear();
    });

    origWs(thisptr, ctx, pMonitor, pWorkspace, now, mode);
    g_deferRenderActive = false;

    if (!g_deferredRenderCalls.empty()) {
        std::stable_sort(g_deferredRenderCalls.begin(), g_deferredRenderCalls.end(), [](const SDeferredRenderCall& a, const SDeferredRenderCall& b) {
            if (a.isPinned != b.isPinned)
                return !a.isPinned && b.isPinned;
            if (a.isPopupPass != b.isPopupPass)
                return !a.isPopupPass && b.isPopupPass;
            return a.zIndex < b.zIndex;
        });

        auto origWin = reinterpret_cast<origRenderWindowFn>(g_pGlobalState->renderWindowHook->m_original);
        for (const auto& call : g_deferredRenderCalls) {
            origWin(thisptr, ctx, call.window, call.monitor, call.presentation, now, call.decoration, call.passMode, call.ignorePosition, call.standalone);
        }
    }
}

static PHLWINDOW findCoveringTiledWindow(const PHLWINDOW& floatingWin, const Vector2D& pos, const PHLWINDOW& ignoreWindow) {
    if (!floatingWin || !floatingWin->m_workspace || !Desktop::windowState() || !g_pGlobalState)
        return nullptr;

    const size_t floatZ  = windowZIndex(floatingWin);
    const double cfgBarH = sc<double>(g_pGlobalState->cachedBarHeight);
    const double cfgFrm  = sc<double>(g_pGlobalState->cachedBarFrameSize);
    const auto&  wins    = Desktop::windowState()->windows();

    // Percorre do topo para baixo no Z-order real: qualquer janela em tiling acima da flutuante
    // cuja área visível (incluindo barra e moldura hyprbar) cubra `pos` oclui totalmente a flutuante atrás dela
    for (auto it = wins.rbegin(); it != wins.rend(); ++it) {
        const auto& w = *it;
        if (!w || w == floatingWin || w == ignoreWindow)
            continue;
        if (!validMapped(w) || w->isHidden() || w->isFloating() || isWindowPinned(w))
            continue;
        if (w->m_workspace != floatingWin->m_workspace)
            continue;
        if (windowZIndex(w) <= floatZ)
            break;

        const bool     barVis  = hasVisibleHyprbar(w);
        const double   barH    = barVis ? cfgBarH : 0.0;
        const double   frame   = barVis ? cfgFrm : 0.0;
        const Vector2D wsOff   = w->m_workspace ? w->m_workspace->m_renderOffset->value() : Vector2D{};
        const Vector2D winPos  = w->position(Desktop::View::IGeometric::GEOMETRIC_CURRENT) + wsOff;
        const Vector2D winSize = w->size(Desktop::View::IGeometric::GEOMETRIC_CURRENT);

        if (pos.x >= winPos.x - frame && pos.x <= winPos.x + winSize.x + frame &&
            pos.y >= winPos.y - barH && pos.y <= winPos.y + winSize.y + frame) {
            return w;
        }
    }

    return nullptr;
}

static PHLWINDOW hkWindowAtInternal(const Desktop::CViewHitTester* thisptr, const Vector2D& pos, uint16_t properties, PHLWINDOW ignoreWindow, PHLWORKSPACE workspace) {
    auto      orig = reinterpret_cast<origWindowAtInternalFn>(g_pGlobalState->windowAtHook->m_original);
    PHLWINDOW res  = orig(thisptr, pos, properties, ignoreWindow, workspace);

    if (!res || !res->isFloating() || isWindowPinned(res))
        return res;

    if (!res->m_workspace || res->m_workspace->type() == Workspace::eWorkspaceType::SPECIAL)
        return res;

    // Impede que hover, scroll ou cliques atravessem uma janela em tiling para atingir flutuantes ocultas atrás dela
    if (const PHLWINDOW coveringTiled = findCoveringTiledWindow(res, pos, ignoreWindow)) {
        if (properties & Desktop::View::FLOATING_ONLY)
            return nullptr;
        return coveringTiled;
    }

    return res;
}

static void onWindowActiveZOrder(PHLWINDOW w, Desktop::eFocusReason reason) {
    // No modo follow_mouse = 1, apenas posicionar o cursor seleciona/foca a janela visível,
    // mas NUNCA altera o Z-order (preservando flutuantes à frente ou atrás das janelas em tiling).
    // O Z-order só muda em ações explícitas (clique, Alt+Tab, Super+Tab, atalhos ou abertura).
    if (reason & (Desktop::FOCUS_REASON_FFM | Desktop::FOCUS_REASON_WORKSPACE_CHANGE))
        return;
    raiseWindowInUnifiedZOrder(w);
}

static void installUnifiedZOrderHooks() {
    auto matchWs = HyprlandAPI::findFunctionsByName(PHANDLE, "renderWorkspaceWindows");
    for (const auto& m : matchWs) {
        if (m.demangled.find("eSceneMode") != std::string::npos) {
            g_pGlobalState->renderWorkspaceWindowsHook = HyprlandAPI::createFunctionHook(PHANDLE, m.address, reinterpret_cast<void*>(&hkRenderWorkspaceWindows));
            if (g_pGlobalState->renderWorkspaceWindowsHook)
                g_pGlobalState->renderWorkspaceWindowsHook->hook();
            break;
        }
    }

    auto matchWin = HyprlandAPI::findFunctionsByName(PHANDLE, "renderWindow");
    for (const auto& m : matchWin) {
        if (m.demangled.find("IHyprRenderer::renderWindow(") != std::string::npos) {
            g_pGlobalState->renderWindowHook = HyprlandAPI::createFunctionHook(PHANDLE, m.address, reinterpret_cast<void*>(&hkRenderWindow));
            if (g_pGlobalState->renderWindowHook)
                g_pGlobalState->renderWindowHook->hook();
            break;
        }
    }

    auto matchHit = HyprlandAPI::findFunctionsByName(PHANDLE, "windowAtInternal");
    for (const auto& m : matchHit) {
        if (m.demangled.find("CViewHitTester::windowAtInternal(") != std::string::npos) {
            g_pGlobalState->windowAtHook = HyprlandAPI::createFunctionHook(PHANDLE, m.address, reinterpret_cast<void*>(&hkWindowAtInternal));
            if (g_pGlobalState->windowAtHook)
                g_pGlobalState->windowAtHook->hook();
            break;
        }
    }
}

static void removeUnifiedZOrderHooks() {
    if (!g_pGlobalState)
        return;

    if (g_pGlobalState->renderWorkspaceWindowsHook) {
        HyprlandAPI::removeFunctionHook(PHANDLE, g_pGlobalState->renderWorkspaceWindowsHook);
        g_pGlobalState->renderWorkspaceWindowsHook = nullptr;
    }
    if (g_pGlobalState->renderWindowHook) {
        HyprlandAPI::removeFunctionHook(PHANDLE, g_pGlobalState->renderWindowHook);
        g_pGlobalState->renderWindowHook = nullptr;
    }
    if (g_pGlobalState->windowAtHook) {
        HyprlandAPI::removeFunctionHook(PHANDLE, g_pGlobalState->windowAtHook);
        g_pGlobalState->windowAtHook = nullptr;
    }
}

static Vector2D g_lastOuterProbePos = {-99999.0, -99999.0};

static void onGlobalMouseMove(Vector2D mouse) {
    if (!g_pGlobalState)
        return;

    if (g_pGlobalState->outerResizeDragging)
        return;

    if (g_layoutManager && g_layoutManager->dragController() && g_layoutManager->dragController()->mode() != MBIND_INVALID) {
        setOuterResizeCursor("");
        return;
    }

    if (std::abs(mouse.x - g_lastOuterProbePos.x) < 1.0 && std::abs(mouse.y - g_lastOuterProbePos.y) < 1.0)
        return;
    g_lastOuterProbePos = mouse;

    const auto hit = findOuterRimHit(mouse);
    if (hit.window && hit.corner != Layout::CORNER_NONE)
        setOuterResizeCursor(cursorNameForCorner(hit.corner));
    else
        setOuterResizeCursor("");
}

static void onGlobalMouseButton(IPointer::SButtonEvent e, Event::SCallbackInfo& info) {
    if (!g_pGlobalState || !g_pInputManager || !Desktop::focusState() || !Desktop::viewState() || !Desktop::windowState())
        return;

    if (e.state != WL_POINTER_BUTTON_STATE_PRESSED) {
        if (g_pGlobalState->outerResizeDragging) {
            g_pGlobalState->outerResizeDragging = false;
            if (g_layoutManager)
                g_layoutManager->endDragTarget();
            info.cancelled      = true;
            g_lastOuterProbePos = {-99999.0, -99999.0};
            onGlobalMouseMove(g_pInputManager->getMouseCoordsInternal());
        }
        return;
    }

    const auto MOUSE = g_pInputManager->getMouseCoordsInternal();

    // Redimensionamento da JANELA pela área mais externa da moldura hyprbar (botão esquerdo)
    if (e.button == BTN_LEFT && g_layoutManager) {
        const auto hit = findOuterRimHit(MOUSE);
        if (hit.window && hit.corner != Layout::CORNER_NONE) {
            if (g_pSeatManager && g_pSeatManager->m_seatGrab && !g_pSeatManager->m_seatGrab->accepts(hit.window->wlSurface()->resource()))
                return;
            if (hit.window->hasPopupAt(MOUSE))
                return;

            if (Desktop::focusState()->window() != hit.window && !hit.window->shouldntFocus())
                Desktop::focusState()->fullWindowFocus(hit.window, Desktop::FOCUS_REASON_CLICK);
            raiseWindowInUnifiedZOrder(hit.window);

            setOuterResizeCursor(cursorNameForCorner(hit.corner));
            g_layoutManager->beginDragTarget(hit.window->layoutTarget(), MBIND_RESIZE, hit.corner);
            g_pGlobalState->outerResizeDragging = true;
            info.cancelled                      = true;
            return;
        }
    }

    const auto PMONITOR = monitorAtPoint(MOUSE);
    if (!PMONITOR)
        return;

    Desktop::CViewHitTester hitTester{*Desktop::viewState()};

    PHLLS    foundSurface = nullptr;
    Vector2D surfaceCoords;
    hitTester.layerSurfaceAt(MOUSE, &PMONITOR->m_layerSurfaceLayers[ZWLR_LAYER_SHELL_V1_LAYER_TOP], &surfaceCoords, &foundSurface);
    if (foundSurface)
        return;
    hitTester.layerSurfaceAt(MOUSE, &PMONITOR->m_layerSurfaceLayers[ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY], &surfaceCoords, &foundSurface);
    if (foundSurface)
        return;

    const auto WINDOWATCURSOR = hitTester.windowAt(MOUSE, Desktop::View::RESERVED_EXTENTS | Desktop::View::INPUT_EXTENTS | Desktop::View::ALLOW_FLOATING);
    if (!WINDOWATCURSOR || !validMapped(WINDOWATCURSOR))
        return;

    if (g_pSeatManager && g_pSeatManager->m_seatGrab && !g_pSeatManager->m_seatGrab->accepts(WINDOWATCURSOR->wlSurface()->resource()))
        return;

    if (WINDOWATCURSOR->hasPopupAt(MOUSE))
        return;

    // Padrão Windows: clicar em qualquer janela (tiling ou flutuante) a traz para frente no Z-order unificado do workspace
    raiseWindowInUnifiedZOrder(WINDOWATCURSOR);
    if (Desktop::focusState()->window() != WINDOWATCURSOR && !WINDOWATCURSOR->shouldntFocus())
        Desktop::focusState()->fullWindowFocus(WINDOWATCURSOR, Desktop::FOCUS_REASON_CLICK);
}

APICALL EXPORT PLUGIN_DESCRIPTION_INFO PLUGIN_INIT(HANDLE handle) {
    PHANDLE = handle;

    const std::string HASH        = __hyprland_api_get_hash();
    const std::string CLIENT_HASH = __hyprland_api_get_client_hash();

    if (HASH != CLIENT_HASH) {
        HyprlandAPI::addNotification(PHANDLE, "[hyprbars] Failure in initialization: Version mismatch (headers ver is not equal to running hyprland ver)",
                                     CHyprColor{1.0, 0.2, 0.2, 1.0}, 5000);
        throw std::runtime_error("[hb] Version mismatch");
    }

    g_pGlobalState                    = makeUnique<SGlobalState>();
    g_pGlobalState->nobarRuleIdx      = Desktop::Rule::windowEffects()->registerEffect("hyprbars:no_bar");
    g_pGlobalState->barColorRuleIdx   = Desktop::Rule::windowEffects()->registerEffect("hyprbars:bar_color");
    g_pGlobalState->titleColorRuleIdx = Desktop::Rule::windowEffects()->registerEffect("hyprbars:title_color");

    static auto P  = Event::bus()->m_events.window.open.listen([&](PHLWINDOW w) { onNewWindow(w); });
    static auto P3 = Event::bus()->m_events.window.updateRules.listen([&](PHLWINDOW w) { onUpdateWindowRules(w); });

    g_pGlobalState->config.barColor            = makeShared<Config::Values::CColorValue>("plugin:hyprbars:bar_color", "Change the bar color", 0x88333333);
    g_pGlobalState->config.textColor           = makeShared<Config::Values::CColorValue>("plugin:hyprbars:col.text", "Change the text color", 0xffffffff);
    g_pGlobalState->config.inactiveButtonColor = makeShared<Config::Values::CColorValue>(
        "plugin:hyprbars:inactive_button_color", "Change the inactive button's color. 0x00000000 means unset", 0x00000000);
    g_pGlobalState->config.barGlassRimColor = makeShared<Config::Values::CColorValue>(
        "plugin:hyprbars:bar_glass_rim_color", "Liquid Glass 1px outer rim color for focused windows (0x00000000 disables)", 0x00000000);
    g_pGlobalState->config.barGlassRimInactiveColor = makeShared<Config::Values::CColorValue>(
        "plugin:hyprbars:bar_glass_rim_inactive_color", "Liquid Glass 1px outer rim color for unfocused windows (0x00000000 uses dimmed active rim)", 0x00000000);
    g_pGlobalState->config.barGlassSheenColor = makeShared<Config::Values::CColorValue>(
        "plugin:hyprbars:bar_glass_sheen_color", "Liquid Glass 1px top refracted sheen line color (0x00000000 disables)", 0x00000000);
    g_pGlobalState->config.barGlassSpecularTop = makeShared<Config::Values::CColorValue>(
        "plugin:hyprbars:bar_glass_specular_top", "Liquid Glass top specular reflection gradient color (0x00000000 disables)", 0x00000000);
    g_pGlobalState->config.barGlassSpecularBottom = makeShared<Config::Values::CColorValue>(
        "plugin:hyprbars:bar_glass_specular_bottom", "Liquid Glass bottom frame specular tint color (0x00000000 disables)", 0x00000000);
    g_pGlobalState->config.barShadowContactColor = makeShared<Config::Values::CColorValue>(
        "plugin:hyprbars:bar_shadow_contact_color", "DynamicBar-style contact/occlusion shadow color around the full hyprbars contour (0x00000000 disables)", 0x00000000);
    g_pGlobalState->config.barShadowDiffuseColor = makeShared<Config::Values::CColorValue>(
        "plugin:hyprbars:bar_shadow_diffuse_color", "DynamicBar-style 45-deg diffuse elevation shadow color around the full hyprbars contour (0x00000000 disables)", 0x00000000);
    g_pGlobalState->config.snapPreviewColor = makeShared<Config::Values::CColorValue>(
        "plugin:hyprbars:snap_preview_color", "Accent color for tiling snap drop-zone suggestions while dragging windows", 0xee89b4fa);
    g_pGlobalState->config.barHeight       = makeShared<Config::Values::CIntValue>("plugin:hyprbars:bar_height", "Change the bar's height", 15);
    g_pGlobalState->config.barFrameSize    = makeShared<Config::Values::CIntValue>("plugin:hyprbars:bar_frame_size", "Width of the translucent hyprbars frame around left/right/bottom window edges", 0);
    g_pGlobalState->config.barTextSize     = makeShared<Config::Values::CIntValue>("plugin:hyprbars:bar_text_size", "Change the bar's text size", 10);
    g_pGlobalState->config.barTextWeight   = makeShared<Config::Values::CFontWeightValue>("plugin:hyprbars:bar_text_weight", "Bar's title text weight (e.g. \"bold\" or an integer 100-1000)", 400);
    g_pGlobalState->config.barTitleEnabled = makeShared<Config::Values::CBoolValue>("plugin:hyprbars:bar_title_enabled", "Whether to enable titles in the bar", true);
    g_pGlobalState->config.barBlur         = makeShared<Config::Values::CBoolValue>("plugin:hyprbars:bar_blur", "Whether to enable blur of the bar", false);
    g_pGlobalState->config.barTextFont     = makeShared<Config::Values::CStringValue>("plugin:hyprbars:bar_text_font", "Bar's text font", "Sans");
    g_pGlobalState->config.barTextAlign    = makeShared<Config::Values::CStringValue>("plugin:hyprbars:bar_text_align", "Bar's text alignment", "center");
    g_pGlobalState->config.barPartOfWindow =
        makeShared<Config::Values::CBoolValue>("plugin:hyprbars:bar_part_of_window", "Whether the bar is a part of the window (reserves space)", true);
    g_pGlobalState->config.barPrecedenceOverBorder =
        makeShared<Config::Values::CBoolValue>("plugin:hyprbars:bar_precedence_over_border", "Whether the bar is before, or after the border", false);
    g_pGlobalState->config.barButtonsAlignment = makeShared<Config::Values::CStringValue>("plugin:hyprbars:bar_buttons_alignment", "Alignment of the bar buttons", "right");
    g_pGlobalState->config.barPadding          = makeShared<Config::Values::CIntValue>("plugin:hyprbars:bar_padding", "Padding of the bar", 7);
    g_pGlobalState->config.barButtonPadding    = makeShared<Config::Values::CIntValue>("plugin:hyprbars:bar_button_padding", "Padding of the bar buttons", 5);
    g_pGlobalState->config.enabled             = makeShared<Config::Values::CBoolValue>("plugin:hyprbars:enabled", "Whether bars are enabled", true);
    g_pGlobalState->config.iconOnHover         = makeShared<Config::Values::CBoolValue>("plugin:hyprbars:icon_on_hover", "Whether to use an icon on hover of the buttons", false);
    g_pGlobalState->config.buttonsOnHover      = makeShared<Config::Values::CBoolValue>(
        "plugin:hyprbars:buttons_on_hover", "Whether the buttons are only drawn while the cursor is over the bar", false);
    g_pGlobalState->config.onDoubleClick       = makeShared<Config::Values::CStringValue>("plugin:hyprbars:on_double_click", "Action to execute on double click of the bar", "");

    HyprlandAPI::addConfigValueV2(PHANDLE, g_pGlobalState->config.barColor);
    HyprlandAPI::addConfigValueV2(PHANDLE, g_pGlobalState->config.textColor);
    HyprlandAPI::addConfigValueV2(PHANDLE, g_pGlobalState->config.inactiveButtonColor);
    HyprlandAPI::addConfigValueV2(PHANDLE, g_pGlobalState->config.barGlassRimColor);
    HyprlandAPI::addConfigValueV2(PHANDLE, g_pGlobalState->config.barGlassRimInactiveColor);
    HyprlandAPI::addConfigValueV2(PHANDLE, g_pGlobalState->config.barGlassSheenColor);
    HyprlandAPI::addConfigValueV2(PHANDLE, g_pGlobalState->config.barGlassSpecularTop);
    HyprlandAPI::addConfigValueV2(PHANDLE, g_pGlobalState->config.barGlassSpecularBottom);
    HyprlandAPI::addConfigValueV2(PHANDLE, g_pGlobalState->config.barShadowContactColor);
    HyprlandAPI::addConfigValueV2(PHANDLE, g_pGlobalState->config.barShadowDiffuseColor);
    HyprlandAPI::addConfigValueV2(PHANDLE, g_pGlobalState->config.snapPreviewColor);
    HyprlandAPI::addConfigValueV2(PHANDLE, g_pGlobalState->config.barHeight);
    HyprlandAPI::addConfigValueV2(PHANDLE, g_pGlobalState->config.barFrameSize);
    HyprlandAPI::addConfigValueV2(PHANDLE, g_pGlobalState->config.barTextSize);
    HyprlandAPI::addConfigValueV2(PHANDLE, g_pGlobalState->config.barTextWeight);
    HyprlandAPI::addConfigValueV2(PHANDLE, g_pGlobalState->config.barTitleEnabled);
    HyprlandAPI::addConfigValueV2(PHANDLE, g_pGlobalState->config.barBlur);
    HyprlandAPI::addConfigValueV2(PHANDLE, g_pGlobalState->config.barTextFont);
    HyprlandAPI::addConfigValueV2(PHANDLE, g_pGlobalState->config.barTextAlign);
    HyprlandAPI::addConfigValueV2(PHANDLE, g_pGlobalState->config.barPartOfWindow);
    HyprlandAPI::addConfigValueV2(PHANDLE, g_pGlobalState->config.barPrecedenceOverBorder);
    HyprlandAPI::addConfigValueV2(PHANDLE, g_pGlobalState->config.barButtonsAlignment);
    HyprlandAPI::addConfigValueV2(PHANDLE, g_pGlobalState->config.barPadding);
    HyprlandAPI::addConfigValueV2(PHANDLE, g_pGlobalState->config.barButtonPadding);
    HyprlandAPI::addConfigValueV2(PHANDLE, g_pGlobalState->config.enabled);
    HyprlandAPI::addConfigValueV2(PHANDLE, g_pGlobalState->config.iconOnHover);
    HyprlandAPI::addConfigValueV2(PHANDLE, g_pGlobalState->config.buttonsOnHover);
    HyprlandAPI::addConfigValueV2(PHANDLE, g_pGlobalState->config.onDoubleClick);

    HyprlandAPI::addLuaFunction(PHANDLE, "hyprbars", "add_button", ::newLuaButton);
    HyprlandAPI::addLuaFunction(PHANDLE, "hyprbars", "set_title", ::setLuaTitle);

    static auto P4 = Event::bus()->m_events.config.preReload.listen([&] { onPreConfigReload(); });
    static auto P5 = Event::bus()->m_events.config.reloaded.listen([&] { onConfigReloaded(); });

    g_pGlobalState->snapPreview                = makeUnique<CSnapPreviewController>();
    g_pGlobalState->floatRaiseMouseListener    = Event::bus()->m_events.input.mouse.button.listen([](IPointer::SButtonEvent e, Event::SCallbackInfo& info) { onGlobalMouseButton(e, info); });
    g_pGlobalState->outerResizeMoveListener    = Event::bus()->m_events.input.mouse.move.listen([](Vector2D coords, Event::SCallbackInfo&) { onGlobalMouseMove(coords); });
    g_pGlobalState->windowActiveZOrderListener = Event::bus()->m_events.window.active.listen([](PHLWINDOW w, Desktop::eFocusReason r) { onWindowActiveZOrder(w, r); });
    installUnifiedZOrderHooks();

    // add deco to existing windows
    for (auto& w : Desktop::windowState()->windows()) {
        if (w->isHidden() || !validMapped(w))
            continue;

        onNewWindow(w);
    }

    HyprlandAPI::reloadConfig();
    refreshScalarConfigCache();

    return {"hyprbars", "A plugin to add title bars to windows.", "Vaxry", "1.0"};
}

APICALL EXPORT void PLUGIN_EXIT() {
    for (auto& m : State::monitorState()->monitors())
        m->m_scheduledRecalc = true;

    g_pHyprRenderer->context().m_pass.removeAllOfType("CBarPassElement");
    g_pHyprRenderer->context().m_pass.removeAllOfType("CBarShadowPassElement");
    g_pHyprRenderer->context().m_pass.removeAllOfType("CSnapPreviewPassElement");

    if (g_pGlobalState) {
        setOuterResizeCursor("");
        removeUnifiedZOrderHooks();
        g_pGlobalState->windowActiveZOrderListener.reset();
        g_pGlobalState->outerResizeMoveListener.reset();
        g_pGlobalState->floatRaiseMouseListener.reset();
        g_pGlobalState->snapPreview.reset();
        g_pGlobalState->glassCache.specTopTex = nullptr;
        g_pGlobalState->glassCache.specBotTex = nullptr;
    }

    Desktop::Rule::windowEffects()->unregisterEffect(g_pGlobalState->barColorRuleIdx);
    Desktop::Rule::windowEffects()->unregisterEffect(g_pGlobalState->titleColorRuleIdx);
    Desktop::Rule::windowEffects()->unregisterEffect(g_pGlobalState->nobarRuleIdx);
}
