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
# Em seguida executa o provisionamento de dependências, compilação dos
# backends nativos em C/C++, tema Pywal/Kvantum/Dolphin e serviços de usuário.
# ==============================================================================

set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

TARGET_HOME="${HOME}"
HYPR_DIR="${TARGET_HOME}/.config/hypr"
QS_DIR="${TARGET_HOME}/.config/quickshell"
BIN_DIR="${TARGET_HOME}/.local/bin"
CACHE_DIR="${TARGET_HOME}/.cache/quickshell"

USE_SUDO=1
DEPLOY_ONLY=0
BUILD_ONLY=0
PORTABLE=0
FORCE_ARCH=0

usage() {
    cat <<'EOF'
Uso: ./install.sh [OPÇÕES]

Opções:
  --deploy-only   Apenas separa e copia hypr/, quickshell/ e bin/ para
                  ~/.config/hypr, ~/.config/quickshell e ~/.local/bin
  --no-sudo       Pula a instalação de pacotes do sistema via sudo
  --build-only    Separa os arquivos e compila os binários C/C++ (sem sudo)
  --portable      Compila os backends C/C++ com -march=x86-64 genérico
  --force         Ignora aviso de arquitetura diferente de x86_64
  -h, --help      Exibe esta ajuda
EOF
}

for arg in "$@"; do
    case "$arg" in
        --deploy-only) DEPLOY_ONLY=1 ;;
        --no-sudo) USE_SUDO=0 ;;
        --build-only) BUILD_ONLY=1; USE_SUDO=0 ;;
        --portable) PORTABLE=1 ;;
        --force) FORCE_ARCH=1 ;;
        -h|--help) usage; exit 0 ;;
        *)
            echo "Opção desconhecida: $arg" >&2
            usage >&2
            exit 1
            ;;
    esac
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

echo ""
echo "✅ Instalação completa do ecossistema Hyprland + Quickshell finalizada para $(whoami) (${TARGET_HOME})!"
