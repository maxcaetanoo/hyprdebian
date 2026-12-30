CC ?= gcc
PKG_CONFIG ?= pkg-config
WAYLAND_SCANNER ?= wayland-scanner
PORTABLE ?= 0

ifeq ($(PORTABLE),1)
ARCH_FLAGS ?= -march=x86-64
else
ARCH_FLAGS ?= -march=native
endif

CFLAGS ?= -O2 $(ARCH_FLAGS) -s -Wall -Wextra
BIN_DIR ?= $(HOME)/.local/bin
LIB_DIR ?= $(HOME)/.local/lib

WAYLAND_CFLAGS := $(shell $(PKG_CONFIG) --cflags wayland-client 2>/dev/null)
WAYLAND_LIBS   := $(shell $(PKG_CONFIG) --libs wayland-client 2>/dev/null || echo -lwayland-client)
SYSTEMD_CFLAGS := $(shell $(PKG_CONFIG) --cflags libsystemd 2>/dev/null)
SYSTEMD_LIBS   := $(shell $(PKG_CONFIG) --libs libsystemd 2>/dev/null || echo -lsystemd)
PNG_CFLAGS     := $(shell $(PKG_CONFIG) --cflags libpng 2>/dev/null)
PNG_LIBS       := $(shell $(PKG_CONFIG) --libs libpng 2>/dev/null || echo -lpng)
JPEG_CFLAGS    := $(shell $(PKG_CONFIG) --cflags libjpeg 2>/dev/null)
JPEG_LIBS      := $(shell $(PKG_CONFIG) --libs libjpeg 2>/dev/null || echo -ljpeg)
ZLIB_CFLAGS    := $(shell $(PKG_CONFIG) --cflags zlib 2>/dev/null)
ZLIB_LIBS      := $(shell $(PKG_CONFIG) --libs zlib 2>/dev/null || echo -lz)
PAM_CFLAGS     ?=
PAM_LIBS       ?= -lpam
PAM_MODULE     := $(LIB_DIR)/security/pam_qs_fprint.so

TARGETS = \
	$(BIN_DIR)/qs-battery \
	$(BIN_DIR)/qs-session \
	$(BIN_DIR)/qs-search \
	$(BIN_DIR)/qs-theme \
	$(BIN_DIR)/qs-control \
	$(BIN_DIR)/qs-brightness \
	$(BIN_DIR)/qs-wifi \
	$(BIN_DIR)/qs-bluetooth \
	$(BIN_DIR)/qs-audio \
	$(BIN_DIR)/qs-wallpaper \
	$(BIN_DIR)/qs-auth \
	$(BIN_DIR)/qs-polkit \
	$(BIN_DIR)/qs-timer \
	$(BIN_DIR)/qs-sddm \
	$(BIN_DIR)/qs-display \
	$(BIN_DIR)/qs-fontconfig \
	$(BIN_DIR)/qs-tray \
	$(BIN_DIR)/qs-windows \
	$(BIN_DIR)/qs-clipboard \
	$(BIN_DIR)/qs-media \
	$(BIN_DIR)/qs-sysmon \
	$(BIN_DIR)/qs-screen \
	$(BIN_DIR)/qs-games \
	$(BIN_DIR)/qs-calendar \
	$(BIN_DIR)/qs-colorpick \
	$(BIN_DIR)/qs-depth \
	$(LIB_DIR)/libmacfinder.so

all: $(BIN_DIR) $(LIB_DIR) $(TARGETS)

plugins:
	@$(MAKE) -C hyprbars

# Módulo PAM (senha ou digital em paralelo no terminal); instalação no sistema via install-pam-qs-fprint.sh (root)
pam: $(PAM_MODULE)

$(PAM_MODULE): pam_qs_fprint.c
	mkdir -p $(LIB_DIR)/security
	$(CC) $(CFLAGS) -fPIC -shared -fvisibility=hidden $(PAM_CFLAGS) $(SYSTEMD_CFLAGS) $< $(PAM_LIBS) $(SYSTEMD_LIBS) -o $@.tmp && mv -f $@.tmp $@

install: all plugins
	@if [ -f ../wal-theme ] && [ "$$(realpath ../wal-theme)" != "$$(realpath -m $(BIN_DIR)/wal-theme)" ]; then \
		install -m 0755 ../wal-theme $(BIN_DIR)/wal-theme; \
	fi
	@if [ -f ../dolphin ] && [ "$$(realpath ../dolphin)" != "$$(realpath -m $(BIN_DIR)/dolphin)" ]; then \
		install -m 0755 ../dolphin $(BIN_DIR)/dolphin; \
	fi
	@chmod +x $(BIN_DIR)/wal-theme $(BIN_DIR)/dolphin 2>/dev/null || true

check-deps:
	@echo "🔎 Verificando toolchain e bibliotecas de compilação..."
	@command -v $(CC) >/dev/null 2>&1 || { echo "❌ Compilador '$(CC)' não encontrado."; exit 1; }
	@command -v $(WAYLAND_SCANNER) >/dev/null 2>&1 || { echo "❌ '$(WAYLAND_SCANNER)' não encontrado."; exit 1; }
	@if command -v $(PKG_CONFIG) >/dev/null 2>&1; then \
		for lib in wayland-client libsystemd libpng libjpeg zlib; do \
			$(PKG_CONFIG) --exists $$lib || { echo "❌ Biblioteca pkg-config '$$lib' ausente."; exit 1; }; \
		done; \
	fi
	@echo "✅ Dependências de compilação OK ($(CC), $(WAYLAND_SCANNER), wayland-client, libsystemd, libpng, zlib)."

$(BIN_DIR):
	mkdir -p $(BIN_DIR)

$(LIB_DIR):
	mkdir -p $(LIB_DIR)

$(LIB_DIR)/libmacfinder.so: qs-macfinder.c qs-paths.h | $(LIB_DIR)
	$(CC) $(CFLAGS) -fPIC -shared $< -ldl -o $@.tmp && mv -f $@.tmp $@

$(BIN_DIR)/qs-battery: qs-battery.c qs-paths.h | $(BIN_DIR)
	$(CC) $(CFLAGS) $(SYSTEMD_CFLAGS) $< $(SYSTEMD_LIBS) -o $@.tmp && mv -f $@.tmp $@

$(BIN_DIR)/qs-session: qs-session.c qs-paths.h | $(BIN_DIR)
	$(CC) $(CFLAGS) $< -o $@.tmp && mv -f $@.tmp $@

$(BIN_DIR)/qs-search: qs-search.c qs-paths.h | $(BIN_DIR)
	$(CC) $(CFLAGS) $< -o $@.tmp && mv -f $@.tmp $@

$(BIN_DIR)/qs-theme: qs-theme.c qs-paths.h | $(BIN_DIR)
	$(CC) $(CFLAGS) $< -o $@.tmp && mv -f $@.tmp $@

$(BIN_DIR)/qs-control: qs-control.c qs-paths.h | $(BIN_DIR)
	$(CC) $(CFLAGS) $(SYSTEMD_CFLAGS) $< $(SYSTEMD_LIBS) -o $@.tmp && mv -f $@.tmp $@

$(BIN_DIR)/qs-wifi: qs-wifi.c | $(BIN_DIR)
	$(CC) $(CFLAGS) $< -o $@.tmp && mv -f $@.tmp $@

$(BIN_DIR)/qs-bluetooth: qs-bluetooth.c qs-paths.h | $(BIN_DIR)
	$(CC) $(CFLAGS) $(SYSTEMD_CFLAGS) $< $(SYSTEMD_LIBS) -o $@.tmp && mv -f $@.tmp $@

$(BIN_DIR)/qs-audio: qs-audio.c | $(BIN_DIR)
	$(CC) $(CFLAGS) $< -o $@.tmp && mv -f $@.tmp $@

$(BIN_DIR)/qs-wallpaper: qs-wallpaper.c qs-paths.h | $(BIN_DIR)
	$(CC) $(CFLAGS) $(JPEG_CFLAGS) $< $(JPEG_LIBS) -o $@.tmp && mv -f $@.tmp $@

$(BIN_DIR)/qs-auth: qs-auth.c | $(BIN_DIR)
	$(CC) $(CFLAGS) $(SYSTEMD_CFLAGS) $< -ldl $(SYSTEMD_LIBS) -o $@.tmp && mv -f $@.tmp $@

$(BIN_DIR)/qs-polkit: qs-polkit.c | $(BIN_DIR)
	$(CC) $(CFLAGS) $(SYSTEMD_CFLAGS) $< $(SYSTEMD_LIBS) -o $@.tmp && mv -f $@.tmp $@

$(BIN_DIR)/qs-timer: qs-timer.c qs-paths.h | $(BIN_DIR)
	$(CC) $(CFLAGS) $< -lm -o $@.tmp && mv -f $@.tmp $@
	ln -sf $(BIN_DIR)/qs-timer $(BIN_DIR)/timer

$(BIN_DIR)/qs-sddm: qs-sddm.c qs-paths.h | $(BIN_DIR)
	$(CC) $(CFLAGS) $< -o $@.tmp && mv -f $@.tmp $@

$(BIN_DIR)/qs-display: qs-display.c qs-paths.h | $(BIN_DIR)
	$(CC) $(CFLAGS) $< -o $@.tmp && mv -f $@.tmp $@

$(BIN_DIR)/qs-fontconfig: qs-fontconfig.c qs-paths.h | $(BIN_DIR)
	$(CC) $(CFLAGS) $< -o $@.tmp && mv -f $@.tmp $@

$(BIN_DIR)/qs-tray: qs-tray.c | $(BIN_DIR)
	$(CC) $(CFLAGS) $(SYSTEMD_CFLAGS) $< $(SYSTEMD_LIBS) -o $@.tmp && mv -f $@.tmp $@

$(BIN_DIR)/qs-windows: qs-windows.c qs-paths.h | $(BIN_DIR)
	$(CC) $(CFLAGS) $< -lm -o $@.tmp && mv -f $@.tmp $@

ext-data-control-v1-client-protocol.h: ext-data-control-v1.xml
	$(WAYLAND_SCANNER) client-header $< $@

ext-data-control-v1-protocol.c: ext-data-control-v1.xml
	$(WAYLAND_SCANNER) private-code $< $@

$(BIN_DIR)/qs-clipboard: qs-clipboard.c qs-paths.h ext-data-control-v1-protocol.c ext-data-control-v1-client-protocol.h | $(BIN_DIR)
	$(CC) $(CFLAGS) $(WAYLAND_CFLAGS) $(ZLIB_CFLAGS) -I. qs-clipboard.c ext-data-control-v1-protocol.c $(WAYLAND_LIBS) $(ZLIB_LIBS) -o $@.tmp && mv -f $@.tmp $@

$(BIN_DIR)/qs-media: qs-media.c qs-paths.h | $(BIN_DIR)
	$(CC) $(CFLAGS) $(SYSTEMD_CFLAGS) $< $(SYSTEMD_LIBS) -o $@.tmp && mv -f $@.tmp $@

$(BIN_DIR)/qs-sysmon: qs-sysmon.c | $(BIN_DIR)
	$(CC) $(CFLAGS) $< -ldl -o $@.tmp && mv -f $@.tmp $@

hyprland-toplevel-export-v1-client-protocol.h: hyprland-toplevel-export-v1.xml
	$(WAYLAND_SCANNER) client-header $< $@

hyprland-toplevel-export-v1-protocol.c: hyprland-toplevel-export-v1.xml
	$(WAYLAND_SCANNER) private-code $< $@

$(BIN_DIR)/qs-screen: qs-screen.c qs-paths.h hyprland-toplevel-export-v1-protocol.c hyprland-toplevel-export-v1-client-protocol.h | $(BIN_DIR)
	$(CC) $(CFLAGS) $(WAYLAND_CFLAGS) $(PNG_CFLAGS) -I. qs-screen.c hyprland-toplevel-export-v1-protocol.c $(WAYLAND_LIBS) $(PNG_LIBS) -o $@.tmp && mv -f $@.tmp $@

$(BIN_DIR)/qs-games: qs-games.c qs-paths.h | $(BIN_DIR)
	$(CC) $(CFLAGS) $< -o $@.tmp && mv -f $@.tmp $@

$(BIN_DIR)/qs-calendar: qs-calendar.c qs-paths.h | $(BIN_DIR)
	$(CC) $(CFLAGS) $< -o $@.tmp && mv -f $@.tmp $@

$(BIN_DIR)/qs-colorpick: qs-colorpick.c qs-paths.h | $(BIN_DIR)
	$(CC) $(CFLAGS) $< -o $@.tmp && mv -f $@.tmp $@

$(BIN_DIR)/qs-depth: qs-depth.c qs-paths.h onnxruntime/onnxruntime_c_api.h onnxruntime/onnxruntime_ep_c_api.h | $(BIN_DIR)
	$(CC) $(CFLAGS) $(PNG_CFLAGS) -I. qs-depth.c $(PNG_LIBS) -ljpeg -lwebp -lm -ldl -o $@.tmp && mv -f $@.tmp $@

hyprland-ctm-control-v1-client-protocol.h: hyprland-ctm-control-v1.xml
	$(WAYLAND_SCANNER) client-header $< $@

hyprland-ctm-control-v1-protocol.c: hyprland-ctm-control-v1.xml
	$(WAYLAND_SCANNER) private-code $< $@

$(BIN_DIR)/qs-brightness: qs-brightness.c qs-paths.h hyprland-ctm-control-v1-protocol.c hyprland-ctm-control-v1-client-protocol.h | $(BIN_DIR)
	$(CC) $(CFLAGS) $(WAYLAND_CFLAGS) -I. qs-brightness.c hyprland-ctm-control-v1-protocol.c $(WAYLAND_LIBS) -lm -o $@.tmp && mv -f $@.tmp $@

clean:
	rm -f $(TARGETS) $(BIN_DIR)/timer \
		ext-data-control-v1-client-protocol.h ext-data-control-v1-protocol.c \
		hyprland-toplevel-export-v1-client-protocol.h hyprland-toplevel-export-v1-protocol.c \
		hyprland-ctm-control-v1-client-protocol.h hyprland-ctm-control-v1-protocol.c

.PHONY: all plugins pam install check-deps clean
