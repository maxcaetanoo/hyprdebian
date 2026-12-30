#!/bin/sh
# Instala o pam_qs_fprint.so (senha OU digital em paralelo nos prompts de terminal),
# provisiona /etc/pam.d/qs-auth (LockScreen) e o suporte dual no SDDM,
# ajustando /etc/pam.d/common-auth com backup automático.
# Uso:
#   sudo ~/.local/bin/src/install-pam-qs-fprint.sh            # instalar
#   sudo ~/.local/bin/src/install-pam-qs-fprint.sh --rollback # restaurar backups
set -eu

find_pam_security_dir() {
    for d in \
        /usr/lib/x86_64-linux-gnu/security \
        /usr/lib64/security \
        /usr/lib/security; do
        if [ -d "$d" ]; then
            printf '%s\n' "$d"
            return 0
        fi
    done
    return 1
}

PAM_DIR="$(find_pam_security_dir || true)"
COMMON_AUTH="/etc/pam.d/common-auth"
COMMON_BACKUP="/etc/pam.d/common-auth.bak-pre-qs-fprint"
QS_AUTH="/etc/pam.d/qs-auth"
SDDM_PAM="/etc/pam.d/sddm"
SDDM_BACKUP="/etc/pam.d/sddm.bak-pre-qs-fprint"
POLKIT_PAM="/etc/pam.d/polkit-1"
POLKIT_BACKUP="/etc/pam.d/polkit-1.bak-pre-qs-fprint"
SDDM_HELPER="/usr/lib/sddm/sddm-empty-authtok"

TARGET_USER="${SUDO_USER:-$(logname 2>/dev/null || id -un)}"
TARGET_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"
MODULE_SRC="$TARGET_HOME/.local/lib/security/pam_qs_fprint.so"

if [ "$(id -u)" -ne 0 ]; then
    echo "Run as root: sudo $0 $*" >&2
    exit 1
fi

if [ -z "$PAM_DIR" ]; then
    echo "System PAM security directory not found." >&2
    exit 1
fi

if [ "${1:-}" = "--rollback" ]; then
    if [ -f "$COMMON_BACKUP" ]; then
        cp -a "$COMMON_BACKUP" "$COMMON_AUTH"
        echo "Restored $COMMON_AUTH from $COMMON_BACKUP"
    else
        echo "No common-auth backup found at $COMMON_BACKUP" >&2
    fi
    if [ -f "$SDDM_BACKUP" ] && [ -f "$SDDM_PAM" ]; then
        cp -a "$SDDM_BACKUP" "$SDDM_PAM"
        echo "Restored $SDDM_PAM from $SDDM_BACKUP"
    fi
    if [ -f "$POLKIT_BACKUP" ]; then
        cp -a "$POLKIT_BACKUP" "$POLKIT_PAM"
        echo "Restored $POLKIT_PAM from $POLKIT_BACKUP"
    elif [ -f "$POLKIT_PAM" ] && grep -q "pam_qs_fprint.so" "$POLKIT_PAM" 2>/dev/null && [ -f /usr/lib/pam.d/polkit-1 ]; then
        rm -f "$POLKIT_PAM"
        echo "Removed custom $POLKIT_PAM (vendor /usr/lib/pam.d/polkit-1 active)"
    fi
    exit 0
fi

if [ ! -f "$MODULE_SRC" ]; then
    echo "Module not found: $MODULE_SRC (build it with: make -C ~/.local/bin/src pam)" >&2
    exit 1
fi

install -o root -g root -m 0644 "$MODULE_SRC" "$PAM_DIR/pam_qs_fprint.so"
echo "Installed $PAM_DIR/pam_qs_fprint.so"

# Perfil dedicado apenas para senha no LockScreen (evita bloqueio do pam_fprintd durante a digitação)
if [ ! -f "$QS_AUTH" ]; then
    TMP_QS="$(mktemp /etc/pam.d/.qs-auth.XXXXXX)"
    cat > "$TMP_QS" <<'EOF'
#%PAM-1.0
# Autenticação direta por senha para o LockScreen do Quickshell
# (a leitura biométrica roda em paralelo via D-Bus sem bloquear a digitação)
auth    [success=1 default=ignore]    pam_unix.so nullok
auth    requisite                     pam_deny.so
auth    required                      pam_permit.so
@include common-account
EOF
    chmod 0644 "$TMP_QS"
    mv -f "$TMP_QS" "$QS_AUTH"
    echo "Created $QS_AUTH"
fi

# Pilha paralela de terminal em /etc/pam.d/common-auth (Debian/Ubuntu/openSUSE)
if [ -f "$COMMON_AUTH" ]; then
    if [ ! -f "$COMMON_BACKUP" ]; then
        cp -a "$COMMON_AUTH" "$COMMON_BACKUP"
        echo "Backup saved to $COMMON_BACKUP"
    fi

    TMP="$(mktemp /etc/pam.d/.common-auth.XXXXXX)"
    cat > "$TMP" <<'EOF'
#
# /etc/pam.d/common-auth - authentication settings common to all services
#
# Locally modified: password OR fingerprint in parallel on terminal prompts
# (pam_qs_fprint.so). Without a terminal, enrolled fingerprints or a free reader,
# the module returns PAM_IGNORE and the original sequential stack runs unchanged.
# Rollback: sudo ~/.local/bin/src/install-pam-qs-fprint.sh --rollback
#
# Line 1: fingerprint match -> pam_permit; typed password -> pam_unix use_first_pass;
#         Ctrl+C / Ctrl+D / timeout -> fail; anything else (incl. module missing) -> ignore
auth	[success=4 authinfo_unavail=2 auth_err=die default=ignore]	pam_qs_fprint.so max-tries=3 timeout=300
auth	[success=3 default=ignore]	pam_fprintd.so max-tries=3 timeout=10
auth	[success=2 default=1]	pam_unix.so nullok try_first_pass
auth	[success=1 default=ignore]	pam_unix.so nullok use_first_pass
auth	requisite			pam_deny.so
auth	required			pam_permit.so
auth	optional	pam_gnome_keyring.so
EOF
    chmod 0644 "$TMP"
    mv -f "$TMP" "$COMMON_AUTH"
    echo "Updated $COMMON_AUTH"
else
    echo "Note: $COMMON_AUTH not found (non-Debian PAM layout). Add pam_qs_fprint.so manually if desired."
fi

# Garante helper para distinguir senha digitada vs senha vazia (usado por SDDM e Polkit dual-mode)
if [ -f "$SDDM_PAM" ] || [ -x "$TARGET_HOME/.local/bin/qs-polkit" ]; then
    mkdir -p /usr/lib/sddm
    if [ ! -x "$SDDM_HELPER" ]; then
        cat > "$SDDM_HELPER" <<'EOF'
#!/bin/sh
b=$(dd bs=1 count=4 2>/dev/null | tr -d '\000')
[ -z "$b" ]
EOF
        chmod 0755 "$SDDM_HELPER"
        echo "Installed $SDDM_HELPER"
    fi
fi

# Polkit dual-mode para o agente nativo do Quickshell (qs-polkit)
if [ -x "$TARGET_HOME/.local/bin/qs-polkit" ] && [ -x "$SDDM_HELPER" ]; then
    if [ -f "$POLKIT_PAM" ] && [ ! -f "$POLKIT_BACKUP" ] && ! grep -q "pam_qs_fprint.so" "$POLKIT_PAM" 2>/dev/null; then
        cp -a "$POLKIT_PAM" "$POLKIT_BACKUP"
        echo "Backup saved to $POLKIT_BACKUP"
    fi
    TMP_POLKIT="$(mktemp /etc/pam.d/.polkit-1.XXXXXX)"
    cat > "$TMP_POLKIT" <<'EOF'
#%PAM-1.0
# Agente Polkit nativo do Quickshell (qs-polkit): digital OU senha em paralelo
# Rollback: sudo ~/.local/bin/src/install-pam-qs-fprint.sh --rollback
auth    [success=3 default=ignore]            pam_unix.so try_first_pass likeauth nullok nodelay
auth    [success=ok ignore=ignore default=1]  pam_exec.so quiet quiet_log expose_authtok /usr/lib/sddm/sddm-empty-authtok
auth    [success=1 default=ignore]            pam_qs_fprint.so socket-cancel max-tries=3 timeout=300
auth    requisite                             pam_deny.so
auth    required                              pam_permit.so
@include common-account
@include common-password
session required                              pam_env.so readenv=1 user_readenv=0
@include common-session-noninteractive
EOF
    chmod 0644 "$TMP_POLKIT"
    mv -f "$TMP_POLKIT" "$POLKIT_PAM"
    echo "Updated $POLKIT_PAM for parallel Quickshell Polkit fingerprint/password"
fi

# SDDM dual-mode (senha instantânea ou digital com senha vazia via pam_qs_fprint.so)
if [ -f "$SDDM_PAM" ] && [ -f "$PAM_DIR/pam_qs_fprint.so" ]; then

    if ! grep -qF "$SDDM_HELPER" "$SDDM_PAM" 2>/dev/null && grep -qE '^@include common-auth' "$SDDM_PAM" 2>/dev/null; then
        if [ ! -f "$SDDM_BACKUP" ]; then
            cp -a "$SDDM_PAM" "$SDDM_BACKUP"
            echo "Backup saved to $SDDM_BACKUP"
        fi
        TMP_SDDM="$(mktemp /etc/pam.d/.sddm.XXXXXX)"
        awk -v helper="$SDDM_HELPER" '
            /^@include common-auth[[:space:]]*$/ && !done {
                print "# 1. Senha digitada: valida instantaneamente via pam_unix sem esperar o leitor biométrico"
                print "auth    [success=3 default=ignore]      pam_unix.so try_first_pass likeauth nullok nodelay"
                print "# 2. Se foi digitada uma senha não-vazia incorreta, recusa imediatamente sem travar 10s no leitor"
                print "auth    [success=ok ignore=ignore default=1] pam_exec.so quiet quiet_log expose_authtok " helper
                print "# 3. Senha vazia (escuta automática no boot, Enter vazio ou clique no ícone 󰈷): desbloqueia pela digital"
                print "auth    [success=1 default=ignore]      pam_qs_fprint.so sddm max-tries=4 timeout=10"
                print "auth    requisite                       pam_deny.so"
                print "auth    required                        pam_permit.so"
                done=1
                next
            }
            { print }
        ' "$SDDM_PAM" > "$TMP_SDDM"
        chmod 0644 "$TMP_SDDM"
        mv -f "$TMP_SDDM" "$SDDM_PAM"
        echo "Updated $SDDM_PAM for instant password or pam_qs_fprint fingerprint unlock"
    elif grep -q "pam_fprintd.so" "$SDDM_PAM" 2>/dev/null; then
        TMP_SDDM="$(mktemp /etc/pam.d/.sddm.XXXXXX)"
        sed -E 's|^auth[[:space:]]+\[success=1 default=ignore\][[:space:]]+pam_fprintd\.so.*|auth    [success=1 default=ignore]      pam_qs_fprint.so sddm max-tries=4 timeout=10|' "$SDDM_PAM" > "$TMP_SDDM"
        chmod 0644 "$TMP_SDDM"
        mv -f "$TMP_SDDM" "$SDDM_PAM"
        echo "Migrated $SDDM_PAM from pam_fprintd.so to pam_qs_fprint.so sddm"
    fi
fi

if command -v apt-get >/dev/null 2>&1 && ! dpkg -s libpam0g-dev >/dev/null 2>&1; then
    apt-get install -y libpam0g-dev >/dev/null 2>&1 \
        && echo "Installed libpam0g-dev (future 'make pam' builds)" \
        || echo "Warning: could not install libpam0g-dev (only needed to rebuild the module)" >&2
fi

# Aplica correção de USB autosuspend / reconexão se o driver Synaptics python3-validity estiver instalado
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
if [ -f /usr/lib/python-validity/dbus-service ] && [ -x "$SCRIPT_DIR/fix-validity-usb.sh" ]; then
    "$SCRIPT_DIR/fix-validity-usb.sh"
fi

echo "Done. Test in a NEW terminal while keeping this one open: sudo -k && sudo true"
