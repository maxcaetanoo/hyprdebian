#!/usr/bin/env bash
# ==============================================================================
# install.sh — Instalador Universal x86_64 dos Backends Nativos em C (~/.local/bin)
#
# Compatível com qualquer computador Linux x86_64:
#   - Debian / Ubuntu (apt-get)
#   - Arch Linux / EndeavourOS / CachyOS (pacman)
#   - Fedora / RHEL-family (dnf)
#   - openSUSE Tumbleweed / Leap (zypper)
#
# Provisiona automaticamente:
#   1. Dependências de compilação (gcc, make, pkg-config, wayland-scanner,
#      libwayland, libsystemd, libpng, zlib, libpam)
#   2. Dependências de runtime de todos os 23 binários qs-*, libmacfinder.so,
#      plugin libhyprbars.so (Liquid Glass + Z-order Windows + resize externo),
#      wal-theme e dolphin (PipeWire/PulseAudio, BlueZ, NetworkManager/wpa_cli,
#      rfkill, grim/slurp/wf-recorder/ffmpeg/wl-clipboard, notify-send, gdbus,
#      curl, pywal16, fzf, fuzzel, Kvantum, Dolphin, Kitty)
#   3. Compilação atômica (-O2 -march=native -s -Wall -Wextra) preservando
#      daemons em execução (como qs-timer)
#   4. Serviço systemd do usuário qs-tray.service (%h), override D-Bus do
#      Dolphin, ~/.local/bin no PATH e cache ~/.cache/quickshell
# ==============================================================================

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BIN_DIR="${HOME}/.local/bin"
SRC_DIR="${BIN_DIR}/src"
LIB_DIR="${HOME}/.local/lib"
QS_CACHE_DIR="${HOME}/.cache/quickshell"
WAL_CACHE_DIR="${HOME}/.cache/wal"

usage() {
    cat <<'EOF'
Uso: ./install.sh [OPÇÕES]

Opções:
  --no-sudo       Pula a instalação de pacotes do sistema via sudo
  --build-only    Apenas compila os 23 binários C + libmacfinder.so + libhyprbars.so (sem sudo)
  --portable      Compila com -march=x86-64 genérico em vez de -march=native
  --check         Audita dependências de compilação, runtime e binários sem alterar nada
  --force         Ignora aviso de arquitetura diferente de x86_64
  -h, --help      Exibe esta ajuda
EOF
}

USE_SUDO=1
BUILD_ONLY=0
PORTABLE=0
CHECK_ONLY=0
FORCE_ARCH=0

for arg in "$@"; do
    case "$arg" in
        --no-sudo) USE_SUDO=0 ;;
        --build-only) BUILD_ONLY=1; USE_SUDO=0 ;;
        --portable) PORTABLE=1 ;;
        --check) CHECK_ONLY=1 ;;
        --force) FORCE_ARCH=1 ;;
        -h|--help) usage; exit 0 ;;
        *)
            echo "Opção desconhecida: $arg" >&2
            usage >&2
            exit 1
            ;;
    esac
done

QS_BINARIES=(
    qs-audio qs-auth qs-battery qs-bluetooth qs-brightness qs-calendar
    qs-clipboard qs-colorpick qs-control qs-display qs-fontconfig qs-games qs-media
    qs-polkit qs-screen qs-sddm qs-search qs-session qs-sysmon qs-theme qs-timer
    qs-tray qs-wallpaper qs-wifi qs-windows
)

RUNTIME_TOOLS=(
    pactl pw-play bluetoothctl rfkill nmcli wpa_cli
    grim slurp wf-recorder ffmpeg wl-copy wl-paste killall
    notify-send gdbus gsettings xdg-open curl jq python3
    wal fzf fuzzel kitty dolphin hyprctl quickshell
)

audit_environment() {
    local ok_build=0
    local missing_build=()
    local cmd

    echo "🔎 Auditoria de Compilação (Toolchain & Bibliotecas):"
    for cmd in gcc g++ make pkg-config wayland-scanner; do
        if command -v "$cmd" >/dev/null 2>&1; then
            echo "   ✓ ${cmd}: $(command -v "$cmd")"
        else
            echo "   ✗ ${cmd}: AUSENTE"
            missing_build+=("$cmd")
            ok_build=1
        fi
    done

    if command -v pkg-config >/dev/null 2>&1; then
        local lib
        for lib in wayland-client libsystemd libpng zlib cairo; do
            if pkg-config --exists "$lib"; then
                echo "   ✓ pkg-config ${lib}: $(pkg-config --modversion "$lib")"
            else
                echo "   ✗ pkg-config ${lib}: AUSENTE"
                missing_build+=("$lib")
                ok_build=1
            fi
        done
        if pkg-config --exists hyprland; then
            echo "   ✓ pkg-config hyprland: $(pkg-config --modversion hyprland) (plugin libhyprbars.so)"
        else
            echo "   ⚠ pkg-config hyprland: AUSENTE (opcional; necessário para compilar libhyprbars.so)"
        fi
    fi

    echo ""
    echo "🔎 Auditoria de Binários Nativos em ${BIN_DIR}:"
    local installed_count=0
    local b
    for b in "${QS_BINARIES[@]}"; do
        if [[ -x "${BIN_DIR}/${b}" ]]; then
            installed_count=$((installed_count + 1))
        else
            echo "   ⚠ ${b}: não compilado/instalado"
        fi
    done
    echo "   • Backends C: ${installed_count}/${#QS_BINARIES[@]} presentes"
    [[ -L "${BIN_DIR}/timer" || -x "${BIN_DIR}/timer" ]] && echo "   ✓ timer -> qs-timer" || echo "   ⚠ timer symlink ausente"
    [[ -f "${LIB_DIR}/libmacfinder.so" ]] && echo "   ✓ libmacfinder.so em ${LIB_DIR}" || echo "   ⚠ libmacfinder.so ausente"
    [[ -f "${LIB_DIR}/hyprland/plugins/libhyprbars.so" ]] && echo "   ✓ libhyprbars.so (Liquid Glass) em ${LIB_DIR}/hyprland/plugins" || echo "   ⚠ libhyprbars.so ausente"
    [[ -f "${LIB_DIR}/security/pam_qs_fprint.so" ]] && echo "   ✓ pam_qs_fprint.so em ${LIB_DIR}/security"
    [[ -x "${BIN_DIR}/wal-theme" ]] && echo "   ✓ wal-theme" || echo "   ⚠ wal-theme ausente"
    [[ -x "${BIN_DIR}/dolphin" ]] && echo "   ✓ dolphin wrapper" || echo "   ⚠ dolphin wrapper ausente"

    echo ""
    echo "🔎 Auditoria de Ferramentas de Runtime:"
    local rt_ok=0
    local rt_missing=()
    for cmd in "${RUNTIME_TOOLS[@]}"; do
        if PATH="${PATH}:/usr/sbin:/sbin" command -v "$cmd" >/dev/null 2>&1; then
            rt_ok=$((rt_ok + 1))
        else
            rt_missing+=("$cmd")
        fi
    done
    echo "   • Presentes: ${rt_ok}/${#RUNTIME_TOOLS[@]}"
    if [[ "${#rt_missing[@]}" -gt 0 ]]; then
        echo "   ⚠ Opcionais/ausentes no PATH: ${rt_missing[*]}"
    fi

    return "$ok_build"
}

if [[ "$CHECK_ONLY" -eq 1 ]]; then
    audit_environment
    exit $?
fi

# Verificação de arquitetura x86_64
ARCH="$(uname -m)"
if [[ "$ARCH" != "x86_64" && "$FORCE_ARCH" -ne 1 ]]; then
    echo "⚠️  Arquitetura detectada: ${ARCH}. Este instalador foi projetado para x86_64." >&2
    echo "   Use --force se desejar continuar mesmo assim." >&2
    exit 1
fi

echo "🚀 Instalando backends nativos em C do ecossistema Quickshell (${ARCH})..."

# 0. Sincronizar fontes e wrappers caso executado de um repositório clonado fora de ~/.local/bin
deploy_sources() {
    mkdir -p "$BIN_DIR" "$SRC_DIR" "$LIB_DIR" "$QS_CACHE_DIR" "$WAL_CACHE_DIR"
    if [[ "$SCRIPT_DIR" != "$BIN_DIR" ]]; then
        echo "📂 Sincronizando fontes e scripts de ${SCRIPT_DIR} para ${BIN_DIR}..."
        if [[ -d "${SCRIPT_DIR}/src" ]]; then
            if command -v rsync >/dev/null 2>&1; then
                rsync -a "${SCRIPT_DIR}/src/" "${SRC_DIR}/"
            else
                cp -af "${SCRIPT_DIR}/src/." "${SRC_DIR}/"
            fi
        fi
        local script_file
        for script_file in wal-theme dolphin install.sh README.md; do
            if [[ -f "${SCRIPT_DIR}/${script_file}" ]]; then
                cp -f "${SCRIPT_DIR}/${script_file}" "${BIN_DIR}/${script_file}"
            fi
        done
    fi
    chmod +x "${BIN_DIR}/wal-theme" "${BIN_DIR}/dolphin" "${BIN_DIR}/install.sh" 2>/dev/null || true
}

deploy_sources

# 1. Instalação multi-distro de dependências de compilação e runtime
install_system_packages() {
    if [[ "$USE_SUDO" -ne 1 ]] || ! command -v sudo >/dev/null 2>&1; then
        echo "⏭️  Pulando instalação de pacotes do sistema (--no-sudo/--build-only ou sudo indisponível)."
        return 0
    fi

    local has_intel_gpu=0
    if grep -qi '0x8086' /sys/class/drm/card*/device/vendor 2>/dev/null; then
        has_intel_gpu=1
    fi

    if command -v apt-get >/dev/null 2>&1; then
        echo "📦 Distro Debian/Ubuntu detectada — verificando pacotes via apt-get..."
        local pkgs=(
            # Compilação (C/C++ + protocolos Wayland + libs + plugin hyprbars Liquid Glass)
            build-essential pkg-config wayland-protocols libwayland-dev libwayland-bin
            libsystemd-dev libpng-dev libjpeg-dev zlib1g-dev libpam0g-dev libcairo2-dev hyprland-dev
            libpixman-1-dev libdrm-dev libinput-dev libudev-dev libxkbcommon-dev
            # Áudio, Bluetooth, Rede, Energia e Sons
            pulseaudio-utils pipewire-bin pipewire-audio-client-libraries
            sound-theme-freedesktop bluez network-manager wpasupplicant rfkill
            playerctl brightnessctl ddcutil
            # Captura de tela, Gravação, Clipboard e Processos
            grim slurp wf-recorder ffmpeg wl-clipboard psmisc
            # Desktop, Notificações, IPC e Utilitários
            libnotify-bin libglib2.0-bin xdg-utils curl jq python3 python3-pip fontconfig unzip rsync
            # Temas e Aplicativos integrados
            fzf fuzzel kitty dolphin qt6-style-kvantum kde-cli-tools
        )
        if [[ "$has_intel_gpu" -eq 1 ]]; then
            pkgs+=(intel-media-va-driver vainfo)
        fi
        local missing=()
        local pkg
        for pkg in "${pkgs[@]}"; do
            if ! dpkg -s "$pkg" >/dev/null 2>&1 && apt-cache policy "$pkg" 2>/dev/null | grep -Eq 'Candidate:[[:space:]]+[^ (]'; then
                missing+=("$pkg")
            fi
        done
        if [[ "${#missing[@]}" -gt 0 ]]; then
            echo "📥 Instalando pacotes ausentes (${#missing[@]}): ${missing[*]}"
            sudo apt-get update -qq
            sudo apt-get install -y "${missing[@]}"
        fi

    elif command -v pacman >/dev/null 2>&1; then
        echo "📦 Distro Arch Linux detectada — verificando pacotes via pacman..."
        local pkgs=(
            # Compilação
            base-devel pkgconf wayland-protocols wayland systemd-libs libpng zlib pam
            cairo hyprland pixman libdrm libinput libxkbcommon
            # Áudio, Bluetooth, Rede, Energia e Sons
            libpulse pipewire pipewire-pulse sound-theme-freedesktop
            bluez bluez-utils networkmanager wpa_supplicant util-linux
            playerctl brightnessctl ddcutil
            # Captura, Gravação, Clipboard e Processos
            grim slurp wf-recorder ffmpeg wl-clipboard psmisc
            # Desktop, Notificações, IPC e Utilitários
            libnotify glib2 xdg-utils curl jq python python-pip fontconfig unzip
            # Temas e Aplicativos integrados
            fzf fuzzel kitty dolphin kvantum kde-cli-tools
        )
        if [[ "$has_intel_gpu" -eq 1 ]]; then
            pkgs+=(intel-media-driver libva-utils)
        fi
        local missing=()
        local pkg
        for pkg in "${pkgs[@]}"; do
            if ! pacman -Qi "$pkg" >/dev/null 2>&1 && pacman -Si "$pkg" >/dev/null 2>&1; then
                missing+=("$pkg")
            fi
        done
        if [[ "${#missing[@]}" -gt 0 ]]; then
            echo "📥 Instalando pacotes ausentes (${#missing[@]}): ${missing[*]}"
            sudo pacman -Sy --needed --noconfirm "${missing[@]}"
        fi

    elif command -v dnf >/dev/null 2>&1; then
        echo "📦 Distro Fedora detectada — verificando pacotes via dnf..."
        local pkgs=(
            # Compilação
            gcc gcc-c++ make pkgconf-pkg-config wayland-protocols-devel wayland-devel
            systemd-devel libpng-devel zlib-devel pam-devel cairo-devel hyprland-devel
            pixman-devel libdrm-devel libinput-devel libxkbcommon-devel
            # Áudio, Bluetooth, Rede, Energia e Sons
            pulseaudio-utils pipewire-utils sound-theme-freedesktop
            bluez NetworkManager wpa_supplicant util-linux
            playerctl brightnessctl ddcutil
            # Captura, Gravação, Clipboard e Processos
            grim slurp wf-recorder ffmpeg wl-clipboard psmisc
            # Desktop, Notificações, IPC e Utilitários
            libnotify glib2 xdg-utils curl jq python3 python3-pip fontconfig unzip
            # Temas e Aplicativos integrados
            fzf fuzzel kitty dolphin kvantum kde-cli-tools
        )
        if [[ "$has_intel_gpu" -eq 1 ]]; then
            pkgs+=(intel-media-driver libva-utils)
        fi
        local missing=()
        local pkg
        for pkg in "${pkgs[@]}"; do
            if ! rpm -q "$pkg" >/dev/null 2>&1; then
                missing+=("$pkg")
            fi
        done
        if [[ "${#missing[@]}" -gt 0 ]]; then
            echo "📥 Instalando pacotes ausentes (${#missing[@]}): ${missing[*]}"
            sudo dnf install -y --skip-unavailable "${missing[@]}"
        fi

    elif command -v zypper >/dev/null 2>&1; then
        echo "📦 Distro openSUSE detectada — verificando pacotes via zypper..."
        local pkgs=(
            # Compilação
            gcc gcc-c++ make pkg-config wayland-protocols-devel wayland-devel
            systemd-devel libpng16-devel zlib-devel pam-devel cairo-devel hyprland-devel
            pixman-devel libdrm-devel libinput-devel libxkbcommon-devel
            # Áudio, Bluetooth, Rede, Energia e Sons
            pulseaudio-utils pipewire-tools sound-theme-freedesktop
            bluez NetworkManager wpa_supplicant util-linux
            playerctl brightnessctl ddcutil
            # Captura, Gravação, Clipboard e Processos
            grim slurp wf-recorder ffmpeg wl-clipboard psmisc
            # Desktop, Notificações, IPC e Utilitários
            libnotify-tools glib2-tools xdg-utils curl jq python3 python3-pip fontconfig unzip
            # Temas e Aplicativos integrados
            fzf fuzzel kitty dolphin kvantum-manager kvantum-qt6 kde-cli-tools6
        )
        if [[ "$has_intel_gpu" -eq 1 ]]; then
            pkgs+=(intel-media-driver libva-utils)
        fi
        local missing=()
        local pkg
        for pkg in "${pkgs[@]}"; do
            if ! rpm -q "$pkg" >/dev/null 2>&1; then
                missing+=("$pkg")
            fi
        done
        if [[ "${#missing[@]}" -gt 0 ]]; then
            echo "📥 Instalando pacotes ausentes (${#missing[@]}): ${missing[*]}"
            sudo zypper --non-interactive install --no-recommends "${missing[@]}" || true
        fi
    else
        echo "⚠️  Gerenciador de pacotes não reconhecido (suportados: apt-get, pacman, dnf, zypper)."
        echo "   Consulte ~/.local/bin/README.md para instalar as dependências manualmente."
    fi
}

if [[ "$BUILD_ONLY" -ne 1 ]]; then
    install_system_packages

    # Garantir Pywal (wal) instalado para wal-theme / qs-theme / qs-sddm
    if ! command -v wal >/dev/null 2>&1 && command -v pip3 >/dev/null 2>&1; then
        echo "🎨 Instalando pywal16 no ambiente do usuário..."
        pip3 install --user --break-system-packages pywal16 >/dev/null 2>&1 || \
            pip3 install --user pywal16 >/dev/null 2>&1 || true
    fi
fi

# 2. Compilação atômica de todos os 23 binários C + libmacfinder.so + libhyprbars.so
if [[ ! -f "${SRC_DIR}/Makefile" ]]; then
    echo "❌ Makefile não encontrado em ${SRC_DIR}." >&2
    exit 1
fi

make -C "$SRC_DIR" check-deps
echo "🔨 Compilando 23 backends C + libmacfinder.so (PORTABLE=${PORTABLE})..."
make -B -C "$SRC_DIR" PORTABLE="$PORTABLE" BIN_DIR="$BIN_DIR" LIB_DIR="$LIB_DIR" install

# Compilação do plugin libhyprbars.so (Liquid Glass + Z-order estilo Windows + resize externo + Tiling/Flutuante)
if [[ -f "${SRC_DIR}/hyprbars/Makefile" ]] && command -v g++ >/dev/null 2>&1 && \
   command -v pkg-config >/dev/null 2>&1 && pkg-config --exists hyprland cairo 2>/dev/null; then
    echo "🪟 Compilando plugin libhyprbars.so (Liquid Glass + Z-order Windows) em ${LIB_DIR}/hyprland/plugins/..."
    if make -B -C "${SRC_DIR}/hyprbars" PORTABLE="$PORTABLE" LIB_DIR="$LIB_DIR"; then
        if [[ "$BUILD_ONLY" -ne 1 ]] && [[ -n "${HYPRLAND_INSTANCE_SIGNATURE:-}" ]] && command -v hyprctl >/dev/null 2>&1; then
            HYPRBARS_SO="${LIB_DIR}/hyprland/plugins/libhyprbars.so"
            echo "🔄 Recarregando plugin libhyprbars.so na sessão Hyprland ativa..."
            hyprctl plugin unload "$HYPRBARS_SO" >/dev/null 2>&1 || true
            hyprctl plugin load "$HYPRBARS_SO" >/dev/null 2>&1 || true
            hyprctl reload >/dev/null 2>&1 || true
        fi
    else
        echo "⚠️  Não foi possível compilar libhyprbars.so (o Hyprland usará o plugin de sistema como fallback)."
    fi
fi

if [[ "$BUILD_ONLY" -eq 1 ]]; then
    echo "✅ Compilação concluída com sucesso em ${BIN_DIR} e ${LIB_DIR}!"
    exit 0
fi

# 3. Garantir ~/.local/bin no PATH do usuário
ensure_local_bin_in_path() {
    local line='export PATH="$HOME/.local/bin:$PATH"'
    local rc
    for rc in "${HOME}/.profile" "${HOME}/.bashrc"; do
        if [[ -f "$rc" ]]; then
            if ! grep -q '\.local/bin' "$rc" 2>/dev/null; then
                printf '\n# Quickshell native C backends\n%s\n' "$line" >> "$rc"
            fi
        elif [[ "$rc" == "${HOME}/.profile" ]]; then
            printf '# Quickshell native C backends\n%s\n' "$line" > "$rc"
        fi
    done
    export PATH="${BIN_DIR}:${PATH}"
}

ensure_local_bin_in_path

# 4. Provisionar serviço systemd de usuário qs-tray.service (portável com %h)
provision_services() {
    mkdir -p "${HOME}/.config/systemd/user" "${HOME}/.local/share/dbus-1/services"

    local tray_svc="${HOME}/.config/systemd/user/qs-tray.service"
    local expected_tray="ExecStart=%h/.local/bin/qs-tray daemon"
    if [[ ! -f "$tray_svc" ]] || ! grep -qF "$expected_tray" "$tray_svc" 2>/dev/null; then
        cat > "$tray_svc" <<'EOF'
[Unit]
Description=Quickshell System Tray & Spotify Guardian Daemon (C Backend)
After=dbus.socket

[Service]
Type=simple
ExecStart=%h/.local/bin/qs-tray daemon
Restart=always
RestartSec=1s

[Install]
WantedBy=default.target
EOF
    fi

    local dbus_svc="${HOME}/.local/share/dbus-1/services/org.kde.dolphin.FileManager1.service"
    local expected_exec="Exec=${BIN_DIR}/dolphin --daemon"
    if [[ ! -f "$dbus_svc" ]] || ! grep -qF "$expected_exec" "$dbus_svc" 2>/dev/null; then
        cat > "$dbus_svc" <<EOF
[D-BUS Service]
Name=org.freedesktop.FileManager1
${expected_exec}
SystemdService=plasma-dolphin.service
EOF
    fi

    if command -v systemctl >/dev/null 2>&1 && systemctl --user status >/dev/null 2>&1; then
        systemctl --user daemon-reload >/dev/null 2>&1 || true
        systemctl --user enable --now qs-tray.service >/dev/null 2>&1 || true
    fi
}

provision_services

# 5. Integração opcional com o provisionamento de usuário do Quickshell (se presente)
if [[ -x "${HOME}/.config/quickshell/install.sh" ]]; then
    "${HOME}/.config/quickshell/install.sh" --ensure-user-config >/dev/null 2>&1 || true
fi

echo ""
audit_environment || true
echo ""
echo "✅ Backends nativos em C instalados com sucesso em ${BIN_DIR} para $(whoami) (${ARCH})!"
