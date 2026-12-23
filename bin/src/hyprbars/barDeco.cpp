#include "barDeco.hpp"

#include <hyprland/src/Compositor.hpp>
#include <hyprland/src/desktop/state/FocusState.hpp>
#include <hyprland/src/desktop/state/WindowState.hpp>
#include <hyprland/src/desktop/state/LayerState.hpp>
#include <hyprland/src/desktop/state/ViewHitTester.hpp>
#include <hyprland/src/desktop/view/window/Window.hpp>
#include <hyprland/src/desktop/view/window/WindowEffectsController.hpp>
#include <hyprland/src/desktop/view/window/WindowPresentation.hpp>
#include <hyprland/src/desktop/view/LayerSurface.hpp>
#include <hyprland/src/helpers/MiscFunctions.hpp>
#include <hyprland/src/keybinds/Manager.hpp>
#include <hyprland/src/managers/SeatManager.hpp>
#include <hyprland/src/managers/input/InputManager.hpp>
#include <hyprland/src/render/Renderer.hpp>
#include <hyprland/src/config/ConfigManager.hpp>
#include <hyprland/src/config/shared/animation/AnimationTree.hpp>
#include <hyprland/src/config/shared/complex/ComplexDataTypes.hpp>
#include <hyprland/src/config/shared/parserUtils/ParserUtils.hpp>
#include <hyprland/src/config/supplementary/executor/Executor.hpp>
#include <hyprland/src/config/shared/actions/ConfigActions.hpp>
#include <hyprland/src/animation/AnimationManager.hpp>
#include <hyprland/src/protocols/LayerShell.hpp>
#include <hyprland/src/event/EventBus.hpp>
#include <hyprland/src/layout/LayoutManager.hpp>
#include <hyprland/src/managers/fullscreen/FullscreenController.hpp>
#include <hyprland/src/render/OpenGL.hpp>
#include <hyprland/src/state/MonitorState.hpp>

#include "globals.hpp"
#include "BarPassElement.hpp"

#include <algorithm>
#include <cairo/cairo.h>
#include <climits>
#include <cmath>

using namespace Render::GL;

static CHyprColor configColor(Config::INTEGER color) {
    return CHyprColor{sc<uint64_t>(color)};
}

// Gera e armazena em cache (1x64 = 256 bytes globais) o degradê vertical contínuo Liquid Glass
// combinando o filete especular superior refratado (0.00..0.06) + reflexo suave (0.06 -> 0.38 -> 0.78 -> 0%)
// para acompanhar 100% das curvas arredondadas sem nenhum corte reto antes dos cantos
static SP<Render::ITexture> ensureVerticalGlassTex(uint64_t rawSpecColor, uint64_t rawSheenColor) {
    auto&          cache = g_pGlobalState->glassCache;
    const uint64_t key   = rawSpecColor ^ (rawSheenColor * 0x9e3779b97f4a7c15ULL);
    if (cache.specTopTex && cache.specTopKey == key)
        return cache.specTopTex;

    cache.specTopTex = nullptr;
    cache.specTopKey = key;

    const CHyprColor col   = configColor(sc<Config::INTEGER>(rawSpecColor));
    const CHyprColor sheen = configColor(sc<Config::INTEGER>(rawSheenColor));
    if (col.a <= 0.001f && sheen.a <= 0.001f)
        return nullptr;

    constexpr int    kW   = 1;
    constexpr int    kH   = 64;
    cairo_surface_t* surf = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, kW, kH);
    cairo_t*         cr   = nullptr;
    cairo_pattern_t* pat  = nullptr;

    if (!surf || cairo_surface_status(surf) != CAIRO_STATUS_SUCCESS)
        goto cleanup;

    cr = cairo_create(surf);
    if (!cr || cairo_status(cr) != CAIRO_STATUS_SUCCESS)
        goto cleanup;

    pat = cairo_pattern_create_linear(0.0, 0.0, 0.0, sc<double>(kH));
    if (!pat || cairo_pattern_status(pat) != CAIRO_STATUS_SUCCESS)
        goto cleanup;

    if (sheen.a > 0.001f) {
        // Realce especular suave junto à borda superior (segue exatamente a curvatura dos cantos arredondados)
        const double topA = std::min(1.0, sc<double>(col.a) + sc<double>(sheen.a) * 0.45);
        cairo_pattern_add_color_stop_rgba(pat, 0.00, sheen.r, sheen.g, sheen.b, topA);
        cairo_pattern_add_color_stop_rgba(pat, 0.08, col.r, col.g, col.b, col.a);
    } else {
        cairo_pattern_add_color_stop_rgba(pat, 0.00, col.r, col.g, col.b, col.a);
    }
    cairo_pattern_add_color_stop_rgba(pat, 0.38, col.r, col.g, col.b, col.a * 0.25);
    cairo_pattern_add_color_stop_rgba(pat, 0.78, col.r, col.g, col.b, 0.0);
    cairo_pattern_add_color_stop_rgba(pat, 1.00, col.r, col.g, col.b, 0.0);

    cairo_set_operator(cr, CAIRO_OPERATOR_SOURCE);
    cairo_set_source(cr, pat);
    cairo_paint(cr);
    cairo_surface_flush(surf);

    cache.specTopTex = g_pHyprRenderer->createTexture(surf);

cleanup:
    if (pat)
        cairo_pattern_destroy(pat);
    if (cr)
        cairo_destroy(cr);
    if (surf)
        cairo_surface_destroy(surf);
    return cache.specTopTex;
}

// Gera e armazena em cache (1x32 = 128 bytes globais) o brilho especular inferior contínuo
// desenhado em caixa com altura >= 2*round para seguir perfeitamente as curvas inferiores
static SP<Render::ITexture> ensureBottomGlassTex(uint64_t rawColor) {
    auto& cache = g_pGlobalState->glassCache;
    if (cache.specBotTex && cache.specBotKey == rawColor)
        return cache.specBotTex;

    cache.specBotTex = nullptr;
    cache.specBotKey = rawColor;

    const CHyprColor col = configColor(sc<Config::INTEGER>(rawColor));
    if (col.a <= 0.001f)
        return nullptr;

    constexpr int    kW   = 1;
    constexpr int    kH   = 32;
    cairo_surface_t* surf = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, kW, kH);
    cairo_t*         cr   = nullptr;
    cairo_pattern_t* pat  = nullptr;

    if (!surf || cairo_surface_status(surf) != CAIRO_STATUS_SUCCESS)
        goto cleanup;

    cr = cairo_create(surf);
    if (!cr || cairo_status(cr) != CAIRO_STATUS_SUCCESS)
        goto cleanup;

    pat = cairo_pattern_create_linear(0.0, 0.0, 0.0, sc<double>(kH));
    if (!pat || cairo_pattern_status(pat) != CAIRO_STATUS_SUCCESS)
        goto cleanup;

    cairo_pattern_add_color_stop_rgba(pat, 0.00, col.r, col.g, col.b, 0.0);
    cairo_pattern_add_color_stop_rgba(pat, 0.78, col.r, col.g, col.b, 0.0);
    cairo_pattern_add_color_stop_rgba(pat, 1.00, col.r, col.g, col.b, col.a);

    cairo_set_operator(cr, CAIRO_OPERATOR_SOURCE);
    cairo_set_source(cr, pat);
    cairo_paint(cr);
    cairo_surface_flush(surf);

    cache.specBotTex = g_pHyprRenderer->createTexture(surf);

cleanup:
    if (pat)
        cairo_pattern_destroy(pat);
    if (cr)
        cairo_destroy(cr);
    if (surf)
        cairo_surface_destroy(surf);
    return cache.specBotTex;
}

// Renderiza sombra de luz topo-frontal com afunilamento triangular progressivo (quase nula no topo, abrindo
// suavemente pelas laterais em formato triangular até máxima profundidade na base).
// Otimizada para Intel UHD 620: pula stencil no modo Sólido e usa 1 único passe em janelas sem foco.
static void renderDynamicBarShadow(Render::CRenderContext& ctx, const CBox& fullBox, int scaledRounding, float roundingPower,
                                   float scale, float alpha, bool isFocused, bool isTranslucentBar) {
    const CHyprColor contactCol = configColor(g_pGlobalState->config.barShadowContactColor->value());
    const CHyprColor diffuseCol = configColor(g_pGlobalState->config.barShadowDiffuseColor->value());
    if (contactCol.a <= 0.001f && diffuseCol.a <= 0.001f)
        return;

    const float focusScale = isFocused ? 1.0f : 0.55f;
    const float effAlpha   = alpha * focusScale;
    if (effAlpha <= 0.001f)
        return;

    // Recorta o interior via Stencil APENAS no modo Translucent em repouso (scissored estritamente à área da sombra)
    CBox stencilClipBox = fullBox;
    if (isTranslucentBar) {
        stencilClipBox.expand(std::round(40.0 * scale));
        g_pHyprOpenGL->scissor(ctx, stencilClipBox);
        glClearStencil(0);
        glClear(GL_STENCIL_BUFFER_BIT);
        g_pHyprOpenGL->setCapStatus(GL_STENCIL_TEST, true);
        glStencilFunc(GL_ALWAYS, 1, -1);
        glStencilOp(GL_KEEP, GL_KEEP, GL_REPLACE);
        glColorMask(GL_FALSE, GL_FALSE, GL_FALSE, GL_FALSE);

        g_pHyprOpenGL->renderRect(ctx, fullBox, CHyprColor(0, 0, 0, 0),
                                  CHyprOpenGLImpl::SRectRenderData{.round = scaledRounding, .roundingPower = roundingPower});

        glColorMask(GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE);
        glStencilFunc(GL_NOTEQUAL, 1, -1);
        glStencilOp(GL_KEEP, GL_KEEP, GL_REPLACE);
    }

    const Render::SWindowRenderPresentation identityPres{};

    // Janela em foco: 2 passes (difusa inferior + contato); janela sem foco: 1 único passe (-50% GPU fill-rate em multitarefa)
    const CHyprColor baseCol = (diffuseCol.a > 0.001) ? diffuseCol : contactCol;
    const double     baseA   = std::max(contactCol.a, diffuseCol.a);

    // Passe 1: Elevação difusa concentrada nos dois terços inferiores e base
    if (baseA > 0.001) {
        const double topCut  = std::min(fullBox.h * 0.85, fullBox.h * (isFocused ? 0.34 : 0.24));
        const double subH    = fullBox.h - topCut;
        if (subH >= 4.0) {
            const int    rangePx = std::max(4, sc<int>(std::round((isFocused ? 24.0f : 18.0f) * scale)));
            const double sideExp = std::max(0.0, sc<double>(rangePx) - sc<double>(4.0f * scale));
            const double botExp  = std::max(0.0, sc<double>(rangePx) - sc<double>(2.0f * scale));
            const double offY    = std::round((isFocused ? 10.0 : 7.0) * scale);

            CBox diffuseBox = {
                fullBox.x - sideExp,
                fullBox.y + topCut + offY,
                fullBox.w + sideExp * 2.0,
                subH + botExp,
            };

            CHyprColor dCol = baseCol;
            dCol.a          = std::min<double>(1.0, baseA * (isFocused ? 0.72 : 0.85));
            const Config::CGradientValueData dGrad(dCol);
            g_pHyprOpenGL->renderRoundedShadow(ctx, diffuseBox, scaledRounding, roundingPower, rangePx, dGrad, effAlpha, identityPres);
        }
    }

    // Passe 2 (apenas janela em foco): contato/oclusão sutil descendo suavemente das laterais superiores até a base
    if (isFocused && contactCol.a > 0.001) {
        const double topCut  = std::min(fullBox.h * 0.85, fullBox.h * 0.10);
        const double subH    = fullBox.h - topCut;
        if (subH >= 4.0) {
            const int    cRange   = std::max(4, sc<int>(std::round(10.0f * scale)));
            const double cSideExp = std::max(0.0, sc<double>(cRange) - sc<double>(3.0f * scale));
            const double cBotExp  = std::max(0.0, sc<double>(cRange) - sc<double>(1.0f * scale));
            const double cOffY    = std::round(3.0 * scale);

            CBox contactBx = {
                fullBox.x - cSideExp,
                fullBox.y + topCut + cOffY,
                fullBox.w + cSideExp * 2.0,
                subH + cBotExp,
            };

            CHyprColor cCol = contactCol;
            cCol.a          = std::min<double>(1.0, contactCol.a * 0.62);
            const Config::CGradientValueData cGrad(cCol);
            g_pHyprOpenGL->renderRoundedShadow(ctx, contactBx, scaledRounding, roundingPower, cRange, cGrad, effAlpha, identityPres);
        }
    }

    if (isTranslucentBar) {
        g_pHyprOpenGL->scissor(ctx, stencilClipBox);
        glClearStencil(0);
        glClear(GL_STENCIL_BUFFER_BIT);
        g_pHyprOpenGL->setCapStatus(GL_STENCIL_TEST, false);
        glStencilMask(-1);
        glStencilFunc(GL_ALWAYS, 1, 0xFF);
        g_pHyprOpenGL->scissor(ctx, nullptr);
    }
}

// Renderiza as camadas ópticas Liquid Glass com gradientes contínuos filtrados em GPU (0 degraus/banding, 0 passes extras de blur)
static void renderLiquidGlassOverlays(Render::CRenderContext& ctx, const CBox& fullBox, double barHeightPx, double framePx, int scaledRounding, float roundingPower,
                                      float scale, float alpha, bool isFocused) {
    const uint64_t   specTopRaw  = sc<uint64_t>(g_pGlobalState->config.barGlassSpecularTop->value());
    const uint64_t   specBotRaw  = sc<uint64_t>(g_pGlobalState->config.barGlassSpecularBottom->value());
    const uint64_t   sheenRaw    = sc<uint64_t>(g_pGlobalState->config.barGlassSheenColor->value());
    const CHyprColor activeRim   = configColor(g_pGlobalState->config.barGlassRimColor->value());
    const CHyprColor inactiveRim = configColor(g_pGlobalState->config.barGlassRimInactiveColor->value());

    const int linePx = std::max(1, sc<int>(std::round(1.0f * scale)));

    // 1. Degradê especular superior contínuo + filete refratado integrados (acompanha 100% as curvas arredondadas superiores)
    if (barHeightPx > 4.0) {
        if (auto specTex = ensureVerticalGlassTex(specTopRaw, sheenRaw)) {
            const CBox topBarBox = {fullBox.x, fullBox.y, fullBox.w, barHeightPx};
            g_pHyprOpenGL->renderTexture(ctx, specTex, topBarBox,
                                         CHyprOpenGLImpl::STextureRenderData{
                                             .a             = alpha * (isFocused ? 1.0f : 0.70f),
                                             .round         = scaledRounding,
                                             .roundingPower = roundingPower,
                                         });
        }
    }

    // 2. Profundidade especular contínua na base da moldura de 5px respeitando as curvas inferiores
    if (framePx > sc<double>(linePx) + 1.0 && fullBox.h > framePx) {
        if (auto botTex = ensureBottomGlassTex(specBotRaw)) {
            const double botBoxH = std::min(fullBox.h, std::max(framePx * 3.0, sc<double>(scaledRounding) * 2.2));
            const CBox   botBox  = {fullBox.x, fullBox.y + fullBox.h - botBoxH, fullBox.w, botBoxH};
            g_pHyprOpenGL->renderTexture(ctx, botTex, botBox,
                                         CHyprOpenGLImpl::STextureRenderData{
                                             .a             = alpha * (isFocused ? 1.0f : 0.65f),
                                             .round         = scaledRounding,
                                             .roundingPower = roundingPower,
                                         });
        }
    }

    // 3. Borda fina externa Liquid Glass de 1px desenhada *sobre* o perímetro do vidro desfocado (1:1 com JellyPill border)
    // Encolhe rimBox em 1px para que renderBorder (que expande 1px para fora) coincida exatamente com fullBox + scaledRounding
    const CHyprColor rimCol = isFocused ? activeRim : (inactiveRim.a > 0.001f ? inactiveRim : CHyprColor(activeRim.r, activeRim.g, activeRim.b, activeRim.a * 0.55f));
    if (rimCol.a > 0.001f && fullBox.w > linePx * 4.0 && fullBox.h > linePx * 4.0) {
        const Config::CGradientValueData rimGrad(rimCol);
        const CBox                       rimBox        = {fullBox.x + linePx, fullBox.y + linePx, fullBox.w - linePx * 2.0, fullBox.h - linePx * 2.0};
        const int                        innerRimRound = std::max(0, scaledRounding - linePx);
        g_pHyprOpenGL->renderBorder(ctx, rimBox, rimGrad,
                                    CHyprOpenGLImpl::SBorderRenderData{
                                        .round         = innerRimRound,
                                        .roundingPower = roundingPower,
                                        .borderSize    = linePx,
                                        .a             = alpha,
                                        .outerRound    = scaledRounding,
                                    });
    }
}

CHyprBar::CHyprBar(PHLWINDOW pWindow) : IHyprWindowDecoration(pWindow) {
    m_pWindow = pWindow;

    const auto PMONITOR         = pWindow->m_monitor.lock();
    PMONITOR->m_scheduledRecalc = true;

    // button events
    m_pMouseButtonCallback = Event::bus()->m_events.input.mouse.button.listen([&](IPointer::SButtonEvent e, Event::SCallbackInfo& info) { onMouseButton(info, e); });
    m_pTouchDownCallback   = Event::bus()->m_events.input.touch.down.listen([&](ITouch::SDownEvent e, Event::SCallbackInfo& info) { onTouchDown(info, e); });
    m_pTouchUpCallback     = Event::bus()->m_events.input.touch.up.listen([&](ITouch::SUpEvent e, Event::SCallbackInfo& info) { onTouchUp(info, e); });

    // move events
    m_pTouchMoveCallback = Event::bus()->m_events.input.touch.motion.listen([&](ITouch::SMotionEvent e, Event::SCallbackInfo& info) { onTouchMove(info, e); });
    m_pMouseMoveCallback = Event::bus()->m_events.input.mouse.move.listen([&](Vector2D c, Event::SCallbackInfo& info) { onMouseMove(c); });

    Animation::mgr()->createAnimation(configColor(g_pGlobalState->config.barColor->value()), m_cRealBarColor, Config::animationTree()->getAnimationPropertyConfig("border"),
                                      pWindow, AVARDAMAGE_NONE);
    m_cRealBarColor->setUpdateCallback([&](auto) { damageEntire(); });
}

CHyprBar::~CHyprBar() {
    std::erase(g_pGlobalState->bars, m_self);
}

SDecorationPositioningInfo CHyprBar::getPositioningInfo() {
    const auto                 HEIGHT     = g_pGlobalState->config.barHeight->value();
    const auto                 FRAME      = std::max<int>(0, sc<int>(g_pGlobalState->config.barFrameSize->value()));
    const auto                 ENABLED    = g_pGlobalState->config.enabled->value();
    const auto                 PRECEDENCE = g_pGlobalState->config.barPrecedenceOverBorder->value();

    const bool                 VISIBLE    = !m_hidden && ENABLED;
    const int                  EFF_FRAME  = VISIBLE ? FRAME : 0;
    const int                  EFF_HEIGHT = VISIBLE ? sc<int>(HEIGHT) : 0;

    SDecorationPositioningInfo info;
    info.policy         = (m_hidden || EFF_FRAME > 0) ? DECORATION_POSITION_ABSOLUTE : DECORATION_POSITION_STICKY;
    info.edges          = EFF_FRAME > 0
        ? (DECORATION_EDGE_TOP | DECORATION_EDGE_LEFT | DECORATION_EDGE_RIGHT | DECORATION_EDGE_BOTTOM)
        : DECORATION_EDGE_TOP;
    info.priority       = PRECEDENCE ? 10005 : 5000;
    info.reserved       = true;
    info.desiredExtents = {{EFF_FRAME, EFF_HEIGHT}, {EFF_FRAME, EFF_FRAME}};
    return info;
}

void CHyprBar::onPositioningReply(const SDecorationPositioningReply& reply) {
    if (reply.assignedGeometry.size() != m_bAssignedBox.size())
        m_bWindowSizeChanged = true;

    m_bAssignedBox = reply.assignedGeometry;
}

std::string CHyprBar::getDisplayName() {
    return "Hyprbar";
}

bool CHyprBar::inputIsValid() {
    if (!g_pGlobalState->config.enabled->value() || m_hidden)
        return false;

    if (g_pSeatManager->m_seatGrab && !g_pSeatManager->m_seatGrab->accepts(m_pWindow->wlSurface()->resource()))
        return false;

    const auto MOUSE    = g_pInputManager->getMouseCoordsInternal();
    auto       PMONITOR = Desktop::focusState()->monitor();

    if (!PMONITOR)
        return false;

    Desktop::CViewHitTester hitTester{*Desktop::viewState()};

    const auto              WINDOWATCURSOR = hitTester.windowAt(MOUSE, Desktop::View::RESERVED_EXTENTS | Desktop::View::INPUT_EXTENTS | Desktop::View::ALLOW_FLOATING);

    // Somente a janela efetivamente sob o cursor pode receber cliques na hyprbar;
    // impede que uma janela em tiling atrás roube cliques de janelas flutuantes sobrepostas
    if (WINDOWATCURSOR != m_pWindow)
        return false;

    PHLLS    foundSurface = nullptr;
    Vector2D surfaceCoords;

    // Check Top Layer
    hitTester.layerSurfaceAt(MOUSE, &PMONITOR->m_layerSurfaceLayers[ZWLR_LAYER_SHELL_V1_LAYER_TOP], &surfaceCoords, &foundSurface);
    if (foundSurface)
        return false;

    // Check Overlay Layer
    hitTester.layerSurfaceAt(MOUSE, &PMONITOR->m_layerSurfaceLayers[ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY], &surfaceCoords, &foundSurface);
    if (foundSurface)
        return false;

    return true;
}

void CHyprBar::onMouseButton(Event::SCallbackInfo& info, IPointer::SButtonEvent e) {
    if (e.state != WL_POINTER_BUTTON_STATE_PRESSED) {
        if (m_bDraggingThis || m_bDragPending || m_bCancelledDown || inputIsValid())
            handleUpEvent(info);
        return;
    }

    if (info.cancelled)
        return;

    if (!inputIsValid())
        return;

    handleDownEvent(info, std::nullopt);
}

void CHyprBar::onTouchDown(Event::SCallbackInfo& info, ITouch::SDownEvent e) {
    // Don't do anything if you're already grabbed a window with another finger
    if (!inputIsValid() || e.touchID != 0)
        return;

    handleDownEvent(info, e);
}

void CHyprBar::onTouchUp(Event::SCallbackInfo& info, ITouch::SUpEvent e) {
    if (!m_bDragPending || !m_bTouchEv || e.touchID != m_touchId)
        return;

    handleUpEvent(info);
}

void CHyprBar::onMouseMove(Vector2D coords) {
    // Saída em 1 ciclo de CPU quando não há arraste pendente nem botões dependentes de hover (99% dos movimentos)
    if (!m_bDragPending && !g_pGlobalState->cachedIconOnHover && !g_pGlobalState->cachedButtonsOnHover)
        return;

    // ensure proper redraws of button icons on hover when using hardware cursors
    if (g_pGlobalState->cachedIconOnHover)
        damageOnButtonHover();

    // buttons_on_hover: the buttons only exist while the cursor is over the bar,
    // so the whole bar has to be redrawn as the cursor crosses its edge.
    if (g_pGlobalState->cachedButtonsOnHover) {
        const auto BOX     = assignedBoxGlobal();
        const auto COORDS  = cursorRelativeToBar();
        const bool HOVERED = VECINRECT(COORDS, 0, 0, BOX.w, BOX.h);
        if (HOVERED != m_bBarHovered) {
            m_bBarHovered = HOVERED;
            damageEntire();
        }
    }

    if (!m_bDragPending || m_bTouchEv || !validMapped(m_pWindow) || m_touchId != 0)
        return;

    m_bDragPending = false;
    handleMovement();
}

void CHyprBar::onTouchMove(Event::SCallbackInfo& info, ITouch::SMotionEvent e) {
    if (!m_bDragPending || !m_bTouchEv || !validMapped(m_pWindow) || e.touchID != m_touchId)
        return;

    if (!m_bDraggingThis) {
        // Initial setup for dragging a window.
        (void)Config::Actions::floatWindow(Config::Actions::eTogglableAction::TOGGLE_ACTION_ENABLE, m_pWindow.lock());
        // Pin it so you can change workspaces while dragging a window
        (void)Config::Actions::pinWindow(Config::Actions::eTogglableAction::TOGGLE_ACTION_ENABLE, m_pWindow.lock());

        g_layoutManager->beginDragTarget(m_pWindow.lock()->layoutTarget(), MBIND_MOVE);
        m_bDraggingThis = true;
    }
}

static void ensureReasonableFloatingSize(const PHLWINDOW& PWINDOW) {
    if (!PWINDOW || !validMapped(PWINDOW) || !PWINDOW->isFloating())
        return;

    const auto PMONITOR = PWINDOW->m_monitor.lock();
    if (!PMONITOR)
        return;

    const Vector2D curSize = PWINDOW->size(Desktop::View::IGeometric::GEOMETRIC_GOAL);
    const Vector2D monSize = PMONITOR->m_size;
    if (curSize.x >= monSize.x * 0.92 && curSize.y >= monSize.y * 0.88) {
        const Vector2D targetSize = {
            std::round(std::clamp(1100.0, 480.0, std::max(480.0, monSize.x - 80.0))),
            std::round(std::clamp(600.0, 360.0, std::max(360.0, monSize.y - 100.0))),
        };
        (void)Config::Actions::resize(targetSize, false, PWINDOW);
        (void)Config::Actions::center(PWINDOW);
    }
}

static void toggleWindowTiling(const PHLWINDOW& PWINDOW) {
    if (!PWINDOW || !validMapped(PWINDOW))
        return;

    const bool wasFloating = PWINDOW->isFloating();

    // Sai de fullscreen/maximizado antes de alternar tiling/flutuante
    if (Fullscreen::controller() && Fullscreen::controller()->isFullscreen(PWINDOW))
        Fullscreen::controller()->setFullscreenMode(PWINDOW, Fullscreen::FSMODE_NONE, Fullscreen::FSMODE_NONE);

    if (wasFloating) {
        // Flutuante -> Tiling (expande ocupando o workspace ou divide lado a lado; eleva acima de flutuantes atrás)
        (void)Config::Actions::floatWindow(Config::Actions::eTogglableAction::TOGGLE_ACTION_DISABLE, PWINDOW);
    } else {
        // Tiling -> Flutuante (restaura tamanho/posição flutuante anterior e eleva ao topo)
        (void)Config::Actions::floatWindow(Config::Actions::eTogglableAction::TOGGLE_ACTION_ENABLE, PWINDOW);
        ensureReasonableFloatingSize(PWINDOW);
    }

    Desktop::windowState()->raise(PWINDOW);
    Desktop::focusState()->fullWindowFocus(PWINDOW, Desktop::FOCUS_REASON_CLICK);
    if (const auto PMONITOR = PWINDOW->m_monitor.lock(); PMONITOR && g_pHyprRenderer)
        g_pHyprRenderer->damageMonitor(PMONITOR);
}

static void executeBarAction(const std::string& cmd, const PHLWINDOW& PWINDOW) {
    if (cmd == "hyprbars:toggle-tiling") {
        toggleWindowTiling(PWINDOW);
        return;
    }
    Config::Supplementary::executor()->spawn(cmd);
}

void CHyprBar::handleDownEvent(Event::SCallbackInfo& info, std::optional<ITouch::SDownEvent> touchEvent) {
    m_bTouchEv = touchEvent.has_value();
    if (m_bTouchEv)
        m_touchId = touchEvent.value().touchID;

    const auto PWINDOW = m_pWindow.lock();

    auto       COORDS = cursorRelativeToBar();
    if (m_bTouchEv) {
        ITouch::SDownEvent e        = touchEvent.value();
        PHLMONITOR         PMONITOR = nullptr;
        for (auto& m : State::monitorState()->monitors()) {
            if (m->m_name == (!e.device->m_boundOutput.empty() ? e.device->m_boundOutput : "")) {
                PMONITOR = m;
                break;
            }
        }
        PMONITOR = PMONITOR ? PMONITOR : Desktop::focusState()->monitor();
        COORDS   = Vector2D(PMONITOR->m_position.x + e.pos.x * PMONITOR->m_size.x, PMONITOR->m_position.y + e.pos.y * PMONITOR->m_size.y) - assignedBoxGlobal().pos();
    }

    const auto HEIGHT           = g_pGlobalState->config.barHeight->value();
    const auto BARBUTTONPADDING = g_pGlobalState->config.barButtonPadding->value();
    const auto BARPADDING       = g_pGlobalState->config.barPadding->value();
    const auto ALIGNBUTTONS     = g_pGlobalState->config.barButtonsAlignment->value();
    const auto ON_DOUBLE_CLICK  = g_pGlobalState->config.onDoubleClick->value();

    const bool BUTTONSRIGHT = ALIGNBUTTONS != "left";

    if (!VECINRECT(COORDS, 0, 0, assignedBoxGlobal().w, HEIGHT - 1)) {

        if (m_bDraggingThis) {
            if (m_bTouchEv)
                (void)Config::Actions::floatWindow(Config::Actions::eTogglableAction::TOGGLE_ACTION_DISABLE);
            g_layoutManager->endDragTarget();
            LOG(Log::DEBUG, "[hyprbars] Dragging ended on {:x}", (uintptr_t)PWINDOW.get());
        }

        m_bDraggingThis = false;
        m_bDragPending  = false;
        m_bTouchEv      = false;
        return;
    }

    // don't swallow clicks meant for xdg popups (e.g. context menus) overlapping the bar
    if (PWINDOW->hasPopupAt(COORDS + assignedBoxGlobal().pos()))
        return;

    if (Desktop::focusState()->window() != PWINDOW)
        Desktop::focusState()->fullWindowFocus(PWINDOW, Desktop::FOCUS_REASON_CLICK);

    if (PWINDOW->isFloating())
        Desktop::windowState()->raise(PWINDOW);

    info.cancelled   = true;
    m_bCancelledDown = true;

    if (doButtonPress(BARPADDING, BARBUTTONPADDING, HEIGHT, COORDS, BUTTONSRIGHT))
        return;

    if (!ON_DOUBLE_CLICK.empty() &&
        std::chrono::duration_cast<std::chrono::milliseconds>(Time::steadyNow() - m_lastMouseDown).count() < 400 /* Arbitrary delay I found suitable */) {
        executeBarAction(ON_DOUBLE_CLICK, PWINDOW);
        m_bDragPending = false;
    } else {
        m_lastMouseDown = Time::steadyNow();
        m_bDragPending  = true;
    }
}

void CHyprBar::handleUpEvent(Event::SCallbackInfo& info) {
    if (m_pWindow.lock() != Desktop::focusState()->window())
        return;

    if (m_bCancelledDown)
        info.cancelled = true;

    m_bCancelledDown = false;

    if (m_bDraggingThis) {
        g_layoutManager->endDragTarget();
        m_bDraggingThis = false;
        if (m_bTouchEv)
            (void)Config::Actions::floatWindow(Config::Actions::eTogglableAction::TOGGLE_ACTION_DISABLE);

        LOG(Log::DEBUG, "[hyprbars] Dragging ended on {:x}", (uintptr_t)m_pWindow.lock().get());
    }

    m_bDragPending = false;
    m_bTouchEv     = false;
    m_touchId      = 0;
}

void CHyprBar::handleMovement() {
    const auto PWINDOW = m_pWindow.lock();
    if (!PWINDOW || !validMapped(PWINDOW))
        return;

    // Padrão Windows: arrastar a barra de título de uma janela em tiling solta-a suavemente para flutuante sob o cursor
    if (!PWINDOW->isFloating()) {
        const Vector2D mouse     = g_pInputManager->getMouseCoordsInternal();
        const Vector2D oldPos    = PWINDOW->position(Desktop::View::IGeometric::GEOMETRIC_CURRENT);
        const Vector2D oldSize   = PWINDOW->size(Desktop::View::IGeometric::GEOMETRIC_CURRENT);
        const double   ratioX    = std::clamp((mouse.x - oldPos.x) / std::max(1.0, oldSize.x), 0.12, 0.88);
        const double   barHeight = sc<double>(std::max<int64_t>(1, g_pGlobalState->config.barHeight->value()));

        if (Fullscreen::controller() && Fullscreen::controller()->isFullscreen(PWINDOW))
            Fullscreen::controller()->setFullscreenMode(PWINDOW, Fullscreen::FSMODE_NONE, Fullscreen::FSMODE_NONE);

        (void)Config::Actions::floatWindow(Config::Actions::eTogglableAction::TOGGLE_ACTION_ENABLE, PWINDOW);
        ensureReasonableFloatingSize(PWINDOW);

        const Vector2D newSize = PWINDOW->size(Desktop::View::IGeometric::GEOMETRIC_GOAL);
        double         targetX = std::round(mouse.x - newSize.x * ratioX);
        double         targetY = std::round(mouse.y + barHeight * 0.5);

        if (const auto PMONITOR = PWINDOW->m_monitor.lock()) {
            const double minX = PMONITOR->m_position.x - newSize.x * 0.5;
            const double maxX = PMONITOR->m_position.x + PMONITOR->m_size.x - newSize.x * 0.5;
            const double minY = PMONITOR->m_position.y + barHeight;
            const double maxY = PMONITOR->m_position.y + PMONITOR->m_size.y - 48.0;
            targetX           = std::clamp(targetX, minX, std::max(minX, maxX));
            targetY           = std::clamp(targetY, minY, std::max(minY, maxY));
        }

        (void)Config::Actions::move({targetX, targetY}, false, PWINDOW);
        Desktop::windowState()->raise(PWINDOW);
    }

    g_layoutManager->beginDragTarget(PWINDOW->layoutTarget(), MBIND_MOVE);
    m_bDraggingThis = true;
    LOG(Log::DEBUG, "[hyprbars] Dragging initiated on {:x}", (uintptr_t)PWINDOW.get());
    return;
}

bool CHyprBar::doButtonPress(Config::INTEGER barPadding, Config::INTEGER barButtonPadding, Config::INTEGER barHeight, Vector2D COORDS, const bool BUTTONSRIGHT) {
    //check if on a button
    float      offset  = barPadding;
    const auto PWINDOW = m_pWindow.lock();

    for (auto& b : g_pGlobalState->buttons) {
        const auto BARBUF     = Vector2D{assignedBoxGlobal().w, sc<double>(barHeight)};
        Vector2D   currentPos = Vector2D{(BUTTONSRIGHT ? BARBUF.x - barButtonPadding - b.size - offset : offset), (BARBUF.y - b.size) / 2.0}.floor();

        if (VECINRECT(COORDS, currentPos.x, currentPos.y, currentPos.x + b.size + barButtonPadding, currentPos.y + b.size)) {
            executeBarAction(b.cmd, PWINDOW);
            return true;
        }

        offset += barButtonPadding + b.size;
    }
    return false;
}

void CHyprBar::renderBarTitle(const Vector2D& bufferSize, const float scale) {
    const auto COLORVAL         = g_pGlobalState->config.textColor->value();
    const auto SIZE             = g_pGlobalState->config.barTextSize->value();
    const auto WEIGHT           = g_pGlobalState->config.barTextWeight->value();
    const auto FONT             = g_pGlobalState->config.barTextFont->value();
    const auto ALIGN            = g_pGlobalState->config.barTextAlign->value();
    const auto BARPADDING       = g_pGlobalState->config.barPadding->value();
    const auto BARBUTTONPADDING = g_pGlobalState->config.barButtonPadding->value();

    float      buttonSizes = BARBUTTONPADDING;
    for (auto& b : g_pGlobalState->buttons) {
        buttonSizes += b.size + BARBUTTONPADDING;
    }

    const int  scaledSize        = std::round(SIZE * scale);
    const auto scaledButtonsSize = buttonSizes * scale;
    const auto scaledBarPadding  = BARPADDING * scale;
    const int  paddingTotal      = scaledBarPadding * 2 + scaledButtonsSize + (ALIGN != "left" && ALIGN != "right" ? scaledButtonsSize : 0);
    const int  maxWidth          = std::clamp(sc<int>(bufferSize.x - paddingTotal), 0, INT_MAX);

    if (m_szLastTitle.empty() || maxWidth < 1) {
        m_pTextTex = nullptr;
        return;
    }

    const CHyprColor COLOR = m_bForcedTitleColor.value_or(configColor(COLORVAL));
    m_pTextTex             = g_pHyprRenderer->renderText(m_szLastTitle, COLOR, scaledSize, false, FONT, maxWidth, WEIGHT.m_value);
}

size_t CHyprBar::getVisibleButtonCount(Config::INTEGER barButtonPadding, Config::INTEGER barPadding, const Vector2D& bufferSize, const float scale) {
    float  availableSpace = bufferSize.x - barPadding * scale * 2;
    size_t count          = 0;

    for (const auto& button : g_pGlobalState->buttons) {
        const float buttonSpace = (button.size + barButtonPadding) * scale;
        if (availableSpace >= buttonSpace) {
            count++;
            availableSpace -= buttonSpace;
        } else
            break;
    }

    return count;
}

void CHyprBar::renderBarButtons(Render::CRenderContext& ctx, CBox* barBox, const float scale, const float a) {
    if (g_pGlobalState->config.buttonsOnHover->value() && !m_bBarHovered)
        return;

    const auto BARBUTTONPADDING = g_pGlobalState->config.barButtonPadding->value();
    const auto BARPADDING       = g_pGlobalState->config.barPadding->value();
    const auto ALIGNBUTTONS     = g_pGlobalState->config.barButtonsAlignment->value();
    const auto INACTIVECOLOR    = g_pGlobalState->config.inactiveButtonColor->value();

    const bool BUTTONSRIGHT    = ALIGNBUTTONS != "left";
    const auto visibleCount    = getVisibleButtonCount(BARBUTTONPADDING, BARPADDING, Vector2D{barBox->w, barBox->h}, scale);
    const bool INVALIDATEICONS = m_bButtonsDirty || m_bWindowSizeChanged;

    int        offset = BARPADDING * scale;
    for (size_t i = 0; i < visibleCount; ++i) {
        auto&      button           = g_pGlobalState->buttons[i];
        const auto scaledButtonSize = button.size * scale;
        const auto scaledButtonsPad = BARBUTTONPADDING * scale;

        auto       color = button.bgcol;

        if (INACTIVECOLOR > 0) {
            color = m_bWindowHasFocus ? color : configColor(INACTIVECOLOR);
            if (INVALIDATEICONS && button.userfg && button.iconTex)
                button.iconTex = nullptr;
        }

        color.a *= a;

        CBox buttonBox = {barBox->x + (BUTTONSRIGHT ? barBox->w - offset - scaledButtonSize : offset), barBox->y + (barBox->h - scaledButtonSize) / 2.0, scaledButtonSize,
                          scaledButtonSize};
        buttonBox.round();

        g_pHyprOpenGL->renderRect(ctx, buttonBox, color, {.round = sc<int>(std::round(scaledButtonSize / 2.0)), .roundingPower = 2.F});

        offset += scaledButtonsPad + scaledButtonSize;
    }
}

void CHyprBar::renderBarButtonsText(Render::CRenderContext& ctx, CBox* barBox, const float scale, const float a) {
    if (g_pGlobalState->config.buttonsOnHover->value() && !m_bBarHovered)
        return;

    const auto HEIGHT           = g_pGlobalState->config.barHeight->value();
    const auto BARBUTTONPADDING = g_pGlobalState->config.barButtonPadding->value();
    const auto BARPADDING       = g_pGlobalState->config.barPadding->value();
    const auto ALIGNBUTTONS     = g_pGlobalState->config.barButtonsAlignment->value();
    const auto ICONONHOVER      = g_pGlobalState->config.iconOnHover->value();

    const bool BUTTONSRIGHT = ALIGNBUTTONS != "left";
    const auto visibleCount = getVisibleButtonCount(BARBUTTONPADDING, BARPADDING, Vector2D{barBox->w, barBox->h}, scale);
    const auto COORDS       = cursorRelativeToBar();

    int        offset        = BARPADDING * scale;
    float      noScaleOffset = BARPADDING;

    for (size_t i = 0; i < visibleCount; ++i) {
        auto&      button           = g_pGlobalState->buttons[i];
        const auto scaledButtonSize = button.size * scale;
        const auto scaledButtonsPad = BARBUTTONPADDING * scale;

        // check if hovering here
        const auto BARBUF     = Vector2D{assignedBoxGlobal().w, sc<double>(HEIGHT)};
        Vector2D   currentPos = Vector2D{(BUTTONSRIGHT ? BARBUF.x - BARBUTTONPADDING - button.size - noScaleOffset : noScaleOffset), (BARBUF.y - button.size) / 2.0}.floor();
        bool       hovering   = VECINRECT(COORDS, currentPos.x, currentPos.y, currentPos.x + button.size + BARBUTTONPADDING, currentPos.y + button.size);
        noScaleOffset += BARBUTTONPADDING + button.size;

        const bool NEEDICON = !button.icon.empty() &&
            (!button.iconTex || button.iconTex->m_texID == 0 || !button.m_fIconScale.has_value() || std::abs(button.m_fIconScale.value_or(0.F) - scale) > 1e-6);
        if (NEEDICON) {
            // render icon
            auto fgcol = button.userfg ? button.fgcol : (button.bgcol.r + button.bgcol.g + button.bgcol.b < 1) ? CHyprColor(0xFFFFFFFF) : CHyprColor(0xFF000000);

            button.iconTex =
                g_pHyprRenderer->renderText(button.icon, fgcol, std::round(button.size * 0.62 * scale), false, g_pGlobalState->config.barTextFont->value(), scaledButtonSize);
            button.m_fIconScale = scale;
        }

        if (!button.iconTex || button.iconTex->m_texID == 0)
            continue;

        const auto iconX = barBox->x + (BUTTONSRIGHT ? barBox->width - offset - scaledButtonSize / 2.0 : offset + scaledButtonSize / 2.0) - button.iconTex->m_size.x / 2.0;
        const auto iconY = barBox->y + barBox->height / 2.0 - button.iconTex->m_size.y / 2.0;
        CBox       pos   = {iconX, iconY, button.iconTex->m_size.x, button.iconTex->m_size.y};
        pos.round(); // snap to whole pixels, otherwise the icon is sampled at a half-pixel offset and blurs

        if (!ICONONHOVER || (ICONONHOVER && m_iButtonHoverState > 0))
            g_pHyprOpenGL->renderTexture(ctx, button.iconTex, pos, {.a = a});
        offset += scaledButtonsPad + scaledButtonSize;

        bool currentBit = (m_iButtonHoverState & (1 << i)) != 0;
        if (hovering != currentBit) {
            m_iButtonHoverState ^= (1 << i);
            // damage to get rid of some artifacts when icons are "hidden"
            damageEntire();
        }
    }
}

void CHyprBar::draw(Render::CRenderContext& ctx, PHLMONITOR monitor, const float& a, const Render::SWindowRenderPresentation& presentation) {
    const auto ENABLED = g_pGlobalState->config.enabled->value();

    if (m_bLastEnabledState != ENABLED) {
        m_bLastEnabledState = ENABLED;
        g_pDecorationPositioner->repositionDeco(this);
    }

    if (m_hidden || !validMapped(m_pWindow) || !ENABLED)
        return;

    const auto PWINDOW = m_pWindow.lock();

    if (!PWINDOW->m_ruleApplicator->decorate().valueOrDefault())
        return;

    auto data = CBarPassElement::SBarData{this, a, presentation};
    Render::IHyprRenderer::addPassElement(ctx, makeUnique<CBarPassElement>(data));
}

void CHyprBar::renderPass(Render::CRenderContext& ctx, PHLMONITOR pMonitor, const float& a) {
    const auto  PWINDOW = m_pWindow.lock();

    static auto PENABLEBLURGLOBAL = CConfigValue<Config::BOOL>("decoration:blur:enabled");
    const auto  BARCOLOR          = g_pGlobalState->config.barColor->value();
    const auto  HEIGHT            = g_pGlobalState->cachedBarHeight;
    const auto  FRAME             = std::max<int>(0, g_pGlobalState->cachedBarFrameSize);
    const auto  PRECEDENCE        = g_pGlobalState->config.barPrecedenceOverBorder->value();
    const bool  BUTTONSRIGHT      = g_pGlobalState->cachedButtonsRight;
    const auto  ENABLETITLE       = g_pGlobalState->config.barTitleEnabled->value();
    const auto  ENABLEBLUR        = g_pGlobalState->config.barBlur->value();
    const auto  INACTIVECOLOR     = g_pGlobalState->config.inactiveButtonColor->value();

    if (INACTIVECOLOR > 0) {
        bool currentWindowFocus = PWINDOW == Desktop::focusState()->window();
        if (currentWindowFocus != m_bWindowHasFocus) {
            m_bWindowHasFocus = currentWindowFocus;
            m_bButtonsDirty   = true;
        }
    }

    const CHyprColor DEST_COLOR = m_bForcedBarColor.value_or(configColor(BARCOLOR));
    if (DEST_COLOR != m_cRealBarColor->goal())
        *m_cRealBarColor = DEST_COLOR;

    CHyprColor color = m_cRealBarColor->value();

    color.a *= a;
    const bool SHOULDBLUR = ENABLEBLUR && *PENABLEBLURGLOBAL && color.a < 1.F;

    if (HEIGHT < 1) {
        m_iLastHeight = HEIGHT;
        return;
    }

    const auto PWORKSPACE      = PWINDOW->m_workspace;
    const auto WORKSPACEOFFSET = PWORKSPACE && !(PWINDOW->m_state & Desktop::View::WINDOW_STATE_PINNED) ? PWORKSPACE->m_renderOffset->value() : Vector2D();

    const auto ROUNDING = PWINDOW->presentation().rounding() + (PRECEDENCE ? 0 : PWINDOW->presentation().borderSize());

    const auto scaledRounding = ROUNDING > 0
        ? (FRAME > 0 ? std::round(ROUNDING * pMonitor->m_scale) : (ROUNDING * pMonitor->m_scale - 2 /* idk why but otherwise it looks bad due to the gaps */))
        : 0;

    m_seExtents = {{FRAME, sc<int>(HEIGHT)}, {FRAME, FRAME}};

    const auto DECOBOX = assignedBoxGlobal();
    const auto WINPOS  = PWINDOW->position(Desktop::View::IGeometric::GEOMETRIC_CURRENT);
    const auto WINSIZE = PWINDOW->size(Desktop::View::IGeometric::GEOMETRIC_CURRENT);
    const auto FLOATOFF = PWINDOW->presentation().floatingOffset();

    if (WINSIZE != m_vLastWinSize) {
        m_vLastWinSize       = WINSIZE;
        m_bWindowSizeChanged = true;
    }

    const Vector2D BARBUF = {DECOBOX.w * pMonitor->m_scale, sc<double>(HEIGHT) * pMonitor->m_scale};

    CBox titleBarBox = {DECOBOX.x - pMonitor->m_position.x, DECOBOX.y - pMonitor->m_position.y, DECOBOX.w,
                        FRAME > 0 ? (WINSIZE.y + HEIGHT + FRAME) : (DECOBOX.h + ROUNDING * 3)};

    titleBarBox.translate(FLOATOFF).scale(pMonitor->m_scale).round();

    if (titleBarBox.w < 1 || titleBarBox.h < 1)
        return;

    const bool isWindowFocused = (PWINDOW == Desktop::focusState()->window());
    const bool isTransforming  = PWINDOW->effects().hasActiveTransformers();
    const bool effectiveBlur   = SHOULDBLUR && !isTransforming;

    // Culling exato de dano na Intel UHD 620:
    // Quando apenas o miolo da janela repinta (ex.: vídeo 60fps no Firefox ou digitação no terminal)
    // sem atingir a barra superior de 29px nem a moldura de 5px, pula 100% do stencil, blur e shaders da barra!
    CBox               scissorBox     = titleBarBox;
    const int          SCALEDTEXTSIZE = std::round(g_pGlobalState->config.barTextSize->value() * pMonitor->m_scale);
    const std::string& TITLE          = m_forcedTitle.has_value() ? *m_forcedTitle : PWINDOW->metadata().title();
    const bool         titleDirty     = ENABLETITLE &&
        (m_szLastTitle != TITLE || m_bWindowSizeChanged || !m_pTextTex || m_pTextTex->m_texID == 0 || m_bTitleColorChanged || m_iLastScaledTextSize != SCALEDTEXTSIZE);

    if (!isTransforming && !titleDirty && !m_bButtonsDirty && pMonitor->m_transform == WL_OUTPUT_TRANSFORM_NORMAL && !ctx.m_data.damage.empty()) {
        const double innerMargin = std::ceil((PWINDOW->presentation().rounding() + 3.0) * pMonitor->m_scale);
        CBox         safeInner   = {
            (WINPOS.x + WORKSPACEOFFSET.x + FLOATOFF.x - pMonitor->m_position.x) * pMonitor->m_scale + innerMargin,
            (WINPOS.y + WORKSPACEOFFSET.y + FLOATOFF.y - pMonitor->m_position.y) * pMonitor->m_scale + innerMargin,
            WINSIZE.x * pMonitor->m_scale - innerMargin * 2.0,
            WINSIZE.y * pMonitor->m_scale - innerMargin * 2.0,
        };

        CRegion ringDmg = ctx.m_data.damage;
        ringDmg.intersect(titleBarBox.x, titleBarBox.y, titleBarBox.w, titleBarBox.h);
        if (safeInner.w > 4.0 && safeInner.h > 4.0)
            ringDmg.subtract(CRegion{safeInner});
        if (ringDmg.empty())
            return;

        CBox dmgExt = ringDmg.getExtents();
        dmgExt.expand(2.0);
        scissorBox = titleBarBox.intersection(dmgExt);
        if (scissorBox.w < 1.0 || scissorBox.h < 1.0)
            return;
    }

    g_pHyprOpenGL->scissor(ctx, scissorBox);

    if (ROUNDING || FRAME > 0) {
        // Recorta o interior da janela via Stencil Buffer respeitando exatamente o raio arredondado da janela (inset 1px)
        // para eliminar qualquer buraco/fresta nos 4 cantos arredondados sem acumular alfa em apps transparentes
        const double inset = 1.0;
        CBox windowBox = {WINPOS.x + FLOATOFF.x - pMonitor->m_position.x + inset,
                          WINPOS.y + FLOATOFF.y - pMonitor->m_position.y + inset,
                          WINSIZE.x - inset * 2.0,
                          WINSIZE.y - inset * 2.0};

        if (windowBox.w < 1 || windowBox.h < 1)
            return;

        glClearStencil(0);
        glClear(GL_STENCIL_BUFFER_BIT);

        g_pHyprOpenGL->setCapStatus(GL_STENCIL_TEST, true);

        glStencilFunc(GL_ALWAYS, 1, -1);
        glStencilOp(GL_KEEP, GL_KEEP, GL_REPLACE);

        glColorMask(GL_FALSE, GL_FALSE, GL_FALSE, GL_FALSE);

        const int innerRound = std::max(0, sc<int>(std::round(PWINDOW->presentation().rounding() * pMonitor->m_scale)));

        windowBox.translate(WORKSPACEOFFSET).scale(pMonitor->m_scale).round();
        g_pHyprOpenGL->renderRect(ctx, windowBox, CHyprColor(0, 0, 0, 0),
                                  CHyprOpenGLImpl::SRectRenderData{.round = innerRound, .roundingPower = m_pWindow->presentation().roundingPower()});
        glColorMask(GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE);

        glStencilFunc(GL_NOTEQUAL, 1, -1);
        glStencilOp(GL_KEEP, GL_KEEP, GL_REPLACE);
    }

    if (effectiveBlur) {
        // 1. Fundo desfocado puro do Hyprland (mesmo pipeline para tiling e floating; culling por ringDmg evita custo em frames internos)
        g_pHyprOpenGL->renderRect(ctx, titleBarBox, CHyprColor(0.0f, 0.0f, 0.0f, 0.004f),
                                  CHyprOpenGLImpl::SRectRenderData{.round = sc<int>(scaledRounding), .roundingPower = m_pWindow->presentation().roundingPower(), .blur = true, .blurA = a});
        // 2. Camada de cor translúcida sRGB exata (1:1 com Theme.barGlassBg na DynamicBar)
        g_pHyprOpenGL->renderRect(ctx, titleBarBox, color,
                                  CHyprOpenGLImpl::SRectRenderData{.round = sc<int>(scaledRounding), .roundingPower = m_pWindow->presentation().roundingPower()});
    } else {
        // Durante arraste/wobble, evita amostrar blur de tela dentro do FBO deformado (zero distorção no papel de parede)
        CHyprColor drawCol = color;
        if (SHOULDBLUR && isTransforming)
            drawCol.a = std::min<double>(0.94, drawCol.a + 0.14);
        g_pHyprOpenGL->renderRect(ctx, titleBarBox, drawCol,
                                  CHyprOpenGLImpl::SRectRenderData{.round = sc<int>(scaledRounding), .roundingPower = m_pWindow->presentation().roundingPower()});
    }

    // render title
    if (titleDirty) {
        m_szLastTitle = TITLE;
        renderBarTitle(BARBUF, pMonitor->m_scale);
        m_iLastScaledTextSize = SCALEDTEXTSIZE;
    }

    if (ROUNDING || FRAME > 0) {
        // cleanup stencil antes das texturas/borda Liquid Glass para funcionar 100% com blur ligado ou desligado (ex.: Modo Economia)
        glClearStencil(0);
        glClear(GL_STENCIL_BUFFER_BIT);
        g_pHyprOpenGL->setCapStatus(GL_STENCIL_TEST, false);
        glStencilMask(-1);
        glStencilFunc(GL_ALWAYS, 1, 0xFF);
    }

    renderLiquidGlassOverlays(ctx, titleBarBox, BARBUF.y, sc<double>(FRAME) * pMonitor->m_scale, sc<int>(scaledRounding),
                              m_pWindow->presentation().roundingPower(), pMonitor->m_scale, a, isWindowFocused);

    CBox textBox = {titleBarBox.x, titleBarBox.y, BARBUF.x, BARBUF.y};
    if (ENABLETITLE && m_pTextTex) {
        const auto BARPADDING       = g_pGlobalState->config.barPadding->value();
        const auto BARBUTTONPADDING = g_pGlobalState->config.barButtonPadding->value();
        const auto ALIGN            = g_pGlobalState->config.barTextAlign->value();

        float      buttonSizes = BARBUTTONPADDING;
        for (auto& b : g_pGlobalState->buttons) {
            buttonSizes += b.size + BARBUTTONPADDING;
        }

        const auto scaledBorderSize  = PWINDOW->presentation().borderSize() * pMonitor->m_scale;
        const auto scaledButtonsSize = buttonSizes * pMonitor->m_scale;
        const auto scaledBarPadding  = BARPADDING * pMonitor->m_scale;
        const auto xOffset           = ALIGN == "left"  ? std::round(scaledBarPadding + (BUTTONSRIGHT ? 0 : scaledButtonsSize)) :
                                       ALIGN == "right" ? std::round(BARBUF.x - scaledBarPadding - (BUTTONSRIGHT ? scaledButtonsSize : 0) - m_pTextTex->m_size.x) :
                                                          std::round(((BARBUF.x - scaledBorderSize) / 2.0 - m_pTextTex->m_size.x / 2.0));
        const auto yOffset           = std::round((BARBUF.y - m_pTextTex->m_size.y) / 2.0);
        CBox       titleBox          = {textBox.x + xOffset, textBox.y + yOffset, m_pTextTex->m_size.x, m_pTextTex->m_size.y};

        g_pHyprOpenGL->renderTexture(ctx, m_pTextTex, titleBox, {.a = a});
    }

    renderBarButtons(ctx, &textBox, pMonitor->m_scale, a);
    m_bButtonsDirty = false;

    g_pHyprOpenGL->scissor(ctx, nullptr);

    renderBarButtonsText(ctx, &textBox, pMonitor->m_scale, a);

    m_bWindowSizeChanged = false;
    m_bTitleColorChanged = false;

    // dynamic updates change the extents
    if (m_iLastHeight != HEIGHT || m_iLastFrameSize != FRAME) {
        PWINDOW->layoutTarget()->recalc();
        m_iLastHeight    = HEIGHT;
        m_iLastFrameSize = FRAME;
    }
}

eDecorationType CHyprBar::getDecorationType() {
    return DECORATION_CUSTOM;
}

void CHyprBar::updateWindow(PHLWINDOW pWindow) {
    damageEntire();
}

void CHyprBar::onConfigReloaded() {
    m_bButtonsDirty      = true;
    m_bTitleColorChanged = true;
    m_pTextTex           = nullptr;

    g_pDecorationPositioner->repositionDeco(this);
    damageEntire();
}

void CHyprBar::damageEntire() {
    const auto FRAME = std::max<int>(0, sc<int>(g_pGlobalState->config.barFrameSize->value()));
    if (FRAME > 0 && validMapped(m_pWindow)) {
        const auto PWINDOW         = m_pWindow.lock();
        const auto HEIGHT          = g_pGlobalState->config.barHeight->value();
        const auto WINPOS          = PWINDOW->position(Desktop::View::IGeometric::GEOMETRIC_CURRENT);
        const auto WINSIZE         = PWINDOW->size(Desktop::View::IGeometric::GEOMETRIC_CURRENT);
        const auto FLOATOFF        = PWINDOW->presentation().floatingOffset();
        const auto PWORKSPACE      = PWINDOW->m_workspace;
        const auto WORKSPACEOFFSET = PWORKSPACE && !(PWINDOW->m_state & Desktop::View::WINDOW_STATE_PINNED) ? PWORKSPACE->m_renderOffset->value() : Vector2D();
        CBox       fullBox         = {WINPOS.x - FRAME + WORKSPACEOFFSET.x + FLOATOFF.x, WINPOS.y - HEIGHT + WORKSPACEOFFSET.y + FLOATOFF.y,
                                      WINSIZE.x + 2.0 * FRAME, WINSIZE.y + HEIGHT + FRAME};
        g_pHyprRenderer->damageBox(fullBox);
        return;
    }
    g_pHyprRenderer->damageBox(assignedBoxGlobal());
}

bool CHyprBar::isTranslucentBar() const {
    if (m_cRealBarColor)
        return m_cRealBarColor->value().a < 0.999f;
    const CHyprColor col = m_bForcedBarColor.value_or(configColor(g_pGlobalState->config.barColor->value()));
    return col.a < 0.999f;
}

Vector2D CHyprBar::cursorRelativeToBar() {
    return g_pInputManager->getMouseCoordsInternal() - assignedBoxGlobal().pos();
}

eDecorationLayer CHyprBar::getDecorationLayer() {
    return DECORATION_LAYER_UNDER;
}

uint64_t CHyprBar::getDecorationFlags() {
    return DECORATION_ALLOWS_MOUSE_INPUT | (g_pGlobalState->config.barPartOfWindow->value() ? DECORATION_PART_OF_MAIN_WINDOW : 0);
}

CBox CHyprBar::assignedBoxGlobal() {
    if (!validMapped(m_pWindow))
        return {};

    const auto PWINDOW         = m_pWindow.lock();
    const auto FRAME           = std::max<int>(0, sc<int>(g_pGlobalState->config.barFrameSize->value()));
    const auto PWORKSPACE      = PWINDOW->m_workspace;
    const auto WORKSPACEOFFSET = PWORKSPACE && !(PWINDOW->m_state & Desktop::View::WINDOW_STATE_PINNED) ? PWORKSPACE->m_renderOffset->value() : Vector2D();

    if (FRAME > 0) {
        const auto HEIGHT  = g_pGlobalState->config.barHeight->value();
        const auto WINPOS  = PWINDOW->position(Desktop::View::IGeometric::GEOMETRIC_CURRENT);
        const auto WINSIZE = PWINDOW->size(Desktop::View::IGeometric::GEOMETRIC_CURRENT);
        return CBox{WINPOS.x - FRAME + WORKSPACEOFFSET.x, WINPOS.y - HEIGHT + WORKSPACEOFFSET.y, WINSIZE.x + 2.0 * FRAME, sc<double>(HEIGHT)};
    }

    CBox box = m_bAssignedBox;
    box.translate(g_pDecorationPositioner->getEdgeDefinedPoint(DECORATION_EDGE_TOP, PWINDOW));

    return box.translate(WORKSPACEOFFSET);
}

PHLWINDOW CHyprBar::getOwner() {
    return m_pWindow.lock();
}

void CHyprBar::setTitle(std::optional<std::string> title) {
    m_forcedTitle = std::move(title);
    damageEntire();
}

void CHyprBar::updateRules() {
    const auto PWINDOW              = m_pWindow.lock();
    auto       prevHidden           = m_hidden;
    auto       prevForcedTitleColor = m_bForcedTitleColor;

    m_bForcedBarColor   = std::nullopt;
    m_bForcedTitleColor = std::nullopt;
    m_hidden            = false;

    if (PWINDOW->m_ruleApplicator->m_otherProps.props.contains(g_pGlobalState->nobarRuleIdx))
        m_hidden = truthy(PWINDOW->m_ruleApplicator->m_otherProps.props.at(g_pGlobalState->nobarRuleIdx)->effect);
    if (PWINDOW->m_ruleApplicator->m_otherProps.props.contains(g_pGlobalState->barColorRuleIdx))
        m_bForcedBarColor = CHyprColor(Config::ParserUtils::parseColor(PWINDOW->m_ruleApplicator->m_otherProps.props.at(g_pGlobalState->barColorRuleIdx)->effect).value_or(0));
    if (PWINDOW->m_ruleApplicator->m_otherProps.props.contains(g_pGlobalState->titleColorRuleIdx))
        m_bForcedTitleColor = CHyprColor(Config::ParserUtils::parseColor(PWINDOW->m_ruleApplicator->m_otherProps.props.at(g_pGlobalState->titleColorRuleIdx)->effect).value_or(0));

    if (prevHidden != m_hidden)
        g_pDecorationPositioner->repositionDeco(this);
    if (prevForcedTitleColor != m_bForcedTitleColor)
        m_bTitleColorChanged = true;
}

void CHyprBar::damageOnButtonHover() {
    const auto HEIGHT = g_pGlobalState->config.barHeight->value();
    const auto BOX    = assignedBoxGlobal();
    const auto COORDS = g_pInputManager->getMouseCoordsInternal() - BOX.pos();

    // Rejeição aritmética imediata (O(1), 0 hit-test) quando o cursor está fora da faixa da barra desta janela
    if (!VECINRECT(COORDS, 0, 0, BOX.w, sc<double>(HEIGHT))) {
        if (m_bButtonHovered) {
            m_bButtonHovered = false;
            damageEntire();
        }
        return;
    }

    if (!inputIsValid()) {
        if (m_bButtonHovered) {
            m_bButtonHovered = false;
            damageEntire();
        }
        return;
    }

    const auto BARPADDING       = g_pGlobalState->config.barPadding->value();
    const auto BARBUTTONPADDING = g_pGlobalState->config.barButtonPadding->value();
    const auto ALIGNBUTTONS     = g_pGlobalState->config.barButtonsAlignment->value();
    const bool BUTTONSRIGHT     = ALIGNBUTTONS != "left";

    float offset = BARPADDING;

    for (auto& b : g_pGlobalState->buttons) {
        const auto BARBUF     = Vector2D{assignedBoxGlobal().w, sc<double>(HEIGHT)};
        Vector2D   currentPos = Vector2D{(BUTTONSRIGHT ? BARBUF.x - BARBUTTONPADDING - b.size - offset : offset), (BARBUF.y - b.size) / 2.0}.floor();

        bool       hover = VECINRECT(COORDS, currentPos.x, currentPos.y, currentPos.x + b.size + BARBUTTONPADDING, currentPos.y + b.size);

        if (hover != m_bButtonHovered) {
            m_bButtonHovered = hover;
            damageEntire();
        }

        offset += BARBUTTONPADDING + b.size;
    }
}

// =============================================================================
// CHyprBarShadow — Sombra Dedicada na Camada DECORATION_LAYER_BOTTOM
// Renderiza fora do FBO do wobble, seguindo a janela a 60 FPS no arraste flutuante/tiling
// =============================================================================

CHyprBarShadow::CHyprBarShadow(PHLWINDOW pWindow, WP<CHyprBar> bar) : IHyprWindowDecoration(pWindow), m_pWindow(pWindow), m_bar(std::move(bar)) {
    m_bLastActiveState = shouldRenderShadow();
}

CHyprBarShadow::~CHyprBarShadow() {
    if (g_pGlobalState)
        std::erase(g_pGlobalState->shadows, m_self);
}

bool CHyprBarShadow::shouldRenderShadow() const {
    if (!g_pGlobalState || !g_pGlobalState->config.enabled->value())
        return false;

    const auto FRAME = std::max<int>(0, sc<int>(g_pGlobalState->config.barFrameSize->value()));
    if (FRAME <= 0)
        return false;

    const bool hasShadow = (g_pGlobalState->config.barShadowContactColor->value() > 0) || (g_pGlobalState->config.barShadowDiffuseColor->value() > 0);
    if (!hasShadow)
        return false;

    if (auto bar = m_bar.lock(); bar && bar->isHidden())
        return false;

    return true;
}

SDecorationPositioningInfo CHyprBarShadow::getPositioningInfo() {
    SDecorationPositioningInfo info;
    info.policy   = DECORATION_POSITION_ABSOLUTE;
    info.edges    = DECORATION_EDGE_TOP | DECORATION_EDGE_BOTTOM | DECORATION_EDGE_LEFT | DECORATION_EDGE_RIGHT;
    info.priority = 10000;
    info.reserved = false;

    if (shouldRenderShadow())
        info.desiredExtents = {{32, 10}, {32, 44}};
    else
        info.desiredExtents = {{0, 0}, {0, 0}};

    return info;
}

void CHyprBarShadow::onPositioningReply(const SDecorationPositioningReply&) {
    ;
}

void CHyprBarShadow::draw(Render::CRenderContext& ctx, PHLMONITOR, const float& a, const Render::SWindowRenderPresentation& presentation) {
    const bool active = shouldRenderShadow();
    if (m_bLastActiveState != active) {
        m_bLastActiveState = active;
        g_pDecorationPositioner->repositionDeco(this);
    }

    if (!active || !validMapped(m_pWindow))
        return;

    const auto PWINDOW = m_pWindow.lock();
    if (!PWINDOW || !PWINDOW->m_ruleApplicator->decorate().valueOrDefault())
        return;

    auto data = CBarShadowPassElement::SShadowData{m_self, a, presentation};
    Render::IHyprRenderer::addPassElement(ctx, makeUnique<CBarShadowPassElement>(data));
}

void CHyprBarShadow::renderPass(Render::CRenderContext& ctx, PHLMONITOR pMonitor, const float& a, const Render::SWindowRenderPresentation& presentation) {
    if (!pMonitor || !validMapped(m_pWindow) || !shouldRenderShadow())
        return;

    const auto PWINDOW = m_pWindow.lock();
    if (!PWINDOW)
        return;

    const auto HEIGHT     = g_pGlobalState->config.barHeight->value();
    const auto FRAME      = std::max<int>(0, sc<int>(g_pGlobalState->config.barFrameSize->value()));
    const auto PRECEDENCE = g_pGlobalState->config.barPrecedenceOverBorder->value();
    if (HEIGHT < 1 || FRAME <= 0)
        return;

    const auto ROUNDING = PWINDOW->presentation().rounding() + (PRECEDENCE ? 0 : PWINDOW->presentation().borderSize());
    const int  scaledRounding = ROUNDING > 0 ? sc<int>(std::round(ROUNDING * pMonitor->m_scale)) : 0;

    const auto WINPOS   = PWINDOW->position(Desktop::View::IGeometric::GEOMETRIC_CURRENT);
    const auto WINSIZE  = PWINDOW->size(Desktop::View::IGeometric::GEOMETRIC_CURRENT);
    const auto WSOFF    = presentation.workspaceOffset;
    const auto FLOATOFF = presentation.floatingOffset;

    CBox logicalBox = {
        WINPOS.x - FRAME + WSOFF.x + FLOATOFF.x,
        WINPOS.y - HEIGHT + WSOFF.y + FLOATOFF.y,
        WINSIZE.x + 2.0 * FRAME,
        WINSIZE.y + HEIGHT + FRAME,
    };

    m_lastShadowBox = logicalBox;
    m_lastShadowBox.expand(48.0);

    CBox fullBox = {
        logicalBox.x - pMonitor->m_position.x,
        logicalBox.y - pMonitor->m_position.y,
        logicalBox.w,
        logicalBox.h,
    };
    fullBox.scale(pMonitor->m_scale).round();

    if (fullBox.w < 1 || fullBox.h < 1)
        return;

    // Pula sombra apenas quando a janela ocupa 100% da tela (fullscreen/maximizada sem margens)
    const bool fillsMonitor = (fullBox.w >= pMonitor->m_pixelSize.x - 4.0 && fullBox.h >= pMonitor->m_pixelSize.y - 4.0);
    if (fillsMonitor)
        return;

    const bool isWindowFocused = (PWINDOW == Desktop::focusState()->window());
    const bool isTransforming  = PWINDOW->effects().hasActiveTransformers();

    // Culling exato da sombra: se o frame só atualizou o interior da janela (vídeo/digitação/scroll),
    // pula 100% do stencil e dos passes de sombra
    if (!isTransforming && pMonitor->m_transform == WL_OUTPUT_TRANSFORM_NORMAL && !ctx.m_data.damage.empty()) {
        const double innerMargin = std::ceil((PWINDOW->presentation().rounding() + 3.0) * pMonitor->m_scale);
        CBox         safeInner   = {
            (WINPOS.x + WSOFF.x + FLOATOFF.x - pMonitor->m_position.x) * pMonitor->m_scale + innerMargin,
            (WINPOS.y + WSOFF.y + FLOATOFF.y - pMonitor->m_position.y) * pMonitor->m_scale + innerMargin,
            WINSIZE.x * pMonitor->m_scale - innerMargin * 2.0,
            WINSIZE.y * pMonitor->m_scale - innerMargin * 2.0,
        };
        CBox shadowClip = fullBox;
        shadowClip.expand(std::round(44.0 * pMonitor->m_scale));

        CRegion shDmg = ctx.m_data.damage;
        shDmg.intersect(shadowClip.x, shadowClip.y, shadowClip.w, shadowClip.h);
        if (safeInner.w > 4.0 && safeInner.h > 4.0)
            shDmg.subtract(CRegion{safeInner});
        if (shDmg.empty())
            return;
    }

    bool isTranslucent = false;
    if (auto bar = m_bar.lock())
        isTranslucent = bar->isTranslucentBar();
    else
        isTranslucent = configColor(g_pGlobalState->config.barColor->value()).a < 0.999f;

    // Durante arraste/wobble pula o recorte por stencil (evita buraco retangular rígido e corrupção do stencil do compositor)
    // e não sobrescreve o scissor de damage do Hyprland
    renderDynamicBarShadow(ctx, fullBox, scaledRounding, PWINDOW->presentation().roundingPower(), pMonitor->m_scale, a, isWindowFocused, isTranslucent && !isTransforming);
}

eDecorationType CHyprBarShadow::getDecorationType() {
    return DECORATION_SHADOW;
}

void CHyprBarShadow::updateWindow(PHLWINDOW) {
    damageEntire();
}

void CHyprBarShadow::damageEntire() {
    if (!m_lastShadowBox.empty())
        g_pHyprRenderer->damageBox(m_lastShadowBox);

    if (!validMapped(m_pWindow))
        return;

    const auto PWINDOW = m_pWindow.lock();
    if (!PWINDOW)
        return;

    const auto FRAME           = std::max<int>(0, sc<int>(g_pGlobalState->config.barFrameSize->value()));
    const auto HEIGHT          = g_pGlobalState->config.barHeight->value();
    const auto WINPOS          = PWINDOW->position(Desktop::View::IGeometric::GEOMETRIC_CURRENT);
    const auto WINSIZE         = PWINDOW->size(Desktop::View::IGeometric::GEOMETRIC_CURRENT);
    const auto FLOATOFF        = PWINDOW->presentation().floatingOffset();
    const auto PWORKSPACE      = PWINDOW->m_workspace;
    const auto WORKSPACEOFFSET = PWORKSPACE && !(PWINDOW->m_state & Desktop::View::WINDOW_STATE_PINNED) ? PWORKSPACE->m_renderOffset->value() : Vector2D();

    CBox shadowBox = {
        WINPOS.x - FRAME + WORKSPACEOFFSET.x + FLOATOFF.x,
        WINPOS.y - HEIGHT + WORKSPACEOFFSET.y + FLOATOFF.y,
        WINSIZE.x + 2.0 * FRAME,
        WINSIZE.y + HEIGHT + FRAME,
    };
    shadowBox.expand(48.0);
    m_lastShadowBox = shadowBox;
    g_pHyprRenderer->damageBox(shadowBox);
}

eDecorationLayer CHyprBarShadow::getDecorationLayer() {
    return DECORATION_LAYER_BOTTOM;
}

uint64_t CHyprBarShadow::getDecorationFlags() {
    return DECORATION_NON_SOLID;
}

std::string CHyprBarShadow::getDisplayName() {
    return "HyprbarShadow";
}

PHLWINDOW CHyprBarShadow::getOwner() {
    return m_pWindow.lock();
}

void CHyprBarShadow::onConfigReloaded() {
    g_pDecorationPositioner->repositionDeco(this);
    damageEntire();
}

void CHyprBarShadow::updateRules() {
    g_pDecorationPositioner->repositionDeco(this);
    damageEntire();
}
