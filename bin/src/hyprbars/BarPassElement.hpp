#pragma once
#include <hyprland/src/render/pass/PassElement.hpp>
#include <hyprland/src/render/WindowRenderPresentation.hpp>

class CHyprBar;
class CHyprBarShadow;

class CBarPassElement : public IPassElement {
  public:
    struct SBarData {
        CHyprBar*                         deco = nullptr;
        float                             a    = 1.F;
        Render::SWindowRenderPresentation presentation;
    };

    CBarPassElement(const SBarData& data_);
    virtual ~CBarPassElement() = default;

    virtual std::vector<UP<IPassElement>> draw(Render::CRenderContext& ctx) override;
    virtual bool                          needsLiveBlur(Render::CRenderContext&) override;
    virtual bool                          needsPrecomputeBlur(Render::CRenderContext&) override;
    virtual std::optional<CBox>           boundingBox(Render::CRenderContext& ctx) override;

    virtual const char*                   passName() override {
        return "CBarPassElement";
    }

    virtual ePassElementType type() override {
        return EK_CUSTOM;
    }

  private:
    SBarData data;
};

class CBarShadowPassElement : public IPassElement {
  public:
    struct SShadowData {
        WP<CHyprBarShadow>                deco;
        float                             a = 1.F;
        Render::SWindowRenderPresentation presentation;
    };

    CBarShadowPassElement(const SShadowData& data_);
    virtual ~CBarShadowPassElement() = default;

    virtual std::vector<UP<IPassElement>> draw(Render::CRenderContext& ctx) override;
    virtual bool                          needsLiveBlur(Render::CRenderContext&) override;
    virtual bool                          needsPrecomputeBlur(Render::CRenderContext&) override;
    virtual std::optional<CBox>           boundingBox(Render::CRenderContext& ctx) override;

    virtual const char*                   passName() override {
        return "CBarShadowPassElement";
    }

    virtual ePassElementType type() override {
        return EK_CUSTOM;
    }

  private:
    SShadowData data;
};
