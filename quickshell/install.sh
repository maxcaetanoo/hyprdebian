#!/usr/bin/env bash
# ==============================================================================
# install.sh — Instalador Universal x86_64 do Ecossistema Quickshell + Hyprland
#
# Compatível com qualquer computador Linux x86_64 (Debian/Ubuntu, Arch, Fedora)
# e qualquer usuário (zero caminhos fixos). Provisiona automaticamente:
#   - Dependências de compilação e runtime (apt-get / pacman / dnf / zypper)
#   - Todos os backends nativos em C (~/.local/bin/qs-*), libmacfinder.so e
#     plugin libhyprbars.so (Liquid Glass, Z-order estilo Windows, resize pela
#     borda externa da moldura e alternância Tiling/Flutuante)
#   - Fonte JetBrainsMono Nerd Font (se ausente)
#   - Serviço systemd do usuário (qs-tray.service com %h)
#   - Pywal + Kvantum (KvMacFinderPywal) + Dolphin (Sonoma Finder + Kitty +
#     StatusBar FullWidth + Seleção branca nos modos Claro e Escuro)
#   - Suporte biométrico condicional (fprintd + pam_qs_fprint.so + PAM paralelo
#     no terminal, lockscreen e SDDM) instalado apenas se houver leitor digital
#   - Cache centralizado em ~/.cache/quickshell/ com idioma padrão en-US
# ==============================================================================

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
QS_DIR="${HOME}/.config/quickshell"
ASSETS_DIR="${QS_DIR}/assets"
[[ -d "${ASSETS_DIR}" ]] || ASSETS_DIR="${SCRIPT_DIR}/assets"
BIN_DIR="${HOME}/.local/bin"
SRC_DIR="${BIN_DIR}/src"
LIB_DIR="${HOME}/.local/lib"
QS_CACHE_DIR="${HOME}/.cache/quickshell"
WAL_CACHE_DIR="${HOME}/.cache/wal"

usage() {
    cat <<'EOF'
Uso: ./install.sh [OPÇÕES]

Opções:
  --no-sudo               Pula a instalação de pacotes do sistema via sudo
  --ensure-user-config    Executa apenas o provisionamento rápido e idempotente
                          de configurações de usuário (sem sudo, usado pelo shell)
  --configure-apt-only    Substitui/padroniza /etc/apt no Debian e sai
  --packages-only         Configura APT (salvo --skip-apt) e instala pacotes do sistema, depois sai
  --skip-apt              Não reconfigura /etc/apt durante a instalação
  --skip-packages         Pula instalação de pacotes do sistema
  --skip-extra-apps       Instala apenas pacotes essenciais (pula Chrome/Spotify/Steam/etc.)
  --skip-pywal            Pula instalação/configuração do Pywal16, ColorThief e Pywalfox
  --skip-icons            Pula instalação de Nerd Font, pacotes de ícones e cursores
  --skip-compile          Pula recompilação dos backends C/C++ (use quando já compilados)
  --skip-sddm             Pula instalação/ativação do tema SDDM
  --skip-fingerprint      Pula configuração biométrica PAM/fprintd
  --force                 Ignora aviso de arquitetura diferente de x86_64
  -h, --help              Exibe esta ajuda
EOF
}

USE_SUDO=1
ENSURE_ONLY=0
APT_ONLY=0
PACKAGES_ONLY=0
SKIP_APT=0
SKIP_PACKAGES=0
SKIP_EXTRA_APPS=0
SKIP_PYWAL=0
SKIP_ICONS=0
SKIP_COMPILE=0
SKIP_SDDM=0
SKIP_FINGERPRINT=0
FORCE_ARCH=0
INSTALL_WARNINGS=()

record_warning() {
    local msg="$1"
    INSTALL_WARNINGS+=("$msg")
    echo "⚠️  ${msg}"
}

retry_net() {
    local attempts="$1"
    shift
    local i=1
    while [[ "$i" -le "$attempts" ]]; do
        if "$@"; then
            return 0
        fi
        if [[ "$i" -lt "$attempts" ]]; then
            echo "↻ Tentativa ${i}/${attempts} falhou — tentando novamente em 2s..."
            sleep 2
        fi
        i=$((i + 1))
    done
    return 1
}

for arg in "$@"; do
    case "$arg" in
        --no-sudo) USE_SUDO=0 ;;
        --ensure-user-config) ENSURE_ONLY=1 ;;
        --configure-apt-only) APT_ONLY=1 ;;
        --packages-only) PACKAGES_ONLY=1 ;;
        --skip-apt) SKIP_APT=1 ;;
        --skip-packages) SKIP_PACKAGES=1 ;;
        --skip-extra-apps) SKIP_EXTRA_APPS=1 ;;
        --skip-pywal) SKIP_PYWAL=1 ;;
        --skip-icons) SKIP_ICONS=1 ;;
        --skip-compile) SKIP_COMPILE=1 ;;
        --skip-sddm) SKIP_SDDM=1 ;;
        --skip-fingerprint) SKIP_FINGERPRINT=1 ;;
        --force) FORCE_ARCH=1 ;;
        -h|--help) usage; exit 0 ;;
        *)
            echo "Opção desconhecida: $arg" >&2
            usage >&2
            exit 1
            ;;
    esac
done

has_kvantum_plugin() {
    local p
    for p in \
        "/usr/lib/x86_64-linux-gnu/qt6/plugins/styles/libkvantum.so" \
        "/usr/lib/qt6/plugins/styles/libkvantum.so" \
        "/usr/lib64/qt6/plugins/styles/libkvantum.so" \
        "${LIB_DIR}/qt6/plugins/styles/libkvantum.so"; do
        [[ -f "$p" ]] && return 0
    done
    return 1
}

has_kde_platform_theme() {
    local p
    for p in \
        "/usr/lib/x86_64-linux-gnu/qt6/plugins/platformthemes/KDEPlasmaPlatformTheme6.so" \
        "/usr/lib/qt6/plugins/platformthemes/KDEPlasmaPlatformTheme6.so" \
        "/usr/lib64/qt6/plugins/platformthemes/KDEPlasmaPlatformTheme6.so" \
        "${LIB_DIR}/qt6/plugins/platformthemes/KDEPlasmaPlatformTheme6.so"; do
        [[ -f "$p" ]] && return 0
    done
    return 1
}

ensure_kvantum_plugin_rootless() {
    local need_kvantum=0
    local need_kde_pt=0
    has_kvantum_plugin || need_kvantum=1
    has_kde_platform_theme || need_kde_pt=1

    if [[ "$need_kvantum" -eq 0 && "$need_kde_pt" -eq 0 ]]; then
        return 0
    fi

    if ! command -v apt >/dev/null 2>&1 || ! command -v dpkg-deb >/dev/null 2>&1; then
        return 0
    fi

    local dl_pkgs=()
    [[ "$need_kvantum" -eq 1 ]] && dl_pkgs+=(qt6-style-kvantum libkf6style6)
    [[ "$need_kde_pt" -eq 1 ]] && dl_pkgs+=(plasma-integration)

    local tmp_deb_dir="${QS_CACHE_DIR}/tmp_kvantum_deb"
    mkdir -p "$tmp_deb_dir" "$LIB_DIR"
    (
        cd "$tmp_deb_dir"
        apt download "${dl_pkgs[@]}" >/dev/null 2>&1 || true
        for deb in ./*.deb; do
            [[ -f "$deb" ]] || continue
            dpkg-deb -x "$deb" "$tmp_deb_dir/extracted" 2>/dev/null || true
        done
        if [[ -d "$tmp_deb_dir/extracted/usr/lib/x86_64-linux-gnu" ]]; then
            if [[ "$need_kvantum" -eq 1 ]]; then
                mkdir -p "${LIB_DIR}/qt6/plugins/styles"
                cp -af "$tmp_deb_dir/extracted/usr/lib/x86_64-linux-gnu/qt6/plugins/styles/"*.so "${LIB_DIR}/qt6/plugins/styles/" 2>/dev/null || true
                cp -af "$tmp_deb_dir/extracted/usr/lib/x86_64-linux-gnu/libKF6Style.so"* "${LIB_DIR}/" 2>/dev/null || true
            fi
            if [[ "$need_kde_pt" -eq 1 ]]; then
                mkdir -p "${LIB_DIR}/qt6/plugins/platformthemes"
                cp -af "$tmp_deb_dir/extracted/usr/lib/x86_64-linux-gnu/qt6/plugins/platformthemes/"*KDEPlasmaPlatformTheme6*.so "${LIB_DIR}/qt6/plugins/platformthemes/" 2>/dev/null || true
            fi
        fi
    )
    rm -rf "$tmp_deb_dir"
}

ensure_user_config() {
    mkdir -p \
        "$BIN_DIR" \
        "$LIB_DIR" \
        "$QS_CACHE_DIR" \
        "$WAL_CACHE_DIR" \
        "${HOME}/.config/wal/templates" \
        "${HOME}/.config/Kvantum" \
        "${HOME}/.config/systemd/user" \
        "${HOME}/.local/share/Kvantum/WhiteSur" \
        "${HOME}/.local/share/Kvantum/WhiteSurDark" \
        "${HOME}/.local/share/kxmlgui5/dolphin" \
        "${HOME}/.local/share/dbus-1/services" \
        "${HOME}/.local/share/color-schemes"

    # 1. Idioma padrão obrigatório em cache (en-US conforme Regra 3) e modo Liquid Glass ativo por padrão
    if [[ ! -f "${QS_CACHE_DIR}/locale" ]]; then
        printf 'en-US' > "${QS_CACHE_DIR}/locale"
    fi
    if [[ ! -f "${QS_CACHE_DIR}/bar_translucent" ]]; then
        printf '1' > "${QS_CACHE_DIR}/bar_translucent"
    fi

    # 1b. Brilho e som alinhados por padrão em múltiplos fechados de base 5 (0..100, passo 5)
    if [[ ! -f "${QS_CACHE_DIR}/brightness" ]]; then
        local init_bright=50
        local bl_dir=""
        for d in /sys/class/backlight/*; do
            if [[ -r "${d}/actual_brightness" && -r "${d}/max_brightness" ]]; then
                bl_dir="$d"
                break
            fi
        done
        if [[ -n "$bl_dir" ]]; then
            local act max raw_pct aligned_pct
            act=$(tr -d ' \r\n' < "${bl_dir}/actual_brightness" 2>/dev/null || echo "")
            max=$(tr -d ' \r\n' < "${bl_dir}/max_brightness" 2>/dev/null || echo "")
            if [[ "$act" =~ ^[0-9]+$ && "$max" =~ ^[0-9]+$ && "$max" -gt 0 ]]; then
                raw_pct=$(( (act * 100 + max / 2) / max ))
                aligned_pct=$(( ((raw_pct + 2) / 5) * 5 ))
                (( aligned_pct < 0 )) && aligned_pct=0
                (( aligned_pct > 100 )) && aligned_pct=100
                init_bright="$aligned_pct"
            fi
        fi
        printf '%d\n' "$init_bright" > "${QS_CACHE_DIR}/brightness"
        if [[ -x "${BIN_DIR}/qs-control" ]]; then
            "${BIN_DIR}/qs-control" set-brightness "$init_bright" >/dev/null 2>&1 || true
        fi
    else
        local cur_b
        cur_b=$(tr -d ' \r\n' < "${QS_CACHE_DIR}/brightness" 2>/dev/null || echo "")
        if [[ "$cur_b" =~ ^[0-9]+$ ]] && (( cur_b % 5 != 0 )); then
            local snapped_b=$(( (cur_b / 5) * 5 ))
            (( snapped_b < 0 )) && snapped_b=0
            (( snapped_b > 100 )) && snapped_b=100
            printf '%d\n' "$snapped_b" > "${QS_CACHE_DIR}/brightness"
            if [[ -x "${BIN_DIR}/qs-control" ]]; then
                "${BIN_DIR}/qs-control" set-brightness "$snapped_b" >/dev/null 2>&1 || true
            fi
        fi
    fi

    if [[ ! -f "${QS_CACHE_DIR}/volume" ]]; then
        printf '50\n' > "${QS_CACHE_DIR}/volume"
    fi
    if [[ -x "${BIN_DIR}/qs-control" ]] && command -v pactl >/dev/null 2>&1 && pactl info >/dev/null 2>&1; then
        local cur_v
        cur_v=$(pactl get-sink-volume @DEFAULT_SINK@ 2>/dev/null | sed -n 's/.*\/\s*\([0-9]\+\)%.*/\1/p' | head -n 1 || true)
        if [[ "$cur_v" =~ ^[0-9]+$ ]] && (( cur_v % 5 != 0 )); then
            local snapped_v=$(( (cur_v / 5) * 5 ))
            (( snapped_v < 0 )) && snapped_v=0
            (( snapped_v > 100 )) && snapped_v=100
            "${BIN_DIR}/qs-control" set-volume "$snapped_v" >/dev/null 2>&1 || true
        fi
    fi

    # 2. Templates do Pywal (kdeglobals, colorschemes, colors-hyprland.lua)
    if [[ -f "${ASSETS_DIR}/wal/kdeglobals" ]]; then
        cp -f "${ASSETS_DIR}/wal/kdeglobals" "${HOME}/.config/wal/templates/kdeglobals"
    fi
    if [[ -f "${ASSETS_DIR}/wal/colors-hyprland.lua" ]] && [[ ! -f "${HOME}/.config/wal/templates/colors-hyprland.lua" ]]; then
        cp -f "${ASSETS_DIR}/wal/colors-hyprland.lua" "${HOME}/.config/wal/templates/colors-hyprland.lua"
    fi
    if [[ -d "${ASSETS_DIR}/wal/colorschemes" ]]; then
        mkdir -p "${HOME}/.config/wal/colorschemes/light" "${HOME}/.config/wal/colorschemes/dark"
        cp -an "${ASSETS_DIR}/wal/colorschemes/." "${HOME}/.config/wal/colorschemes/" 2>/dev/null || true
    fi

    # 2b. Tema GTK3/GTK4, symlink ~/.icons, cursor padrão Bibata-Modern-Ice e configs Kitty/Fuzzel
    if [[ -f "${ASSETS_DIR}/gtk/settings.ini" ]]; then
        mkdir -p "${HOME}/.config/gtk-3.0" "${HOME}/.config/gtk-4.0"
        [[ -f "${HOME}/.config/gtk-3.0/settings.ini" ]] || cp -f "${ASSETS_DIR}/gtk/settings.ini" "${HOME}/.config/gtk-3.0/settings.ini"
        [[ -f "${HOME}/.config/gtk-4.0/settings.ini" ]] || cp -f "${ASSETS_DIR}/gtk/settings.ini" "${HOME}/.config/gtk-4.0/settings.ini"
    fi
    if [[ -f "${ASSETS_DIR}/kitty/kitty.conf" ]]; then
        mkdir -p "${HOME}/.config/kitty"
        if [[ ! -s "${HOME}/.config/kitty/kitty.conf" ]]; then
            cp -f "${ASSETS_DIR}/kitty/kitty.conf" "${HOME}/.config/kitty/kitty.conf"
            pkill -USR1 -x kitty >/dev/null 2>&1 || true
        fi
    fi
    if [[ -f "${ASSETS_DIR}/fuzzel/fuzzel.ini" ]]; then
        mkdir -p "${HOME}/.config/fuzzel"
        if [[ ! -s "${HOME}/.config/fuzzel/fuzzel.ini" ]]; then
            cp -f "${ASSETS_DIR}/fuzzel/fuzzel.ini" "${HOME}/.config/fuzzel/fuzzel.ini"
        fi
    fi
    mkdir -p "${HOME}/.local/share/icons/default"
    if [[ ! -L "${HOME}/.icons" ]]; then
        if [[ -d "${HOME}/.icons" ]]; then
            cp -an "${HOME}/.icons/." "${HOME}/.local/share/icons/" 2>/dev/null || true
            rm -rf "${HOME}/.icons"
        fi
        ln -sfn "${HOME}/.local/share/icons" "${HOME}/.icons"
    fi
    if [[ ! -f "${HOME}/.local/share/icons/default/index.theme" ]]; then
        cat > "${HOME}/.local/share/icons/default/index.theme" <<'EOF'
[Icon Theme]
Name=Default
Comment=Default Cursor Theme
Inherits=Bibata-Modern-Ice
EOF
    fi

    # 3. Templates base WhiteSur / WhiteSurDark do Kvantum
    if [[ -d "${ASSETS_DIR}/kvantum/WhiteSur" ]]; then
        for f in WhiteSur.kvconfig WhiteSur.svg; do
            if [[ -f "${ASSETS_DIR}/kvantum/WhiteSur/${f}" ]] && [[ ! -f "${HOME}/.local/share/Kvantum/WhiteSur/${f}" ]]; then
                cp -f "${ASSETS_DIR}/kvantum/WhiteSur/${f}" "${HOME}/.local/share/Kvantum/WhiteSur/${f}"
            fi
        done
    fi
    if [[ -d "${ASSETS_DIR}/kvantum/WhiteSurDark" ]]; then
        for f in WhiteSurDark.kvconfig WhiteSurDark.svg; do
            if [[ -f "${ASSETS_DIR}/kvantum/WhiteSurDark/${f}" ]] && [[ ! -f "${HOME}/.local/share/Kvantum/WhiteSurDark/${f}" ]]; then
                cp -f "${ASSETS_DIR}/kvantum/WhiteSurDark/${f}" "${HOME}/.local/share/Kvantum/WhiteSurDark/${f}"
            fi
        done
    fi

    # 4. Configuração do Dolphin (Sonoma Finder + Barra de Status FullWidth + Sem Konsole)
    if [[ ! -f "${HOME}/.config/dolphinrc" ]] && [[ -f "${ASSETS_DIR}/dolphin/dolphinrc" ]]; then
        cp -f "${ASSETS_DIR}/dolphin/dolphinrc" "${HOME}/.config/dolphinrc"
    fi
    if [[ -f "${HOME}/.config/dolphinrc" ]]; then
        sed -i \
            -e '/^State=/d' \
            -e '/^ColorScheme=/d' \
            -e 's/^ShowStatusBar=.*/ShowStatusBar=FullWidth/' \
            "${HOME}/.config/dolphinrc" 2>/dev/null || true
        if ! grep -q '^ShowStatusBar=' "${HOME}/.config/dolphinrc" 2>/dev/null; then
            sed -i '/^\[General\]/a ShowStatusBar=FullWidth' "${HOME}/.config/dolphinrc" 2>/dev/null || true
        fi
        if ! grep -q '^HomeUrl=' "${HOME}/.config/dolphinrc" 2>/dev/null; then
            sed -i "/^\[General\]/a HomeUrl=file://${HOME}" "${HOME}/.config/dolphinrc" 2>/dev/null || true
        fi
    fi
    if [[ -f "${HOME}/.local/state/dolphinstaterc" ]]; then
        sed -i '/^State=/d' "${HOME}/.local/state/dolphinstaterc" 2>/dev/null || true
    fi

    # 5. Layout da barra de ferramentas estilo Finder (dolphinui.rc)
    if [[ ! -f "${HOME}/.local/share/kxmlgui5/dolphin/dolphinui.rc" ]] && [[ -f "${ASSETS_DIR}/dolphin/dolphinui.rc" ]]; then
        cp -f "${ASSETS_DIR}/dolphin/dolphinui.rc" "${HOME}/.local/share/kxmlgui5/dolphin/dolphinui.rc"
    fi

    # 6. Override do serviço D-Bus do FileManager1 apontando para o wrapper em ~/.local/bin/dolphin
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

    # 7. Serviço systemd do usuário para o daemon da bandeja (portável com %h)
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

    # 8. Compilação automática sob demanda da libmacfinder.so, qs-fontconfig e do plugin libhyprbars.so
    # (GNU Make valida timestamps em <5ms e recompila automaticamente se o fonte for mais novo)
    if [[ ! -f "${LIB_DIR}/libmacfinder.so" ]] && [[ -f "${SRC_DIR}/qs-macfinder.c" ]]; then
        if command -v cc >/dev/null 2>&1; then
            cc -O2 -march=native -s -Wall -Wextra -I"${SRC_DIR}" -fPIC -shared "${SRC_DIR}/qs-macfinder.c" -ldl \
                -o "${LIB_DIR}/libmacfinder.so.tmp" && mv -f "${LIB_DIR}/libmacfinder.so.tmp" "${LIB_DIR}/libmacfinder.so"
        fi
    fi
    if [[ ! -x "${BIN_DIR}/qs-fontconfig" ]] && [[ -f "${SRC_DIR}/qs-fontconfig.c" ]]; then
        if command -v cc >/dev/null 2>&1; then
            cc -O2 -march=native -s -Wall -Wextra -I"${SRC_DIR}" "${SRC_DIR}/qs-fontconfig.c" \
                -o "${BIN_DIR}/qs-fontconfig.tmp" && mv -f "${BIN_DIR}/qs-fontconfig.tmp" "${BIN_DIR}/qs-fontconfig"
        fi
    fi
    if [[ -x "${BIN_DIR}/qs-fontconfig" ]]; then
        "${BIN_DIR}/qs-fontconfig" sync --quiet >/dev/null 2>&1 || true
    fi
    if [[ -f "${SRC_DIR}/hyprbars/Makefile" ]]; then
        if command -v g++ >/dev/null 2>&1 && command -v pkg-config >/dev/null 2>&1 && \
           pkg-config --exists hyprland cairo 2>/dev/null; then
            make -C "${SRC_DIR}/hyprbars" LIB_DIR="$LIB_DIR" >/dev/null 2>&1 || true
        fi
    fi

    # 9. Garantir plugin Qt6 Kvantum disponível (pacote de sistema ou fallback local)
    ensure_kvantum_plugin_rootless

    # 10. Gerar tema KvMacFinderPywal e sincronizar kdeglobals caso ainda não existam
    if [[ -x "${BIN_DIR}/wal-theme" ]]; then
        if [[ ! -f "${WAL_CACHE_DIR}/colors.json" ]]; then
            local init_mode="dark"
            [[ -f "${QS_CACHE_DIR}/mode" ]] && init_mode=$(tr -d ' \r\n' < "${QS_CACHE_DIR}/mode")
            "${BIN_DIR}/wal-theme" "$init_mode" >/dev/null 2>&1 || true
        elif [[ ! -f "${HOME}/.config/Kvantum/KvMacFinderPywal/KvMacFinderPywal.kvconfig" ]] || \
             [[ ! -f "${HOME}/.config/kdeglobals" ]]; then
            "${BIN_DIR}/wal-theme" --refresh-kvantum >/dev/null 2>&1 || true
        fi
    fi

    # 11. Garantir manifesto Native Messaging do Pywalfox (legado + XDG)
    ensure_pywalfox_manifest 0
}

ensure_pywalfox_manifest() {
    local force_register="${1:-0}"
    export PATH="${BIN_DIR}:${PATH}"
    local pf_bin=""
    if [[ -x "${BIN_DIR}/pywalfox" ]]; then
        pf_bin="${BIN_DIR}/pywalfox"
    elif command -v pywalfox >/dev/null 2>&1; then
        pf_bin="$(command -v pywalfox)"
    else
        return 0
    fi

    local legacy_manifest="${HOME}/.mozilla/native-messaging-hosts/pywalfox.json"
    local xdg_manifest="${HOME}/.config/mozilla/native-messaging-hosts/pywalfox.json"
    local has_xdg_mozilla=0
    [[ -d "${HOME}/.config/mozilla" ]] && has_xdg_mozilla=1

    local pf_profile_args=()
    if [[ -f "${HOME}/.config/mozilla/firefox/profiles.ini" ]]; then
        pf_profile_args=(--profile-path "${HOME}/.config/mozilla/firefox")
    elif [[ -f "${HOME}/.mozilla/firefox/profiles.ini" ]]; then
        pf_profile_args=(--profile-path "${HOME}/.mozilla/firefox")
    fi

    local needs_legacy=0
    if [[ "$force_register" -eq 1 ]] || [[ ! -f "$legacy_manifest" ]] || ! grep -qF "\"${pf_bin}\"" "$legacy_manifest" 2>/dev/null; then
        needs_legacy=1
    fi

    local needs_xdg=0
    if [[ "$has_xdg_mozilla" -eq 1 ]]; then
        if [[ "$force_register" -eq 1 ]] || [[ ! -f "$xdg_manifest" ]] || ! grep -qF "\"${pf_bin}\"" "$xdg_manifest" 2>/dev/null; then
            needs_xdg=1
        fi
    fi

    # Firefox ESR/147+ pode usar perfis em ~/.config/mozilla/firefox mas ainda buscar
    # native-messaging-hosts em ~/.mozilla/native-messaging-hosts (Mozilla Bug 2005167).
    if [[ "$needs_legacy" -eq 1 ]]; then
        mkdir -p "${HOME}/.mozilla/native-messaging-hosts"
        "$pf_bin" install --executable "$pf_bin" --manifest-path "${HOME}/.mozilla/native-messaging-hosts" "${pf_profile_args[@]}" >/dev/null 2>&1 || true
    fi

    if [[ "$needs_xdg" -eq 1 ]]; then
        mkdir -p "${HOME}/.config/mozilla/native-messaging-hosts"
        "$pf_bin" install --executable "$pf_bin" --manifest-path "${HOME}/.config/mozilla/native-messaging-hosts" "${pf_profile_args[@]}" >/dev/null 2>&1 || true
    fi
}

if [[ "$ENSURE_ONLY" -eq 1 ]]; then
    ensure_user_config
    exit 0
fi

# Verificação de arquitetura x86_64
ARCH="$(uname -m)"
if [[ "$ARCH" != "x86_64" && "$FORCE_ARCH" -ne 1 ]]; then
    echo "⚠️  Arquitetura detectada: ${ARCH}. Este instalador foi otimizado para x86_64." >&2
    echo "   Use --force se desejar continuar mesmo assim." >&2
    exit 1
fi

echo "🚀 Iniciando instalação do ecossistema Quickshell + Hyprland (${ARCH})..."

# 0. Sincronizar repositório caso install.sh seja executado de um diretório clonado
if [[ "$SCRIPT_DIR" != "$QS_DIR" ]]; then
    echo "📂 Instalando arquivos QML em ${QS_DIR}..."
    mkdir -p "$QS_DIR"
    if command -v rsync >/dev/null 2>&1; then
        rsync -a --exclude='.git' "${SCRIPT_DIR}/" "${QS_DIR}/"
    else
        cp -af "${SCRIPT_DIR}/." "${QS_DIR}/"
        rm -rf "${QS_DIR}/.git"
    fi
    ASSETS_DIR="${QS_DIR}/assets"
fi

# 1. Substituição e correção garantida de /etc/apt no Debian antes de instalar pacotes
configure_debian_apt() {
    if ! command -v apt-get >/dev/null 2>&1 || [[ ! -f /etc/debian_version ]]; then
        return 0
    fi
    if [[ "$USE_SUDO" -ne 1 ]] || ! command -v sudo >/dev/null 2>&1; then
        return 0
    fi

    local apt_src_dir="${ASSETS_DIR}/apt"
    [[ -d "$apt_src_dir" ]] || return 0

    # Verifica se /etc/apt já está idêntico (sources.list vazio e mesmas fontes sem extras errados)
    local already_synced=1
    if [[ -s /etc/apt/sources.list ]]; then
        already_synced=0
    fi
    if ! dpkg --print-foreign-architectures 2>/dev/null | grep -qw "i386"; then
        already_synced=0
    fi
    local f
    for f in debian.sources google-chrome.sources spotify.sources twingate.list; do
        if [[ -f "${apt_src_dir}/${f}" ]] && ! cmp -s "${apt_src_dir}/${f}" "/etc/apt/sources.list.d/${f}"; then
            already_synced=0
            break
        fi
    done
    local extra
    for extra in /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; do
        [[ -e "$extra" ]] || continue
        case "$(basename "$extra")" in
            debian.sources|google-chrome.sources|spotify.sources|twingate.list) ;;
            docker.sources|discord.sources|extrepo_*.sources|helium.sources|nodesource.sources|winehq-*.sources|vscode.sources) ;;
            *) already_synced=0; break ;;
        esac
    done
    if [[ "$already_synced" -eq 1 ]]; then
        echo "✅ Configurações de /etc/apt já estão padronizadas."
        return 0
    fi

    echo "🛠️  Substituindo e padronizando configurações erradas/duplicadas em /etc/apt (preservando fontes vendor válidas)..."
    sudo dpkg --add-architecture i386 || true

    # Faz backup e limpa /etc/apt/sources.list antigo (remove cdrom:, suites desatualizadas ou faltando non-free-firmware)
    if [[ -s /etc/apt/sources.list ]]; then
        if [[ ! -f /etc/apt/sources.list.pre-hyprdebian.bak ]]; then
            sudo cp -af /etc/apt/sources.list /etc/apt/sources.list.pre-hyprdebian.bak
        fi
        printf '' | sudo tee /etc/apt/sources.list >/dev/null
    fi

    # Move arquivos Debian quebrados, CD-ROMs ou listas legadas conflitantes para backup seguro
    local backup_d="/etc/apt/sources.list.d.pre-hyprdebian.bak"
    if [[ -d /etc/apt/sources.list.d ]]; then
        local existing bname
        for existing in /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; do
            [[ -e "$existing" ]] || continue
            bname="$(basename "$existing")"
            case "$bname" in
                docker.sources|discord.sources|extrepo_*.sources|helium.sources|nodesource.sources|winehq-*.sources|vscode.sources)
                    continue
                    ;;
            esac
            sudo mkdir -p "$backup_d"
            sudo mv -f "$existing" "$backup_d/" 2>/dev/null || true
        done
    else
        sudo mkdir -p /etc/apt/sources.list.d
    fi

    # Instala primeiramente fontes oficiais Debian (main contrib non-free non-free-firmware)
    if [[ -f "${apt_src_dir}/debian.sources" ]]; then
        sudo install -m 0644 "${apt_src_dir}/debian.sources" /etc/apt/sources.list.d/debian.sources
    fi

    sudo apt-get update -qq || true
    sudo apt-get install -y ca-certificates curl gnupg debian-archive-keyring >/dev/null 2>&1 || true

    # Instala keyrings e fontes de terceiros (Google Chrome, Spotify, Twingate)
    sudo mkdir -p /usr/share/keyrings /etc/apt/trusted.gpg.d
    if [[ -f "${apt_src_dir}/keyrings/google-chrome.gpg" ]]; then
        sudo install -m 0644 "${apt_src_dir}/keyrings/google-chrome.gpg" /usr/share/keyrings/google-chrome.gpg
    elif command -v curl >/dev/null 2>&1 && command -v gpg >/dev/null 2>&1; then
        curl -fsSL https://dl.google.com/linux/linux_signing_key.pub | sudo gpg --dearmor --yes -o /usr/share/keyrings/google-chrome.gpg || true
    fi
    if [[ -f "${apt_src_dir}/keyrings/twingate-client-keyring.gpg" ]]; then
        sudo install -m 0644 "${apt_src_dir}/keyrings/twingate-client-keyring.gpg" /usr/share/keyrings/twingate-client-keyring.gpg
    fi
    if [[ -f "${apt_src_dir}/keyrings/spotify.gpg" ]]; then
        sudo install -m 0644 "${apt_src_dir}/keyrings/spotify.gpg" /etc/apt/trusted.gpg.d/spotify.gpg
    fi

    [[ -f "${apt_src_dir}/google-chrome.sources" ]] && \
        sudo install -m 0644 "${apt_src_dir}/google-chrome.sources" /etc/apt/sources.list.d/google-chrome.sources
    [[ -f "${apt_src_dir}/spotify.sources" ]] && \
        sudo install -m 0644 "${apt_src_dir}/spotify.sources" /etc/apt/sources.list.d/spotify.sources
    [[ -f "${apt_src_dir}/twingate.list" ]] && \
        sudo install -m 0644 "${apt_src_dir}/twingate.list" /etc/apt/sources.list.d/twingate.list

    sudo apt-get update -qq
}

if [[ "$APT_ONLY" -eq 1 ]]; then
    configure_debian_apt
    exit 0
fi

# Detectores de hardware opcionais isolados (permitem instalar cada recurso apenas onde existe)
has_usb_vendor() {
    local target_vid="$1"
    if grep -qi "^${target_vid}$" /sys/bus/usb/devices/*/idVendor 2>/dev/null; then
        return 0
    fi
    if command -v lsusb >/dev/null 2>&1 && lsusb 2>/dev/null | grep -qiE "${target_vid}:"; then
        return 0
    fi
    return 1
}

detect_rgb_controller() {
    local usb_dev
    for usb_dev in /sys/bus/usb/devices/*; do
        [[ -f "${usb_dev}/idVendor" && -f "${usb_dev}/idProduct" ]] || continue
        local vid pid prod=""
        vid="$(tr '[:upper:]' '[:lower:]' < "${usb_dev}/idVendor" 2>/dev/null | tr -d ' \r\n')"
        pid="$(tr '[:upper:]' '[:lower:]' < "${usb_dev}/idProduct" 2>/dev/null | tr -d ' \r\n')"
        [[ -f "${usb_dev}/product" ]] && prod="$(tr '[:upper:]' '[:lower:]' < "${usb_dev}/product" 2>/dev/null || true)"
        case "${vid}:${pid}" in
            1462:7b*|1462:7c*|1462:156*|1462:1720|1462:3fa4|\
            0b05:18*|0b05:19*|\
            048d:57*|048d:82*|\
            26ce:01a2|\
            1b1c:0c*|\
            2516:0051|2516:004*|2516:007*)
                return 0
                ;;
        esac
        if [[ "$prod" =~ (mystic[[:space:]]*light|aura[[:space:]]*led|polychrome|rgb[[:space:]]*fusion|led[[:space:]]*controller|rgb[[:space:]]*controller) ]]; then
            return 0
        fi
    done

    if command -v lsusb >/dev/null 2>&1 && lsusb 2>/dev/null | grep -qiE '1462:(7b|7c|156|1720|3fa4)|0b05:1[89]|048d:(57|82)|26ce:01a2|1b1c:0c|mystic light|aura led|polychrome|rgb fusion|led controller'; then
        return 0
    fi

    if command -v openrgb >/dev/null 2>&1; then
        if timeout 5 openrgb --noautoconnect --list-devices 2>/dev/null | grep -qiE '^[0-9]+:'; then
            return 0
        fi
    fi

    return 1
}

detect_deepcool_cooler() {
    if has_usb_vendor "3633"; then
        return 0
    fi
    if grep -qiE 'AG-DIGITAL|AK-DIGITAL|LP[0-9]|LD[0-9]|CH[0-9].*DIGITAL|MYSTIQUE|DEEPCOOL' /sys/bus/usb/devices/*/product 2>/dev/null; then
        return 0
    fi
    if command -v lsusb >/dev/null 2>&1 && lsusb 2>/dev/null | grep -qiE '3633:|deepcool|dc .*-?digital'; then
        return 0
    fi
    return 1
}

detect_broadcom_wifi() {
    if grep -qi '0x14e4' /sys/bus/pci/devices/*/vendor 2>/dev/null && lspci -nn 2>/dev/null | grep -qiE '14e4:43'; then
        return 0
    fi
    if lsmod 2>/dev/null | grep -qw "wl"; then
        return 0
    fi
    return 1
}

# 1b. Instalação multi-distro de dependências, temas, ícones, SDDM e aplicativos
install_system_packages() {
    if [[ "$USE_SUDO" -ne 1 ]] || ! command -v sudo >/dev/null 2>&1; then
        echo "⏭️  Pulando instalação de pacotes do sistema (--no-sudo ou sudo indisponível)."
        return 0
    fi

    local has_intel_gpu=0
    local has_nvidia_gpu=0
    local has_amd_gpu=0
    if grep -qi '0x8086' /sys/class/drm/card*/device/vendor 2>/dev/null; then
        has_intel_gpu=1
    fi
    if grep -qi '0x10de' /sys/class/drm/card*/device/vendor 2>/dev/null; then
        has_nvidia_gpu=1
    fi
    if grep -qi '0x1002' /sys/class/drm/card*/device/vendor 2>/dev/null; then
        has_amd_gpu=1
    fi

    if command -v apt-get >/dev/null 2>&1; then
        [[ "$SKIP_APT" -eq 1 ]] || configure_debian_apt
        echo "📦 Distro Debian/Ubuntu detectada — verificando pacotes via apt-get..."
        local pkgs=(
            build-essential pkg-config cmake linux-headers-amd64 wayland-protocols libwayland-dev libwayland-bin
            libsystemd-dev libpng-dev libjpeg-dev zlib1g-dev libpam0g-dev libcairo2-dev hyprland-dev
            libpixman-1-dev libdrm-dev libinput-dev libudev-dev libxkbcommon-dev
            hyprland hyprland-guiutils hyprland-plugin-hyprbars hyprland-protocols hyprwayland-scanner uwsm quickshell
            xdg-desktop-portal-hyprland xdg-desktop-portal-gtk
            sddm qt6-virtualkeyboard-plugin qt6-svg-plugins qt6-image-formats-plugins qt6-gtk-platformtheme qt6-wayland
            qt6-style-kvantum qml6-module-qtquick qml6-module-qtquick-controls qml6-module-qtquick-dialogs
            qml6-module-qtquick-effects qml6-module-qtquick-layouts qml6-module-qtquick-shapes
            qml6-module-qtquick-templates qml6-module-qtquick-virtualkeyboard qml6-module-qtquick-window
            qml6-module-qt5compat-graphicaleffects qml6-module-qt-labs-folderlistmodel qml6-module-qt-labs-platform
            qml6-module-qtqml-models polkit-kde-agent-1 gnome-keyring
            papirus-icon-theme breeze-icon-theme adwaita-icon-theme gnome-themes-extra-data bibata-cursor-theme gtk-update-icon-cache
            fonts-quicksand fonts-noto-mono fonts-noto-color-emoji fonts-dejavu fontconfig
            python3 python3-pip python3-venv pipx python3-gi python3-yaml python3-cryptography git rsync curl wget jq unzip unar 7zip zip
            kitty dolphin dolphin-plugins kio-fuse kde-cli-tools
            wl-clipboard grim slurp fzf fuzzel psmisc
            libnotify-bin libglib2.0-bin xdg-utils
            playerctl brightnessctl ddcutil network-manager-applet wpasupplicant rfkill iw
            blueman bluez pipewire pipewire-audio pipewire-pulse wireplumber pulseaudio-utils pipewire-bin
            sound-theme-freedesktop ffmpeg wf-recorder udiskie udisks2 ntfs-3g exfatprogs mesa-vulkan-drivers
        )
        if [[ "$SKIP_EXTRA_APPS" -ne 1 ]]; then
            pkgs+=(
                gwenview ark filelight gnome-calculator vlc transmission-qt neovim btop bat tree speedtest-go fastfetch firefox-esr openssh-server
                google-chrome-stable spotify-client spotify-client-gnome-support twingate steam-installer steam-devices
            )
        fi
        if grep -qi "GenuineIntel" /proc/cpuinfo 2>/dev/null; then
            pkgs+=(intel-microcode)
        elif grep -qi "AuthenticAMD" /proc/cpuinfo 2>/dev/null; then
            pkgs+=(amd64-microcode)
        fi
        if [[ "$has_intel_gpu" -eq 1 ]]; then
            pkgs+=(intel-media-va-driver vainfo firmware-intel-graphics intel-gpu-tools)
        fi
        if [[ "$has_amd_gpu" -eq 1 ]]; then
            pkgs+=(firmware-amd-graphics mesa-va-drivers radeontop vainfo)
        fi
        if [[ "$has_nvidia_gpu" -eq 1 ]]; then
            if [[ ! -f /etc/apt/sources.list.d/extrepo_nvidia-cuda.sources ]]; then
                echo "🟩 GPU NVIDIA detectada — configurando repositório nvidia-cuda via extrepo..."
                sudo DEBIAN_FRONTEND=noninteractive apt-get install -y extrepo >/dev/null 2>&1 || true
                if [[ -f /etc/extrepo/config.yaml ]]; then
                    sudo sed -i 's/^# - non-free$/- non-free/' /etc/extrepo/config.yaml || true
                fi
                if ! sudo extrepo enable nvidia-cuda >/dev/null 2>&1 && [[ -f /etc/extrepo/config.yaml ]]; then
                    sudo sed -i -E 's/^version: .*/version: trixie/' /etc/extrepo/config.yaml || true
                    sudo extrepo enable nvidia-cuda >/dev/null 2>&1 || true
                fi
                sudo apt-get update -qq || true
            fi
            if lspci -nn 2>/dev/null | grep -qiE 'RTX 50|Blackwell|GB20[0-9]|RTX 40|AD10[0-9]'; then
                pkgs+=(nvidia-kernel-open-dkms)
            fi
            pkgs+=(nvidia-driver nvidia-smi nvidia-settings libnvidia-ml1 firmware-nvidia-graphics nvidia-vulkan-icd nvidia-egl-icd libnvidia-egl-wayland1 libnvidia-egl-wayland21 libnvidia-egl-gbm1)
        fi
        if detect_broadcom_wifi; then
            pkgs+=(broadcom-sta-dkms)
        fi
        if detect_rgb_controller; then
            pkgs+=(openrgb i2c-tools)
        fi
        if grep -qi '0x10ec' /sys/bus/pci/devices/*/vendor 2>/dev/null; then
            pkgs+=(firmware-realtek)
        fi
        if dpkg --print-foreign-architectures 2>/dev/null | grep -qw "i386"; then
            pkgs+=(libgl1-mesa-dri:i386 libglx-mesa0:i386 mesa-vulkan-drivers:i386)
            if [[ "$has_nvidia_gpu" -eq 1 ]]; then
                pkgs+=(nvidia-vulkan-icd:i386 nvidia-driver-libs:i386)
            fi
        fi
        local ort_pkg
        ort_pkg=$(apt-cache search -n '^libonnxruntime1(\.[0-9]+)?$' 2>/dev/null | awk '{print $1}' | sort -V | tail -n 1 || true)
        if [[ -n "$ort_pkg" ]]; then
            pkgs+=("$ort_pkg")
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
            sudo dpkg --configure -a >/dev/null 2>&1 || true
            sudo apt-get update -qq || record_warning "apt-get update teve avisos em algum repositório (prosseguindo com cache disponível)"
            if ! sudo DEBIAN_FRONTEND=noninteractive apt-get install -y "${missing[@]}"; then
                record_warning "Instalação em lote falhou — aplicando contorno: reparo dpkg e instalação individual pacote por pacote"
                sudo dpkg --configure -a || true
                sudo DEBIAN_FRONTEND=noninteractive apt-get -f install -y || true
                local single_pkg
                for single_pkg in "${missing[@]}"; do
                    if ! sudo DEBIAN_FRONTEND=noninteractive apt-get install -y "$single_pkg"; then
                        record_warning "Falha ao instalar pacote opcional/sistema '${single_pkg}' (contornado sem interromper)"
                    fi
                done
            fi
        fi
        # plasma-integration fornece KDEPlasmaPlatformTheme6.so (QT_QPA_PLATFORMTHEME=kde / kdeglobals);
        # --no-install-recommends evita instalar xdg-desktop-portal-kde em conflito com Hyprland.
        if ! has_kde_platform_theme && apt-cache policy plasma-integration 2>/dev/null | grep -Eq 'Candidate:[[:space:]]+[^ (]'; then
            echo "📥 Instalando plasma-integration (--no-install-recommends) para suporte ao kdeglobals no Dolphin..."
            if ! sudo DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends plasma-integration; then
                record_warning "Falha ao instalar plasma-integration via apt (fallback rootless extrairá KDEPlasmaPlatformTheme6.so)"
            fi
        fi
        if [[ "$has_nvidia_gpu" -eq 1 && -f /etc/default/grub ]]; then
            local grub_changed=0
            local kparam
            for kparam in "nvidia_drm.modeset=1" "nvidia_drm.fbdev=1" "nvidia.NVreg_PreserveVideoMemoryAllocations=1"; do
                if ! grep -qw "$kparam" /etc/default/grub; then
                    sudo sed -i -E "s|^GRUB_CMDLINE_LINUX_DEFAULT=\"([^\"]*)\"|GRUB_CMDLINE_LINUX_DEFAULT=\"\1 ${kparam}\"|" /etc/default/grub
                    grub_changed=1
                fi
            done
            if [[ "$grub_changed" -eq 1 ]] && command -v update-grub >/dev/null 2>&1; then
                sudo sed -i -E 's|^GRUB_CMDLINE_LINUX_DEFAULT=" +|GRUB_CMDLINE_LINUX_DEFAULT="|' /etc/default/grub
                sudo update-grub || true
            fi
        fi
    elif command -v pacman >/dev/null 2>&1; then
        echo "📦 Distro Arch Linux detectada — verificando pacotes via pacman..."
        local pkgs=(
            base-devel pkgconf wayland-protocols wayland systemd-libs
            libpng zlib pam cairo hyprland pixman libdrm libinput libxkbcommon
            python python-pip curl jq unzip fontconfig
            kitty dolphin kvantum plasma-integration kde-cli-tools
            wl-clipboard grim slurp fzf fuzzel
            playerctl brightnessctl ddcutil network-manager-applet
            blueman libpulse ffmpeg wf-recorder ttf-jetbrains-mono-nerd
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
            echo "📥 Instalando pacotes ausentes: ${missing[*]}"
            sudo pacman -Sy --needed --noconfirm "${missing[@]}"
        fi
    elif command -v dnf >/dev/null 2>&1; then
        echo "📦 Distro Fedora detectada — verificando pacotes via dnf..."
        local pkgs=(
            gcc gcc-c++ make pkgconf-pkg-config wayland-protocols-devel wayland-devel
            systemd-devel libpng-devel zlib-devel pam-devel cairo-devel hyprland-devel
            pixman-devel libdrm-devel libinput-devel libxkbcommon-devel
            python3 python3-pip curl jq unzip fontconfig
            kitty dolphin kvantum plasma-integration kde-cli-tools
            wl-clipboard grim slurp fzf fuzzel
            playerctl brightnessctl ddcutil network-manager-applet
            blueman pulseaudio-utils ffmpeg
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
            echo "📥 Instalando pacotes ausentes: ${missing[*]}"
            sudo dnf install -y --skip-unavailable "${missing[@]}"
        fi
    elif command -v zypper >/dev/null 2>&1; then
        echo "📦 Distro openSUSE detectada — verificando pacotes via zypper..."
        local pkgs=(
            gcc gcc-c++ make pkg-config wayland-protocols-devel wayland-devel
            systemd-devel libpng16-devel zlib-devel pam-devel cairo-devel hyprland-devel
            pixman-devel libdrm-devel libinput-devel libxkbcommon-devel
            python3 python3-pip curl jq unzip fontconfig
            kitty dolphin kvantum-manager kvantum-qt6 plasma6-integration-plugin kde-cli-tools6
            wl-clipboard grim slurp fzf fuzzel psmisc
            libnotify-tools glib2-tools xdg-utils
            playerctl brightnessctl ddcutil NetworkManager wpa_supplicant util-linux
            blueman bluez pulseaudio-utils pipewire-tools sound-theme-freedesktop ffmpeg wf-recorder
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
            echo "📥 Instalando pacotes ausentes: ${missing[*]}"
            sudo zypper --non-interactive install --no-recommends "${missing[@]}" || true
        fi
    else
        echo "⚠️  Gerenciador de pacotes não reconhecido (suportados: apt-get, pacman, dnf, zypper)."
        echo "   Consulte o README.md para instalar as dependências manualmente."
    fi
}

if [[ "$SKIP_PACKAGES" -ne 1 ]]; then
    install_system_packages
else
    echo "⏭️  Pulando instalação de pacotes do sistema (--skip-packages)."
fi

if [[ "$PACKAGES_ONLY" -eq 1 ]]; then
    if [[ "${#INSTALL_WARNINGS[@]}" -gt 0 ]]; then
        echo "⚠️  Avisos da fase de pacotes (${#INSTALL_WARNINGS[@]}): ${INSTALL_WARNINGS[*]}"
    fi
    exit 0
fi

# 2. Garantir Pywal16 + ColorThief + Pywalfox com contorno PEP 668 (pipx -> venv -> pip3)
install_pywal_and_pywalfox() {
    if [[ "$SKIP_PYWAL" -eq 1 ]]; then
        echo "⏭️  Pulando instalação de Pywal e Pywalfox (--skip-pywal)."
        return 0
    fi

    echo "🎨 Configurando Pywal16 (backend colorthief) e Pywalfox..."
    export PATH="${BIN_DIR}:${PATH}"

    if ! command -v pipx >/dev/null 2>&1 && [[ "$USE_SUDO" -eq 1 ]] && command -v sudo >/dev/null 2>&1; then
        if command -v apt-get >/dev/null 2>&1; then
            sudo DEBIAN_FRONTEND=noninteractive apt-get install -y pipx python3-venv >/dev/null 2>&1 || true
        elif command -v pacman >/dev/null 2>&1; then
            sudo pacman -Sy --needed --noconfirm python-pipx >/dev/null 2>&1 || true
        elif command -v dnf >/dev/null 2>&1; then
            sudo dnf install -y pipx >/dev/null 2>&1 || true
        fi
    fi

    local pipx_ok=0
    if command -v pipx >/dev/null 2>&1; then
        pipx_ok=1
    fi

    # 2a. Pywal16 + colorthief (verifica no interpretador real do 'wal', seja pipx, venv ou sistema)
    local has_wal=0
    local wal_bin=""
    wal_bin="$(command -v wal 2>/dev/null || true)"
    if [[ -n "$wal_bin" ]]; then
        local wal_py=""
        wal_py="$(head -n1 "$wal_bin" 2>/dev/null | sed -E 's/^#![[:space:]]*//; s/[[:space:]].*$//' || true)"
        if [[ -n "$wal_py" && -x "$wal_py" ]] && "$wal_py" -c "import pywal, colorthief" >/dev/null 2>&1; then
            has_wal=1
        fi
    fi

    if [[ "$has_wal" -ne 1 ]]; then
        if [[ "$pipx_ok" -eq 1 ]] && PIPX_HOME="${HOME}/.local/share/pipx" PIPX_BIN_DIR="${BIN_DIR}" pipx install --force pywal16 >/dev/null 2>&1; then
            PIPX_HOME="${HOME}/.local/share/pipx" PIPX_BIN_DIR="${BIN_DIR}" pipx inject pywal16 colorthief >/dev/null 2>&1 || true
            echo "   ✓ pywal16 + colorthief instalados isoladamente via pipx"
        elif command -v python3 >/dev/null 2>&1; then
            local wal_venv="${HOME}/.local/share/quickshell/venv-wal"
            if python3 -m venv "$wal_venv" >/dev/null 2>&1 && "${wal_venv}/bin/pip" install --quiet --upgrade pywal16 colorthief >/dev/null 2>&1; then
                mkdir -p "$BIN_DIR"
                ln -sf "${wal_venv}/bin/wal" "${BIN_DIR}/wal"
                echo "   ✓ pywal16 + colorthief instalados em venv dedicada (${wal_venv})"
            elif command -v pip3 >/dev/null 2>&1; then
                pip3 install --user --break-system-packages pywal16 colorthief >/dev/null 2>&1 || \
                    pip3 install --user pywal16 colorthief >/dev/null 2>&1 || \
                    record_warning "Não foi possível instalar pywal16/colorthief via pipx, venv ou pip3"
            fi
        fi
    fi

    # 2b. Pywalfox + Native Messaging Host (Firefox/LibreWolf)
    if ! command -v pywalfox >/dev/null 2>&1; then
        if [[ "$pipx_ok" -eq 1 ]] && PIPX_HOME="${HOME}/.local/share/pipx" PIPX_BIN_DIR="${BIN_DIR}" pipx install --force pywalfox >/dev/null 2>&1; then
            echo "   ✓ pywalfox instalado via pipx"
        else
            local pf_venv="${HOME}/.local/share/quickshell/venv-pywalfox"
            if command -v python3 >/dev/null 2>&1 && python3 -m venv "$pf_venv" >/dev/null 2>&1 && "${pf_venv}/bin/pip" install --quiet --upgrade pywalfox >/dev/null 2>&1; then
                mkdir -p "$BIN_DIR"
                ln -sf "${pf_venv}/bin/pywalfox" "${BIN_DIR}/pywalfox"
                echo "   ✓ pywalfox instalado em venv dedicada (${pf_venv})"
            elif command -v pip3 >/dev/null 2>&1; then
                pip3 install --user --break-system-packages pywalfox >/dev/null 2>&1 || \
                    pip3 install --user pywalfox >/dev/null 2>&1 || \
                    record_warning "Não foi possível instalar pywalfox automaticamente"
            fi
        fi
    fi

    if command -v pywalfox >/dev/null 2>&1; then
        ensure_pywalfox_manifest 1
        if [[ -f "${HOME}/.mozilla/native-messaging-hosts/pywalfox.json" ]]; then
            echo "   ✓ pywalfox host nativo registrado em ~/.mozilla/native-messaging-hosts/pywalfox.json"
            if [[ -f "${HOME}/.config/mozilla/native-messaging-hosts/pywalfox.json" ]]; then
                echo "   ✓ pywalfox host nativo XDG registrado em ~/.config/mozilla/native-messaging-hosts/pywalfox.json"
            fi
        else
            record_warning "pywalfox instalado, mas manifesto Firefox não foi encontrado (rode 'pywalfox install' após abrir o Firefox)"
        fi
    fi

    # 2c. Garante colors.json inicial caso o sistema seja recém-instalado
    if command -v wal >/dev/null 2>&1 && [[ ! -s "${WAL_CACHE_DIR}/colors.json" ]]; then
        if [[ -f "${HOME}/.cache/quickshell/current_wallpaper" ]] && [[ -x "${BIN_DIR}/wal-theme" ]]; then
            local wp_saved=""
            wp_saved="$(tr -d '\r\n' < "${HOME}/.cache/quickshell/current_wallpaper" 2>/dev/null || true)"
            [[ -f "$wp_saved" ]] && "${BIN_DIR}/wal-theme" "$wp_saved" >/dev/null 2>&1 || true
        fi
        if [[ ! -s "${WAL_CACHE_DIR}/colors.json" ]] && [[ -f "${ASSETS_DIR}/wal/colorschemes/dark/tokyonight-night.json" ]]; then
            wal --theme "${ASSETS_DIR}/wal/colorschemes/dark/tokyonight-night.json" -n -q >/dev/null 2>&1 || true
        fi
    fi
    if command -v pywalfox >/dev/null 2>&1 && [[ -s "${WAL_CACHE_DIR}/colors.json" ]]; then
        local pf_mode="dark"
        [[ -f "${QS_CACHE_DIR}/mode" ]] && pf_mode="$(tr -d ' \r\n' < "${QS_CACHE_DIR}/mode" 2>/dev/null || echo dark)"
        [[ "$pf_mode" == "light" || "$pf_mode" == "dark" ]] && pywalfox "$pf_mode" >/dev/null 2>&1 || true
        pywalfox update >/dev/null 2>&1 || true
    fi
}

install_pywal_and_pywalfox

# 3. Garantir JetBrainsMono Nerd Font (usada em todo o shell.qml e subtelas)
install_nerd_font() {
    if [[ "$SKIP_ICONS" -eq 1 ]]; then
        return 0
    fi
    if command -v fc-list >/dev/null 2>&1 && fc-list : family | grep -qi "JetBrainsMono Nerd Font"; then
        return 0
    fi
    if ! command -v curl >/dev/null 2>&1 || ! command -v unzip >/dev/null 2>&1; then
        record_warning "Fonte JetBrainsMono Nerd Font ausente (instale curl + unzip)"
        return 0
    fi
    echo "🔤 Baixando e instalando JetBrainsMono Nerd Font..."
    local font_dir="${HOME}/.local/share/fonts/JetBrainsMonoNerdFont"
    local tmp_zip="${QS_CACHE_DIR}/JetBrainsMonoNerdFont.zip"
    mkdir -p "$font_dir" "$QS_CACHE_DIR"
    if retry_net 3 curl -fsSL --connect-timeout 10 --max-time 90 "https://github.com/ryanoasis/nerd-fonts/releases/latest/download/JetBrainsMono.zip" -o "$tmp_zip"; then
        unzip -oq "$tmp_zip" -d "$font_dir"
        rm -f "$tmp_zip"
        command -v fc-cache >/dev/null 2>&1 && fc-cache -f "$font_dir" >/dev/null 2>&1 || true
    else
        record_warning "Falha ao baixar JetBrainsMono Nerd Font após 3 tentativas"
    fi
}

install_nerd_font

# 3b. Garantir todos os pacotes de ícones e cursores idênticos ao sistema (Papirus, WhiteSur, Slot, Bibata, macOS)
install_icon_and_cursor_themes() {
    if [[ "$SKIP_ICONS" -eq 1 ]]; then
        echo "⏭️  Pulando instalação de ícones e cursores (--skip-icons)."
        return 0
    fi
    local icons_dir="${HOME}/.local/share/icons"
    local tmp_dir="${QS_CACHE_DIR}/tmp_themes_install"
    mkdir -p "$icons_dir" "$tmp_dir"
    ln -sfn "$icons_dir" "${HOME}/.icons" 2>/dev/null || true

    # Papirus (via pacote papirus-icon-theme do sistema)
    local p_theme
    for p_theme in Papirus Papirus-Dark Papirus-Light; do
        if [[ ! -d "${icons_dir}/${p_theme}" ]] && [[ -d "/usr/share/icons/${p_theme}" ]]; then
            echo "🎨 Copiando tema de ícones ${p_theme} para ${icons_dir}..."
            cp -af "/usr/share/icons/${p_theme}" "${icons_dir}/${p_theme}"
        fi
    done

    # Bibata Cursors (cópia do sistema ou download oficial do GitHub com retry)
    local b_cursor
    for b_cursor in Bibata-Modern-Ice Bibata-Modern-Classic Bibata-Original-Ice Bibata-Original-Classic; do
        if [[ -d "${icons_dir}/${b_cursor}" ]]; then
            continue
        elif [[ -d "/usr/share/icons/${b_cursor}" ]]; then
            echo "🖱️  Copiando cursor ${b_cursor} para ${icons_dir}..."
            cp -af "/usr/share/icons/${b_cursor}" "${icons_dir}/${b_cursor}"
        elif command -v curl >/dev/null 2>&1 && command -v tar >/dev/null 2>&1; then
            echo "🖱️  Baixando cursor ${b_cursor}..."
            local arc="${tmp_dir}/${b_cursor}.tar.xz"
            if retry_net 3 curl -fsSL --connect-timeout 10 --max-time 60 "https://github.com/ful1e5/Bibata_Cursor/releases/latest/download/${b_cursor}.tar.xz" -o "$arc"; then
                tar -xf "$arc" -C "$icons_dir" || true
            else
                record_warning "Falha ao baixar cursor ${b_cursor} (mantendo tema padrão do sistema)"
            fi
        fi
    done

    # macOS Cursors (apple_cursor com retry)
    local m_cursor
    for m_cursor in macOS macOS-White; do
        if [[ ! -d "${icons_dir}/${m_cursor}" ]] && command -v curl >/dev/null 2>&1 && command -v tar >/dev/null 2>&1; then
            echo "🖱️  Baixando cursor ${m_cursor}..."
            local m_arc="${tmp_dir}/${m_cursor}.tar.xz"
            if retry_net 3 curl -fsSL --connect-timeout 10 --max-time 60 "https://github.com/ful1e5/apple_cursor/releases/latest/download/${m_cursor}.tar.xz" -o "$m_arc"; then
                tar -xf "$m_arc" -C "$icons_dir" || true
            else
                record_warning "Falha ao baixar cursor ${m_cursor}"
            fi
        fi
    done

    # WhiteSur Icon Theme (WhiteSur / WhiteSur-dark / WhiteSur-light)
    if [[ ! -d "${icons_dir}/WhiteSur-dark" || ! -d "${icons_dir}/WhiteSur-light" ]] && command -v git >/dev/null 2>&1; then
        echo "🎨 Instalando pacotes de ícones WhiteSur em ${icons_dir}..."
        local ws_repo="${tmp_dir}/WhiteSur-icon-theme"
        rm -rf "$ws_repo"
        if retry_net 2 git clone --depth=1 https://github.com/vinceliuice/WhiteSur-icon-theme.git "$ws_repo" >/dev/null 2>&1; then
            bash "${ws_repo}/install.sh" -d "$icons_dir" >/dev/null 2>&1 || true
        else
            record_warning "Falha ao baixar WhiteSur-icon-theme do GitHub"
        fi
    fi

    # Slot Icon Themes (Slot-Dark-Icons / Slot-Light-Icons / Slot-Nord-Dark-Icons)
    if [[ ! -d "${icons_dir}/Slot-Dark-Icons" || ! -d "${icons_dir}/Slot-Light-Icons" ]] && command -v git >/dev/null 2>&1; then
        echo "🎨 Instalando pacotes de ícones Slot em ${icons_dir}..."
        local slot_repo="${tmp_dir}/Slot-Plasma-Themes"
        rm -rf "$slot_repo"
        if retry_net 2 git clone --depth=1 --filter=blob:none --sparse https://github.com/L4ki/Slot-Plasma-Themes.git "$slot_repo" >/dev/null 2>&1; then
            git -C "$slot_repo" sparse-checkout set "Slot Icons Themes/Slot-Dark-Icons" "Slot Icons Themes/Slot-Light-Icons" "Slot Icons Themes/Slot-Nord-Dark-Icons" >/dev/null 2>&1 || true
            local s_name
            for s_name in Slot-Dark-Icons Slot-Light-Icons Slot-Nord-Dark-Icons; do
                if [[ -d "${slot_repo}/Slot Icons Themes/${s_name}" ]] && [[ ! -d "${icons_dir}/${s_name}" ]]; then
                    cp -af "${slot_repo}/Slot Icons Themes/${s_name}" "${icons_dir}/${s_name}"
                fi
            done
        else
            record_warning "Falha ao baixar Slot-Plasma-Themes do GitHub"
        fi
    fi

    rm -rf "$tmp_dir"
}

install_icon_and_cursor_themes

# 4. Garantir ~/.local/bin no PATH do usuário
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

# 5. Compilação otimizada de todos os binários C e bibliotecas em ~/.local/bin/src
if [[ "$SKIP_COMPILE" -eq 1 ]]; then
    echo "⏭️  Compilação C/C++ ignorada nesta etapa (--skip-compile)."
elif [[ -x "${BIN_DIR}/install.sh" ]]; then
    echo "🔨 Compilando backends nativos em C via ~/.local/bin/install.sh --build-only..."
    "${BIN_DIR}/install.sh" --build-only || "${BIN_DIR}/install.sh" --build-only --portable || record_warning "Falha parcial ao compilar backends C"
elif [[ -f "${SRC_DIR}/Makefile" ]]; then
    echo "🔨 Compilando backends nativos em C (-O2 -march=native -s -Wall -Wextra) e libmacfinder.so..."
    make -B -C "$SRC_DIR" BIN_DIR="$BIN_DIR" LIB_DIR="$LIB_DIR" install
    if [[ -f "${SRC_DIR}/hyprbars/Makefile" ]] && command -v g++ >/dev/null 2>&1 && \
       command -v pkg-config >/dev/null 2>&1 && pkg-config --exists hyprland cairo 2>/dev/null; then
        echo "🪟 Compilando plugin libhyprbars.so (Liquid Glass + Z-order estilo Windows + resize externo)..."
        make -B -C "${SRC_DIR}/hyprbars" LIB_DIR="$LIB_DIR" || true
    fi
else
    echo "⚠️  Diretório de fontes C não encontrado em ${SRC_DIR}."
    echo "   Certifique-se de clonar/copiar os binários e fontes para ~/.local/bin/src antes de compilar."
fi

# Hot-reload imediato do plugin libhyprbars.so caso o instalador rode dentro de uma sessão Hyprland ativa
HYPRBARS_SO="${LIB_DIR}/hyprland/plugins/libhyprbars.so"
if [[ -f "$HYPRBARS_SO" ]] && [[ -n "${HYPRLAND_INSTANCE_SIGNATURE:-}" ]] && command -v hyprctl >/dev/null 2>&1; then
    echo "🔄 Recarregando plugin libhyprbars.so na sessão Hyprland ativa..."
    hyprctl plugin unload "$HYPRBARS_SO" >/dev/null 2>&1 || true
    hyprctl plugin load "$HYPRBARS_SO" >/dev/null 2>&1 || true
    hyprctl reload >/dev/null 2>&1 || true
fi

chmod +x "${BIN_DIR}/dolphin" "${BIN_DIR}/wal-theme" "${QS_DIR}/install.sh" 2>/dev/null || true

# 6. Provisionamento completo das configurações de usuário, Kvantum, Pywal, Dolphin e qs-tray.service
echo "🎨 Configurando temas Pywal, Kvantum, Dolphin (Sonoma Finder + Kitty) e serviços..."
ensure_user_config

if [[ -x "${BIN_DIR}/qs-fontconfig" ]]; then
    echo "🔤 Provisionando regras de suavização e hinting do Fontconfig (qs-fontconfig)..."
    "${BIN_DIR}/qs-fontconfig" sync || true
fi

if [[ -x "${BIN_DIR}/wal-theme" ]]; then
    "${BIN_DIR}/wal-theme" --refresh-kvantum || true
fi

# 6b. Instalação e ativação obrigatória do novo tema SDDM (quickshell-dynamic + /etc/sddm.conf.d/10-theme.conf)
install_sddm_theme() {
    if [[ "$SKIP_SDDM" -eq 1 ]]; then
        echo "⏭️  Pulando instalação do tema SDDM (--skip-sddm)."
        return 0
    fi
    if [[ "$USE_SUDO" -ne 1 ]] || ! command -v sudo >/dev/null 2>&1; then
        echo "⏭️  --no-sudo ativo: pulando instalação de sistema do SDDM."
        return 0
    fi
    if [[ ! -x "${BIN_DIR}/qs-sddm" ]] || [[ ! -d "${QS_DIR}/sddm" ]]; then
        echo "⚠️  qs-sddm ou diretório ${QS_DIR}/sddm ausente — pulando SDDM."
        return 0
    fi

    echo "🖥️  Instalando e configurando o novo SDDM (quickshell-dynamic + Bibata-Modern-Ice)..."
    sudo "${BIN_DIR}/qs-sddm" install || true
    if command -v systemctl >/dev/null 2>&1; then
        sudo systemctl enable sddm.service >/dev/null 2>&1 || true
    fi
}

install_sddm_theme

    # 7. Habilitar serviço systemd de usuário qs-tray.service (se sessão systemd ativa)
if command -v systemctl >/dev/null 2>&1 && systemctl --user status >/dev/null 2>&1; then
    systemctl --user daemon-reload >/dev/null 2>&1 || true
    systemctl --user enable --now qs-tray.service >/dev/null 2>&1 || true
fi

detect_fingerprint_usb_ids() {
    local dev vid pid usb_id
    for dev in /sys/bus/usb/devices/*; do
        [[ -f "${dev}/idVendor" && -f "${dev}/idProduct" ]] || continue
        vid="$(tr '[:upper:]' '[:lower:]' < "${dev}/idVendor" 2>/dev/null | tr -d ' \r\n')"
        pid="$(tr '[:upper:]' '[:lower:]' < "${dev}/idProduct" 2>/dev/null | tr -d ' \r\n')"
        [[ -n "$vid" && -n "$pid" && "$vid" != "1d6b" ]] || continue
        usb_id="${vid}:${pid}"
        case "$usb_id" in
            06cb:009a|06cb:009b|06cb:00bd|06cb:00be|06cb:00da|06cb:00df|06cb:00f9|06cb:00fc|06cb:00ff|\
            138a:*|27c6:5*|27c6:6*|10a5:*|08ff:*|147e:*|04f3:0c*|0bda:58*|2808:*|0483:2015|0483:2016|1c7a:*|1162:*)
                return 0
                ;;
        esac
        local hwdb_file
        for hwdb_file in /lib/udev/hwdb.d/60-autosuspend-libfprint-2.hwdb /usr/lib/udev/hwdb.d/60-autosuspend-libfprint-2.hwdb; do
            if [[ -r "$hwdb_file" ]] && grep -qi "^usb:v${vid}p${pid}" "$hwdb_file"; then
                return 0
            fi
        done
        local rules_file
        for rules_file in /lib/udev/rules.d/70-libfprint-2.rules /usr/lib/udev/rules.d/70-libfprint-2.rules; do
            if [[ -r "$rules_file" ]] && grep -qiE "(${vid}.*${pid}|${pid}.*${vid})" "$rules_file"; then
                return 0
            fi
        done
    done
    return 1
}

detect_fingerprint_sensor() {
    # 1. Dispositivo já exposto no D-Bus biométrico (fprintd ou open-fprintd)
    if command -v gdbus >/dev/null 2>&1; then
        local dbus_dev=""
        dbus_dev="$(gdbus call --system --dest net.reactivated.Fprint \
            --object-path /net/reactivated/Fprint/Manager \
            --method net.reactivated.Fprint.Manager.GetDefaultDevice 2>/dev/null || true)"
        if [[ "$dbus_dev" == *"/net/reactivated/Fprint/Device/"* ]]; then
            return 0
        fi
    fi

    # 2. Barramento USB via sysfs / regras do libfprint
    if detect_fingerprint_usb_ids; then
        return 0
    fi

    # 3. Descrição explícita via lsusb (cobre modelos novos presentes na base usb.ids)
    if command -v lsusb >/dev/null 2>&1; then
        if lsusb 2>/dev/null | grep -qiE "fingerprint|validity.*sensor|biometric"; then
            return 0
        fi
    fi

    # 4. Sensores SPI embutidos via ACPI (notebooks Elan)
    local acpi_mod=""
    for acpi_mod in /sys/bus/acpi/devices/*/modalias; do
        [[ -r "$acpi_mod" ]] || continue
        if grep -qiE "acpi:(ELAN7001|ELAN70A1)" "$acpi_mod" 2>/dev/null; then
            return 0
        fi
    done

    return 1
}

has_synaptics_metallica_sensor() {
    local dev vid pid
    for dev in /sys/bus/usb/devices/*; do
        [[ -f "${dev}/idVendor" && -f "${dev}/idProduct" ]] || continue
        vid="$(tr '[:upper:]' '[:lower:]' < "${dev}/idVendor" 2>/dev/null | tr -d ' \r\n')"
        pid="$(tr '[:upper:]' '[:lower:]' < "${dev}/idProduct" 2>/dev/null | tr -d ' \r\n')"
        if [[ "${vid}:${pid}" == "06cb:009a" ]]; then
            return 0
        fi
    done
    return 1
}

install_fingerprint_support() {
    if [[ "$SKIP_FINGERPRINT" -eq 1 ]]; then
        echo "⏭️  Pulando configuração biométrica (--skip-fingerprint)."
        return 0
    fi
    if ! detect_fingerprint_sensor; then
        echo "⏭️  Nenhum sensor de impressão digital detectado — pulando instalação biométrica e PAM."
        return 0
    fi

    echo "👆 Sensor de impressão digital detectado — provisionando suporte biométrico..."

    if [[ "$USE_SUDO" -ne 1 ]] || ! command -v sudo >/dev/null 2>&1; then
        echo "⏭️  --no-sudo ativo ou sudo indisponível: pulei pacotes do sistema e PAM biométrico."
        if [[ -f "${SRC_DIR}/pam_qs_fprint.c" ]] && [[ -f "${SRC_DIR}/Makefile" ]]; then
            make -B -C "$SRC_DIR" BIN_DIR="$BIN_DIR" LIB_DIR="$LIB_DIR" pam >/dev/null 2>&1 || true
        fi
        return 0
    fi

    if command -v apt-get >/dev/null 2>&1; then
        local fp_pkgs=(fprintd libpam-fprintd usbutils)
        local fp_missing=()
        local pkg
        for pkg in "${fp_pkgs[@]}"; do
            if ! dpkg -s "$pkg" >/dev/null 2>&1 && apt-cache show "$pkg" >/dev/null 2>&1; then
                fp_missing+=("$pkg")
            fi
        done
        if [[ "${#fp_missing[@]}" -gt 0 ]]; then
            echo "📥 Instalando pacotes biométricos: ${fp_missing[*]}"
            sudo apt-get install -y "${fp_missing[@]}"
        fi
    elif command -v pacman >/dev/null 2>&1; then
        local fp_pkgs=(fprintd usbutils)
        local fp_missing=()
        local pkg
        for pkg in "${fp_pkgs[@]}"; do
            if ! pacman -Qi "$pkg" >/dev/null 2>&1 && pacman -Si "$pkg" >/dev/null 2>&1; then
                fp_missing+=("$pkg")
            fi
        done
        if [[ "${#fp_missing[@]}" -gt 0 ]]; then
            sudo pacman -Sy --needed --noconfirm "${fp_missing[@]}"
        fi
    elif command -v dnf >/dev/null 2>&1; then
        local fp_pkgs=(fprintd fprintd-pam usbutils)
        local fp_missing=()
        local pkg
        for pkg in "${fp_pkgs[@]}"; do
            rpm -q "$pkg" >/dev/null 2>&1 || fp_missing+=("$pkg")
        done
        if [[ "${#fp_missing[@]}" -gt 0 ]]; then
            sudo dnf install -y --skip-unavailable "${fp_missing[@]}"
        fi
    elif command -v zypper >/dev/null 2>&1; then
        local fp_pkgs=(fprintd fprintd-pam usbutils)
        local fp_missing=()
        local pkg
        for pkg in "${fp_pkgs[@]}"; do
            rpm -q "$pkg" >/dev/null 2>&1 || fp_missing+=("$pkg")
        done
        if [[ "${#fp_missing[@]}" -gt 0 ]]; then
            sudo zypper --non-interactive install --no-recommends "${fp_missing[@]}" || true
        fi
    fi

    if has_synaptics_metallica_sensor; then
        if ! systemctl list-unit-files 2>/dev/null | grep -q "open-fprintd"; then
            echo "⚠️  Sensor Synaptics 06cb:009a detectado: ele requer os pacotes python3-validity e open-fprintd para responder no D-Bus."
        fi
    fi

    if [[ -f "${SRC_DIR}/pam_qs_fprint.c" ]] && [[ -f "${SRC_DIR}/Makefile" ]]; then
        echo "🔐 Compilando módulo PAM paralelo (pam_qs_fprint.so)..."
        make -B -C "$SRC_DIR" BIN_DIR="$BIN_DIR" LIB_DIR="$LIB_DIR" pam
        if [[ -x "${SRC_DIR}/install-pam-qs-fprint.sh" ]]; then
            echo "🛡️  Instalando módulo PAM paralelo no sistema (sudo)..."
            sudo "${SRC_DIR}/install-pam-qs-fprint.sh"
        fi
    fi

    if [[ -x "${BIN_DIR}/qs-sddm" ]] && [[ -d "/usr/share/sddm/themes/quickshell-dynamic" ]]; then
        "${BIN_DIR}/qs-sddm" sync >/dev/null 2>&1 || true
    fi
}

install_openrgb_udev_support() {
    if ! detect_rgb_controller; then
        echo "⏭️  Nenhum controlador RGB/LED detectado — pulando configuração e udev do OpenRGB."
        return 0
    fi
    if ! command -v openrgb >/dev/null 2>&1; then
        echo "⏭️  Controlador RGB detectado, mas openrgb não está instalado — pulando regras udev."
        return 0
    fi
    if [[ "$USE_SUDO" -ne 1 ]] || ! command -v sudo >/dev/null 2>&1; then
        echo "⏭️  --no-sudo ativo ou sudo indisponível: pulei regras udev do OpenRGB."
        return 0
    fi

    echo "🌈 OpenRGB detectado — garantindo regras udev e acesso SMBus/I2C..."

    local has_udev_rules=0
    local r
    for r in /etc/udev/rules.d/60-openrgb.rules /usr/lib/udev/rules.d/60-openrgb.rules /lib/udev/rules.d/60-openrgb.rules; do
        if [[ -s "$r" ]]; then
            has_udev_rules=1
            break
        fi
    done

    if [[ "$has_udev_rules" -eq 0 ]]; then
        sudo mkdir -p /etc/udev/rules.d
        if openrgb --print-udev-rules 2>/dev/null | sudo tee /etc/udev/rules.d/60-openrgb.rules >/dev/null && [[ -s /etc/udev/rules.d/60-openrgb.rules ]]; then
            sudo chmod 0644 /etc/udev/rules.d/60-openrgb.rules
            echo "   ✓ Regras udev gravadas em /etc/udev/rules.d/60-openrgb.rules"
        elif sudo openrgb --generate-udev-rules /etc/udev/rules.d/60-openrgb.rules >/dev/null 2>&1 && [[ -s /etc/udev/rules.d/60-openrgb.rules ]]; then
            sudo chmod 0644 /etc/udev/rules.d/60-openrgb.rules
            echo "   ✓ Regras udev geradas em /etc/udev/rules.d/60-openrgb.rules"
        else
            record_warning "Não foi possível gerar /etc/udev/rules.d/60-openrgb.rules via openrgb"
        fi
    fi

    if [[ -d /etc/modules-load.d ]]; then
        local mod_file="/etc/modules-load.d/i2c.conf"
        local need_mods=("i2c-dev")
        if grep -qi "AuthenticAMD" /proc/cpuinfo 2>/dev/null; then
            need_mods+=("i2c-piix4")
        elif grep -qi "GenuineIntel" /proc/cpuinfo 2>/dev/null; then
            need_mods+=("i2c-i801")
        fi
        local m
        for m in "${need_mods[@]}"; do
            if ! grep -qxF "$m" "$mod_file" 2>/dev/null; then
                echo "$m" | sudo tee -a "$mod_file" >/dev/null
            fi
            sudo modprobe "$m" >/dev/null 2>&1 || true
        done
    fi

    local target_user
    target_user="$(whoami)"
    if getent group i2c >/dev/null 2>&1 || sudo groupadd -r i2c >/dev/null 2>&1; then
        if ! id -nG "$target_user" 2>/dev/null | tr ' ' '\n' | grep -qx "i2c"; then
            sudo usermod -aG i2c "$target_user" >/dev/null 2>&1 || true
            echo "   ✓ Usuário ${target_user} adicionado ao grupo i2c"
        fi
    fi

    if command -v udevadm >/dev/null 2>&1; then
        sudo udevadm control --reload-rules >/dev/null 2>&1 || true
        sudo udevadm trigger --subsystem-match=hidraw --subsystem-match=i2c-dev --subsystem-match=usb >/dev/null 2>&1 || true
    fi
}

install_deepcool_digital_service() {
    if ! detect_deepcool_cooler; then
        echo "⏭️  Nenhum cooler DeepCool USB detectado — pulando serviço deepcool-digital."
        return 0
    fi

    local dc_bin="${BIN_DIR}/deepcool-digital-linux"
    if [[ ! -e "$dc_bin" && -f "${HOME}/Downloads/deepcool-digital-linux" ]]; then
        mkdir -p "${BIN_DIR}"
        mv -f "${HOME}/Downloads/deepcool-digital-linux" "$dc_bin"
    fi
    if [[ ! -e "$dc_bin" ]]; then
        echo "⚠️  Cooler DeepCool detectado (USB 3633), mas deepcool-digital-linux não encontrado em ${BIN_DIR} nem ~/Downloads."
        return 0
    fi
    chmod +x "$dc_bin" 2>/dev/null || true

    if [[ "$USE_SUDO" -ne 1 ]] || ! command -v sudo >/dev/null 2>&1; then
        echo "⏭️  --no-sudo ativo ou sudo indisponível: pulei serviço systemd do deepcool-digital-linux."
        return 0
    fi

    echo "❄️  deepcool-digital-linux detectado — configurando serviço systemd e sudo..."

    local target_user
    target_user="$(whoami)"
    local unit_tmp
    unit_tmp="$(mktemp)"
    cat > "$unit_tmp" <<EOF
[Unit]
Description=DeepCool Digital Cooler Display Daemon
After=systemd-udev-settle.service local-fs.target
Wants=systemd-udev-settle.service

[Service]
Type=simple
ExecStart=${dc_bin}
Restart=on-failure
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
    sudo install -m 0644 "$unit_tmp" /etc/systemd/system/deepcool-digital.service
    rm -f "$unit_tmp"

    local sudoers_tmp
    sudoers_tmp="$(mktemp)"
    printf '%s ALL=(root) NOPASSWD: %s\n' "$target_user" "$dc_bin" > "$sudoers_tmp"
    if sudo PATH="$PATH:/usr/sbin:/sbin" visudo -cf "$sudoers_tmp" >/dev/null 2>&1; then
        sudo install -m 0440 "$sudoers_tmp" /etc/sudoers.d/deepcool-digital
    else
        record_warning "Validação visudo falhou para /etc/sudoers.d/deepcool-digital"
    fi
    rm -f "$sudoers_tmp"

    if command -v systemctl >/dev/null 2>&1; then
        sudo systemctl daemon-reload >/dev/null 2>&1 || true
        sudo systemctl enable --now deepcool-digital.service >/dev/null 2>&1 || \
            record_warning "Não foi possível iniciar deepcool-digital.service automaticamente"
    fi
}

install_broadcom_nm_fix() {
    if [[ ! -d /etc/NetworkManager/conf.d ]]; then
        return 0
    fi
    if ! detect_broadcom_wifi; then
        return 0
    fi
    if [[ "$USE_SUDO" -ne 1 ]] || ! command -v sudo >/dev/null 2>&1; then
        echo "⏭️  --no-sudo ativo ou sudo indisponível: pulei ajuste Broadcom wl no NetworkManager."
        return 0
    fi

    echo "📶 Placa Wi-Fi Broadcom (wl) + NetworkManager detectados — desativando randomização de MAC..."
    local nm_conf_tmp
    nm_conf_tmp="$(mktemp)"
    cat > "$nm_conf_tmp" <<'EOF'
[device]
wifi.scan-rand-mac-address=no

[connection]
wifi.powersave=2
EOF
    sudo install -m 0644 "$nm_conf_tmp" /etc/NetworkManager/conf.d/broadcom-wl.conf
    rm -f "$nm_conf_tmp"

    if command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet NetworkManager 2>/dev/null; then
        sudo systemctl reload NetworkManager >/dev/null 2>&1 || sudo systemctl restart NetworkManager >/dev/null 2>&1 || true
    fi
}

install_hidraw_battery_udev_rules() {
    if ! has_usb_vendor "3554"; then
        return 0
    fi
    if [[ "$USE_SUDO" -ne 1 ]] || ! command -v sudo >/dev/null 2>&1; then
        echo "⏭️  --no-sudo ativo ou sudo indisponível: pulei regra udev hidraw Compx (0x3554)."
        return 0
    fi

    echo "🔋 Periférico HID Compx (0x3554) detectado — garantindo permissão udev em /dev/hidraw*..."
    local rule_tmp
    rule_tmp="$(mktemp)"
    cat > "$rule_tmp" <<'EOF'
# Permitir leitura de telemetria de bateria em periféricos Compx 3-Mode / 2.4G sem root
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="3554", MODE="0660", GROUP="plugdev", TAG+="uaccess"
EOF
    sudo mkdir -p /etc/udev/rules.d
    sudo install -m 0644 "$rule_tmp" /etc/udev/rules.d/70-qs-battery-hidraw.rules
    rm -f "$rule_tmp"

    if command -v udevadm >/dev/null 2>&1; then
        sudo udevadm control --reload-rules >/dev/null 2>&1 || true
        sudo udevadm trigger --subsystem-match=hidraw >/dev/null 2>&1 || true
    fi
}

install_ddc_i2c_brightness_support() {
    if ! command -v ddcutil >/dev/null 2>&1 && ! ls /sys/class/drm/card*-HDMI-* /sys/class/drm/card*-DP-* >/dev/null 2>&1; then
        return 0
    fi
    if [[ "$USE_SUDO" -ne 1 ]] || ! command -v sudo >/dev/null 2>&1; then
        return 0
    fi

    if [[ -d /etc/modules-load.d ]]; then
        local mod_file="/etc/modules-load.d/i2c.conf"
        if ! grep -qxF "i2c-dev" "$mod_file" 2>/dev/null; then
            echo "i2c-dev" | sudo tee -a "$mod_file" >/dev/null
        fi
        sudo modprobe i2c-dev >/dev/null 2>&1 || true
    fi

    local target_user
    target_user="$(whoami)"
    if getent group i2c >/dev/null 2>&1 || sudo groupadd -r i2c >/dev/null 2>&1; then
        if ! id -nG "$target_user" 2>/dev/null | tr ' ' '\n' | grep -qx "i2c"; then
            sudo usermod -aG i2c "$target_user" >/dev/null 2>&1 || true
            echo "   ✓ Usuário ${target_user} adicionado ao grupo i2c (brilho DDC/CI)"
        fi
    fi

    if command -v udevadm >/dev/null 2>&1; then
        sudo udevadm control --reload-rules >/dev/null 2>&1 || true
        sudo udevadm trigger --subsystem-match=i2c-dev >/dev/null 2>&1 || true
    fi
}

install_fingerprint_support
install_ddc_i2c_brightness_support
install_openrgb_udev_support
install_deepcool_digital_service
install_broadcom_nm_fix
install_hidraw_battery_udev_rules

# 8. Verificação final de binários essenciais (Hyprland e Quickshell)
echo ""
echo "🔎 Verificação rápida do ambiente:"
for cmd in hyprland quickshell kitty dolphin wal qs-calendar qs-fontconfig; do
    if command -v "$cmd" >/dev/null 2>&1; then
        echo "   ✓ ${cmd}: $(command -v "$cmd")"
    else
        echo "   ⚠ ${cmd}: não encontrado no PATH (instale conforme README.md)"
    fi
done
if [[ -f "${LIB_DIR}/hyprland/plugins/libhyprbars.so" ]]; then
    echo "   ✓ libhyprbars.so: ${LIB_DIR}/hyprland/plugins/libhyprbars.so"
else
    echo "   ⚠ libhyprbars.so: não compilado (verifique g++ e hyprland-dev/cairo)"
fi
if detect_fingerprint_sensor; then
    if [[ -f /usr/lib/x86_64-linux-gnu/security/pam_qs_fprint.so ]] || \
       [[ -f /usr/lib64/security/pam_qs_fprint.so ]] || \
       [[ -f /usr/lib/security/pam_qs_fprint.so ]]; then
        echo "   ✓ pam_qs_fprint.so: autenticação paralela senha/digital ativa no PAM"
    else
        echo "   ⚠ pam_qs_fprint.so: sensor detectado, mas módulo PAM não instalado no sistema"
    fi
fi

if [[ "${#INSTALL_WARNINGS[@]}" -gt 0 ]]; then
    echo ""
    echo "⚠️  Resumo de contornos/avisos durante a instalação (${#INSTALL_WARNINGS[@]}):"
    for w in "${INSTALL_WARNINGS[@]}"; do
        echo "   • ${w}"
    done
fi

echo ""
echo "✅ Ecossistema Quickshell configurado com sucesso para $(whoami) em $(uname -m)!"
echo "💡 Para aplicar agora no Hyprland, pressione SUPER + R ou execute: qs-session reload"
