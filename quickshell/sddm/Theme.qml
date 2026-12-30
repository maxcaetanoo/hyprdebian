pragma Singleton
import QtQuick

QtObject {
    id: root

    readonly property string mode: "dark"
    readonly property string locale: "en-US"
    readonly property string cursorTheme: "Bibata-Modern-Ice"
    readonly property bool isBarTranslucent: true

    readonly property color bg: "#12070d"
    readonly property color rawFg: "#c3c1c2"
    readonly property bool isDark: (bg.r * 0.299 + bg.g * 0.587 + bg.b * 0.114) < 0.5
    readonly property color fg: isBarTranslucent
        ? (isDark ? mixOpaque(rawFg, Qt.rgba(1.0, 1.0, 1.0, 1.0), 0.80) : mixOpaque(rawFg, Qt.rgba(0.043, 0.043, 0.063, 1.0), 0.65))
        : rawFg
    readonly property color accent: "#ec7e88"

    readonly property color color1: "#a4262a"
    readonly property color color2: "#46b9c9"
    readonly property color color3: "#ec7e88"
    readonly property color color4: "#9db3a5"
    readonly property color color5: "#c8cb15"
    readonly property color color6: "#f1d49c"
    readonly property color color7: "#c3c1c2"

    readonly property color barGlassBg: Qt.rgba(bg.r, bg.g, bg.b, isDark ? 0.34 : 0.26)
    readonly property color barGlassFrost: isDark ? Qt.rgba(fg.r, fg.g, fg.b, 0.035) : Qt.rgba(1.0, 1.0, 1.0, 0.10)
    readonly property color barGlassRim: isDark ? Qt.rgba(fg.r, fg.g, fg.b, 0.18) : Qt.rgba(1.0, 1.0, 1.0, 0.52)
    readonly property color barGlassSheenLine: isDark ? Qt.rgba(fg.r, fg.g, fg.b, 0.14) : Qt.rgba(1.0, 1.0, 1.0, 0.56)
    readonly property color barGlassSpecularBottom: isDark ? Qt.rgba(accent.r, accent.g, accent.b, 0.05) : Qt.rgba(1.0, 1.0, 1.0, 0.12)
    readonly property real barGlassRimWidth: 1

    readonly property color surface: isBarTranslucent ? barGlassBg : bg
    readonly property color surfaceBorder: Qt.rgba(fg.r, fg.g, fg.b, 0.14)
    readonly property color surfaceHover: Qt.rgba(fg.r, fg.g, fg.b, 0.08)
    readonly property color muted: isBarTranslucent
        ? (isDark ? mixOpaque(fg, bg, 0.16) : mixOpaque(fg, bg, 0.30))
        : mixOpaque(fg, bg, 0.42)
    readonly property color powerOff: "#f38ba8"
    readonly property color reboot: "#a6e3a1"
    readonly property color suspend: "#89b4fa"
    readonly property color lock: "#f9e2af"
    readonly property color dangerRed: "#ff5f56"
    readonly property color dangerRedInk: "#4d0000"

    readonly property bool lockClockEnabled: true
    readonly property bool depthEffectEnabled: true
    readonly property bool hasDepthMask: false
    readonly property bool hasFingerprint: true
    readonly property string clockModel: "ios"
    readonly property string clockFont: "Quicksand"
    readonly property real clockScale: 0.9069
    readonly property string clockColorKey: "white"
    readonly property string dateColorKey: "same"
    readonly property bool clockTranslucent: false
    readonly property real clockGlassOpacity: 0.77
    readonly property real clockSolidOpacity: 1.00
    readonly property string datePosition: "above"
    readonly property string dateFormat: "full"
    readonly property real clockXRatio: 0.5000
    readonly property real clockYRatio: 0.5000

    function mixOpaque(c1, c2, ratio) {
        let t = Math.max(0.0, Math.min(1.0, ratio));
        return Qt.rgba(
            c1.r + (c2.r - c1.r) * t,
            c1.g + (c2.g - c1.g) * t,
            c1.b + (c2.b - c1.b) * t,
            1.0
        );
    }
}
