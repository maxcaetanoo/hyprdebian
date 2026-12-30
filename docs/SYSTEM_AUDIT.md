# Documentação Técnica e Guia de Estilo — Ecossistema `hyprdebian` (Hyprland + Quickshell + C/C++)

> **Objetivo deste documento**: consolidar a auditoria completa de funcionalidades, arquitetura, fluxos de execução, backends nativos, atalhos, IPCs e padrões estéticos extraídos diretamente do código-fonte para servir como base única de revisão antes da criação do mini site estático tutorial hospedável no GitHub Pages.

---

## 1. Visão Geral da Arquitetura e Hardware Alvo

O ecossistema **hyprdebian** é dividido em quatro árvores independentes sincronizadas no monorepo `hyprdebian`:

| Camada | Caminho no Sistema | Pasta no Monorepo | Responsabilidade |
| :--- | :--- | :--- | :--- |
| **Compositor Wayland** | `/home/suel/.config/hypr` | `hypr/` | Configuração modular em Lua (Hyprland v0.56.2 Lua ABI), atalhos, submaps, animações Jelly, regras de janela/camada, plugin `hyprbars` e orquestração de boot. |
| **Interface Gráfica (UI)** | `/home/suel/.config/quickshell` | `quickshell/` | Frontend modular em QML (Quickshell v0.3.2, `QSG_RHI_BACKEND=opengl`), paletas Pywal, i18n, telas carregadas sob demanda, widgets, notificações e tema SDDM. |
| **Backend Nativo (C/C++)** | `/home/suel/.local/bin` | `bin/` (`src/`) | 25 binários nativos `qs-*` (+ symlink `timer`), `libmacfinder.so`, `pam_qs_fprint.so`, `libhyprbars.so` e scripts (`wal-theme`, `dolphin`, instaladores PAM/USB). |
| **Cache Centralizado** | `/home/suel/.cache/quickshell` | *(runtime)* | Único local de persistência de preferências, estados da UI, máscaras de profundidade, histórico de notificações/clipboard/calendário/timers e locks de daemons. |

### Otimização para Hardware Específico
- **Perfil calibrado**: Lenovo ThinkPad (Intel Core i5-8350U 4C/8T @ 1.70GHz, 7.6 GiB RAM, Intel UHD Graphics 620, NVMe SSD, Debian GNU/Linux forky/sid x86_64).
- **Variáveis de GPU e Qt (`modules/env.lua` & `qs-session.c`)**:
  - GPU Intel (`0x8086`): força `MESA_LOADER_DRIVER_OVERRIDE=iris` e `LIBVA_DRIVER_NAME=iHD` (quando `iHD_drv_video.so` está presente).
  - Renderização Qt/Quickshell: `QSG_RHI_BACKEND=opengl`, `QML_DISABLE_DISTANCEFIELD=1`, `QT_QPA_PLATFORM="wayland;xcb"`, `QT_QPA_PLATFORMTHEME=kde`.
- **Economia de recursos**:
  - Telas e submenus usam `Loader` (`active: false` quando recolhidos para liberar RAM).
  - Módulos de telemetria usam observação orientada a eventos (`sd-bus`, sockets UNIX Hyprland/Wayland, `inotify`, `pactl subscribe`), sem loops interpretados pesados (Python/Node) em segundo plano.
  - Timers de interface e animações pausam automaticamente quando `visible: false`.

---

## 2. Fluxo Completo de Boot, Sessão e Isolamento de Falhas

### 2.1 Cadeia SDDM ➔ Hyprland ➔ Quickshell (`Main.qml`, `autostart.lua`, `StartupTransitionWindow.qml`)
1. **SDDM (`sddm/Main.qml`)**:
   - Tema `quickshell-dynamic` sincronizado pelo `qs-sddm` com `background.jpg`, `theme.conf` e `Theme.qml` (cores Pywal, cursor `Bibata-Modern-Ice` 24px e modo translúcido).
   - Autenticação dupla simultânea via PAM (`/etc/pam.d/sddm`): `pam_unix.so` (senha instantânea), `/usr/lib/sddm/sddm-empty-authtok` (impede espera do leitor caso senha digitada esteja errada) e `pam_fprintd.so max-tries=4 timeout=15` para escuta biométrica automática (1 inicial + 3 reintentos).
2. **Watchdog do Hyprland (`modules/autostart.lua`)**:
   - No evento `hyprland.start`, limpa `mirror_mode`, grava `~/.cache/quickshell/autostart_pending = "1"`, inicia exclusivamente o `quickshell -d` e arma o watchdog `ensureQuickshellRunningDuringBoot` (checagens a cada `1500ms`, até 20 tentativas / ~30s) caso o `quickshell` caia antes de concluir a carga.
3. **Cortina de Transição (`screens/StartupTransitionWindow.qml`)**:
   - Enquanto `autostart_pending == "1"`, o `shell.qml` ativa `WidgetManager.isBootTransitionPending = true` e exibe `StartupTransitionWindow` sobre todas as telas (mesmo fundo do SDDM + overlay preto `0.35`, namespace `qs-startup-transition` com `no_anim = true`).
   - O `DynamicBar` pré-carrega silenciosamente `OverviewWorkspacesScreen.qml`. Assim que `OverviewWorkspacesScreen` conclui `initialLoadCompleted` + `WidgetManager.isReady` + `WidgetManager.isWallpaperReady` (+ `80ms` de acomodação ou fallback de segurança de `3200ms`), a cortina faz fade out em `550ms` (`InOutCubic`) e dispara `hyprctl eval "_G.onQuickshellOverviewReady()"`.
4. **Autostart Diferido (`runDeferredAutostart`)**:
   - Somente após o Quickshell estar aberto e pronto, o Hyprland limpa `autostart_pending` e sobe em ordem segura: cursor ativo, `qs-tray.service`, `qs-display apply-layout`, `qs-brightness daemon`, `qs-calendar daemon` (e agente Polkit legado apenas se `qs-polkit` não existir).

### 2.2 Isolamento por Fronteiras de Erro (Error Boundaries)
- **`ShellModuleBoundary.qml`** (`shell.qml`): instancia cada janela/serviço top-level via `Qt.createComponent` com destruição segura de `IpcHandler`s antigos (`Qt.callLater`), suporte a `recreate()` em hotplug de monitor e `reload()` com cache-busting (`?retry=N`). Se uma janela falhar, apenas ela abre um `ErrorPanelCard` no canto superior direito (`WlrLayer.Overlay`, `Esc` ou `Retry`), preservando todo o shell.
- **`ErrorBoundary.qml`** (`DynamicBar.qml`, `ControlCenterScreen.qml`): encapsula cada `Loader` de tela/submenu calculando `implicitWidth`/`implicitHeight` dinamicamente entre o conteúdo e o `ErrorPanelCard`.

### 2.3 Recarga Segura (`qs-session`)
- `qs-session reload` e `qs-session kill-quickshell` encerram apenas o processo `quickshell` e watchers transitórios (`qs-media watch`, `qs-bluetooth watch`, `qs-sysmon watch`, `qs-clipboard watch`, `pactl subscribe`), **protegendo explicitamente** os daemons autônomos (`qs-timer`, `qs-tray`, `qs-brightness`, `qs-calendar`, `daemon-loop`).

---

## 3. Design System & Padrões Estéticos (Base Visual do Site)

Esta seção documenta exatamente os tokens, geometrias, shaders/canvas e curvas usadas na UI para reproduzir fielmente a identidade visual no mini site tutorial.

### 3.1 Sistema de Cores Pywal 60-30-10 e Modo Claro/Escuro (`Theme.qml`, `wal-theme`)
- **Proporção 60-30-10**:
  - **60% Base (`bg`)**: fundo dominante dos painéis e superfícies (`colors.json` -> `special.background`, fallback `#1e1e2e`).
  - **30% Estrutura/Texto (`fg`, `muted`, `surfaceHover`)**: `rawFg` (`special.foreground`, fallback `#cdd6f4`). No modo translúcido (`isBarTranslucent`), `fg` mistura `rawFg` em `80%` para branco `#ffffff` (modo escuro) ou `65%` para `#0b0b10` (modo claro) para máximo contraste sobre vidro. `muted` e `fgMuted` usam `mixOpaque(..., alpha = 1.0)` para nunca vazar o fundo através de textos secundários.
  - **10% Destaque (`accent`)**: derivado da chave salva em `~/.cache/quickshell/accent` (`color4` padrão `#89b4fa`, trocável por 7 swatches `color4, color6, color2, color3, color1, color5, color7`).
- **Paleta Estendida Pywal (`color0`–`color15`)**: fallbacks Catppuccin-like (`#45475a`, `#f38ba8`, `#a6e3a1`, `#f9e2af`, `#89b4fa`, `#f5c2e7`, `#94e2d5`, `#bac2de`, `#585b70`, etc.).
- **Cores Semânticas Fixas**:
  - **Vermelho Canônico Fechar/Excluir (Regra 11)**: `dangerRed: "#ff5f56"` e `dangerRedInk: "#4d0000"` (idêntico ao botão fechar estilo macOS da `hyprbar`, aplicado em botões de fechar janela, lixeira, confirmação de exclusão e erros biométricos).
  - **Energia/Alertas de Sistema**: `powerOff: "#f38ba8"` (desligar, notificações críticas e carga `>= 90%`), `reboot: "#a6e3a1"`, `logout: "#89b4fa"`, `lock: "#f9e2af"`, gravação ativa `#ff453a`.
- **Hot Reload Reativo**: `wal-theme` gera a paleta Light/Dark via `pywal16 --backend colorthief` (com tabela de pares conhecidos ou inversão matemática automática `BG <-> FG`), atualiza `KvMacFinderPywal` (Dolphin), `kdeglobals`, GTK 2/3/4, Kitty (`SIGUSR1`), `pywalfox`, Hyprland (`hyprctl reload`), SDDM (`qs-sddm sync`) e dispara `quickshell ipc call theme reload` sem reiniciar o processo, aguardando a conclusão da `ColorAnimation`.
- **Economia de Energia**: se `power_profile == 0` (Eco), `isPowerSaverActive` bloqueia `isBarTranslucent` e desabilita `blur` do compositor.

### 3.2 Superfícies Liquid Glass (iOS 26 / iPhone 17) e Sombras
- **Tokens Translúcidos (`Theme.qml`)**:
  - **Barra & Painéis**: `barGlassBg` (`bg` alpha `0.34` dark / `0.26` light), `barGlassCard` (`fg` @ `0.05` dark / `#ffffff` @ `0.18` light).
  - **Notificações & Cartões de Bloqueio**: `notifGlassBg` (`bg` @ `0.64` dark / `0.74` light) e `notifGlassCard` (`bg` @ `0.48` dark / `#ffffff` @ `0.56` light) — calibrados para manter leitura nítida sobre imagens de fundo.
  - **Óptica Especular (`LiquidGlassOverlay.qml`, `Shape.CurveRenderer`, 1px)**:
    - Véu fosco: `barGlassFrost` (`fg` @ `0.035` dark / `#ffffff` @ `0.10` light).
    - Borda 1px (`barGlassRimWidth: 1`): `barGlassRim` (`fg` @ `0.18` dark / `#ffffff` @ `0.52` light).
    - Realce curvo superior (`barGlassSheenLine`: `fg` @ `0.14` dark / `#ffffff` @ `0.56` light) e brilho inferior (`barGlassSpecularBottom`: `accent` @ `0.05` dark / `#ffffff` @ `0.12` light).
- **Desfoque por Contexto**:
  - **Janelas LayerShell externas** (`modules/rules.lua`): Hyprland aplica `blur = true` (`size: 6, passes: 3, contrast: 1.04, vibrancy: 0.18`, `ignore_alpha` `0.15` dark / `0.11` light) nos namespaces `qs-dynamicbar`, `qs-notification`, `qs-osd`, `qs-polkit`, `qs-gamebar` e `qs-widget` (`xray = true`).
  - **Dentro da Tela de Bloqueio (`LockWindow.qml` + `LockGlassSurface.qml`)**: como o papel de parede está na mesma janela `qs-lockscreen`, `LockWindow` gera um `FastBlur` (`radius: 52`) em `20%` de escala (`ShaderEffectSource`) e cada card em `LockNotificationsPanel` / `LockStatusCard` recorta dinamicamente seu retângulo exato via `OpacityMask` + `Theme.notifGlassBg` + `LiquidGlassOverlay`.
- **Sombra de Elevação (`GlassOuterShadow.qml`)**:
  - Desenhada em `Canvas` puro (zero shader blur GPU), 14 micro-camadas com gradiente vertical `destination-in` (`padX: 26, padTop: 6, padBot: 30`) e recorte `destination-out` interno para não escurecer vidro translúcido. Atualiza após `70ms` de acomodação ao redimensionar.
- **`hyprbars` C++ (Barra de Título Nativa)**:
  - `bar_height: 29`, `bar_frame_size: 5`, título `10px Bold` alinhado à direita. Três estilos adaptados ao tema de ícones: `whitesur` (botões circulares à esquerda `#ff5f56`, `#ffbd2e`, `#27c93f`), `slot` (pílulas coloridas com fundo Pywal à direita) e `papirus` (minimalista com contorno transparente à direita), com bordas Glass + snap preview em janelas lado a lado.

### 3.3 Geometria, Raios, Tipografia e Padrões de Interação
- **Hierarquia de Raios (`radius`)**:
  - Pílula compacta: `height / 2` (`22px` na `DynamicBar` de 44px, `28px` no `OsdWindow` de 56px, `19px` no `LockScreen` de 38px).
  - Jumbos / Modais / Cards principais: `18px` (`JellyPill` expandido `20px`, `PolkitScreen` `22px` / biométrico `28px`, popups, `NotificationMenuScreen`, widgets de desktop/overlay, editor de notas).
  - Cards de bloqueio e subpainéis: `15px` (`LockNotificationsPanel` frente, `LockStatusCard`), `14px` (`OverviewWorkspacesScreen`, `WindowSwitcherScreen`, `TimerScreen`, `TrayContextMenu`, `CaptureSelectScreen`, `WidgetsScreen`), `10–13px` (linhas internas, botões de ação e squircles de ícones `36x36` com `radius: 10`).
  - Botões circulares: `circleSize / 2` (`22px` para botões `44x44` do `DynamicCircleButton`, `21px` no `OsdWindow`).
- **Tipografia**:
  - Interface geral: `JetBrainsMono Nerd Font` (provisionada automaticamente com regras `hintmedium` via `qs-fontconfig` e embarcada também no tema SDDM; fallback `Inter` apenas no badge auxiliar de `LockStatusCard`).
  - Relógio de Profundidade (`DepthClockService`): `"Quicksand"`, `"P052"`, `"Nimbus Sans"`, `"JetBrainsMono Nerd Font"`, `"FiraCode Nerd Font"`, `"URW Bookman"`.
- **Regras Visuais Estritas de UI**:
  - **Zero botão `"X"` de fechar** (Regra 7): painéis fecham exclusivamente por `Esc`, perda de foco / afastamento do cursor (`closeGraceTimer`) ou ação conclusiva. Exceção única: círculos `#ff5f56` (`󰅖`) de fechar janelas individuais dentro do `OverviewWorkspacesScreen`.
  - **Carets de Navegação sem Contorno** (Regra 8): `nf-fa-caret_right` (`U+F0DA` ) para entrar em submenus e `nf-fa-caret_left` (`U+F0D9` ) para voltar, sem caixa de fundo (`color: "transparent"`, acendendo `Theme.muted -> Theme.accent` em `150ms`).
  - **Atenuação por Opacidade (Regra 9)**: funções desligadas/mudas preservam o mesmo glifo original reduzindo a opacidade para `0.35–0.40` (em `150ms`), proibindo vermelho em inatividade comum.

### 3.4 Curvas de Movimento e Física Jelly
- **Compositor (`animations.lua` & `appearance.lua`)**:
  - `jellySpring` (`mass: 1.0, stiffness: 100.0, dampening: 9.2`), `jellyMove` (`105.0 / 9.8`), `workspaceJelly` (`130.0 / 11.2`) e deformação `wobble` (malha `8`, `stiffness: 95, damping: 7.0`). Desativados apenas em jogos nativos e layers estáticas (`wallpaper`, `lockscreen`, `startup-transition`, `quick-access`, `tray-menu`, `gamebar`, `calendar-backdrop`).
- **DynamicBar & Componentes QML**:
  - `JellyPill`: expansão `230ms` `OutBack` (`overshoot: 1.08–1.15`) / retração `180ms` `OutCubic`.
  - Troca de workspace no Hyprland: `barShakeAnim` inercial em 8 ondas na barra.
  - Entrada/Saída padrão de painéis e popups: hover `150ms`, popups `OutBack` `260ms` (entrada) / `InCubic` `200ms` (saída), `PowerScreen` com efeito cascata escalonado (`0, 25, 50, 75ms`, `overshoot: 1.35`), anel radial do `WidgetGameBar` em `800ms` sentido horário polar, `LockWindow` e `StartupTransitionWindow` fade em `500ms–550ms` `InOutCubic`.

---

## 4. Guia de Atalhos, Gestos e Controles (`Hyprland Lua`)

### 4.1 Atalhos de Sistema, Menus e Tap vs. Hold (`modules/keybindings.lua`)
| Atalho | Comportamento | Ação |
| :--- | :--- | :--- |
| `Super + R` / `Super + Ctrl + R` | Emergência | Recarga limpa (`qs-session reload`) / Encerrar shell (`qs-session kill-quickshell`) |
| `Super + Return` / `Super + E` | Apps base | Abre Terminal (`kitty`) / Gerenciador de Arquivos macOS-patched (`dolphin`) |
| `Super + Q` | Fechar inteligente | Se janela ativa for Spotify, oculta para tray (`qs-tray hide`); senão fecha janela |
| `Super + A` / `Super + C` | Busca / Central | Alterna `SearchScreen` / alterna `ControlCenterScreen` |
| `Super + Ctrl + C` / `Super + N` | Agenda / Notif. | Alterna `CalendarScreen` / alterna `NotificationMenuScreen` |
| `Super + W` / `Super + T` | Papel / Timer | Alterna `WallpaperMenuScreen` / alterna `TimerScreen` |
| `Super + V` / `Print` / `Super + Print` | Clipboard / Captura | Alterna `ClipboardScreen` / abre `CaptureSelectScreen` (ou `ControlCenter` no modo captura) |
| `Super + L` / `Super + BackSpace` / `Alt + F4` | Sessão | Bloqueia tela (`lockScreen`) / alterna `PowerScreen` |
| `Super + D` / `Alt + Space` | Widgets | Alterna `WidgetGameBar` (modo Overlay + scrim) / revela apenas widgets fixados (`pinnedRevealed`) |
| `Ctrl + Ctrl` *(duplo Ctrl isolado ≤380ms)* | Acesso Rápido | Revela e expande o hub circular flutuante `WidgetGameBar` (navegável por teclado) |
| `Super + G` | **Tap (<400ms)** / **Hold (≥400ms)** | Abre `GamesMenuScreen` / alterna **Game Mode** |
| `Super + Space` | **Tap (<300ms)** / **Hold (≥300ms)** | Play/Pause Spotify (`qs-media play-pause`) / abre `MediaScreen` |
| `Super + Shift + Space` | **Tap (<400ms)** / **Hold (≥400ms)** | Play/Pause navegador (`qs-media browser-play-pause`) / abre `BrowserMediaScreen` |
| `Super + B` | **Tap (<400ms)** / **Hold (≥400ms)** | Espia barra em Auto-Hide / alterna modo Auto-Hide da `DynamicBar` |
| `Super + Tab` / `+ Shift` | **Tap (<400ms)** / **Hold (≥400ms)** | Próximo/anterior workspace populado / abre `OverviewWorkspacesScreen` |
| `Alt + Tab` / `+ Shift` | **Tap (<300ms)** / **Hold (≥300ms)** | Alterna janela imediatamente / navega no carrossel `WindowSwitcherScreen` |
| `Super + 1..0` / `+ Shift` | Workspaces | Foca ou move janela para workspace `1..10` (respeitando vínculo de monitor) |
| `Super + S` / `Super + Shift + S` | Special Magic | Abre/foca ou envia janela para `special:magic` |
| `Super + Ctrl + V` / `P` / `J` | Tiling/Float | Alterna float, pseudo-tile ou split dwindle |
| `Super + Ctrl + Setas` / `+ Shift` | Foco/Troca | Move foco ou troca posição das janelas |
| `Super + Ctrl + Scroll` / Swipe 3 dedos | Navegação | Alterna workspaces no monitor ativo / gesto horizontal de 3 dedos no touchpad |
| `Super + Botão Esq/Dir Mouse` | Janela | Arrasta (`mouse:272`) ou redimensiona (`mouse:273`) |
| `Super + Ctrl + Shift + M` / `XF86Display` | Monitores | Alterna modo Espelho vs Estendido |
| `XF86Tools` (`Fn+F11` / `F24` / `code:452`) | Tema | Alterna Light/Dark (`qs-theme toggle`); com `Ctrl`, alterna modo Glass Translúcido |

### 4.2 Controles de Hardware e Submap Exclusivo `"lock"`
- Teclas `XF86AudioRaiseVolume`, `LowerVolume`, `Mute`, `MicMute`, `XF86MonBrightnessUp`, `Down`, `XF86AudioNext`, `Pause`, `Play` e `Prev` funcionam normalmente e também **dentro do submap `"lock"`**.
- **Exclusivo na tela de bloqueio (`submap lock`)**: botões laterais do mouse `mouse:275` (voltar faixa via `qs-media prev`) e `mouse:276` (avançar faixa via `qs-media next`), com `catchall { non_consuming = true }` bloqueando demais atalhos globais enquanto permite digitação normal de senha.

---

## 5. Catálogo Completo de Telas e Módulos (Frontend QML)

### 5.1 Barra Flutuante (`DynamicBar.qml` & `HomeScreen.qml`)
- **`DynamicBar.qml`**: `PanelWindow` transparente ancorada no topo (`exclusiveZone: 49` normal ou `0` em Auto-Hide/Game Mode), máscara dinâmica `Region` evitando jitter no Wayland. Expande no hover após `200ms` e fecha automaticamente por afastamento do mouse (`1000ms–1500ms`) exceto com campos de texto em foco ou fluxos ativos.
- **`HomeScreen.qml`**:
  - **Compacta (`44px`)**: relógio digital `HH:mm:ss` (scroll vertical alterna entre relógio e timers `task` ativos; clique direito pausa/retoma timer), ponto indicador de gravação (`#ff453a` pulsante ou pausado), indicador animado de bateria (`qs-battery`).
  - **Expandida (`70px` / `108px` com minimizados)**: revela data curta clicável (abre `CalendarScreen`), botão de menu (`ControlCenterScreen`) e fileira de janelas minimizadas (`qs-windows list`, clique restaura foco).

### 5.2 Central de Controle & Subtelas de Sistema (`ControlCenterScreen.qml`)
- **Central de Controle iOS-18 (`360px`)**: 5 módulos (`quick_settings`, `display`, `sound`, `system_status`, `power_buttons`) reordenáveis e redimensionáveis (`full` 332px / `half` 162px e alturas `compact`/`standard`/`expanded`) em modo de edição (lápis no topo) salvos em `CCLayout`.
  - Grade expansível de controles rápidos: Wi-Fi, Bluetooth, Tema, DND, Monitores, Widgets, Captura de Tela, Game Mode, Barra Translúcida, Barra Auto-Ocultar, Touchpad e Digital.
  - Sliders de Brilho e Volume/Mudo (mouse + scroll), seletor de Perfil de Energia (`Eco` / `Balanceado` / `Desempenho`), alternador de idioma (`en-US` / `pt-BR`) e barra de energia (`shutdown`, `reboot`, `lock`, `logout`).
- **`WifiScreen.qml`**: alternância de rádio, cartão de Ethernet cabeada quando conectado, scan, conexão com redes salvas/abertas com 1 clique, esquecer com botão direito, desconectar inline e prompt de senha inline (com foco automático ao digitar).
- **`BluetoothScreen.qml`**: liga/desliga, varredura `bluetoothctl`, lista de pareados com bateria integrada (`BluetoothBatteryService`), remoção/unpair, filtro automático de dispositivos sem nome e auto-conexão com cooldown de `10s` após desconexão manual.
- **`AudioScreen.qml`**: controle granular PipeWire/PulseAudio (`qs-audio` + `pactl subscribe`) com separação de Saídas e Entradas, nomes amigáveis, slider e mudo por dispositivo, além de testes reais de áudio e gravação/retorno de microfone.
- **`DisplayScreen.qml`**: alterna Estendido/Espelho, canvas visual arrastável para posicionamento de 2 monitores (com snap + botões direcionais `Top`/`Bottom`/`Left`/`Right`), seleção de monitor principal, escalas (`80%–200%`), taxas de atualização e grade de atribuição exclusiva de workspaces `1..10` + `special`.
- **`ThemeScreen.qml`**: alterna Claro/Escuro, escolhe entre 7 chaves de cor de destaque Pywal, filtra esquemas de cores ao digitar, aplica temas de ícones (`Slot`/`WhiteSur`/`Papirus` com preview) e famílias de cursor (`Bibata-Modern`, `Bibata-Original`, `macOS` com variantes Light/Dark automáticas).
- **`WidgetsScreen.qml` & `DepthClockScreen.qml`**: chave geral de widgets, inserção/remoção com detecção de espaço livre e painel Bento do Relógio de Profundidade (modelos `Classic`/`Editorial`/`Stacked`/`Minimal`, 6 fontes, escalas `S/M/L/XL`, modo Vidro vs Sólido com opacidade, paleta de cores de hora/data, posição/formato de data, nível de profundidade IA e modo de arraste livre na área de trabalho).
- **`FingerprintScreen.qml`**: gerencia digitais via `qs-auth`: rotação de registro em 5 direções (anel segmentado de 25 arcos estilo Touch ID), teste em tempo real, renomeação inline e exclusão/limpeza com dupla confirmação.

### 5.3 Bloqueio, Notificações, Mídia e OSD
- **`LockWindow.qml` & `LockScreen.qml`**:
  - Multi-monitor com vinheta radial, relógio de profundidade e DPMS automático em 10 min (restaurando cursor em 250ms ao despertar).
  - Pilula Dynamic Island para senha + anel biométrico animado (`116x116`, até 4 tentativas) + modo energia no clique do avatar.
  - **Desbloqueio local de notificações (`LockNotificationsPanel.qml`)**: ao bloquear com notificações ativas ou música tocando, exibe miniatura empilhada estilo iPhone na base inferior central (oculta após `4s`, reaparece ao aproximar o mouse a até `20px` da área inferior). Clicar na miniatura solicita **digital ou senha** mantendo o usuário na tela de bloqueio com cards expansíveis, ações e exclusão, além de rebloqueio automático após `1 min` sem interação; após liberado, arrastar o mouse (`>= 80px`) ou deslizar 2 dedos no touchpad desbloqueia a sessão completa.
  - **Pseudo-notificação de música no bloqueio**: aparece automaticamente sempre que houver música tocando (`available && status == Playing`), exibe capa + título + artista no modo compacto e carrega a `MediaScreen.qml` completa ao expandir após autenticação.
  - **`LockStatusCard.qml` & `OsdWindow.qml`**: quando a tela está bloqueada, o OSD padrão (`OsdWindow`) é suprimido e os ajustes de volume, brilho, microfone e mídia (troca de faixa ou ação play/pause/next/prev, sem botão/rótulo de play) aparecem no card discreto estilo notificação na base inferior. Fora do bloqueio, `OsdWindow` segue automaticamente o monitor em foco com barra líquida e alertas instantâneos de Spotify, Bluetooth, Tema, Workspace e Monitores.
- **`NotificationPopup.qml` & `NotificationMenuScreen.qml`**:
  - **`NotificationHistory.qml`**: salva até 50 notificações em disco, respeita modo DND, mantém ações D-Bus vivas e reexibe após reinício tanto notificações críticas não interagidas quanto popups comuns cujo tempo ainda não expirou (com retenção visível de `1s` antes de reiniciar a contagem regressiva). Pausa drenagem e expiração sob hover.
  - **Regra Twingate**: atualizações na notificação de autenticação Twingate (`open_url_action` / `authenticate`) promovem-na para alerta urgente persistente com som (`pw-play`) e animação de reentrada. (A pseudo-notificação persistente de música permanece exclusiva da tela de bloqueio em `LockNotificationsPanel.qml`.)
- **`MediaScreen.qml` & `BrowserMediaScreen.qml`**: controle exclusivo do Spotify (capa `92x92`, barra de progresso arrastável, play/pause/prev/next e abrir app) e controle MPRIS multi-navegador (Firefox, Chrome, Brave, Edge, Opera, Zen com seletor por chip/scroll).
- **`PolkitScreen.qml` & `PowerScreen.qml`**: agente gráfico nativo para elevação de privilégios (`qs-polkit`, senha + digital paralela) e menu horizontal de energia em cascata (`PowerScreen`).

### 5.4 Busca, Produtividade, Captura, Janelas e Jogos
- **`SearchScreen.qml` (`460px`)**: busca unificada de aplicativos e arquivos (`qs-search`, debounce `35ms`), setores `Applications`/`Files` alternáveis via `Tab`, ícones animados no item focado e submenu `"Abrir com..."` (priorizando Neovim, padrão do sistema e Dolphin com atalhos `1/2/3`).
- **`ClipboardScreen.qml` (`460px`)**: histórico persistente de textos e imagens (`qs-clipboard` via Wayland + `inotify`), busca com remoção de acentos, filtros temporários via `Tab` (`All`, `Favorites`, `Text`, `Image`), preview expansível (`+`/`-`), favoritar (`Ctrl+F`), excluir (`Del`) e limpar histórico.
- **`CalendarScreen.qml` (`632x428`)**: calendário 6x7 mensal à esquerda com marcações coloridas e resumo de atrasos/mês; agenda diária à direita com lista de atrasados, marcação de concluídos e editor completo de eventos/lembretes (11 cores).
- **`TimerScreen.qml` (`420px`)**: 4 abas (`Task`, `Simple`, `Stopwatch`, `Alarms`). Timers `Task` alternam trabalho e pausa com alertas sonoros (`kitchen_bell.wav`/`kitchen_finish.wav`), ajuste em tempo real de tempo restante e contagem de passos/offset (`set-alerts --sync`), presets salvos, cronômetro com voltas, alarmes diários com soneca (`5 min`) e recuperação após queda.
- **`CaptureSelectScreen.qml`, `ScreenshotScreen.qml`, `RecordScreen.qml`, `ColorPickerOverlay.qml`**: captura de tela (`Full`, `Area` via `slurp`, `Window` com lista ou seleção em tela e atraso `0/3/5s`), gravação de vídeo MP4/H.264 segmentada com pausa/retomada e áudio opcional do microfone, e conta-gotas fullscreen (`qs-colorpick`) com lupa `9x9` a ~60Hz copiando código HEX.
- **`OverviewWorkspacesScreen.qml`, `TrayContextMenu.qml`, `WindowSwitcherScreen.qml`**: visão geral estilo grade (1–4 colunas) com tira superior de ícones da bandeja (`SystemTray` + menus DBus nativos sem contorno), miniaturas proporcionais arrastáveis entre workspaces, fechamento individual em círculo `#ff5f56`, navegação por teclado (`Tab`, setas, `1..9`, `M`, `Delete`) e switcher horizontal estilo macOS/iOS (`Alt+Tab`).
- **`GamesMenuScreen.qml`**: biblioteca unificada Steam / Flatpak / `.desktop` com capas baixadas em cache, filtro inline ao digitar e lançamento com Game Mode.

### 5.5 Widgets, Camada de Jogo & Acesso Rápido (`WidgetGameBar.qml`, `widgets/`)
- **Hub Flutuante AssistiveTouch (`WidgetGameBar.qml` + `DynamicCircleButton.qml`)**: botão circular translúcido arrastável por toda a borda da tela (respeitando a `DynamicBar`), ativado por clique ou duplo `Ctrl`, que anima 6 botões satélites no sentido horário em `800ms`:
  1. `Screenshot` (submenu: `Full`, `Area`, `Window`, `Delay` ajustável `0–30s` por clique/scroll/`+`/`-`, `Mais Opções`).
  2. `Record` (submenu: `Full`, `Area`, `Window`, toggle `Audio`, `Stop`, `Pause/Resume`, `Mais Opções`).
  3. `Game Mode` (toggle imediato).
  4. `Power` (submenu: `Shutdown`, `Reboot`, `Lock`, `Suspend`, `Logout`).
  5. `Quick Apps` (até 6 atalhos escolhidos via `QuickAppsPicker.qml`, removíveis com `Delete`).
  6. `Lock` (bloqueio imediato).
- **Arquitetura Dual de Widgets (`Desktop` vs `Overlay` / `Pinned Reveal`)**:
  - No desktop (`WlrLayer.Bottom`, `qs-widget`) ou flutuando sobre jogos/janelas (`Super+D` em `WlrLayer.Overlay`, `Alt+Space` para fixados em `WlrLayer.Top` com `PinnedRevealBackdrop`).
  - Edição ao segurar o widget (`420–500ms`) ou ícone de lápis: arraste magnético com linhas-guia (`AlignmentGuides.qml`), redimensionamento pelos 4 cantos (`WidgetResizeCorner.qml`) e botão de fixar (`pin`).
  - **Widgets disponíveis**:
    - `SystemMonitor`: grade adaptativa `4x1`/`1x4`/`2x2` (CPU, GPU, RAM, Disco) com gráficos Canvas de 28 amostras e flip nos cards.
    - `MediaWidget`: capa + controles Spotify + modo de letras sincronizadas em tempo real (`lrclib.net`).
    - `StickyNotes`: bloco multi-abas com modos de teclado estilo Neovim (`normal`/`insert`/`visual`), formatação rica (`**negrito**`, `*itálico*`, checklists `[ ]`/`[x]`, listas `•`), seletor de cor customizada, e arraste para destacar/reacoplar notas soltas (`StickyNotesDetachedLayer`).

---

## 6. Inventário dos Backends C/C++ e Scripts (`~/.local/bin/`)

Compilados com `-O2 -march=native -s -Wall -Wextra` (ou `-march=x86-64` com `PORTABLE=1`) via `Makefile` atômico:

| Executável / Biblioteca | Função & Protocolo Principal | Principais Subcomandos / Arquivos de Cache |
| :--- | :--- | :--- |
| `qs-audio` | Controle PipeWire/PulseAudio (`pactl -f json`, `pw-play`, `pw-record`) | `status`, `select-sink/source`, `set-*-volume`, `toggle-*-mute`, `test-sink/source` |
| `qs-auth` | PAM (`libpam.so.0` `qs-auth`) + Fprintd (`sd-bus`, 4 tentativas lock / 3 teste) + `gnome-keyring` | `login`, `fingerprint`, `fingerprint-test`, `fingerprint-status/enroll/rename/delete/clear`, `keyring-auto-unlock` • `fingerprints.map` |
| `pam_qs_fprint.so` | Módulo PAM paralelo (`/dev/tty` + `sd-bus` em terminal; `socket-cancel` para Polkit) | Usado em `/etc/pam.d/common-auth` e `/etc/pam.d/polkit-1` (`max-tries=3 timeout=300`) |
| `qs-battery` | Telemetria `/sys/class/power_supply` (`has_battery`/`hasBattery` false sem bateria física em desktops) + BlueZ `Battery1`, dispositivos HID/USB/Bluetooth e Eco automático (`< 30%`) | `devices`/`all`, `--simulate <0-100>` • `auto_eco_prev`, `auto_eco_dismissed`, `power_profile` |
| `qs-bluetooth` | `sd-bus` BlueZ + `bluetoothctl` + bateria | `status`, `watch`, `watch-events`, `battery`, `toggle/on/off`, `scan`, `connect/disconnect/pair/remove` • `bluetooth_devices.cache` |
| `qs-brightness` | Daemon Wayland `hyprland-ctm-control-v1` + backlight interno (`qs-paths.h`) | `daemon`, `daemon-loop`, `set <1-100>`, `status` • socket `$XDG_RUNTIME_DIR/qs-brightness.sock`, `brightness` |
| `qs-calendar` | CRUD agenda e daemon de alertas (`30s` + recuperação 30 dias) | `status [YYYY-MM]`, `add`, `update`, `delete`, `toggle-done`, `daemon` • `calendar/events.json`, `notified.json` |
| `qs-clipboard` | Daemon Wayland `ext-data-control-v1`, histórico zlib + imagens + `inotify` | `daemon`, `list [all\|text\|image\|favorite]`, `watch`, `fav`, `copy`, `delete`, `clear` • `clipboard/*` |
| `qs-colorpick` | Conta-gotas PPM via `grim -t ppm` | `capture [out]`, `sample <x> <y>`, `pick <gx> <gy>`, `quit` • `eyedropper_frame.ppm` |
| `qs-control` | Hub de volume, brilho, energia, DND, touchpad e Game Mode (`sd-bus`, `pactl`, `hyprctl`) | `status`, `power-info/watch`, `set-power-profile <0\|1\|2>`, `set-brightness/volume`, `toggle-mute/mic-mute/wifi/bt/dnd/touchpad/game-mode` • `brightness`, `power_profile`, `game_mode`, `dnd`, `touchpad_enabled`, `bar_translucent` |
| `qs-depth` | Inferência ONNX Runtime (`Depth Anything V2 Small`) + filtro bilateral 5x5 + máscaras RGBA | `ensure <path> [auto\|0..100]`, `status`, `download-model` • `models/depth_anything_v2_vits.onnx`, `depth_masks/*.{qsd,json,png}` |
| `qs-display` | Motor autônomo de monitores por EDID, escala, espelhamento e workspaces | `status`, `toggle-mirror`, `set-primary/mode/scale/position/layout`, `apply-layout`, `assign-ws` • `primary_monitor`, `monitors_cache.json`, `workspace_monitors.json`, `display_layouts.json` |
| `qs-fontconfig` | Provisiona `10-jetbrains-nerd.conf` (`hintmedium`) + `fc-cache -f` | `sync`, `status` |
| `qs-games` | Descoberta `.desktop`/Steam/Flatpak, download de capas e Game Mode | `list`, `fetch-covers`, `launch <id> [--gamemode]` • `game_covers/`, `games_history.json` |
| `qs-media` | Controle/watch Spotify e navegadores MPRIS (`sd-bus`) + letras `lrclib.net` | `status`, `watch`, `watch-events`, `play-pause/next/prev/set-pos/open-app`, `lyrics`, `browser-*` • `lyrics/`, `browser_media_recent.txt` |
| `qs-polkit` | Agente Polkit nativo (`sd-bus` + `/run/polkit/agent-helper.socket`) | Protocolo JSON stdin (`submit`, `cancel`, `retry_fp`, `finish_fp`) |
| `qs-screen` | Capturas `grim`/`slurp`/`hyprland-toplevel-export-v1` + gravação `wf-recorder`/`ffmpeg` | `check`, `windows`, `screenshot`, `record <type> [target] [audio]`, `record status\|pause\|resume\|stop` • `recording.json`, `rec_segments/` |
| `qs-sddm` | Sincroniza tema Pywal, papel de parede, cursor e vidro líquido com SDDM | `sync`, `install`, `sync-wallpaper`, `sync-theme`, `status` |
| `qs-search` | Indexação de apps e arquivos + lista de aplicativos abridores | `query <q>`, `openers <path>`, `launch <cmd>` |
| `qs-session` | Recarga segura (preserva daemons) e ações de sessão (`loginctl`/`systemctl`) | `reload`, `kill-quickshell`, `shutdown`, `reboot`, `suspend`, `logout`, `lock` • `session.log` |
| `qs-sysmon` | Telemetria CPU, RAM, Swap, GPU e NVMe via `/proc` e `/sys` | `status`, `watch [interval_ms]` |
| `qs-theme` | Leitura/troca de tema Pywal, accent, ícones e cursor | `status`, `toggle`, `set`, `restore`, `set-accent`, `appearance`, `set-icon/cursor` • `theme`, `mode`, `accent`, `icon_family`, `cursor_family` |
| `qs-timer` (+ `timer`) | Daemon com auto-reexecução em atualização, presets, `task`/`simple`, cronômetro e alarmes (`pw-play`) | `daemon-loop`, `json`, `watch`, `task`, `simple`, `save/load/delete`, `pause/resume/toggle/reset/stop`, `adjust`, `set-alerts [--sync]`, `recover`, `sw-*`, `alarm-*`, `test-sound` • `timers.json`, `timer_state.json`, `timer_recovery.json` |
| `qs-tray` | Daemon DBus `StatusNotifierWatcher`, menu `com.canonical.dbusmenu` e guarda do Spotify | `daemon`, `status`, `start-hidden`, `toggle/show/hide`, `close-active`, `play-pause/next/prev` |
| `qs-wallpaper` | API Wallhaven v1, preview `/tmp`, salvamento local + miniaturas `ffmpeg` | `search`, `list-saved`, `set-temp`, `set-permanent`, `rename-saved`, `delete-saved`, `prewarm-thumbs` • `current_wallpaper`, `wallpapers/{saved,thumbs}` |
| `qs-wifi` | Controle Wi-Fi/Ethernet (`/sbin/wpa_cli`, `rfkill`, `getifaddrs`) | `status`, `scan`, `toggle/on/off`, `connect`, `disconnect`, `forget` |
| `qs-windows` | Socket UNIX Hyprland para overview, minimização e janela ativa | `status`, `list`, `focus`, `focus-ws`, `move`, `close`, `minimize` • `minimized_windows` |
| `libmacfinder.so` | `LD_PRELOAD` Qt6/KF6 que adapta toolbar/sidebar/contraste do `dolphin` | Consumido via wrapper `~/.local/bin/dolphin` |
| `libhyprbars.so` | Plugin C++23 decorador de janelas no Hyprland com vidro especular e snap preview | Carregado por `modules/hyprbars.lua` |
| `wal-theme` / `install-pam-qs-fprint.sh` / `fix-validity-usb.sh` | Orquestração de tema Pywal + configuração PAM/SDDM + correção USB leitor Validity (`06cb:009a`, `138a:0090/0097`) | `~/.config/wal/colorschemes/{light,dark}/`, `/etc/pam.d/*`, `/etc/udev/rules.d/61-python3-validity-no-autosuspend.rules` |

---

## 7. Referência Rápida de Interfaces IPC (`quickshell ipc call <alvo> <método>`)

- **Sistema e Aparência (`shell.qml`)**:
  - `theme`: `reload`, `getBg`, `getFg`, `getAccent`, `getAccentColor`, `setAccent`, `setIcons`, `setCursor`, `toggleBarTranslucent`, `setBarTranslucent`, `isBarTranslucent`, `toggleBarAutoHide`, `setBarAutoHide`, `isBarAutoHide`, `syncPowerSaverState`
  - `locale`: `set <en-US|pt-BR>`, `toggle`, `get`
  - `wallpaper`: `reload`, `set <path>`, `get`
  - `btBattery`: `check`, `status`, `devices`, `testAlert`
  - `batteryMonitor`: `check`, `status`, `devices`, `test`
  - `gameMode`: `toggle`, `set <bool>`, `status`
- **Telas e Menus (`DynamicBar.qml`)**:
  - `bar`: `setPrimaryScreen`, `getPrimaryScreen`, `setLidClosed`, `isLidClosed`, `toggleAutoHide`, `setAutoHide`, `isAutoHide`
  - `lockScreen`: `lock`, `unlock`, `toggle`, `isLocked`
  - `powerMenu`, `searchMenu`, `wallpaperMenu`, `notificationMenu`, `timerMenu`, `calendarMenu`, `clipboardMenu`, `mediaMenu`, `browserMediaMenu`, `gamesMenu`: `toggle`, `open`, `close` (e `isOpen` em `gamesMenu`)
  - `controlCenter`: `toggle`, `open`, `close`, `openWifi`, `openBluetooth`, `openTheme`, `openAudio`, `openDisplay`, `openWidgets`, `openDepthClock`, `openScreenshot`, `openRecord`, `openCapture`, `openFingerprint`, `openBattery`
  - `overviewWorkspaces`: `toggle`, `open`, `close`, `focusWindow`, `focusWorkspace`
  - `windowSwitcher`: `step`, `commit`, `cancel`, `toggle`, `open`, `close`, `isOpen`
- **OSD e Feedback (`OsdWindow.qml`)**:
  - `osd`: `volume`, `brightness`, `volumeSync`, `brightnessSync`, `mic`, `micSync`, `bluetooth`, `bluetoothDevice`, `wifi`, `theme`, `workspace`, `specialWorkspace`, `displayMode`, `media`, `mediaAction`
- **Widgets & Game Bar (`shell.qml` e `widgets/`)**:
  - `widgetOverlay`: `toggle`, `open`, `close`, `toggleQuickAccess`, `revealPinned`, `hidePinned`, `onCtrlPressed`, `togglePin`, `status`
  - `widgets`: `toggle`, `open`, `close`, `insert`, `remove`, `setSize`, `refreshGaps`, `gaps`, `status`
  - `sysmon` / `mediaWidget` / `notesWidget` / `batteryWidget`: `toggle`, `open`, `close`, `setSize`, `setLayout`, `resetPosition`, `status` (+ ações específicas como `flip`, `toggleLyrics`, `addPage`, `detachCurrent`, `refresh`)

---

## 8. Instalação Unificada (`install.sh`) e Proposta para o Mini Site Estático

### 8.1 Pipeline de Instalação (`hyprdebian/install.sh`)
- **Flags disponíveis**: `--deploy-only`, `--no-sudo`, `--build-only`, `--portable` (`-march=x86-64`), `--force`.
- **Suporte cross-distro**: detecta `apt-get`, `pacman`, `dnf` e `zypper`; instala dependências, `pywal16`, fontes `JetBrainsMono Nerd Font`, `kvantum`, compila todos os binários C/C++ e `libhyprbars.so`, configura Kvantum/Dolphin/Fontconfig e provisiona `fprintd` + PAM + SDDM quando hardware biométrico é detectado.

### 8.2 Estrutura Sugerida para o Mini Site Tutorial Estático (GitHub Pages)
Para facilitar a publicação direta pelo GitHub (pasta `docs/` com HTML + CSS + JS puros, sem etapa de build e reproduzindo o visual **Pywal Dark/Light + Liquid Glass** do próprio desktop):
1. **Página Inicial / Visão Geral (`index.html`)**: arquitetura em 4 camadas, ciclo de boot SDDM -> Hyprland -> Quickshell, e seletor interativo **Pywal Dark/Light** + **Accent Color** demonstrando ao vivo a regra 60-30-10.
2. **Guia Interativo de Atalhos & Gestos**: busca/filtro por categoria (Sessão, Tap-vs-Hold, Janelas, Mídia/Mouse na Tela de Bloqueio, Touchpad).
3. **Tour pelas Telas & Fluxos**: cartões demonstrando Central de Controle modular, Telas de Mídia/Relógio de Profundidade IA, Clipboard/Search, Overview & Tray, Timer Task/Simple, Notificações & Tela de Bloqueio estilo iPhone 17, e Widgets/AssistiveTouch (`Ctrl+Ctrl`, `Super+D`, `Alt+Space`).
4. **Guia do Usuário & Manutenção (`CLI / IPC / Cache`)**: referência pesquisável de `qs-*`, `wal-theme`, `qs-session reload`, `quickshell ipc call ...` e instalação em máquinas x86_64 via `install.sh`.
