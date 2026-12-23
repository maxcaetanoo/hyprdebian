# Backends Nativos em C — Ecossistema Quickshell + Hyprland (`~/.local/bin`)

Conjunto de **22 microserviços nativos em C**, biblioteca `libmacfinder.so` e wrappers (`wal-theme`, `dolphin`) que alimentam toda a telemetria, controle de hardware, áudio, rede, janelas, área de transferência, captura de tela, timers e temas do ecossistema **Quickshell + Hyprland**.

Todos os binários são compilados nativamente para **qualquer computador Linux x86_64** (Debian/Ubuntu, Arch Linux, Fedora e openSUSE) e **qualquer nome de usuário**, sem caminhos fixos, com flags `-O2 -march=native -s -Wall -Wextra` (zero warnings) e segurança de memória defensiva (SEI CERT C via [`src/qs-paths.h`](src/qs-paths.h)).

---

## 📦 Inventário dos Binários e Módulos

| Binário / Arquivo | Tipo | Responsabilidade |
| :--- | :--- | :--- |
| `qs-audio` | C nativo | Controle de saídas/entradas de áudio, perfis e teste sonoro via PipeWire/PulseAudio (`pactl`, `pw-play`). |
| `qs-auth` | C nativo | Autenticação PAM para a tela de bloqueio (`LockScreen.qml`) via `dlopen("libpam.so.0")` multi-distro. |
| `qs-battery` | C nativo | Telemetria de baterias (`BAT*` / adaptador AC) via `/sys/class/power_supply` (opera limpo em desktops). |
| `qs-bluetooth` | C nativo | Gerenciamento completo de dispositivos Bluetooth, pareamento e bateria (`bluetoothctl`, `rfkill`, `busctl`). |
| `qs-brightness` | C nativo | Daemon Wayland de brilho CTM (`hyprland-ctm-control-v1`) para monitores externos + detecção dinâmica de backlight interno. |
| `qs-clipboard` | C nativo | Daemon e histórico persistente da área de transferência Wayland (`ext-data-control-v1`, zlib). |
| `qs-colorpick` | C nativo | Conta-gotas de cor em tela cheia com grade de ampliação via `grim`. |
| `qs-control` | C nativo | Hub de estado e ações rápidas (volume, microfone, brilho multi-GPU, DND, perfil de energia, modo jogo). |
| `qs-display` | C nativo | Gerenciamento autônomo de monitores, espelhamento, escalas, frequências, tela principal e workspaces no Hyprland. |
| `qs-games` | C nativo | Descoberta de jogos (Steam, `.desktop`, Flatpak), histórico, capas e ativação automática do Modo Jogo. |
| `qs-media` | C nativo | Monitoramento MPRIS via `libsystemd` (`sd-bus`) e busca/cache de letras de músicas. |
| `qs-screen` | C nativo | Captura de tela (tela inteira/região/janela via `hyprland-toplevel-export-v1`, `libpng`) e gravação com pausa/áudio (`wf-recorder`, `ffmpeg`). |
| `qs-sddm` | C nativo | Sincronização de tema, paleta Pywal, cursor e wallpaper com o SDDM (`quickshell-dynamic`). |
| `qs-search` | C nativo | Motor ultrarrápido de busca de aplicativos, arquivos e abridores padrão para o `SearchScreen`. |
| `qs-session` | C nativo | Recarga segura (`reload`), encerramento limpo (`kill-quickshell`, preservando `qs-timer`), bloqueio, logout, reboot e shutdown. |
| `qs-sysmon` | C nativo | Telemetria de CPU, RAM, GPU (Intel/AMD/DRM) e disco em tempo real via `/proc` e `/sys`. |
| `qs-theme` | C nativo | Consulta/alternância de temas, ícones, cursores e cores Pywal com hot reload IPC. |
| `qs-timer` (+ `timer`) | C nativo | Daemon de timers/alarmes blindado contra recargas da UI, com hot-reload automático ao recompilar. |
| `qs-tray` | C nativo | Daemon de bandeja do sistema e guardião do Spotify (`sd-bus`, gerenciado por `qs-tray.service`). |
| `qs-wallpaper` | C nativo | Busca, download, gestão de favoritos e sincronização automática com Pywal e SDDM. |
| `qs-wifi` | C nativo | Varredura, conexão, desconexão e status Wi-Fi/Ethernet (`wpa_cli`, `rfkill`, `/sys/class/net`). |
| `qs-windows` | C nativo | Listagem de janelas/workspaces do Hyprland, foco direto, movimentação, minimização e fechamento. |
| `libmacfinder.so` | Shared Lib C | Biblioteca `LD_PRELOAD` em `~/.local/lib` para estética Sonoma Finder e contraste branco na seleção do Dolphin. |
| `wal-theme` | Bash | Motor de geração e troca em tempo real (hot reload IPC) de paletas Pywal, Kvantum (`KvMacFinderPywal`) e `kdeglobals`. |
| `dolphin` | Bash | Wrapper que injeta `libmacfinder.so`, plugins Qt6 multi-distro, `ShowStatusBar=FullWidth` e auto-provisionamento. |

---

## 💻 Sistemas Suportados (x86_64)

O instalador [`install.sh`](install.sh) detecta automaticamente a distribuição e instala todas as dependências de **compilação** e **runtime**:

- **Debian / Ubuntu** (`apt-get`)
- **Arch Linux / EndeavourOS / CachyOS** (`pacman`)
- **Fedora / RHEL-family** (`dnf`)
- **openSUSE Tumbleweed / Leap** (`zypper`)

### Dependências Principais

- **Compilação**: `gcc`, `make`, `pkg-config`, `wayland-scanner`, `wayland-protocols`, `libwayland-client`, `libsystemd`, `libpng`, `zlib`, `libpam`.
- **Runtime**: `pactl`, `pw-play`, `sound-theme-freedesktop`, `bluetoothctl` (`bluez`), `nmcli` (`NetworkManager`), `wpa_cli` (`wpa_supplicant`), `rfkill`, `grim`, `slurp`, `wf-recorder`, `ffmpeg`, `wl-clipboard`, `killall` (`psmisc`), `notify-send` (`libnotify`), `gdbus`/`gsettings` (`glib2`), `xdg-open`, `curl`, `jq`, `python3`, `wal` (`pywal16`), `fzf`, `fuzzel`, `kitty`, `dolphin`, `kvantum`.

---

## 🚀 Instalação Rápida

### 1. Instalação completa (recomendada)

Instala dependências do sistema, compila todos os 22 binários C + `libmacfinder.so`, configura `~/.local/bin` no `PATH`, habilita `qs-tray.service` (`%h`) e audita o ambiente:

```bash
chmod +x ~/.local/bin/install.sh
~/.local/bin/install.sh
```

> Se o repositório foi clonado em outra pasta (ex.: `~/quickshell-bin`), execute `./install.sh` de dentro dela — os arquivos de `src/`, `wal-theme`, `dolphin` e `install.sh` serão sincronizados automaticamente para `~/.local/bin`.

### 2. Modos alternativos

```bash
# Sem usar sudo (usa o toolchain e pacotes já instalados no sistema)
~/.local/bin/install.sh --no-sudo

# Apenas recompilar todos os 22 binários C + libmacfinder.so (substituição atômica)
~/.local/bin/install.sh --build-only

# Compilar com arquitetura x86-64 genérica (-march=x86-64) em vez de -march=native
~/.local/bin/install.sh --portable

# Auditar toolchain, binários compilados e ferramentas de runtime sem alterar nada
~/.local/bin/install.sh --check
```

---

## 🔨 Compilação Manual via `Makefile`

```bash
# Verificar dependências de compilação (gcc, wayland-scanner, pkg-config libs)
make -C ~/.local/bin/src check-deps

# Compilar todos os alvos nativamente (-O2 -march=native -s -Wall -Wextra)
make -B -C ~/.local/bin/src

# Compilar em modo portável (-march=x86-64) e instalar scripts/symlinks
make -B -C ~/.local/bin/src PORTABLE=1 install
```

> **Compilação atômica**: o `Makefile` compila cada alvo para `$@.tmp` e substitui via `mv -f $@.tmp $@`. Isso permite recompilar com segurança mesmo com daemons ativos (`qs-timer`, `qs-tray`, `qs-clipboard`, `qs-brightness`) sem interrompê-los.

---

## 🛠️ Depuração e Diagnóstico

- **Verificar cobertura de dependências e binários**:
  ```bash
  ~/.local/bin/install.sh --check
  ```
- **Depurar memória/UB em um binário específico com ASan + UBSan**:
  ```bash
  gcc -g -O1 -Wall -Wextra -fsanitize=address,undefined ~/.local/bin/src/qs-control.c -o /tmp/qs-control-debug
  ```
- **Verificar serviço da bandeja (`qs-tray.service`)**:
  ```bash
  systemctl --user status qs-tray.service
  ```
- **Recarregar o ecossistema completo preservando timers**:
  ```bash
  ~/.local/bin/qs-session reload
  ```
