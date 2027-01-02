#!/usr/bin/env bash
# ==============================================================================
# install.sh — Instalador Unificado do Ecossistema Hyprland + Quickshell + Bin
#
# Separa e instala automaticamente cada componente deste repositório nas suas
# posições exatas sob $HOME (independente do nome do usuário):
#   - hypr/        -> ~/.config/hypr/
#   - quickshell/  -> ~/.config/quickshell/
#   - bin/         -> ~/.local/bin/
#
# Suporta modo de migração suave (--replace) com backup completo, rollback
# automático (restore.sh), parada limpa de serviços/processos legados e
# preservação seletiva de binários críticos em ~/.local/bin.
# ==============================================================================

set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

TARGET_HOME="${HOME}"
HYPR_DIR="${TARGET_HOME}/.config/hypr"
QS_DIR="${TARGET_HOME}/.config/quickshell"
BIN_DIR="${TARGET_HOME}/.local/bin"
CACHE_DIR="${TARGET_HOME}/.cache/quickshell"
SYSTEMD_USER_DIR="${TARGET_HOME}/.config/systemd/user"

USE_SUDO=1
DEPLOY_ONLY=0
BUILD_ONLY=0
PORTABLE=0
FORCE_ARCH=0
REPLACE_MODE=0
DRY_RUN=0
NO_RELOAD=0
NON_INTERACTIVE=0
FORCE_INTERACTIVE=0
TARGET_PHASE=""
BACKUP_DIR=""

# Opções modulares do wizard passo a passo (1 = instalar, 0 = pular)
OPT_APT=1
OPT_BASE_PKGS=1
OPT_EXTRA_APPS=1
OPT_COMPILE=1
OPT_PYWAL=1
OPT_ICONS=1
OPT_SDDM=1
OPT_FINGERPRINT=1
WIZARD_WARNINGS=()

# Binários/links críticos preservados em ~/.local/bin durante --replace
PRESERVE_BIN_ITEMS=(
    agy
    claude
    codex
    copilot
    deepcool-digital-linux
    wal
    pywalfox
)

# Serviços systemd de usuário do setup antigo que serão parados, desabilitados e movidos ao backup
LEGACY_USER_UNITS_ARCHIVE=(
    quickshell.service
    qs_notif_catcher.service
    qs_sni_watcher.service
)

# Serviços systemd de usuário conflitantes (do sistema) apenas parados/desabilitados
LEGACY_USER_UNITS_DISABLE=(
    waybar.service
    hyprpaper.service
    hyprsunset.service
    hyprpolkitagent.service
)

usage() {
    cat <<'EOF'
Uso: ./install.sh [OPÇÕES]

Opções:
  --replace           Migração suave: faz backup completo, para serviços/processos
                      antigos conflitantes, substitui ~/.config/hypr e
                      ~/.config/quickshell do zero, limpa ~/.local/bin preservando
                      apenas os binários críticos e recarrega a sessão ativa
  --yes, -y           Executa todas as 3 fases sem perguntas interativas (padrões)
  --interactive       Força o modo passo a passo interativo
  --phase N           Executa somente a fase N (1=Preparo/APT/Pacotes, 2=Compilação,
                      3=Pywal/Pywalfox/Temas/SDDM/Serviços)
  --dry-run           Simula as ações (especialmente com --replace) sem alterar nada
  --backup-dir DIR    Define o diretório de backup usado pelo --replace
                      (padrão: ~/.backup/pre-hyprdebian-YYYYMMDD-HHMMSS)
  --no-reload         Não recarrega o Hyprland/Quickshell ao final
  --deploy-only       Apenas separa e copia hypr/, quickshell/ e bin/ para
                      ~/.config/hypr, ~/.config/quickshell e ~/.local/bin
  --no-sudo           Pula a instalação de pacotes do sistema via sudo
  --build-only        Separa os arquivos e executa apenas a Fase 2 (compilação C/C++)
  --portable          Compila os backends C/C++ com -march=x86-64 genérico
  --force             Ignora aviso de arquitetura diferente de x86_64
  -h, --help          Exibe esta ajuda
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --replace) REPLACE_MODE=1 ;;
        --yes|-y) NON_INTERACTIVE=1 ;;
        --interactive) FORCE_INTERACTIVE=1 ;;
        --phase)
            if [[ $# -lt 2 ]] || ! [[ "$2" =~ ^[123]$ ]]; then
                echo "❌ --phase requer 1, 2 ou 3." >&2
                exit 1
            fi
            TARGET_PHASE="$2"
            shift
            ;;
        --dry-run) DRY_RUN=1 ;;
        --no-reload) NO_RELOAD=1 ;;
        --backup-dir)
            if [[ $# -lt 2 ]]; then
                echo "❌ --backup-dir requer um caminho." >&2
                exit 1
            fi
            BACKUP_DIR="$2"
            shift
            ;;
        --deploy-only) DEPLOY_ONLY=1 ;;
        --no-sudo) USE_SUDO=0 ;;
        --build-only) BUILD_ONLY=1; USE_SUDO=0 ;;
        --portable) PORTABLE=1 ;;
        --force) FORCE_ARCH=1 ;;
        -h|--help) usage; exit 0 ;;
        *)
            echo "Opção desconhecida: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
    shift
done

ARCH="$(uname -m)"
if [[ "$DEPLOY_ONLY" -ne 1 && "$ARCH" != "x86_64" && "$FORCE_ARCH" -ne 1 ]]; then
    echo "⚠️  Arquitetura detectada: ${ARCH}. Use --force para prosseguir mesmo assim." >&2
    exit 1
fi

for subdir in hypr quickshell bin; do
    if [[ ! -d "${REPO_DIR}/${subdir}" ]]; then
        echo "❌ Subdiretório obrigatório ausente no repositório: ${REPO_DIR}/${subdir}" >&2
        exit 1
    fi
done

is_preserved_bin() {
    local name="$1"
    local keep
    for keep in "${PRESERVE_BIN_ITEMS[@]}"; do
        if [[ "$name" == "$keep" ]]; then
            return 0
        fi
    done
    return 1
}

write_restore_script() {
    local bdir="$1"
    cat > "${bdir}/restore.sh" <<EOF
#!/usr/bin/env bash
set -euo pipefail

BACKUP_DIR="\$(cd "\$(dirname "\${BASH_SOURCE[0]}")" && pwd)"
TARGET_HOME="${TARGET_HOME}"
HYPR_DIR="\${TARGET_HOME}/.config/hypr"
QS_DIR="\${TARGET_HOME}/.config/quickshell"
BIN_DIR="\${TARGET_HOME}/.local/bin"
SYSTEMD_USER_DIR="\${TARGET_HOME}/.config/systemd/user"

echo "♻️  Restaurando ambiente anterior a partir de \${BACKUP_DIR}..."

if command -v systemctl >/dev/null 2>&1; then
    systemctl --user stop qs-tray.service >/dev/null 2>&1 || true
    systemctl --user disable qs-tray.service >/dev/null 2>&1 || true
fi
quickshell kill >/dev/null 2>&1 || true
pkill -x quickshell >/dev/null 2>&1 || true

if [[ -d "\${BACKUP_DIR}/hypr" ]]; then
    rm -rf "\${HYPR_DIR}"
    cp -a "\${BACKUP_DIR}/hypr" "\${HYPR_DIR}"
fi

if [[ -d "\${BACKUP_DIR}/quickshell" ]]; then
    rm -rf "\${QS_DIR}"
    cp -a "\${BACKUP_DIR}/quickshell" "\${QS_DIR}"
fi

if [[ -d "\${BACKUP_DIR}/local-bin" ]]; then
    mkdir -p "\${BIN_DIR}"
    shopt -s dotglob nullglob
    for item in "\${BACKUP_DIR}/local-bin"/*; do
        cp -a "\$item" "\${BIN_DIR}/"
    done
    shopt -u dotglob nullglob
fi

if [[ -d "\${BACKUP_DIR}/systemd-user" ]]; then
    mkdir -p "\${SYSTEMD_USER_DIR}"
    shopt -s nullglob
    for unit in "\${BACKUP_DIR}/systemd-user"/*.service; do
        cp -a "\$unit" "\${SYSTEMD_USER_DIR}/"
        systemctl --user enable "\$(basename "\$unit")" >/dev/null 2>&1 || true
    done
    shopt -u nullglob
    systemctl --user daemon-reload >/dev/null 2>&1 || true
    systemctl --user restart qs_sni_watcher.service quickshell.service qs_notif_catcher.service >/dev/null 2>&1 || true
fi

if [[ -n "\${HYPRLAND_INSTANCE_SIGNATURE:-}" ]] && command -v hyprctl >/dev/null 2>&1; then
    hyprctl reload >/dev/null 2>&1 || true
fi

echo "✅ Rollback concluído!"
EOF
    chmod +x "${bdir}/restore.sh"
}

stop_legacy_services_and_processes() {
    echo "🛑 Parando e desabilitando serviços/processos legados conflitantes..."

    if command -v systemctl >/dev/null 2>&1 && systemctl --user status >/dev/null 2>&1; then
        local unit
        for unit in "${LEGACY_USER_UNITS_ARCHIVE[@]}"; do
            if systemctl --user is-enabled "$unit" >/dev/null 2>&1 || systemctl --user is-active "$unit" >/dev/null 2>&1; then
                echo "   • Parando e desabilitando ${unit}"
                systemctl --user disable --now "$unit" >/dev/null 2>&1 || true
            fi
            if [[ -e "${SYSTEMD_USER_DIR}/${unit}" || -L "${SYSTEMD_USER_DIR}/${unit}" ]]; then
                echo "   • Arquivando ${SYSTEMD_USER_DIR}/${unit} -> ${BACKUP_DIR}/systemd-user/"
                mkdir -p "${BACKUP_DIR}/systemd-user"
                mv -f "${SYSTEMD_USER_DIR}/${unit}" "${BACKUP_DIR}/systemd-user/"
            fi
        done

        for unit in "${LEGACY_USER_UNITS_DISABLE[@]}"; do
            if systemctl --user is-enabled "$unit" >/dev/null 2>&1 || systemctl --user is-active "$unit" >/dev/null 2>&1; then
                echo "   • Parando e desabilitando ${unit}"
                systemctl --user disable --now "$unit" >/dev/null 2>&1 || true
            fi
        done

        systemctl --user daemon-reload >/dev/null 2>&1 || true
    fi

    # Encerramento limpo de processos do setup anterior
    quickshell kill >/dev/null 2>&1 || true
    pkill -x quickshell >/dev/null 2>&1 || true
    pkill -x qs_notif_catcher >/dev/null 2>&1 || true
    pkill -x qs_autostart_waiter >/dev/null 2>&1 || true
    pkill -f '/\.local/bin/python/(hyprland_utils|hyprland/fullscreen_monitor|services/sni_watcher|services/spotify_notifier)\.py' >/dev/null 2>&1 || true
    pkill -x hyprpolkitagent >/dev/null 2>&1 || true
    pkill -x hyprsunset >/dev/null 2>&1 || true
    pkill -x hyprpaper >/dev/null 2>&1 || true
    pkill -x waybar >/dev/null 2>&1 || true

    rm -f /tmp/qs_tray_ready /tmp/qs_dock_ready
}

prepare_replace_migration() {
    if [[ -z "$BACKUP_DIR" ]]; then
        BACKUP_DIR="${TARGET_HOME}/.backup/pre-hyprdebian-$(date +%Y%m%d-%H%M%S)"
    fi

    if [[ "$DRY_RUN" -eq 1 ]]; then
        echo "🧪 [DRY-RUN] Simulação da migração suave (--replace):"
        echo "   • Diretório de backup: ${BACKUP_DIR}"
        echo ""
        echo "   [1] Serviços systemd --user que serão parados/desabilitados/arquivados:"
        local unit
        for unit in "${LEGACY_USER_UNITS_ARCHIVE[@]}"; do
            [[ -e "${SYSTEMD_USER_DIR}/${unit}" ]] && echo "       - Arquivar + desabilitar: ${unit}"
        done
        for unit in "${LEGACY_USER_UNITS_DISABLE[@]}"; do
            if command -v systemctl >/dev/null 2>&1 && (systemctl --user is-enabled "$unit" >/dev/null 2>&1 || systemctl --user is-active "$unit" >/dev/null 2>&1); then
                echo "       - Desabilitar + parar: ${unit}"
            fi
        done
        echo ""
        echo "   [2] Pastas que serão movidas para backup e substituídas do zero:"
        [[ -e "$HYPR_DIR" ]] && echo "       - ${HYPR_DIR} -> ${BACKUP_DIR}/hypr"
        [[ -e "$QS_DIR" ]] && echo "       - ${QS_DIR} -> ${BACKUP_DIR}/quickshell"
        echo ""
        echo "   [3] Tratamento de ${BIN_DIR}:"
        if [[ -d "$BIN_DIR" ]]; then
            local kept=()
            local moved=()
            shopt -s dotglob nullglob
            local item base
            for item in "${BIN_DIR}"/*; do
                base="$(basename "$item")"
                [[ "$base" == "." || "$base" == ".." ]] && continue
                if is_preserved_bin "$base"; then
                    kept+=("$base")
                else
                    moved+=("$base")
                fi
            done
            shopt -u dotglob nullglob
            echo "       - PRESERVADOS (${#kept[@]}): ${kept[*]:-(nenhum)}"
            echo "       - MOVIDOS PARA BACKUP (${#moved[@]}): ${moved[*]:-(nenhum)}"
        fi
        echo ""
        echo "   [4] Instalação & ativação:"
        echo "       - Deploy limpo de hypr/, quickshell/, bin/ e apt/"
        if [[ "$DEPLOY_ONLY" -ne 1 ]]; then
            [[ "$USE_SUDO" -eq 1 && "$BUILD_ONLY" -ne 1 ]] && echo "       - quickshell/install.sh --configure-apt-only"
            echo "       - bin/install.sh (USE_SUDO=${USE_SUDO}, BUILD_ONLY=${BUILD_ONLY}, PORTABLE=${PORTABLE})"
            [[ "$BUILD_ONLY" -ne 1 ]] && echo "       - quickshell/install.sh (USE_SUDO=${USE_SUDO})"
        fi
        if [[ "$NO_RELOAD" -ne 1 && "$DEPLOY_ONLY" -ne 1 && "$BUILD_ONLY" -ne 1 ]]; then
            echo "       - Ativação ao vivo: qs-tray.service + hyprctl reload + qs-session reload"
        fi
        echo ""
        echo "✅ [DRY-RUN] Nenhuma alteração foi feita no sistema."
        exit 0
    fi

    if [[ "$USE_SUDO" -eq 1 && "$DEPLOY_ONLY" -ne 1 && "$BUILD_ONLY" -ne 1 ]] && command -v sudo >/dev/null 2>&1; then
        echo "🔐 Validando permissão sudo antes de iniciar a migração..."
        sudo -v
    fi

    echo "📦 Criando backup de segurança em ${BACKUP_DIR}..."
    mkdir -p "${BACKUP_DIR}/local-bin"
    write_restore_script "${BACKUP_DIR}"

    stop_legacy_services_and_processes

    if [[ -e "$HYPR_DIR" || -L "$HYPR_DIR" ]]; then
        echo "   • Movendo ${HYPR_DIR} -> ${BACKUP_DIR}/hypr"
        mv "$HYPR_DIR" "${BACKUP_DIR}/hypr"
    fi

    if [[ -e "$QS_DIR" || -L "$QS_DIR" ]]; then
        echo "   • Movendo ${QS_DIR} -> ${BACKUP_DIR}/quickshell"
        mv "$QS_DIR" "${BACKUP_DIR}/quickshell"
    fi

    if [[ -d "$BIN_DIR" ]]; then
        echo "   • Limpando ${BIN_DIR} (preservando binários críticos: ${PRESERVE_BIN_ITEMS[*]})..."
        shopt -s dotglob nullglob
        local item base
        for item in "${BIN_DIR}"/*; do
            base="$(basename "$item")"
            [[ "$base" == "." || "$base" == ".." ]] && continue
            if is_preserved_bin "$base"; then
                echo "     ✓ Preservado: ${base}"
            else
                mv -- "$item" "${BACKUP_DIR}/local-bin/"
            fi
        done
        shopt -u dotglob nullglob
    fi
}

sync_component() {
    local src="$1"
    local dst="$2"
    mkdir -p "$dst"
    if command -v rsync >/dev/null 2>&1; then
        rsync -a --exclude='.git' "${src}/" "${dst}/"
    else
        cp -af "${src}/." "${dst}/"
        rm -rf "${dst}/.git"
    fi
}

add_wizard_warning() {
    local msg="$1"
    WIZARD_WARNINGS+=("$msg")
    echo "⚠️  ${msg}"
}

ask_yes_no() {
    local prompt="$1"
    local default_val="${2:-1}"
    local suffix="[S/n]"
    [[ "$default_val" -eq 0 ]] && suffix="[s/N]"

    local ans=""
    read -r -p "${prompt} ${suffix}: " ans || ans=""
    ans="${ans// /}"
    if [[ -z "$ans" ]]; then
        [[ "$default_val" -eq 1 ]] && return 0 || return 1
    fi
    case "${ans,,}" in
        s|sim|y|yes) return 0 ;;
        n|nao|não|no) return 1 ;;
        *)
            [[ "$default_val" -eq 1 ]] && return 0 || return 1
            ;;
    esac
}

detect_hardware_summary() {
    local cpu_name gpu_names="" fp_status="Não detectado"
    local rgb_status="Não detectado" dc_status="Não detectado" bcm_status="Não detectado" compx_status="Não detectado"
    cpu_name="$(awk -F: '/model name/{print $2; exit}' /proc/cpuinfo 2>/dev/null | sed 's/^[[:space:]]*//' || echo "x86_64")"
    if command -v lspci >/dev/null 2>&1; then
        gpu_names="$(lspci 2>/dev/null | grep -iE 'vga|3d controller' | sed 's/^[^:]*: //' | paste -sd '; ' - || true)"
        if grep -qi '0x14e4' /sys/bus/pci/devices/*/vendor 2>/dev/null && lspci -nn 2>/dev/null | grep -qiE '14e4:43'; then
            bcm_status="Broadcom Wi-Fi (wl)"
        fi
    fi
    [[ -n "$gpu_names" ]] || gpu_names="Detecção via DRM (/sys/class/drm)"
    local usb_dev
    for usb_dev in /sys/bus/usb/devices/*; do
        [[ -f "${usb_dev}/idVendor" && -f "${usb_dev}/idProduct" ]] || continue
        local vid pid prod=""
        vid="$(tr '[:upper:]' '[:lower:]' < "${usb_dev}/idVendor" 2>/dev/null | tr -d ' \r\n')"
        pid="$(tr '[:upper:]' '[:lower:]' < "${usb_dev}/idProduct" 2>/dev/null | tr -d ' \r\n')"
        [[ -f "${usb_dev}/product" ]] && prod="$(tr '[:upper:]' '[:lower:]' < "${usb_dev}/product" 2>/dev/null || true)"
        case "${vid}:${pid}" in
            06cb:009*|06cb:00b*|06cb:00d*|06cb:00f*|138a:*|27c6:5*|27c6:6*|10a5:*|04f3:0c*|1c7a:*)
                fp_status="Detectado (${vid}:${pid})"
                ;;
            1462:7b*|1462:7c*|1462:156*|1462:1720|1462:3fa4|0b05:18*|0b05:19*|048d:57*|048d:82*|26ce:01a2|1b1c:0c*|2516:0051)
                rgb_status="Detectado (${vid}:${pid})"
                ;;
            3633:*)
                dc_status="Detectado (${vid}:${pid})"
                ;;
            3554:*)
                compx_status="Detectado (${vid}:${pid})"
                ;;
        esac
        if [[ "$rgb_status" == "Não detectado" && "$prod" =~ (mystic[[:space:]]*light|aura[[:space:]]*led|polychrome|rgb[[:space:]]*fusion|led[[:space:]]*controller) ]]; then
            rgb_status="Detectado (${vid}:${pid})"
        fi
    done
    if [[ "$fp_status" == "Não detectado" ]] && command -v lsusb >/dev/null 2>&1 && lsusb 2>/dev/null | grep -qiE 'fingerprint|validity|biometric'; then
        fp_status="Detectado"
    fi
    echo "💻 Hardware detectado:"
    echo "   • CPU: ${cpu_name}"
    echo "   • GPU: ${gpu_names}"
    echo "   • Leitor Digital: ${fp_status}"
    echo "   • Controlador RGB: ${rgb_status} | Cooler DeepCool: ${dc_status}"
    echo "   • Wi-Fi Broadcom: ${bcm_status} | Mouse/HID Compx: ${compx_status}"
}

run_interactive_wizard() {
    echo ""
    echo "════════════════════════════════════════════════════════════════"
    echo "  HYPRDEBIAN — INSTALADOR MODULAR PASSO A PASSO (3 FASES)"
    echo "════════════════════════════════════════════════════════════════"
    detect_hardware_summary
    echo "════════════════════════════════════════════════════════════════"
    echo ""

    if [[ "$REPLACE_MODE" -ne 1 && ( -d "$HYPR_DIR" || -d "$QS_DIR" ) ]]; then
        if ask_yes_no "Configurações anteriores encontradas. Usar migração limpa (--replace com backup + restore.sh)?" 1; then
            REPLACE_MODE=1
        fi
    fi

    echo ""
    echo "── FASE 1: Sistema, APT e Pacotes ──"
    if [[ "$USE_SUDO" -eq 1 ]]; then
        ask_yes_no "1. Padronizar /etc/apt (mantendo fontes vendor) e drivers CPU/GPU?" 1 && OPT_APT=1 || OPT_APT=0
        ask_yes_no "2. Instalar dependências base (Hyprland, Quickshell, áudio, rede, deps C)?" 1 && OPT_BASE_PKGS=1 || OPT_BASE_PKGS=0
        if [[ "$OPT_BASE_PKGS" -eq 1 ]]; then
            ask_yes_no "3. Instalar aplicativos extras (Chrome, Spotify, Steam, Twingate, Firefox, VLC, Ark, btop)?" 1 && OPT_EXTRA_APPS=1 || OPT_EXTRA_APPS=0
        else
            OPT_EXTRA_APPS=0
        fi
    else
        OPT_APT=0
        OPT_BASE_PKGS=0
        OPT_EXTRA_APPS=0
        echo "⏭️  --no-sudo ativo: APT e pacotes do sistema serão pulados."
    fi

    echo ""
    echo "── FASE 2: Backends Nativos C/C++ ──"
    ask_yes_no "4. Compilar os 26 backends em C e o plugin libhyprbars.so (-O2 -march=native)?" 1 && OPT_COMPILE=1 || OPT_COMPILE=0

    echo ""
    echo "── FASE 3: Pywal, Pywalfox, Temas, SDDM e Serviços ──"
    ask_yes_no "5. Instalar e configurar Pywal16 + ColorThief + Pywalfox (Firefox)?" 1 && OPT_PYWAL=1 || OPT_PYWAL=0
    ask_yes_no "6. Instalar fonte JetBrainsMono Nerd Font e pacotes de ícones/cursores (Papirus/WhiteSur/Slot/Bibata)?" 1 && OPT_ICONS=1 || OPT_ICONS=0
    if [[ "$USE_SUDO" -eq 1 ]]; then
        ask_yes_no "7. Instalar e ativar tela de login SDDM (quickshell-dynamic)?" 1 && OPT_SDDM=1 || OPT_SDDM=0
        ask_yes_no "8. Configurar biometria (fprintd + pam_qs_fprint.so) se houver leitor digital?" 1 && OPT_FINGERPRINT=1 || OPT_FINGERPRINT=0
    else
        OPT_SDDM=0
        OPT_FINGERPRINT=0
    fi

    echo ""
    echo "════════════════════════════════════════════════════════════════"
    echo "  RESUMO DA INSTALAÇÃO EM 3 FASES:"
    echo "  • Migração limpa (--replace): $([[ "$REPLACE_MODE" -eq 1 ]] && echo 'SIM' || echo 'NÃO (sobreposição)')"
    echo "  • Fase 1 — APT=${OPT_APT} | Base=${OPT_BASE_PKGS} | AppsExtras=${OPT_EXTRA_APPS}"
    echo "  • Fase 2 — Compilação C/C++=${OPT_COMPILE}"
    echo "  • Fase 3 — Pywal/Pywalfox=${OPT_PYWAL} | Ícones/Fontes=${OPT_ICONS} | SDDM=${OPT_SDDM} | Biometria=${OPT_FINGERPRINT}"
    echo "════════════════════════════════════════════════════════════════"
    if ! ask_yes_no "Iniciar a instalação com essas escolhas?" 1; then
        echo "Instalação cancelada pelo usuário."
        exit 0
    fi
}

should_run_phase() {
    local p="$1"
    [[ -z "$TARGET_PHASE" || "$TARGET_PHASE" == "$p" ]]
}

if [[ "$DRY_RUN" -eq 1 && "$REPLACE_MODE" -eq 1 ]]; then
    prepare_replace_migration
elif [[ "$DRY_RUN" -eq 1 ]]; then
    echo "🧪 [DRY-RUN] Modo padrão (sobreposição sem --replace): nenhuma alteração aplicada."
    exit 0
fi

if [[ "$DEPLOY_ONLY" -ne 1 && "$BUILD_ONLY" -ne 1 && -z "$TARGET_PHASE" ]]; then
    if [[ "$FORCE_INTERACTIVE" -eq 1 ]] || [[ "$NON_INTERACTIVE" -ne 1 && -t 0 ]]; then
        run_interactive_wizard
    fi
fi

deploy_repo_files() {
    echo "📂 Separando e instalando componentes para o usuário $(whoami) (${TARGET_HOME})..."
    echo "   • hypr/       -> ${HYPR_DIR}"
    sync_component "${REPO_DIR}/hypr" "${HYPR_DIR}"

    echo "   • quickshell/ -> ${QS_DIR}"
    sync_component "${REPO_DIR}/quickshell" "${QS_DIR}"

    echo "   • bin/        -> ${BIN_DIR}"
    sync_component "${REPO_DIR}/bin" "${BIN_DIR}"

    if [[ -d "${REPO_DIR}/apt" ]]; then
        echo "   • apt/        -> ${QS_DIR}/assets/apt"
        sync_component "${REPO_DIR}/apt" "${QS_DIR}/assets/apt"
    fi

    mkdir -p "${CACHE_DIR}"

    # Links portáveis para GEMINI.md apontando sempre para o $HOME do usuário atual
    ln -sfn "${QS_DIR}/GEMINI.md" "${HYPR_DIR}/GEMINI.md"
    ln -sfn "${QS_DIR}/GEMINI.md" "${BIN_DIR}/GEMINI.md"

    # Permissões de execução dos scripts e utilitários
    chmod +x \
        "${BIN_DIR}/install.sh" \
        "${BIN_DIR}/wal-theme" \
        "${BIN_DIR}/dolphin" \
        "${BIN_DIR}/src/install-pam-qs-fprint.sh" \
        "${BIN_DIR}/src/fix-validity-usb.sh" \
        "${QS_DIR}/install.sh" 2>/dev/null || true
}

DEPLOYED_FILES=0

# ==============================================================================
# FASE 1 — PREPARAÇÃO, DEPLOY DE ARQUIVOS E PACOTES DO SISTEMA
# ==============================================================================
if should_run_phase 1; then
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "  FASE 1/3 — Preparação, Arquivos de Configuração e Pacotes"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

    if [[ "$REPLACE_MODE" -eq 1 ]]; then
        prepare_replace_migration
    fi

    deploy_repo_files
    DEPLOYED_FILES=1

    if [[ "$DEPLOY_ONLY" -eq 1 ]]; then
        echo "✅ Arquivos separados e sincronizados com sucesso para ${TARGET_HOME}!"
        [[ "$REPLACE_MODE" -eq 1 ]] && echo "🛟 Backup e rollback disponíveis em: ${BACKUP_DIR}/restore.sh"
        exit 0
    fi

    if [[ "$BUILD_ONLY" -ne 1 && "$USE_SUDO" -eq 1 && ( "$OPT_APT" -eq 1 || "$OPT_BASE_PKGS" -eq 1 ) ]]; then
        PHASE1_ARGS=(--packages-only)
        [[ "$OPT_APT" -ne 1 ]] && PHASE1_ARGS+=(--skip-apt)
        [[ "$OPT_BASE_PKGS" -ne 1 ]] && PHASE1_ARGS+=(--skip-packages)
        [[ "$OPT_EXTRA_APPS" -ne 1 ]] && PHASE1_ARGS+=(--skip-extra-apps)
        [[ "$FORCE_ARCH" -eq 1 ]] && PHASE1_ARGS+=(--force)

        if ! HOME="${TARGET_HOME}" "${QS_DIR}/install.sh" "${PHASE1_ARGS[@]}"; then
            add_wizard_warning "Fase 1 encontrou erro nos pacotes — tentando contorno com dpkg/apt-get -f..."
            if command -v apt-get >/dev/null 2>&1 && command -v sudo >/dev/null 2>&1; then
                sudo dpkg --configure -a || true
                sudo DEBIAN_FRONTEND=noninteractive apt-get -f install -y || true
                HOME="${TARGET_HOME}" "${QS_DIR}/install.sh" "${PHASE1_ARGS[@]}" || \
                    add_wizard_warning "Alguns pacotes falharam mesmo após reparo (prosseguindo para Fase 2)"
            fi
        fi
    fi
fi

# ==============================================================================
# FASE 2 — COMPILAÇÃO NATIVA DOS BACKENDS C/C++
# ==============================================================================
if should_run_phase 2 && [[ "$OPT_COMPILE" -eq 1 ]]; then
    if [[ "$DEPLOYED_FILES" -ne 1 ]]; then
        deploy_repo_files
        DEPLOYED_FILES=1
    fi
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "  FASE 2/3 — Compilação Nativa dos Backends C/C++"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

    BIN_ARGS=(--build-only)
    [[ "$PORTABLE" -eq 1 ]] && BIN_ARGS+=(--portable)
    [[ "$FORCE_ARCH" -eq 1 ]] && BIN_ARGS+=(--force)

    if ! HOME="${TARGET_HOME}" "${BIN_DIR}/install.sh" "${BIN_ARGS[@]}"; then
        if [[ "$PORTABLE" -ne 1 ]]; then
            add_wizard_warning "Compilação com -march=native falhou — aplicando fallback --portable (-march=x86-64)..."
            HOME="${TARGET_HOME}" "${BIN_DIR}/install.sh" --build-only --portable || \
                add_wizard_warning "Compilação C apresentou erros parciais (verifique libs *-dev)"
        else
            add_wizard_warning "Compilação C apresentou erros parciais (verifique libs *-dev)"
        fi
    fi
fi

if [[ "$BUILD_ONLY" -eq 1 ]]; then
    echo "✅ Fase 2 concluída (--build-only)!"
    exit 0
fi

activate_live_session() {
    if [[ "$NO_RELOAD" -eq 1 ]]; then
        return 0
    fi
    if [[ -z "${HYPRLAND_INSTANCE_SIGNATURE:-}" ]] || ! command -v hyprctl >/dev/null 2>&1; then
        return 0
    fi

    echo ""
    echo "🔄 Ativando o novo ecossistema Hyprland + Quickshell na sessão atual..."

    export LD_LIBRARY_PATH="${TARGET_HOME}/.local/lib${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"
    export QT_PLUGIN_PATH="${TARGET_HOME}/.local/lib/qt6/plugins:/usr/lib/x86_64-linux-gnu/qt6/plugins:/usr/lib/qt6/plugins:/usr/lib64/qt6/plugins"
    export QT_QPA_PLATFORMTHEME="kde"
    export QSG_RHI_BACKEND="opengl"
    export QML_DISABLE_DISTANCEFIELD="1"

    if grep -qi '0x10de' /sys/class/drm/card*/device/vendor 2>/dev/null && ! grep -qiE '0x8086|0x1002' /sys/class/drm/card*/device/vendor 2>/dev/null; then
        export LIBVA_DRIVER_NAME="nvidia"
        export GBM_BACKEND="nvidia-drm"
        export __GLX_VENDOR_LIBRARY_NAME="nvidia"
        export NVD_BACKEND="direct"
        [[ -f /usr/share/glvnd/egl_vendor.d/10_nvidia.json ]] && \
            export __EGL_VENDOR_LIBRARY_FILENAMES="/usr/share/glvnd/egl_vendor.d/10_nvidia.json"
    fi

    if command -v dbus-update-activation-environment >/dev/null 2>&1; then
        dbus-update-activation-environment --systemd \
            WAYLAND_DISPLAY XDG_CURRENT_DESKTOP LD_LIBRARY_PATH QT_PLUGIN_PATH \
            QT_QPA_PLATFORMTHEME QSG_RHI_BACKEND QML_DISABLE_DISTANCEFIELD \
            LIBVA_DRIVER_NAME GBM_BACKEND __GLX_VENDOR_LIBRARY_NAME \
            NVD_BACKEND __EGL_VENDOR_LIBRARY_FILENAMES >/dev/null 2>&1 || true
    fi

    if command -v systemctl >/dev/null 2>&1 && systemctl --user status >/dev/null 2>&1; then
        systemctl --user restart qs-tray.service >/dev/null 2>&1 || true
    fi

    if [[ -x "${BIN_DIR}/qs-session" ]]; then
        "${BIN_DIR}/qs-session" reload >/dev/null 2>&1 || true
    else
        hyprctl reload >/dev/null 2>&1 || true
    fi

    if [[ -x "${BIN_DIR}/qs-display" ]]; then
        "${BIN_DIR}/qs-display" apply-layout >/dev/null 2>&1 || true
    fi
    if [[ -x "${BIN_DIR}/qs-brightness" ]]; then
        nohup "${BIN_DIR}/qs-brightness" daemon >/dev/null 2>&1 &
    fi
    if [[ -x "${BIN_DIR}/qs-calendar" ]]; then
        nohup "${BIN_DIR}/qs-calendar" daemon >/dev/null 2>&1 &
    fi
}

# ==============================================================================
# FASE 3 — PYWAL / PYWALFOX, TEMAS, ÍCONES, SDDM, SERVIÇOS E ATIVAÇÃO
# ==============================================================================
if should_run_phase 3; then
    if [[ "$DEPLOYED_FILES" -ne 1 ]]; then
        deploy_repo_files
        DEPLOYED_FILES=1
    fi
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "  FASE 3/3 — Pywal / Pywalfox, Temas, Ícones, SDDM e Serviços"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

    PHASE3_ARGS=(--skip-apt --skip-packages --skip-compile)
    [[ "$USE_SUDO" -ne 1 ]] && PHASE3_ARGS+=(--no-sudo)
    [[ "$FORCE_ARCH" -eq 1 ]] && PHASE3_ARGS+=(--force)
    [[ "$OPT_PYWAL" -ne 1 ]] && PHASE3_ARGS+=(--skip-pywal)
    [[ "$OPT_ICONS" -ne 1 ]] && PHASE3_ARGS+=(--skip-icons)
    [[ "$OPT_SDDM" -ne 1 ]] && PHASE3_ARGS+=(--skip-sddm)
    [[ "$OPT_FINGERPRINT" -ne 1 ]] && PHASE3_ARGS+=(--skip-fingerprint)

    if ! HOME="${TARGET_HOME}" "${QS_DIR}/install.sh" "${PHASE3_ARGS[@]}"; then
        add_wizard_warning "Fase 3 encontrou avisos — aplicando ensure-user-config como contorno seguro..."
        HOME="${TARGET_HOME}" "${QS_DIR}/install.sh" --ensure-user-config || true
    fi

    # Garante serviço qs-tray.service e D-Bus Dolphin mesmo sem recompilar no modo --phase 3
    if [[ -x "${BIN_DIR}/install.sh" ]]; then
        HOME="${TARGET_HOME}" "${BIN_DIR}/install.sh" --no-sudo >/dev/null 2>&1 || true
    fi

    if [[ "$REPLACE_MODE" -eq 1 || -n "${HYPRLAND_INSTANCE_SIGNATURE:-}" ]]; then
        activate_live_session
    fi
fi

echo ""
echo "════════════════════════════════════════════════════════════════"
echo "✅ Instalação em 3 Fases finalizada para $(whoami) (${TARGET_HOME})!"
if [[ "${#WIZARD_WARNINGS[@]}" -gt 0 ]]; then
    echo "⚠️  Avisos/Contornos aplicados (${#WIZARD_WARNINGS[@]}):"
    for w in "${WIZARD_WARNINGS[@]}"; do
        echo "   • ${w}"
    done
fi
if [[ "$REPLACE_MODE" -eq 1 ]]; then
    echo "🛟 Backup completo salvo em: ${BACKUP_DIR}"
    echo "↩️  Para reverter se necessário: ${BACKUP_DIR}/restore.sh"
fi
echo "════════════════════════════════════════════════════════════════"
