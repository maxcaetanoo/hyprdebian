#pragma once

#include <hyprland/src/Compositor.hpp>
#include <hyprland/src/event/EventBus.hpp>
#include <hyprland/src/layout/target/Target.hpp>
#include <hyprland/src/render/pass/PassElement.hpp>
#include <hyprland/src/helpers/time/Time.hpp>

#include <optional>

enum class eSnapZone : uint8_t {
    NONE = 0,
    FULL,
    PAIR_LEFT,
    PAIR_RIGHT,
    SPLIT_LEFT,
    SPLIT_RIGHT,
    SPLIT_TOP,
    SPLIT_BOTTOM,
};

class CSnapPreviewPassElement : public IPassElement {
  public:
    struct SSnapPreviewData {
        CBox       globalBox;
        CHyprColor color;
        float      alpha = 1.0f;
    };

    explicit CSnapPreviewPassElement(const SSnapPreviewData& data_);
    ~CSnapPreviewPassElement() override = default;

    std::vector<UP<IPassElement>> draw(Render::CRenderContext& ctx) override;
    bool                          needsLiveBlur(Render::CRenderContext&) override;
    bool                          needsPrecomputeBlur(Render::CRenderContext&) override;
    std::optional<CBox>           boundingBox(Render::CRenderContext& ctx) override;

    const char*                   passName() override {
        return "CSnapPreviewPassElement";
    }

    ePassElementType type() override {
        return EK_CUSTOM;
    }

  private:
    SSnapPreviewData m_data;
};

class CSnapPreviewController {
  public:
    CSnapPreviewController();
    ~CSnapPreviewController();

    void reset();

  private:
    struct SComputedZone {
        eSnapZone           zone = eSnapZone::NONE;
        CBox                box  = {};
        WP<Layout::ITarget> anchorTarget;
        PHLMONITORREF       monitor;
        PHLWORKSPACEREF     workspace;
    };

    void          onDragMotion();
    void          onDragEnded();
    void          onRenderStage(Event::SRenderStageEvent e);

    SComputedZone computeDropZone(const Vector2D& mouse, const SP<Layout::ITarget>& draggedTarget) const;
    void          applySnapOnDrop(const SP<Layout::ITarget>& draggedTarget, bool wasDraggingTiled);
    void          stepAnimation();
    void          damageBoxExpanded(const CBox& box) const;
    void          emitPassElement(Render::CRenderContext& ctx, const PHLMONITOR& pMonitor);

    CHyprSignalListener m_dragMotionListener;
    CHyprSignalListener m_dragEndListener;
    CHyprSignalListener m_renderStageListener;

    WP<Layout::ITarget> m_draggedTarget;
    PHLWINDOWREF        m_draggedWindow;
    bool                m_wasDraggingTiled = false;
    bool                m_isDragging       = false;

    eSnapZone           m_zone = eSnapZone::NONE;
    WP<Layout::ITarget> m_anchorTarget;
    PHLMONITORREF       m_previewMonitor;
    PHLWORKSPACEREF     m_previewWorkspace;

    CBox                m_targetBox   = {};
    CBox                m_visualBox   = {};
    float               m_targetAlpha = 0.0f;
    float               m_visualAlpha = 0.0f;
    Time::steady_tp     m_lastAnimTs  = {};
    bool                m_hasAnimTs   = false;
    bool                m_emittedThisFrame = false;
};
