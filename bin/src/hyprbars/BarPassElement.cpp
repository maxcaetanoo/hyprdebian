#include "BarPassElement.hpp"
#include <hyprland/src/desktop/view/window/Window.hpp>
#include <hyprland/src/desktop/view/window/WindowEffectsController.hpp>
#include <hyprland/src/desktop/view/window/WindowPresentation.hpp>
#include <hyprland/src/render/OpenGL.hpp>
#include <hyprland/src/render/Renderer.hpp>
#include "barDeco.hpp"

using namespace Render::GL;

CBarPassElement::CBarPassElement(const CBarPassElement::SBarData& data_) : data(data_) {
    ;
}

std::vector<UP<IPassElement>> CBarPassElement::draw(Render::CRenderContext& ctx) {
    data.deco->renderPass(ctx, ctx.m_data.pMonitor.lock(), data.a);
    return {};
}

bool CBarPassElement::needsLiveBlur(Render::CRenderContext& ctx) {
    static auto PENABLEBLURGLOBAL = CConfigValue<Config::BOOL>("decoration:blur:enabled");

    const auto PWINDOW = data.deco ? data.deco->getOwner() : nullptr;
    if (PWINDOW && PWINDOW->effects().hasActiveTransformers())
        return false;

    CHyprColor color = data.deco->m_bForcedBarColor.value_or(CHyprColor{static_cast<uint64_t>(g_pGlobalState->config.barColor->value())});
    color.a *= data.a;
    const bool SHOULDBLUR = g_pGlobalState->config.barBlur->value() && *PENABLEBLURGLOBAL && color.a < 1.F;
    if (!SHOULDBLUR)
        return false;

    // Culling exato de dano interno (tiling e floating): se o frame só atualizou o miolo da janela (ex.: vídeo 60fps ou cursor piscando)
    // sem tocar na barra de 29px nem na moldura de 5px, não dispara live blur
    const auto pMonitor = ctx.m_data.pMonitor.lock();
    if (PWINDOW && pMonitor && pMonitor->m_transform == WL_OUTPUT_TRANSFORM_NORMAL && !ctx.m_data.damage.empty()) {
        const double scale    = pMonitor->m_scale;
        const double frame    = std::max<double>(0.0, g_pGlobalState->cachedBarFrameSize);
        const double barH     = std::max<double>(0.0, g_pGlobalState->cachedBarHeight);
        const auto   WINPOS   = PWINDOW->position(Desktop::View::IGeometric::GEOMETRIC_CURRENT);
        const auto   WINSIZE  = PWINDOW->size(Desktop::View::IGeometric::GEOMETRIC_CURRENT);
        const auto   WSOFF    = data.presentation.workspaceOffset;
        const auto   FLOATOFF = data.presentation.floatingOffset;
        const double margin   = std::ceil((PWINDOW->presentation().rounding() + 3.0) * scale);

        CBox outerBox = {
            (WINPOS.x - frame + WSOFF.x + FLOATOFF.x - pMonitor->m_position.x) * scale,
            (WINPOS.y - barH + WSOFF.y + FLOATOFF.y - pMonitor->m_position.y) * scale,
            (WINSIZE.x + 2.0 * frame) * scale,
            (WINSIZE.y + barH + frame) * scale,
        };
        outerBox.round();

        CBox safeInner = {
            (WINPOS.x + WSOFF.x + FLOATOFF.x - pMonitor->m_position.x) * scale + margin,
            (WINPOS.y + WSOFF.y + FLOATOFF.y - pMonitor->m_position.y) * scale + margin,
            WINSIZE.x * scale - margin * 2.0,
            WINSIZE.y * scale - margin * 2.0,
        };

        CRegion ringDmg = ctx.m_data.damage;
        ringDmg.intersect(outerBox.x, outerBox.y, outerBox.w, outerBox.h);
        if (safeInner.w > 4.0 && safeInner.h > 4.0)
            ringDmg.subtract(CRegion{safeInner});
        if (ringDmg.empty())
            return false;
    }

    return true;
}

std::optional<CBox> CBarPassElement::boundingBox(Render::CRenderContext& ctx) {
    // Inclui a moldura completa (laterais + base) e os offsets reais de workspace/flutuação durante o arraste
    const auto FRAME = std::max<int>(0, static_cast<int>(g_pGlobalState->config.barFrameSize->value()));
    if (FRAME > 0) {
        const auto PWINDOW = data.deco->getOwner();
        if (PWINDOW) {
            const auto HEIGHT   = g_pGlobalState->config.barHeight->value();
            const auto WINPOS   = PWINDOW->position(Desktop::View::IGeometric::GEOMETRIC_CURRENT);
            const auto WINSIZE  = PWINDOW->size(Desktop::View::IGeometric::GEOMETRIC_CURRENT);
            const auto WSOFF    = data.presentation.workspaceOffset;
            const auto FLOATOFF = data.presentation.floatingOffset;
            CBox       fullBox  = {WINPOS.x - FRAME + WSOFF.x + FLOATOFF.x, WINPOS.y - HEIGHT + WSOFF.y + FLOATOFF.y,
                                   WINSIZE.x + 2.0 * FRAME, WINSIZE.y + HEIGHT + FRAME};
            return fullBox.translate(-ctx.m_data.pMonitor->m_position).expand(12.0);
        }
    }
    return data.deco->assignedBoxGlobal().translate(data.presentation.floatingOffset).translate(-ctx.m_data.pMonitor->m_position).expand(12.0);
}

bool CBarPassElement::needsPrecomputeBlur(Render::CRenderContext&) {
    return false;
}

CBarShadowPassElement::CBarShadowPassElement(const CBarShadowPassElement::SShadowData& data_) : data(data_) {
    ;
}

std::vector<UP<IPassElement>> CBarShadowPassElement::draw(Render::CRenderContext& ctx) {
    if (auto deco = data.deco.lock())
        deco->renderPass(ctx, ctx.m_data.pMonitor.lock(), data.a, data.presentation);
    return {};
}

bool CBarShadowPassElement::needsLiveBlur(Render::CRenderContext&) {
    return false;
}

bool CBarShadowPassElement::needsPrecomputeBlur(Render::CRenderContext&) {
    return false;
}

std::optional<CBox> CBarShadowPassElement::boundingBox(Render::CRenderContext& ctx) {
    auto deco = data.deco.lock();
    if (!deco)
        return std::nullopt;

    const auto PWINDOW = deco->getOwner();
    if (!PWINDOW)
        return std::nullopt;

    const auto FRAME    = std::max<int>(0, static_cast<int>(g_pGlobalState->config.barFrameSize->value()));
    const auto HEIGHT   = g_pGlobalState->config.barHeight->value();
    const auto WINPOS   = PWINDOW->position(Desktop::View::IGeometric::GEOMETRIC_CURRENT);
    const auto WINSIZE  = PWINDOW->size(Desktop::View::IGeometric::GEOMETRIC_CURRENT);
    const auto WSOFF    = data.presentation.workspaceOffset;
    const auto FLOATOFF = data.presentation.floatingOffset;
    CBox       fullBox  = {WINPOS.x - FRAME + WSOFF.x + FLOATOFF.x, WINPOS.y - HEIGHT + WSOFF.y + FLOATOFF.y,
                           WINSIZE.x + 2.0 * FRAME, WINSIZE.y + HEIGHT + FRAME};
    return fullBox.translate(-ctx.m_data.pMonitor->m_position).expand(52.0);
}
