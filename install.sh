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
BACKUP_DIR=""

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
  --dry-run           Simula as ações (especialmente com --replace) sem alterar nada
  --backup-dir DIR    Define o diretório de backup usado pelo --replace
                      (padrão: ~/.backup/pre-hyprdebian-YYYYMMDD-HHMMSS)
  --no-reload         Não recarrega o Hyprland/Quickshell ao final do --replace
  --deploy-only       Apenas separa e copia hypr/, quickshell/ e bin/ para
                      ~/.config/hypr, ~/.config/quickshell e ~/.local/bin
  --no-sudo           Pula a instalação de pacotes do sistema via sudo
  --build-only        Separa os arquivos e compila os binários C/C++ (sem sudo)
  --portable          Compila os backends C/C++ com -march=x86-64 genérico
  --force             Ignora aviso de arquitetura diferente de x86_64
  -h, --help          Exibe esta ajuda
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --replace) REPLACE_MODE=1 ;;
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

if [[ "$REPLACE_MODE" -eq 1 ]]; then
    prepare_replace_migration
elif [[ "$DRY_RUN" -eq 1 ]]; then
    echo "🧪 [DRY-RUN] Modo padrão (sobreposição sem --replace): nenhuma alteração aplicada."
    exit 0
fi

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

if [[ "$DEPLOY_ONLY" -eq 1 ]]; then
    echo "✅ Arquivos separados e sincronizados com sucesso para ${TARGET_HOME}!"
    [[ "$REPLACE_MODE" -eq 1 ]] && echo "🛟 Backup e rollback disponíveis em: ${BACKUP_DIR}/restore.sh"
    exit 0
fi

BIN_ARGS=()
QS_ARGS=()

if [[ "$USE_SUDO" -ne 1 ]]; then
    BIN_ARGS+=(--no-sudo)
    QS_ARGS+=(--no-sudo)
fi
if [[ "$BUILD_ONLY" -eq 1 ]]; then
    BIN_ARGS+=(--build-only)
fi
if [[ "$PORTABLE" -eq 1 ]]; then
    BIN_ARGS+=(--portable)
fi
if [[ "$FORCE_ARCH" -eq 1 ]]; then
    BIN_ARGS+=(--force)
    QS_ARGS+=(--force)
fi

if [[ "$USE_SUDO" -eq 1 && "$BUILD_ONLY" -ne 1 ]] && [[ -x "${QS_DIR}/install.sh" ]]; then
    echo ""
    echo "🛠️  Verificando/substituindo /etc/apt antes da instalação de pacotes..."
    HOME="${TARGET_HOME}" "${QS_DIR}/install.sh" --configure-apt-only
fi

echo ""
echo "🔨 Executando instalador dos backends C/C++ em ${BIN_DIR}/install.sh..."
HOME="${TARGET_HOME}" "${BIN_DIR}/install.sh" "${BIN_ARGS[@]}"

if [[ "$BUILD_ONLY" -ne 1 ]]; then
    echo ""
    echo "🎨 Executando instalador da UI e temas em ${QS_DIR}/install.sh..."
    HOME="${TARGET_HOME}" "${QS_DIR}/install.sh" "${QS_ARGS[@]}"
fi

activate_live_session() {
    if [[ "$NO_RELOAD" -eq 1 || "$BUILD_ONLY" -eq 1 ]]; then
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

    if grep -qi '0x10de' /sys/class/drm/card*/device/vendor 2>/dev/null; then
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

if [[ "$REPLACE_MODE" -eq 1 ]]; then
    activate_live_session
fi

echo ""
echo "✅ Instalação completa do ecossistema Hyprland + Quickshell finalizada para $(whoami) (${TARGET_HOME})!"
if [[ "$REPLACE_MODE" -eq 1 ]]; then
    echo "🛟 Backup completo salvo em: ${BACKUP_DIR}"
    echo "↩️  Para reverter se necessário: ${BACKUP_DIR}/restore.sh"
fi

echo ""
echo "✅ Instalação completa do ecossistema Hyprland + Quickshell finalizada para $(whoami) (${TARGET_HOME})!"
