#include "snapPreview.hpp"
#include "globals.hpp"

#include <hyprland/src/config/ConfigValue.hpp>
#include <hyprland/src/config/shared/complex/ComplexDataTypes.hpp>
#include <hyprland/src/desktop/state/FocusState.hpp>
#include <hyprland/src/desktop/state/WindowState.hpp>
#include <hyprland/src/desktop/view/window/Window.hpp>
#include <hyprland/src/layout/LayoutManager.hpp>
#include <hyprland/src/layout/space/Space.hpp>
#include <hyprland/src/managers/input/InputManager.hpp>
#include <hyprland/src/output/Monitor.hpp>
#include <hyprland/src/render/OpenGL.hpp>
#include <hyprland/src/render/Renderer.hpp>
#include <hyprland/src/state/MonitorState.hpp>
#include <hyprland/src/workspace/HLWorkspace.hpp>

#include <algorithm>
#include <cmath>
#include <limits>

using namespace Render::GL;

namespace {

    CHyprColor configAccentColor() {
        if (!g_pGlobalState || !g_pGlobalState->config.snapPreviewColor)
            return CHyprColor(0.537, 0.706, 0.980, 0.93);

        const uint64_t raw = sc<uint64_t>(g_pGlobalState->config.snapPreviewColor->value());
        if (raw == 0)
            return CHyprColor(0.537, 0.706, 0.980, 0.93);

        return CHyprColor{raw};
    }

    Config::CCssGapData readGapConfig(const char* name, int64_t fallback) {
        const auto val = CConfigValue<Config::IComplexConfigValue>(name);
        if (val.good() && val.ptr()) {
            const auto* gap = dynamic_cast<const Config::CCssGapData*>(val.ptr());
            if (gap)
                return *gap;
        }
        return Config::CCssGapData(fallback);
    }

    CBox halfBoxLeft(const CBox& b, double gapIn) {
        const double halfW = std::max(1.0, (b.w - gapIn * 2.0) * 0.5);
        return CBox{b.x, b.y, halfW, b.h};
    }

    CBox halfBoxRight(const CBox& b, double gapIn) {
        const double halfW = std::max(1.0, (b.w - gapIn * 2.0) * 0.5);
        return CBox{b.x + b.w - halfW, b.y, halfW, b.h};
    }

    CBox halfBoxTop(const CBox& b, double gapIn) {
        const double halfH = std::max(1.0, (b.h - gapIn * 2.0) * 0.5);
        return CBox{b.x, b.y, b.w, halfH};
    }

    CBox halfBoxBottom(const CBox& b, double gapIn) {
        const double halfH = std::max(1.0, (b.h - gapIn * 2.0) * 0.5);
        return CBox{b.x, b.y + b.h - halfH, b.w, halfH};
    }

    double distancePointToBox(const Vector2D& pt, const CBox& b) {
        const double dx = std::max({b.x - pt.x, 0.0, pt.x - (b.x + b.w)});
        const double dy = std::max({b.y - pt.y, 0.0, pt.y - (b.y + b.h)});
        return std::hypot(dx, dy);
    }

    bool boxesLookAdjacent(const CBox& a, const CBox& b, double maxGap) {
        const bool horizAdjacent =
            (std::abs((a.x + a.w) - b.x) <= maxGap || std::abs((b.x + b.w) - a.x) <= maxGap) &&
            std::abs(a.y - b.y) <= maxGap && std::abs(a.h - b.h) <= maxGap;
        const bool vertAdjacent =
            (std::abs((a.y + a.h) - b.y) <= maxGap || std::abs((b.y + b.h) - a.y) <= maxGap) &&
            std::abs(a.x - b.x) <= maxGap && std::abs(a.w - b.w) <= maxGap;
        return horizAdjacent || vertAdjacent;
    }

    PHLMONITOR findMonitorAt(const Vector2D& pos) {
        for (const auto& m : State::monitorState()->monitors()) {
            if (!m)
                continue;
            const CBox monBox = {m->m_position.x, m->m_position.y, m->m_size.x, m->m_size.y};
            if (monBox.containsPoint(pos))
                return m;
        }
        return Desktop::focusState()->monitor();
    }

} // namespace

CSnapPreviewPassElement::CSnapPreviewPassElement(const SSnapPreviewData& data_) : m_data(data_) {}

std::vector<UP<IPassElement>> CSnapPreviewPassElement::draw(Render::CRenderContext& ctx) {
    const auto pMonitor = ctx.m_data.pMonitor.lock();
    if (!pMonitor || m_data.alpha <= 0.004f || m_data.globalBox.w < 4.0 || m_data.globalBox.h < 4.0)
        return {};

    static auto PROUNDING      = CConfigValue<Config::INTEGER>("decoration:rounding");
    static auto PROUNDINGPOWER = CConfigValue<Config::FLOAT>("decoration:rounding_power");

    const float scale         = std::max(0.5f, pMonitor->m_scale);
    const int   rounding      = PROUNDING.good() ? std::max<int>(0, sc<int>(*PROUNDING)) : 10;
    const float roundingPower = PROUNDINGPOWER.good() ? std::max(1.0f, *PROUNDINGPOWER) : 2.0f;
    const int   scaledRound   = sc<int>(std::round(sc<float>(rounding) * scale));
    const int   borderPx      = std::max(2, sc<int>(std::round(2.0f * scale)));

    CBox localBox = m_data.globalBox;
    localBox.translate(-pMonitor->m_position).scale(scale).round();

    if (localBox.w <= borderPx * 4.0 || localBox.h <= borderPx * 4.0)
        return {};

    // 1. Translucent accent fill (lightweight single rect pass, no extra blur overhead on Intel UHD 620)
    CHyprColor fillCol = m_data.color;
    fillCol.a          = std::clamp<double>(0.18 * sc<double>(m_data.alpha), 0.0, 1.0);
    g_pHyprOpenGL->renderRect(ctx, localBox, fillCol,
                              CHyprOpenGLImpl::SRectRenderData{
                                  .round         = scaledRound,
                                  .roundingPower = roundingPower,
                              });

    // 2. Crisp rounded accent border inset by borderPx so outer contour matches localBox pixel-for-pixel
    CHyprColor borderCol = m_data.color;
    borderCol.a          = std::clamp<double>(0.78 * sc<double>(m_data.alpha), 0.0, 1.0);
    const Config::CGradientValueData borderGrad(borderCol);
    const CBox innerBorderBox = {
        localBox.x + borderPx,
        localBox.y + borderPx,
        localBox.w - borderPx * 2.0,
        localBox.h - borderPx * 2.0,
    };
    const int innerRound = std::max(0, scaledRound - borderPx);

    g_pHyprOpenGL->renderBorder(ctx, innerBorderBox, borderGrad,
                                CHyprOpenGLImpl::SBorderRenderData{
                                    .round         = innerRound,
                                    .roundingPower = roundingPower,
                                    .borderSize    = borderPx,
                                    .a             = 1.0f,
                                    .outerRound    = scaledRound,
                                });

    return {};
}

bool CSnapPreviewPassElement::needsLiveBlur(Render::CRenderContext&) {
    return false;
}

bool CSnapPreviewPassElement::needsPrecomputeBlur(Render::CRenderContext&) {
    return false;
}

std::optional<CBox> CSnapPreviewPassElement::boundingBox(Render::CRenderContext& ctx) {
    const auto pMonitor = ctx.m_data.pMonitor.lock();
    if (!pMonitor || m_data.globalBox.w < 1.0 || m_data.globalBox.h < 1.0)
        return std::nullopt;

    return m_data.globalBox.copy().translate(-pMonitor->m_position).expand(8.0);
}

CSnapPreviewController::CSnapPreviewController() {
    if (g_layoutManager && g_layoutManager->dragController()) {
        m_dragMotionListener = g_layoutManager->dragController()->m_events.motion.listen([this] { onDragMotion(); });
        m_dragEndListener    = g_layoutManager->dragController()->m_events.ended.listen([this] { onDragEnded(); });
    }
    m_renderStageListener = Event::bus()->m_events.render.stage.listen([this](Event::SRenderStageEvent e) { onRenderStage(e); });
}

CSnapPreviewController::~CSnapPreviewController() {
    reset();
}

void CSnapPreviewController::reset() {
    if (m_visualAlpha > 0.004f)
        damageBoxExpanded(m_visualBox);

    m_draggedTarget.reset();
    m_draggedWindow.reset();
    m_anchorTarget.reset();
    m_previewMonitor.reset();
    m_previewWorkspace.reset();
    m_wasDraggingTiled = false;
    m_isDragging       = false;
    m_zone             = eSnapZone::NONE;
    m_targetBox        = {};
    m_visualBox        = {};
    m_targetAlpha      = 0.0f;
    m_visualAlpha      = 0.0f;
    m_hasAnimTs        = false;
    m_emittedThisFrame = false;
}

void CSnapPreviewController::damageBoxExpanded(const CBox& box) const {
    if (!g_pHyprRenderer || box.w < 1.0 || box.h < 1.0)
        return;

    CBox dmg = box;
    dmg.expand(12.0);
    g_pHyprRenderer->damageBox(dmg);
}

void CSnapPreviewController::onDragMotion() {
    if (!g_layoutManager || !g_layoutManager->dragController() || !g_pInputManager)
        return;

    const auto& dc = g_layoutManager->dragController();
    if (dc->mode() != MBIND_MOVE) {
        if (m_targetAlpha > 0.0f || m_zone != eSnapZone::NONE) {
            damageBoxExpanded(m_visualBox);
            m_zone        = eSnapZone::NONE;
            m_targetAlpha = 0.0f;
        }
        return;
    }

    const auto target = dc->target();
    if (!target)
        return;

    const auto win = target->window();
    if (!win || !validMapped(win))
        return;

    m_isDragging       = true;
    m_draggedTarget    = target;
    m_draggedWindow    = win;
    m_wasDraggingTiled = dc->draggingTiled();

    const Vector2D      mouse    = g_pInputManager->getMouseCoordsInternal();
    const SComputedZone computed = computeDropZone(mouse, target);

    const bool hadPrevVisible = (m_visualAlpha > 0.004f);
    if (hadPrevVisible)
        damageBoxExpanded(m_visualBox);

    m_zone             = computed.zone;
    m_anchorTarget     = computed.anchorTarget;
    m_previewWorkspace = computed.workspace;

    if (computed.zone != eSnapZone::NONE && computed.box.w >= 40.0 && computed.box.h >= 40.0) {
        m_previewMonitor = computed.monitor;
        m_targetBox      = computed.box;
        m_targetAlpha    = 1.0f;

        // First appearance: start slightly inset at the target box so it pops in cleanly instead of flying from (0,0)
        if (!hadPrevVisible) {
            m_visualBox = m_targetBox;
            m_visualBox.expand(-10.0);
            m_lastAnimTs = Time::steadyNow();
            m_hasAnimTs  = true;
        }

        damageBoxExpanded(m_targetBox);
        damageBoxExpanded(m_visualBox);
    } else {
        m_targetAlpha = 0.0f;
        if (hadPrevVisible)
            damageBoxExpanded(m_visualBox);
    }
}

void CSnapPreviewController::onDragEnded() {
    if (!m_isDragging)
        return;

    const auto draggedTarget    = m_draggedTarget.lock();
    const bool wasDraggingTiled = m_wasDraggingTiled;

    if (m_visualAlpha > 0.004f)
        damageBoxExpanded(m_visualBox);

    if (draggedTarget && m_zone != eSnapZone::NONE)
        applySnapOnDrop(draggedTarget, wasDraggingTiled);

    reset();
}

CSnapPreviewController::SComputedZone CSnapPreviewController::computeDropZone(const Vector2D& mouse, const SP<Layout::ITarget>& draggedTarget) const {
    SComputedZone result{};

    const auto pMonitor = findMonitorAt(mouse);
    if (!pMonitor)
        return result;

    const auto pWorkspace = pMonitor->m_activeSpecialWorkspace ? pMonitor->m_activeSpecialWorkspace : pMonitor->m_activeWorkspace;
    if (!pWorkspace)
        return result;

    const auto space = pWorkspace->space();
    if (!space)
        return result;

    const CBox workArea = space->workArea(false);
    if (workArea.w < 80.0 || workArea.h < 80.0)
        return result;

    const Config::CCssGapData gapsOut = readGapConfig("general:gaps_out", 20);
    const Config::CCssGapData gapsIn  = readGapConfig("general:gaps_in", 5);
    const double              gapInH  = sc<double>(std::max<int64_t>(0, std::max(gapsIn.m_left, gapsIn.m_right)));
    const double              gapInV  = sc<double>(std::max<int64_t>(0, std::max(gapsIn.m_top, gapsIn.m_bottom)));

    const CBox innerWork = {
        workArea.x + sc<double>(gapsOut.m_left),
        workArea.y + sc<double>(gapsOut.m_top),
        std::max(1.0, workArea.w - sc<double>(gapsOut.m_left + gapsOut.m_right)),
        std::max(1.0, workArea.h - sc<double>(gapsOut.m_top + gapsOut.m_bottom)),
    };

    const auto draggedWin = draggedTarget ? draggedTarget->window() : nullptr;

    std::vector<SP<Layout::ITarget>> tiledTargets;
    std::vector<SP<Layout::ITarget>> otherFloatingTargets;

    for (const auto& weakT : space->targets()) {
        const auto t = weakT.lock();
        if (!t || t == draggedTarget)
            continue;

        const auto w = t->window();
        if (!w || !validMapped(w) || w->isHidden())
            continue;
        if (draggedWin && w == draggedWin)
            continue;

        if (t->floating())
            otherFloatingTargets.push_back(t);
        else
            tiledTargets.push_back(t);
    }

    result.monitor   = pMonitor;
    result.workspace = pWorkspace;

    // Case 1: No tiled windows exist on this workspace yet
    if (tiledTargets.empty()) {
        const CBox   monBox    = {pMonitor->m_position.x, pMonitor->m_position.y, pMonitor->m_size.x, pMonitor->m_size.y};
        const bool   nearTop   = (mouse.y <= workArea.y + 42.0);
        const bool   nearLeft  = (mouse.x <= monBox.x + 48.0);
        const bool   nearRight = (mouse.x >= monBox.x + monBox.w - 48.0);

        if (nearTop) {
            result.zone = eSnapZone::FULL;
            result.box  = innerWork;
            return result;
        }

        if (nearLeft || nearRight) {
            if (!otherFloatingTargets.empty()) {
                // Pair with the topmost other floating window on this workspace
                SP<Layout::ITarget> partner = otherFloatingTargets.back();
                const auto&         allWins = Desktop::windowState()->windows();
                for (auto it = allWins.rbegin(); it != allWins.rend(); ++it) {
                    const auto& w = *it;
                    if (!w || w == draggedWin || !validMapped(w) || w->isHidden())
                        continue;
                    for (const auto& cand : otherFloatingTargets) {
                        if (cand->window() == w) {
                            partner = cand;
                            goto found_partner;
                        }
                    }
                }
            found_partner:
                result.anchorTarget = partner;
                result.zone         = nearLeft ? eSnapZone::PAIR_LEFT : eSnapZone::PAIR_RIGHT;
                result.box          = nearLeft ? halfBoxLeft(innerWork, gapInH) : halfBoxRight(innerWork, gapInH);
                return result;
            }

            // Sole window on the screen: full dwindle tile
            result.zone = eSnapZone::FULL;
            result.box  = innerWork;
            return result;
        }

        return result;
    }

    // Case 2: One or more existing tiled windows — suggest splitting the hovered/adjacent tiled window
    SP<Layout::ITarget> hoveredTarget;
    double              bestDist = std::numeric_limits<double>::max();
    const double        maxSnapMargin = sc<double>(std::max({gapsOut.m_left, gapsOut.m_right, gapsOut.m_top, gapsOut.m_bottom, int64_t{20}})) + 36.0;

    for (const auto& t : tiledTargets) {
        const CBox b = t->position();
        if (b.w < 40.0 || b.h < 40.0)
            continue;

        const double d = distancePointToBox(mouse, b);
        if (d < bestDist && d <= maxSnapMargin) {
            bestDist      = d;
            hoveredTarget = t;
        }
    }

    if (!hoveredTarget)
        return result;

    const CBox   box   = hoveredTarget->position();
    const double zoneX = std::min(box.w * 0.40, std::clamp(box.w * 0.28, 48.0, 220.0));
    const double zoneY = std::min(box.h * 0.40, std::clamp(box.h * 0.28, 48.0, 180.0));

    const double dLeft   = std::max(0.0, mouse.x - box.x);
    const double dRight  = std::max(0.0, (box.x + box.w) - mouse.x);
    const double dTop    = std::max(0.0, mouse.y - box.y);
    const double dBottom = std::max(0.0, (box.y + box.h) - mouse.y);

    double    bestScore = 1.0; // must be strictly < 1.0 to enter an edge zone (center remains free for floating!)
    eSnapZone bestZone  = eSnapZone::NONE;

    const auto consider = [&](eSnapZone z, double dist, double thresh) {
        if (thresh <= 1.0)
            return;
        const double score = dist / thresh;
        if (score < bestScore) {
            bestScore = score;
            bestZone  = z;
        }
    };

    consider(eSnapZone::SPLIT_LEFT, dLeft, zoneX);
    consider(eSnapZone::SPLIT_RIGHT, dRight, zoneX);
    consider(eSnapZone::SPLIT_TOP, dTop, zoneY);
    consider(eSnapZone::SPLIT_BOTTOM, dBottom, zoneY);

    if (bestZone == eSnapZone::NONE)
        return result;

    result.zone         = bestZone;
    result.anchorTarget = hoveredTarget;

    switch (bestZone) {
        case eSnapZone::SPLIT_LEFT: result.box = halfBoxLeft(box, gapInH); break;
        case eSnapZone::SPLIT_RIGHT: result.box = halfBoxRight(box, gapInH); break;
        case eSnapZone::SPLIT_TOP: result.box = halfBoxTop(box, gapInV); break;
        case eSnapZone::SPLIT_BOTTOM: result.box = halfBoxBottom(box, gapInV); break;
        default: break;
    }

    return result;
}

void CSnapPreviewController::applySnapOnDrop(const SP<Layout::ITarget>& draggedTarget, bool wasDraggingTiled) {
    if (!g_layoutManager || !draggedTarget)
        return;

    const auto draggedWin = draggedTarget->window();
    if (!draggedWin || !validMapped(draggedWin))
        return;

    const auto targetWs = m_previewWorkspace.lock();
    if (targetWs && draggedTarget->workspace() != targetWs) {
        if (const auto space = targetWs->space())
            draggedTarget->assignToSpace(space);
    }

    if (m_zone == eSnapZone::FULL) {
        if (draggedTarget->floating())
            g_layoutManager->changeFloatingMode(draggedTarget);
        Desktop::focusState()->fullWindowFocus(draggedWin, Desktop::FOCUS_REASON_CLICK);
        return;
    }

    const auto anchorTarget = m_anchorTarget.lock();
    if (!anchorTarget || anchorTarget == draggedTarget)
        return;

    const auto anchorWin = anchorTarget->window();
    if (!anchorWin || !validMapped(anchorWin))
        return;

    if (m_zone == eSnapZone::PAIR_LEFT || m_zone == eSnapZone::PAIR_RIGHT) {
        if (anchorTarget->floating())
            g_layoutManager->changeFloatingMode(anchorTarget);

        Desktop::focusState()->fullWindowFocus(anchorWin, Desktop::FOCUS_REASON_CLICK);

        if (draggedTarget->floating())
            g_layoutManager->changeFloatingMode(draggedTarget);

        Desktop::focusState()->fullWindowFocus(draggedWin, Desktop::FOCUS_REASON_CLICK);

        if (!draggedTarget->floating() && !anchorTarget->floating()) {
            CBox dragBox   = draggedTarget->position();
            CBox anchorBox = anchorTarget->position();

            const bool isHoriz = std::abs(dragBox.middle().x - anchorBox.middle().x) >= std::abs(dragBox.middle().y - anchorBox.middle().y);
            if (!isHoriz) {
                (void)g_layoutManager->layoutMsg("togglesplit");
                dragBox   = draggedTarget->position();
                anchorBox = anchorTarget->position();
            }

            const bool wantLeft = (m_zone == eSnapZone::PAIR_LEFT);
            const bool isLeft   = (dragBox.middle().x < anchorBox.middle().x);
            if (wantLeft != isLeft)
                g_layoutManager->switchTargets(draggedTarget, anchorTarget, true);
        }
        return;
    }

    // SPLIT_LEFT / SPLIT_RIGHT / SPLIT_TOP / SPLIT_BOTTOM relative to an existing tiled anchorTarget
    if (draggedTarget->floating()) {
        // Focus anchor first so dwindle splits the exact hovered tiled node
        Desktop::focusState()->fullWindowFocus(anchorWin, Desktop::FOCUS_REASON_CLICK);
        g_layoutManager->changeFloatingMode(draggedTarget);
    }

    Desktop::focusState()->fullWindowFocus(draggedWin, Desktop::FOCUS_REASON_CLICK);

    if (draggedTarget->floating() || anchorTarget->floating())
        return;

    CBox dragBox   = draggedTarget->position();
    CBox anchorBox = anchorTarget->position();

    // If the user dragged an already-tiled window and Hyprland placed it elsewhere, don't force an unrelated split toggle
    const double maxGap = 48.0;
    if (wasDraggingTiled && !boxesLookAdjacent(dragBox, anchorBox, maxGap))
        return;

    const bool wantHoriz = (m_zone == eSnapZone::SPLIT_LEFT || m_zone == eSnapZone::SPLIT_RIGHT);
    const bool isHoriz   = std::abs(dragBox.middle().x - anchorBox.middle().x) >= std::abs(dragBox.middle().y - anchorBox.middle().y);

    if (isHoriz != wantHoriz) {
        (void)g_layoutManager->layoutMsg("togglesplit");
        dragBox   = draggedTarget->position();
        anchorBox = anchorTarget->position();
    }

    bool needsSwap = false;
    switch (m_zone) {
        case eSnapZone::SPLIT_LEFT: needsSwap = (dragBox.middle().x > anchorBox.middle().x); break;
        case eSnapZone::SPLIT_RIGHT: needsSwap = (dragBox.middle().x < anchorBox.middle().x); break;
        case eSnapZone::SPLIT_TOP: needsSwap = (dragBox.middle().y > anchorBox.middle().y); break;
        case eSnapZone::SPLIT_BOTTOM: needsSwap = (dragBox.middle().y < anchorBox.middle().y); break;
        default: break;
    }

    if (needsSwap)
        g_layoutManager->switchTargets(draggedTarget, anchorTarget, true);
}

void CSnapPreviewController::stepAnimation() {
    const auto now = Time::steadyNow();
    double     dt  = 0.016;
    if (m_hasAnimTs)
        dt = std::clamp(std::chrono::duration<double>(now - m_lastAnimTs).count(), 0.001, 0.05);
    m_lastAnimTs = now;
    m_hasAnimTs  = true;

    const double k = 1.0 - std::exp(-dt * 20.0);

    const CBox prevVisual = m_visualBox;
    m_visualAlpha += sc<float>((sc<double>(m_targetAlpha) - sc<double>(m_visualAlpha)) * k);

    if (m_targetAlpha > 0.0f) {
        m_visualBox.x += (m_targetBox.x - m_visualBox.x) * k;
        m_visualBox.y += (m_targetBox.y - m_visualBox.y) * k;
        m_visualBox.w += (m_targetBox.w - m_visualBox.w) * k;
        m_visualBox.h += (m_targetBox.h - m_visualBox.h) * k;
    }

    const bool alphaDone = std::abs(m_visualAlpha - m_targetAlpha) <= 0.004f;
    const bool boxDone   = (m_targetAlpha <= 0.0f) ||
        (std::abs(m_visualBox.x - m_targetBox.x) <= 0.5 && std::abs(m_visualBox.y - m_targetBox.y) <= 0.5 &&
         std::abs(m_visualBox.w - m_targetBox.w) <= 0.5 && std::abs(m_visualBox.h - m_targetBox.h) <= 0.5);

    if (alphaDone)
        m_visualAlpha = m_targetAlpha;
    if (boxDone && m_targetAlpha > 0.0f)
        m_visualBox = m_targetBox;

    if (!alphaDone || !boxDone) {
        damageBoxExpanded(prevVisual);
        damageBoxExpanded(m_visualBox);
    } else if (m_targetAlpha <= 0.0f) {
        damageBoxExpanded(prevVisual);
        m_hasAnimTs = false;
    }
}

void CSnapPreviewController::emitPassElement(Render::CRenderContext& ctx, const PHLMONITOR& pMonitor) {
    if (!pMonitor || m_visualAlpha <= 0.004f || m_visualBox.w < 4.0 || m_visualBox.h < 4.0)
        return;

    CSnapPreviewPassElement::SSnapPreviewData data;
    data.globalBox = m_visualBox;
    data.color     = configAccentColor();
    data.alpha     = m_visualAlpha;

    Render::IHyprRenderer::addPassElement(ctx, makeUnique<CSnapPreviewPassElement>(data));
    m_emittedThisFrame = true;
}

void CSnapPreviewController::onRenderStage(Event::SRenderStageEvent e) {
    if (!m_isDragging && m_visualAlpha <= 0.004f && m_targetAlpha <= 0.004f)
        return;

    const auto previewMon = m_previewMonitor.lock();
    if (!previewMon || e.monitor != previewMon)
        return;

    if (e.stage == RENDER_PRE_WINDOWS) {
        m_emittedThisFrame = false;
        stepAnimation();
        return;
    }

    if (m_emittedThisFrame || !e.context.has_value())
        return;

    if (m_visualAlpha <= 0.004f)
        return;

    auto& ctx = e.context->get();

    if (e.stage == RENDER_PRE_WINDOW) {
        const auto draggedWin = m_draggedWindow.lock();
        if (draggedWin && ctx.m_data.currentWindow.lock() == draggedWin)
            emitPassElement(ctx, e.monitor);
        return;
    }

    if (e.stage == RENDER_POST_WINDOWS)
        emitPassElement(ctx, e.monitor);
}
