pragma Singleton
import QtQuick
import QtCore

QtObject {
    id: root

    // Diretórios dinâmicos resolvidos em tempo de execução (portável para qualquer usuário x86_64)
    readonly property string homeDir: {
        let raw = StandardPaths.standardLocations(StandardPaths.HomeLocation)[0].toString();
        if (raw.startsWith("file://")) {
            raw = raw.substring(7);
        }
        return raw.replace(/\/+$/, "");
    }
    readonly property string binDir: homeDir + "/.local/bin"
    readonly property string cacheDir: homeDir + "/.cache/quickshell"
    readonly property string iconsDir: homeDir + "/.local/share/icons"

    // Cores base dinâmicas (Regra 60-30-10 do GEMINI.md)
    property bool isLoaded: false
    property color bg: "#1e1e2e"
    property color rawFg: "#cdd6f4"
    readonly property color fg: isBarTranslucent
        ? (isDark ? mixOpaque(rawFg, Qt.rgba(1.0, 1.0, 1.0, 1.0), 0.80) : mixOpaque(rawFg, Qt.rgba(0.043, 0.043, 0.063, 1.0), 0.65))
        : rawFg
    property color accent: "#89b4fa"
    property string accentKey: "color4"
    property string iconFamily: "slot"
    property string iconTheme: "Slot-Dark-Icons"
    property string cursorFamily: "bibata-modern"
    property string cursorTheme: "Bibata-Modern-Ice"
    readonly property bool isDark: (bg.r * 0.299 + bg.g * 0.587 + bg.b * 0.114) < 0.5

    // Variações líquidas e translúcidas calibradas para o efeito Liquid Glass / Jelly (bloqueado no modo Economia de Energia)
    property bool isPowerSaverActive: false
    property bool isBarTranslucent: true
    property bool isBarAutoHide: false
    property string barBatteryMode: "inside" // "inside" | "outside" | "icon"
    property bool isBarPrefsLoaded: false
    property bool isThemeSwitching: false

    signal osdThemeCommitRequested()
    signal osdTranslucentCommitRequested()
    readonly property color barGlassBg: Qt.rgba(bg.r, bg.g, bg.b, isDark ? 0.34 : 0.26)
    readonly property color barGlassCard: isDark ? Qt.rgba(fg.r, fg.g, fg.b, 0.05) : Qt.rgba(1.0, 1.0, 1.0, 0.18)
    // Vidro fosco estilo iPhone 17 calibrado para manter contraste legível em notificações sobre fotos
    readonly property color notifGlassBg: Qt.rgba(bg.r, bg.g, bg.b, isDark ? 0.64 : 0.74)
    readonly property color notifGlassCard: isDark ? Qt.rgba(bg.r, bg.g, bg.b, 0.48) : Qt.rgba(1.0, 1.0, 1.0, 0.56)
    // Valores ópticos alinhados 1:1 com hyprbars (hyprland.lua): véu fosco uniforme + realces e borda de 1px sobre o vidro borrado
    readonly property color barGlassFrost: isDark ? Qt.rgba(fg.r, fg.g, fg.b, 0.035) : Qt.rgba(1.0, 1.0, 1.0, 0.10)
    readonly property color barGlassSpecularTop: isDark ? Qt.rgba(fg.r, fg.g, fg.b, 0.07) : Qt.rgba(1.0, 1.0, 1.0, 0.24)
    readonly property color barGlassSpecularMid: isDark ? Qt.rgba(fg.r, fg.g, fg.b, 0.018) : Qt.rgba(1.0, 1.0, 1.0, 0.08)
    readonly property color barGlassSpecularBottom: isDark ? Qt.rgba(accent.r, accent.g, accent.b, 0.05) : Qt.rgba(1.0, 1.0, 1.0, 0.12)
    readonly property real barGlassRimWidth: 1
    // Borda externa e realces especulares alinhados 1:1 com hyprbars (hyprland.lua)
    readonly property color barGlassRim: isDark ? Qt.rgba(fg.r, fg.g, fg.b, 0.18) : Qt.rgba(1.0, 1.0, 1.0, 0.52)
    readonly property color barGlassSheenLine: isDark ? Qt.rgba(fg.r, fg.g, fg.b, 0.14) : Qt.rgba(1.0, 1.0, 1.0, 0.56)
    readonly property color surface: Qt.rgba(bg.r, bg.g, bg.b, 0.85)
    readonly property color surfaceSolid: bg
    readonly property color surfaceBorder: Qt.rgba(fg.r, fg.g, fg.b, 0.14)
    readonly property color surfaceHover: Qt.rgba(fg.r, fg.g, fg.b, 0.08)
    readonly property color accentGlow: Qt.rgba(accent.r, accent.g, accent.b, 0.30)
    readonly property color accentSurface: Qt.rgba(accent.r, accent.g, accent.b, 0.18)

    // Paleta de apoio estrita 100% opaca (alpha = 1.0 para jamais vazar o fundo através dos textos)
    readonly property color muted: isBarTranslucent
        ? (isDark ? mixOpaque(fg, bg, 0.16) : mixOpaque(fg, bg, 0.30))
        : mixOpaque(fg, bg, 0.42)
    readonly property color fgMuted: isBarTranslucent
        ? (isDark ? mixOpaque(fg, bg, 0.08) : mixOpaque(fg, bg, 0.20))
        : mixOpaque(fg, bg, 0.32)

    // Cores Isoladas do Menu Liga/Desliga
    property color powerOff: "#f38ba8"
    property color reboot: "#a6e3a1"
    property color logout: "#89b4fa"
    property color lock: "#f9e2af"

    // Vermelho canônico do botão de fechar da hyprbar (Regra 11) — padrão obrigatório para fechar e excluir
    readonly property color dangerRed: "#ff5f56"
    readonly property color dangerRedInk: "#4d0000"

    // Paleta estendida do Pywal (color0 até color15)
    property color color0: "#45475a"
    property color color1: "#f38ba8"
    property color color2: "#a6e3a1"
    property color color3: "#f9e2af"
    property color color4: "#89b4fa"
    property color color5: "#f5c2e7"
    property color color6: "#94e2d5"
    property color color7: "#bac2de"
    property color color8: "#585b70"
    property color color9: "#f38ba8"
    property color color10: "#a6e3a1"
    property color color11: "#f9e2af"
    property color color12: "#89b4fa"
    property color color13: "#f5c2e7"
    property color color14: "#94e2d5"
    property color color15: "#a6adc8"

    function mixOpaque(c1, c2, ratio) {
        let t = Math.max(0.0, Math.min(1.0, ratio));
        return Qt.rgba(
            c1.r + (c2.r - c1.r) * t,
            c1.g + (c2.g - c1.g) * t,
            c1.b + (c2.b - c1.b) * t,
            1.0
        );
    }

    // Define e aplica dinamicamente a cor de destaque com base na chave do Pywal
    function setAccentKey(key) {
        if (!key || key.length === 0) return;
        if (root[key] !== undefined) {
            root.accent = root[key];
        }
        root.accentKey = key;
    }

    // Atualiza família e tema ativo de ícones de forma reativa (sem reiniciar o Quickshell)
    function setIconState(family, themeName) {
        if (family && family.length > 0) root.iconFamily = family;
        if (themeName && themeName.length > 0) root.iconTheme = themeName;
    }

    // Atualiza família e tema ativo de cursor de forma reativa (claro/escuro)
    function setCursorState(family, themeName) {
        if (family && family.length > 0) root.cursorFamily = family;
        if (themeName && themeName.length > 0) root.cursorTheme = themeName;
    }

    // Alterna o modo Translucent global (Quickshell + hyprbars), bloqueado enquanto o perfil Economia estiver ativo
    function setBarTranslucent(enabled) {
        if (root.isPowerSaverActive && enabled === true) {
            root.isBarTranslucent = false;
            return;
        }
        root.isBarTranslucent = (enabled === true);
    }

    function toggleBarTranslucent() {
        if (root.isPowerSaverActive) return;
        root.isBarTranslucent = !root.isBarTranslucent;
    }

    // Alterna o modo Auto-Ocultar da DynamicBar (persistido em ~/.cache/quickshell/bar_autohide)
    function setBarAutoHide(enabled) {
        root.isBarAutoHide = (enabled === true);
    }

    function toggleBarAutoHide() {
        root.isBarAutoHide = !root.isBarAutoHide;
    }

    // Sincroniza estado de Economia de Energia + Translucent vindo do backend C (qs-control)
    function syncPowerSaverState(powerSaver, translucent) {
        root.isPowerSaverActive = (powerSaver === true);
        root.isBarTranslucent = root.isPowerSaverActive ? false : (translucent === true);
    }

    function setBarBatteryMode(mode) {
        let m = (mode === "outside" || mode === "icon") ? mode : "inside";
        if (root.barBatteryMode !== m) {
            root.barBatteryMode = m;
        }
    }

    // Hot Reload reativo das cores sem reiniciar o Quickshell
    function loadFromJson(jsonText) {
        if (!jsonText || jsonText.length === 0) return;
        try {
            let data = JSON.parse(jsonText);
            if (data.special) {
                if (data.special.background) root.bg = data.special.background;
                if (data.special.foreground) root.rawFg = data.special.foreground;
            }
            if (data.colors) {
                if (data.colors.color0) root.color0 = data.colors.color0;
                if (data.colors.color1) root.color1 = data.colors.color1;
                if (data.colors.color2) root.color2 = data.colors.color2;
                if (data.colors.color3) root.color3 = data.colors.color3;
                if (data.colors.color4) root.color4 = data.colors.color4;
                if (data.colors.color5) root.color5 = data.colors.color5;
                if (data.colors.color6) root.color6 = data.colors.color6;
                if (data.colors.color7) root.color7 = data.colors.color7;
                if (data.colors.color8) root.color8 = data.colors.color8;
                if (data.colors.color9) root.color9 = data.colors.color9;
                if (data.colors.color10) root.color10 = data.colors.color10;
                if (data.colors.color11) root.color11 = data.colors.color11;
                if (data.colors.color12) root.color12 = data.colors.color12;
                if (data.colors.color13) root.color13 = data.colors.color13;
                if (data.colors.color14) root.color14 = data.colors.color14;
                if (data.colors.color15) root.color15 = data.colors.color15;

                // Aplica a cor de destaque selecionada com base na paleta atual do Pywal
                let key = root.accentKey || "color4";
                if (data.colors[key]) {
                    root.accent = data.colors[key];
                } else if (data.colors.color4) {
                    root.accent = data.colors.color4;
                }
            }
            root.isLoaded = true;
        } catch (e) {
            console.warn("Theme: Falha ao interpretar colors.json:", e);
        }
    }
}
