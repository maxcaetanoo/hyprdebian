#!/bin/sh
# Corrige quedas por USB autosuspend e falha de reconexão após suspensão/reset
# no leitor biométrico Synaptics 06cb:009a (python3-validity + udev + systemd).
# Uso: sudo ~/.local/bin/src/fix-validity-usb.sh
set -eu

DBUS_SVC="/usr/lib/python-validity/dbus-service"
UDEV_RULE="/etc/udev/rules.d/61-python3-validity-no-autosuspend.rules"
SVC_OVERRIDE_DIR="/etc/systemd/system/python3-validity.service.d"
SVC_OVERRIDE="${SVC_OVERRIDE_DIR}/override.conf"

if [ "$(id -u)" -ne 0 ]; then
    echo "Run as root: sudo $0 $*" >&2
    exit 1
fi

# 1. Desativa USB autosuspend para leitores Synaptics/Validity 06cb:009a / 138a:0090 / 138a:0097
cat > "$UDEV_RULE" <<'EOF'
# Mantém o leitor biométrico fora do USB autosuspend para evitar desconexões (Errno 19)
SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ATTR{idVendor}=="06cb", ATTR{idProduct}=="009a", ACTION=="add|change", TEST=="power/control", ATTR{power/control}="on"
SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ATTR{idVendor}=="138a", ATTR{idProduct}=="0090", ACTION=="add|change", TEST=="power/control", ATTR{power/control}="on"
SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ATTR{idVendor}=="138a", ATTR{idProduct}=="0097", ACTION=="add|change", TEST=="power/control", ATTR{power/control}="on"
EOF
chmod 0644 "$UDEV_RULE"

for d in /sys/bus/usb/devices/*; do
    [ -f "$d/idVendor" ] && [ -f "$d/idProduct" ] || continue
    vp="$(tr '[:upper:]' '[:lower:]' < "$d/idVendor" 2>/dev/null):$(tr '[:upper:]' '[:lower:]' < "$d/idProduct" 2>/dev/null)"
    case "$vp" in
        06cb:009a|138a:0090|138a:0097)
            [ -w "$d/power/control" ] && printf 'on' > "$d/power/control" || true
            ;;
    esac
done

udevadm control --reload-rules >/dev/null 2>&1 || true

# 2. Garante reinício automático caso o daemon caia por qualquer falha USB
mkdir -p "$SVC_OVERRIDE_DIR"
cat > "$SVC_OVERRIDE" <<'EOF'
[Service]
Restart=always
RestartSec=2
EOF
chmod 0644 "$SVC_OVERRIDE"
systemctl daemon-reload >/dev/null 2>&1 || true

# 3. Atualiza /usr/lib/python-validity/dbus-service para reabrir o dispositivo USB ao voltar do sleep/reset
if [ -f "$DBUS_SVC" ]; then
    if [ ! -f "${DBUS_SVC}.bak-pre-usb-fix" ]; then
        cp -a "$DBUS_SVC" "${DBUS_SVC}.bak-pre-usb-fix"
    fi
    python3 - "$DBUS_SVC" <<'PY'
import pathlib, sys

p = pathlib.Path(sys.argv[1])
src = p.read_text()

if "def _reopen_usb(self):" in src:
    print("dbus-service already patched for USB auto-recovery")
    sys.exit(0)

# Garante atexit + threading + usb.util importados
if "import atexit\n" not in src:
    src = src.replace("import argparse\n", "import argparse\nimport atexit\nimport threading\n", 1)
if "from usb import util as usb_util\n" not in src:
    src = src.replace("from usb import core as usb_core\n", "from usb import core as usb_core\nfrom usb import util as usb_util\n", 1)

old_resume = """    @dbus.service.method(dbus_interface=INTERFACE_NAME, in_signature='', out_signature='')
    def Resume(self):
        logging.debug('In Resume')
        tls.reset()
        try:
            init.open_common()
        except:
            init.open_common()"""

new_resume = """    def _reopen_usb(self):
        logging.warning('Reopening validity USB device after disconnect/resume')
        if self.worker_thread is not None and self.worker_thread is threading.current_thread():
            self.worker_thread = None
            usb.cancel = False
        else:
            self._stop_active_worker()
        with self.io_lock:
            old_dev = getattr(usb, 'dev', None)
            usb.dev = None
            if old_dev is not None:
                try:
                    usb_util.dispose_resources(old_dev)
                except Exception:
                    pass
            try:
                atexit.unregister(init.close)
            except Exception:
                pass
            tls.reset()
            usb.open()
            init.open_common()

    @dbus.service.method(dbus_interface=INTERFACE_NAME, in_signature='', out_signature='')
    def Resume(self):
        logging.debug('In Resume')
        try:
            self._reopen_usb()
        except Exception as e:
            logging.exception(e)
            self._reopen_usb()"""

assert old_resume in src, "Anchor Resume() not found in dbus-service"
src = src.replace(old_resume, new_resume, 1)

old_list = """    @dbus.service.method(dbus_interface=INTERFACE_NAME, in_signature="s", out_signature="as")
    def ListEnrolledFingers(self, user):
        try:
            logging.debug('In ListEnrolledFingers %s' % user)
            with self.io_lock:
                usr = self.user2record(user)"""

new_list = """    @dbus.service.method(dbus_interface=INTERFACE_NAME, in_signature="s", out_signature="as")
    def ListEnrolledFingers(self, user):
        try:
            logging.debug('In ListEnrolledFingers %s' % user)
            try:
                with self.io_lock:
                    usr = self.user2record(user)
            except usb_core.USBError:
                self._reopen_usb()
                with self.io_lock:
                    usr = self.user2record(user)"""

assert old_list in src, "Anchor ListEnrolledFingers() not found in dbus-service"
src = src.replace(old_list, new_list, 1)

old_verify_lookup = """        self._stop_active_worker()
        self.last_matched_slot = ''

        with self.io_lock:
            usr = self.user2record(user)"""

new_verify_lookup = """        self._stop_active_worker()
        self.last_matched_slot = ''

        try:
            with self.io_lock:
                usr = self.user2record(user)
        except usb_core.USBError:
            self._reopen_usb()
            with self.io_lock:
                usr = self.user2record(user)"""

assert src.count(old_verify_lookup) == 1, "Expected unique VerifyStart user2record lookup"
src = src.replace(old_verify_lookup, new_verify_lookup, 1)

old_verify_err = """            except usb_core.USBError as e:
                logging.exception(e)
                self.VerifyStatus('verify-no-match', True)
                loop.quit()"""

new_verify_err = """            except usb_core.USBError as e:
                logging.exception(e)
                self.VerifyStatus('verify-no-match', True)
                try:
                    self._reopen_usb()
                except Exception:
                    os._exit(1)"""

assert old_verify_err in src, "Anchor VerifyStart USBError handler not found"
src = src.replace(old_verify_err, new_verify_err, 1)

old_enroll_err = """            except usb_core.USBError as e:
                logging.exception(e)
                self.EnrollStatus('enroll-failed', True)
                loop.quit()"""

new_enroll_err = """            except usb_core.USBError as e:
                logging.exception(e)
                self.EnrollStatus('enroll-failed', True)
                try:
                    self._reopen_usb()
                except Exception:
                    os._exit(1)"""

assert old_enroll_err in src, "Anchor EnrollStart USBError handler not found"
src = src.replace(old_enroll_err, new_enroll_err, 1)

p.write_text(src)
print("Patched dbus-service cleanly")
PY
    python3 -m py_compile "$DBUS_SVC"
fi

systemctl restart python3-validity.service open-fprintd.service
echo "python3-validity & open-fprintd restarted cleanly"
