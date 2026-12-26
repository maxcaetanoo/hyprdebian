#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>
#include <dirent.h>
#include <sys/stat.h>
#include <unistd.h>
#include "qs-paths.h"

#define MAX_THEMES 512

typedef struct {
    char name[64];
    char bg[16];
    char fg[16];
    char c1[16];
    char c2[16];
    char c3[16];
    char c4[16];
    char c5[16];
    char c6[16];
} ThemeItem;

static const char *CURATED_DARK[] = {
    "catppuccin-mocha",
    "base16-nord",
    "tokyonight-night",
    "rose-pine",
    "dracula",
    "base16-gruvbox-dark-medium",
    "base16-onedark",
    "base16-monokai",
    NULL
};

static const char *CURATED_LIGHT[] = {
    "catppuccin-latte",
    "tokyonight-day",
    "rose-pine-dawn",
    "base16-solarized",
    "base16-github",
    "base16-one",
    NULL
};

static void extract_color(const char *buf, const char *key, char *out, size_t out_sz, const char *def_val) {
    char search_pattern[64];
    snprintf(search_pattern, sizeof(search_pattern), "\"%s\"", key);
    const char *pos = strstr(buf, search_pattern);
    if (!pos) {
        snprintf(out, out_sz, "%s", def_val);
        return;
    }
    pos += strlen(search_pattern);
    while (*pos && (*pos == ' ' || *pos == ':' || *pos == '\t' || *pos == '\r' || *pos == '\n')) pos++;
    if (*pos == '"') {
        pos++;
        size_t i = 0;
        while (*pos && *pos != '"' && i < out_sz - 1) {
            out[i++] = *pos++;
        }
        out[i] = '\0';
    } else {
        snprintf(out, out_sz, "%s", def_val);
    }
}

static int compare_themes(const void *a, const void *b) {
    const ThemeItem *ta = (const ThemeItem *)a;
    const ThemeItem *tb = (const ThemeItem *)b;
    return strcmp(ta->name, tb->name);
}

static int is_curated(const char *name, const char **curated_list) {
    for (int i = 0; curated_list[i] != NULL; i++) {
        if (strcmp(name, curated_list[i]) == 0) return 1;
    }
    return 0;
}

static void print_colors_json(const char *home) {
    char path[512];
    snprintf(path, sizeof(path), "%s/.cache/wal/colors.json", home);

    FILE *f = fopen(path, "r");
    if (!f) {
        printf("{}\n");
        return;
    }

    int c;
    int in_string = 0;
    int escape = 0;

    while ((c = fgetc(f)) != EOF) {
        if (escape) {
            putchar(c);
            escape = 0;
            continue;
        }

        if (c == '\\' && in_string) {
            putchar(c);
            escape = 1;
            continue;
        }

        if (c == '"') {
            in_string = !in_string;
            putchar(c);
            continue;
        }

        if (!in_string && isspace((unsigned char)c)) {
            continue;
        }

        putchar(c);
    }
    putchar('\n');
    fclose(f);
}

static void read_file_string(const char *path, char *out, size_t out_sz, const char *def_val) {
    FILE *f = fopen(path, "r");
    if (!f) {
        snprintf(out, out_sz, "%s", def_val);
        return;
    }
    if (fgets(out, out_sz, f)) {
        size_t len = strlen(out);
        while (len > 0 && (out[len - 1] == '\n' || out[len - 1] == '\r' || out[len - 1] == ' ')) {
            out[--len] = '\0';
        }
    } else {
        snprintf(out, out_sz, "%s", def_val);
    }
    fclose(f);
}

static int scan_directory_themes(const char *dir, ThemeItem *items, int count, int max_count) {
    DIR *d = opendir(dir);
    if (!d) return count;

    struct dirent *de;
    while ((de = readdir(d)) != NULL && count < max_count) {
        size_t len = strlen(de->d_name);
        if (len < 6 || strcmp(de->d_name + len - 5, ".json") != 0) continue;

        size_t name_len = len - 5;
        char name[64];
        if (name_len >= sizeof(name)) name_len = sizeof(name) - 1;
        memcpy(name, de->d_name, name_len);
        name[name_len] = '\0';

        // Evita duplicatas se já adicionado (ex.: sobrescrita de usuário)
        int duplicate = 0;
        for (int i = 0; i < count; i++) {
            if (strcmp(items[i].name, name) == 0) {
                duplicate = 1;
                break;
            }
        }
        if (duplicate) continue;

        char path[512];
        snprintf(path, sizeof(path), "%s/%s", dir, de->d_name);

        FILE *f = fopen(path, "r");
        if (!f) continue;
        char buf[2048];
        size_t n = fread(buf, 1, sizeof(buf) - 1, f);
        buf[n] = '\0';
        fclose(f);

        strncpy(items[count].name, name, sizeof(items[count].name) - 1);
        items[count].name[sizeof(items[count].name) - 1] = '\0';

        extract_color(buf, "background", items[count].bg, sizeof(items[count].bg), "#1e1e2e");
        extract_color(buf, "foreground", items[count].fg, sizeof(items[count].fg), "#cdd6f4");
        extract_color(buf, "color1", items[count].c1, sizeof(items[count].c1), "#f38ba8");
        extract_color(buf, "color2", items[count].c2, sizeof(items[count].c2), "#a6e3a1");
        extract_color(buf, "color3", items[count].c3, sizeof(items[count].c3), "#f9e2af");
        extract_color(buf, "color4", items[count].c4, sizeof(items[count].c4), "#89b4fa");
        extract_color(buf, "color5", items[count].c5, sizeof(items[count].c5), "#f5c2e7");
        extract_color(buf, "color6", items[count].c6, sizeof(items[count].c6), "#94e2d5");

        count++;
    }
    closedir(d);
    return count;
}

static void load_wallpaper_theme_item(const char *home, int is_active, ThemeItem *wp_item) {
    memset(wp_item, 0, sizeof(*wp_item));
    strncpy(wp_item->name, "wallpaper", sizeof(wp_item->name) - 1);

    char buf[4096] = {0};
    int loaded = 0;

    if (is_active) {
        char path[512];
        snprintf(path, sizeof(path), "%s/.cache/wal/colors.json", home);
        FILE *f = fopen(path, "r");
        if (f) {
            size_t n = fread(buf, 1, sizeof(buf) - 1, f);
            buf[n] = '\0';
            fclose(f);
            loaded = 1;
        }
    } else {
        char path[512];
        snprintf(path, sizeof(path), "%s/.cache/quickshell/wallpaper_colors.json", home);
        FILE *f = fopen(path, "r");
        if (f) {
            size_t n = fread(buf, 1, sizeof(buf) - 1, f);
            buf[n] = '\0';
            fclose(f);
            loaded = 1;
        } else {
            snprintf(path, sizeof(path), "%s/.cache/wal/colors.json", home);
            f = fopen(path, "r");
            if (f) {
                size_t n = fread(buf, 1, sizeof(buf) - 1, f);
                buf[n] = '\0';
                fclose(f);
                loaded = 1;
            }
        }
    }

    if (loaded && buf[0]) {
        extract_color(buf, "background", wp_item->bg, sizeof(wp_item->bg), "#1e1e2e");
        extract_color(buf, "foreground", wp_item->fg, sizeof(wp_item->fg), "#cdd6f4");
        extract_color(buf, "color1", wp_item->c1, sizeof(wp_item->c1), "#f38ba8");
        extract_color(buf, "color2", wp_item->c2, sizeof(wp_item->c2), "#a6e3a1");
        extract_color(buf, "color3", wp_item->c3, sizeof(wp_item->c3), "#f9e2af");
        extract_color(buf, "color4", wp_item->c4, sizeof(wp_item->c4), "#89b4fa");
        extract_color(buf, "color5", wp_item->c5, sizeof(wp_item->c5), "#f5c2e7");
        extract_color(buf, "color6", wp_item->c6, sizeof(wp_item->c6), "#94e2d5");
    } else {
        strncpy(wp_item->bg, "#1a1b26", sizeof(wp_item->bg) - 1);
        strncpy(wp_item->fg, "#c0caf5", sizeof(wp_item->fg) - 1);
        strncpy(wp_item->c1, "#f7768e", sizeof(wp_item->c1) - 1);
        strncpy(wp_item->c2, "#9ece6a", sizeof(wp_item->c2) - 1);
        strncpy(wp_item->c3, "#e0af68", sizeof(wp_item->c3) - 1);
        strncpy(wp_item->c4, "#7aa2f7", sizeof(wp_item->c4) - 1);
        strncpy(wp_item->c5, "#bb9af7", sizeof(wp_item->c5) - 1);
        strncpy(wp_item->c6, "#7dcfff", sizeof(wp_item->c6) - 1);
    }
}

typedef struct {
    const char *id;
    const char *label;
    const char *dark_theme;
    const char *light_theme;
    const char *preview_rel;
} IconFamily;

static const IconFamily ICON_FAMILIES[] = {
    { "papirus",  "Papirus",  "Papirus-Dark",    "Papirus-Light",    "48x48/apps/firefox.svg" },
    { "whitesur", "WhiteSur", "WhiteSur-dark",   "WhiteSur-light",   "apps/scalable/firefox.svg" },
    { "slot",     "Slot",     "Slot-Dark-Icons", "Slot-Light-Icons", "apps/48/firefox.svg" },
    { NULL, NULL, NULL, NULL, NULL }
};

typedef struct {
    const char *id;
    const char *label;
    const char *dark_theme;
    const char *light_theme;
} CursorFamily;

static const CursorFamily CURSOR_FAMILIES[] = {
    { "bibata-modern",   "Bibata Modern",   "Bibata-Modern-Ice",   "Bibata-Modern-Classic" },
    { "macos",           "macOS",           "macOS-White",         "macOS" },
    { "bibata-original", "Bibata Original", "Bibata-Original-Ice", "Bibata-Original-Classic" },
    { NULL, NULL, NULL, NULL }
};

static int icon_theme_exists(const char *home, const char *theme_name) {
    char p[512];
    snprintf(p, sizeof(p), "%s/.local/share/icons/%s/index.theme", home, theme_name);
    if (access(p, R_OK) == 0) return 1;
    snprintf(p, sizeof(p), "/usr/share/icons/%s/index.theme", theme_name);
    return (access(p, R_OK) == 0);
}

static int cursor_theme_exists(const char *home, const char *theme_name) {
    char p[512];
    struct stat st;
    snprintf(p, sizeof(p), "%s/.local/share/icons/%s/cursors", home, theme_name);
    if (stat(p, &st) == 0 && S_ISDIR(st.st_mode)) return 1;
    snprintf(p, sizeof(p), "/usr/share/icons/%s/cursors", theme_name);
    return (stat(p, &st) == 0 && S_ISDIR(st.st_mode));
}

static const IconFamily *find_icon_family(const char *id) {
    if (!id || id[0] == '\0') return NULL;
    for (int i = 0; ICON_FAMILIES[i].id != NULL; i++) {
        if (strcmp(ICON_FAMILIES[i].id, id) == 0) return &ICON_FAMILIES[i];
    }
    return NULL;
}

static const CursorFamily *find_cursor_family(const char *id) {
    if (!id || id[0] == '\0') return NULL;
    for (int i = 0; CURSOR_FAMILIES[i].id != NULL; i++) {
        if (strcmp(CURSOR_FAMILIES[i].id, id) == 0) return &CURSOR_FAMILIES[i];
    }
    return NULL;
}

static void read_active_mode(const char *home, char *mode, size_t mode_sz) {
    char mode_path[512];
    snprintf(mode_path, sizeof(mode_path), "%s/.cache/quickshell/mode", home);
    read_file_string(mode_path, mode, mode_sz, "");
    if (mode[0] == '\0') {
        snprintf(mode_path, sizeof(mode_path), "%s/.cache/wal/current_mode", home);
        read_file_string(mode_path, mode, mode_sz, "dark");
    }
    if (strcmp(mode, "light") != 0 && strcmp(mode, "dark") != 0) {
        snprintf(mode, mode_sz, "dark");
    }
}

static const IconFamily *resolve_current_icon_family(const char *home) {
    char fam_id[64] = {0};
    char path[512];
    snprintf(path, sizeof(path), "%s/.cache/quickshell/icon_family", home);
    read_file_string(path, fam_id, sizeof(fam_id), "slot");
    const IconFamily *f = find_icon_family(fam_id);
    if (f && icon_theme_exists(home, f->dark_theme)) return f;
    for (int i = 0; ICON_FAMILIES[i].id != NULL; i++) {
        if (icon_theme_exists(home, ICON_FAMILIES[i].dark_theme)) return &ICON_FAMILIES[i];
    }
    return &ICON_FAMILIES[2];
}

static const CursorFamily *resolve_current_cursor_family(const char *home) {
    char fam_id[64] = {0};
    char path[512];
    snprintf(path, sizeof(path), "%s/.cache/quickshell/cursor_family", home);
    read_file_string(path, fam_id, sizeof(fam_id), "bibata-modern");
    const CursorFamily *f = find_cursor_family(fam_id);
    if (f && cursor_theme_exists(home, f->dark_theme) && cursor_theme_exists(home, f->light_theme)) return f;
    for (int i = 0; CURSOR_FAMILIES[i].id != NULL; i++) {
        if (cursor_theme_exists(home, CURSOR_FAMILIES[i].dark_theme)
            && cursor_theme_exists(home, CURSOR_FAMILIES[i].light_theme)) {
            return &CURSOR_FAMILIES[i];
        }
    }
    return &CURSOR_FAMILIES[0];
}

static void resolve_icon_preview(const char *home, const IconFamily *fam, int is_light, char *out, size_t out_sz) {
    out[0] = '\0';
    const char *theme = is_light ? fam->light_theme : fam->dark_theme;
    const char *bases[2] = { theme, (strcmp(fam->id, "papirus") == 0 ? "Papirus" : (strcmp(fam->id, "whitesur") == 0 ? "WhiteSur" : fam->dark_theme)) };
    const char *rels[3] = { fam->preview_rel, "48x48/places/folder.svg", "places/scalable/folder.svg" };

    for (int b = 0; b < 2; b++) {
        for (int r = 0; r < 3; r++) {
            char cand[512];
            snprintf(cand, sizeof(cand), "%s/.local/share/icons/%s/%s", home, bases[b], rels[r]);
            if (access(cand, R_OK) == 0) {
                snprintf(out, out_sz, "%s", cand);
                return;
            }
        }
    }
}

static void write_gtk_and_default_configs(const char *home, int is_light, const char *icon_theme, const char *cursor_theme) {
    char dir[512];
    char path[600];
    int prefer_dark = is_light ? 0 : 1;

    snprintf(dir, sizeof(dir), "%s/.config/gtk-3.0", home);
    mkdir(dir, 0755);
    snprintf(path, sizeof(path), "%s/settings.ini", dir);
    FILE *f = fopen(path, "w");
    if (f) {
        fprintf(f, "[Settings]\ngtk-icon-theme-name=%s\ngtk-cursor-theme-name=%s\ngtk-cursor-theme-size=24\ngtk-application-prefer-dark-theme=%d\ngtk-decoration-layout=:\n",
                icon_theme, cursor_theme, prefer_dark);
        fclose(f);
    }

    snprintf(dir, sizeof(dir), "%s/.config/gtk-4.0", home);
    mkdir(dir, 0755);
    snprintf(path, sizeof(path), "%s/settings.ini", dir);
    f = fopen(path, "w");
    if (f) {
        fprintf(f, "[Settings]\ngtk-icon-theme-name=%s\ngtk-cursor-theme-name=%s\ngtk-cursor-theme-size=24\ngtk-application-prefer-dark-theme=%d\ngtk-decoration-layout=:\n",
                icon_theme, cursor_theme, prefer_dark);
        fclose(f);
    }

    snprintf(path, sizeof(path), "%s/.gtkrc-2.0", home);
    f = fopen(path, "w");
    if (f) {
        fprintf(f, "gtk-icon-theme-name=\"%s\"\ngtk-cursor-theme-name=\"%s\"\ngtk-cursor-theme-size=24\n",
                icon_theme, cursor_theme);
        fclose(f);
    }

    snprintf(dir, sizeof(dir), "%s/.local/share/icons/default", home);
    mkdir(dir, 0755);
    snprintf(path, sizeof(path), "%s/index.theme", dir);
    f = fopen(path, "w");
    if (f) {
        fprintf(f, "[Icon Theme]\nName=Default\nComment=Default Cursor Theme\nInherits=%s\n", cursor_theme);
        fclose(f);
    }
}

static void apply_icon_family_live(const char *home, const IconFamily *fam) {
    char cache_dir[512];
    snprintf(cache_dir, sizeof(cache_dir), "%s/.cache/quickshell", home);
    mkdir(cache_dir, 0755);

    char path[600];
    snprintf(path, sizeof(path), "%s/icon_family", cache_dir);
    FILE *f = fopen(path, "w");
    if (f) {
        fprintf(f, "%s\n", fam->id);
        fclose(f);
    }

    char mode[32];
    read_active_mode(home, mode, sizeof(mode));
    int is_light = (strcmp(mode, "light") == 0);
    const char *icon_theme = is_light ? fam->light_theme : fam->dark_theme;
    const CursorFamily *cfam = resolve_current_cursor_family(home);
    const char *cursor_theme = is_light ? cfam->light_theme : cfam->dark_theme;

    write_gtk_and_default_configs(home, is_light, icon_theme, cursor_theme);

    char cmd[2048];
    snprintf(cmd, sizeof(cmd),
        "("
        "command -v kwriteconfig6 >/dev/null 2>&1 && kwriteconfig6 --file kdeglobals --group Icons --key Theme '%s' 2>/dev/null || true; "
        "command -v gsettings >/dev/null 2>&1 && gsettings set org.gnome.desktop.interface icon-theme '%s' 2>/dev/null || true; "
        "command -v gdbus >/dev/null 2>&1 && gdbus emit --session --object-path /kdeglobals --signal org.kde.kconfig.notify.ConfigChanged \"{'Icons': @aay [b'Theme']}\" 2>/dev/null || true; "
        "command -v dbus-send >/dev/null 2>&1 && dbus-send --type=signal /KGlobalSettings org.kde.KGlobalSettings.notifyChange int32:0 int32:0 2>/dev/null || true; "
        "command -v dbus-send >/dev/null 2>&1 && dbus-send --type=signal /KIconLoader org.kde.KIconLoader.iconChanged int32:0 2>/dev/null || true; "
        "command -v busctl >/dev/null 2>&1 && for svc in $(busctl --user list 2>/dev/null | awk '$1 ~ /^org\\.kde\\.dolphin-/ {print $1}'); do busctl --user call \"$svc\" /dolphin/Dolphin_1/actions/view_redisplay org.qtproject.Qt.QAction trigger 2>/dev/null || true; done; "
        "command -v kbuildsycoca6 >/dev/null 2>&1 && kbuildsycoca6 --noincremental 2>/dev/null || true; "
        "command -v hyprctl >/dev/null 2>&1 && [ -n \"$HYPRLAND_INSTANCE_SIGNATURE\" ] && hyprctl reload 2>/dev/null || true; "
        "quickshell ipc call theme setIcons '%s' '%s' 2>/dev/null || true"
        ") >/dev/null 2>&1 &",
        icon_theme, icon_theme, fam->id, icon_theme);
    int r = system(cmd);
    (void)r;

    printf("{\"success\":true,\"icon_family\":\"%s\",\"active_icon_theme\":\"%s\"}\n", fam->id, icon_theme);
}

static void apply_cursor_family_live(const char *home, const CursorFamily *fam) {
    char cache_dir[512];
    snprintf(cache_dir, sizeof(cache_dir), "%s/.cache/quickshell", home);
    mkdir(cache_dir, 0755);

    char path[600];
    snprintf(path, sizeof(path), "%s/cursor_family", cache_dir);
    FILE *f = fopen(path, "w");
    if (f) {
        fprintf(f, "%s\n", fam->id);
        fclose(f);
    }

    char mode[32];
    read_active_mode(home, mode, sizeof(mode));
    int is_light = (strcmp(mode, "light") == 0);
    const char *cursor_theme = is_light ? fam->light_theme : fam->dark_theme;
    const IconFamily *ifam = resolve_current_icon_family(home);
    const char *icon_theme = is_light ? ifam->light_theme : ifam->dark_theme;

    write_gtk_and_default_configs(home, is_light, icon_theme, cursor_theme);

    // Aplicação instantânea síncrona no compositor Hyprland (mudança visível em tempo real)
    char live_cmd[512];
    snprintf(live_cmd, sizeof(live_cmd), "hyprctl setcursor '%s' 24 >/dev/null 2>&1 || true", cursor_theme);
    int r1 = system(live_cmd);
    (void)r1;

    char cmd[2048];
    snprintf(cmd, sizeof(cmd),
        "("
        "command -v kwriteconfig6 >/dev/null 2>&1 && kwriteconfig6 --file kdeglobals --group Mouse --key cursorTheme '%s' 2>/dev/null && kwriteconfig6 --file kdeglobals --group Mouse --key cursorSize 24 2>/dev/null || true; "
        "command -v gsettings >/dev/null 2>&1 && gsettings set org.gnome.desktop.interface cursor-theme '%s' 2>/dev/null && gsettings set org.gnome.desktop.interface cursor-size 24 2>/dev/null || true; "
        "command -v dbus-update-activation-environment >/dev/null 2>&1 && dbus-update-activation-environment --systemd XCURSOR_THEME='%s' HYPRCURSOR_THEME='%s' XCURSOR_SIZE=24 HYPRCURSOR_SIZE=24 2>/dev/null || true; "
        "quickshell ipc call theme setCursor '%s' '%s' 2>/dev/null || true; "
        "command -v qs-sddm >/dev/null 2>&1 && qs-sddm sync 2>/dev/null || true"
        ") >/dev/null 2>&1 &",
        cursor_theme, cursor_theme, cursor_theme, cursor_theme, fam->id, cursor_theme);
    int r2 = system(cmd);
    (void)r2;

    printf("{\"success\":true,\"cursor_family\":\"%s\",\"active_cursor_theme\":\"%s\"}\n", fam->id, cursor_theme);
}

static void print_appearance_json(const char *home) {
    char mode[32];
    read_active_mode(home, mode, sizeof(mode));
    int is_light = (strcmp(mode, "light") == 0);
    const IconFamily *ifam = resolve_current_icon_family(home);
    const CursorFamily *cfam = resolve_current_cursor_family(home);
    const char *icon_theme = is_light ? ifam->light_theme : ifam->dark_theme;
    const char *cursor_theme = is_light ? cfam->light_theme : cfam->dark_theme;

    printf("{\"mode\":\"%s\",\"icon_family\":\"%s\",\"active_icon_theme\":\"%s\",\"cursor_family\":\"%s\",\"active_cursor_theme\":\"%s\"}\n",
           mode, ifam->id, icon_theme, cfam->id, cursor_theme);
}

static void print_status_json(const char *home) {
    char mode[32];
    read_active_mode(home, mode, sizeof(mode));

    char active[64];
    char active_path[512];
    snprintf(active_path, sizeof(active_path), "%s/.cache/quickshell/theme", home);
    read_file_string(active_path, active, sizeof(active), "");
    if (active[0] == '\0') {
        snprintf(active_path, sizeof(active_path), "%s/.cache/wal/active_theme_name", home);
        read_file_string(active_path, active, sizeof(active), "catppuccin-mocha");
    }

    int is_light = (strcmp(mode, "light") == 0);
    const char *bri = is_light ? "light" : "dark";

    // 1. Diretórios de temas: Usuário tem precedência sobre o módulo
    char user_dir[512];
    snprintf(user_dir, sizeof(user_dir), "%s/.config/wal/colorschemes/%s", home, bri);

    char module_dir[512];
    snprintf(module_dir, sizeof(module_dir), "%s/.local/lib/python3.14/site-packages/pywal/colorschemes/%s", home, bri);

    ThemeItem raw_items[MAX_THEMES];
    int count = 0;
    count = scan_directory_themes(user_dir, raw_items, count, MAX_THEMES);
    count = scan_directory_themes(module_dir, raw_items, count, MAX_THEMES);

    // Fallback se python3.14 não for o caminho correto
    if (count == 0) {
        count = scan_directory_themes("/usr/lib/python3/dist-packages/pywal/colorschemes/dark", raw_items, count, MAX_THEMES);
    }

    // 2. Ordenação inteligente:
    //    a) Tema atual no topo
    //    b) Tema "wallpaper" logo no topo
    //    c) Temas curados populares
    //    d) Todos os outros temas em ordem alfabética
    const char **curated = is_light ? CURATED_LIGHT : CURATED_DARK;

    ThemeItem wp_item;
    int is_wp_active = (strcmp(active, "wallpaper") == 0);
    load_wallpaper_theme_item(home, is_wp_active, &wp_item);

    ThemeItem ordered[MAX_THEMES];
    int o_count = 0;

    // a) Tema ativo
    if (is_wp_active) {
        ordered[o_count++] = wp_item;
    } else {
        for (int i = 0; i < count; i++) {
            if (strcmp(raw_items[i].name, active) == 0) {
                ordered[o_count++] = raw_items[i];
                break;
            }
        }
        // b) Se "wallpaper" não for o ativo, fica no topo dos temas selecionáveis
        ordered[o_count++] = wp_item;
    }

    // c) Temas curados
    for (int c = 0; curated[c] != NULL && o_count < MAX_THEMES; c++) {
        if (strcmp(curated[c], active) == 0) continue;
        for (int i = 0; i < count; i++) {
            if (strcmp(raw_items[i].name, curated[c]) == 0) {
                ordered[o_count++] = raw_items[i];
                break;
            }
        }
    }

    // d) Restante em ordem alfabética
    ThemeItem rest[MAX_THEMES];
    int r_count = 0;
    for (int i = 0; i < count; i++) {
        if (strcmp(raw_items[i].name, active) == 0) continue;
        if (strcmp(raw_items[i].name, "wallpaper") == 0) continue;
        if (is_curated(raw_items[i].name, curated)) continue;
        rest[r_count++] = raw_items[i];
    }
    qsort(rest, r_count, sizeof(ThemeItem), compare_themes);

    for (int i = 0; i < r_count && o_count < MAX_THEMES; i++) {
        ordered[o_count++] = rest[i];
    }

    char accent_key[32];
    char accent_path[512];
    snprintf(accent_path, sizeof(accent_path), "%s/.cache/quickshell/accent", home);
    read_file_string(accent_path, accent_key, sizeof(accent_key), "color4");
    if (accent_key[0] == '\0') snprintf(accent_key, sizeof(accent_key), "color4");

    const IconFamily *active_ifam = resolve_current_icon_family(home);
    const CursorFamily *active_cfam = resolve_current_cursor_family(home);
    const char *active_icon_theme = is_light ? active_ifam->light_theme : active_ifam->dark_theme;
    const char *active_cursor_theme = is_light ? active_cfam->light_theme : active_cfam->dark_theme;

    // 3. Montar JSON unificado em uma única linha
    printf("{\"mode\":\"%s\",\"active_theme\":\"%s\",\"accent_key\":\"%s\","
           "\"icon_family\":\"%s\",\"active_icon_theme\":\"%s\","
           "\"cursor_family\":\"%s\",\"active_cursor_theme\":\"%s\","
           "\"icon_themes\":[",
           mode, active, accent_key,
           active_ifam->id, active_icon_theme,
           active_cfam->id, active_cursor_theme);

    int first_icon = 1;
    for (int i = 0; ICON_FAMILIES[i].id != NULL; i++) {
        if (!icon_theme_exists(home, ICON_FAMILIES[i].dark_theme)) continue;
        char prev_path[512] = {0};
        resolve_icon_preview(home, &ICON_FAMILIES[i], is_light, prev_path, sizeof(prev_path));
        if (!first_icon) printf(",");
        first_icon = 0;
        printf("{\"id\":\"%s\",\"label\":\"%s\",\"dark\":\"%s\",\"light\":\"%s\",\"preview\":\"%s\"}",
               ICON_FAMILIES[i].id, ICON_FAMILIES[i].label,
               ICON_FAMILIES[i].dark_theme, ICON_FAMILIES[i].light_theme,
               prev_path);
    }

    printf("],\"cursor_themes\":[");
    int first_cur = 1;
    for (int i = 0; CURSOR_FAMILIES[i].id != NULL; i++) {
        if (!cursor_theme_exists(home, CURSOR_FAMILIES[i].dark_theme)
            || !cursor_theme_exists(home, CURSOR_FAMILIES[i].light_theme)) continue;
        if (!first_cur) printf(",");
        first_cur = 0;
        printf("{\"id\":\"%s\",\"label\":\"%s\",\"dark\":\"%s\",\"light\":\"%s\"}",
               CURSOR_FAMILIES[i].id, CURSOR_FAMILIES[i].label,
               CURSOR_FAMILIES[i].dark_theme, CURSOR_FAMILIES[i].light_theme);
    }

    printf("],\"themes\":[");
    for (int i = 0; i < o_count; i++) {
        if (i > 0) printf(",");
        printf("{\"name\":\"%s\",\"colors\":[\"%s\",\"%s\",\"%s\",\"%s\",\"%s\",\"%s\",\"%s\",\"%s\"]}",
               ordered[i].name,
               ordered[i].bg, ordered[i].fg,
               ordered[i].c1, ordered[i].c2, ordered[i].c3,
               ordered[i].c4, ordered[i].c5, ordered[i].c6);
    }
    printf("]}\n");
}

int main(int argc, char *argv[]) {
    const char *home = qs_get_home();

    // 1. Se nenhum argumento for passado: emite ~/.cache/wal/colors.json (Compatibilidade retroativa)
    if (argc <= 1) {
        print_colors_json(home);
        return 0;
    }

    // 2. Subcomando 'status': status completo do tema e lista formatada
    if (strcmp(argv[1], "status") == 0 || strcmp(argv[1], "list") == 0) {
        print_status_json(home);
        return 0;
    }

    // 3. Subcomando 'toggle': alternar modo claro / escuro
    if (strcmp(argv[1], "toggle") == 0) {
        char cmd[512];
        snprintf(cmd, sizeof(cmd), "%s/.local/bin/wal-theme toggle >/dev/null 2>&1 &", home);
        int r = system(cmd);
        (void)r;
        return 0;
    }

    // 4. Subcomando 'set <nome> [mode]': definir tema específico
    if (strcmp(argv[1], "set") == 0 && argc >= 3) {
        const char *theme_name = argv[2];
        char mode[32] = "dark";
        if (argc >= 4) {
            snprintf(mode, sizeof(mode), "%s", argv[3]);
        } else {
            char mode_path[512];
            snprintf(mode_path, sizeof(mode_path), "%s/.cache/quickshell/mode", home);
            read_file_string(mode_path, mode, sizeof(mode), "");
            if (mode[0] == '\0') {
                snprintf(mode_path, sizeof(mode_path), "%s/.cache/wal/current_mode", home);
                read_file_string(mode_path, mode, sizeof(mode), "dark");
            }
        }

        // Persiste imediatamente em cache centralizado (~/.cache/quickshell/)
        char theme_path[512];
        snprintf(theme_path, sizeof(theme_path), "%s/.cache/quickshell/theme", home);
        FILE *tf = fopen(theme_path, "w");
        if (tf) {
            fprintf(tf, "%s\n", theme_name);
            fclose(tf);
        }

        char mode_file[512];
        snprintf(mode_file, sizeof(mode_file), "%s/.cache/quickshell/mode", home);
        FILE *mf = fopen(mode_file, "w");
        if (mf) {
            fprintf(mf, "%s\n", mode);
            fclose(mf);
        }

        char cmd[512];
        snprintf(cmd, sizeof(cmd), "%s/.local/bin/wal-theme %s '%s' >/dev/null 2>&1 &", home, mode, theme_name);
        int r = system(cmd);
        (void)r;
        return 0;
    }

    // 5. Subcomando 'restore': restaurar tema salvo em cache
    if (strcmp(argv[1], "restore") == 0) {
        char theme[64] = "catppuccin-mocha";
        char theme_path[512];
        snprintf(theme_path, sizeof(theme_path), "%s/.cache/quickshell/theme", home);
        read_file_string(theme_path, theme, sizeof(theme), "");
        if (theme[0] == '\0') {
            snprintf(theme_path, sizeof(theme_path), "%s/.cache/wal/active_theme_name", home);
            read_file_string(theme_path, theme, sizeof(theme), "catppuccin-mocha");
        }

        char mode[32] = "dark";
        char mode_path[512];
        snprintf(mode_path, sizeof(mode_path), "%s/.cache/quickshell/mode", home);
        read_file_string(mode_path, mode, sizeof(mode), "");
        if (mode[0] == '\0') {
            snprintf(mode_path, sizeof(mode_path), "%s/.cache/wal/current_mode", home);
            read_file_string(mode_path, mode, sizeof(mode), "dark");
        }

        char cmd[512];
        snprintf(cmd, sizeof(cmd), "%s/.local/bin/wal-theme %s '%s' >/dev/null 2>&1 &", home, mode, theme);
        int r = system(cmd);
        (void)r;
        return 0;
    }

    // 6. Subcomando 'get-accent': obter chave da cor de destaque atual
    if (strcmp(argv[1], "get-accent") == 0) {
        char accent_key[32];
        char accent_path[512];
        snprintf(accent_path, sizeof(accent_path), "%s/.cache/quickshell/accent", home);
        read_file_string(accent_path, accent_key, sizeof(accent_key), "color4");
        if (accent_key[0] == '\0') snprintf(accent_key, sizeof(accent_key), "color4");
        printf("%s\n", accent_key);
        return 0;
    }

    // 7. Subcomando 'set-accent <key>': definir e persistir chave da cor de destaque
    if (strcmp(argv[1], "set-accent") == 0 && argc >= 3) {
        const char *key = argv[2];
        char accent_path[512];
        snprintf(accent_path, sizeof(accent_path), "%s/.cache/quickshell/accent", home);
        FILE *af = fopen(accent_path, "w");
        if (af) {
            fprintf(af, "%s\n", key);
            fclose(af);
        }

        char cmd[1024];
        snprintf(cmd, sizeof(cmd),
                 "quickshell ipc call theme setAccent '%s' >/dev/null 2>&1 || true; "
                 "(%s/.local/bin/wal-theme --refresh-kvantum >/dev/null 2>&1; "
                 "%s/.local/bin/qs-sddm sync >/dev/null 2>&1) &",
                 key, home, home);
        int r = system(cmd);
        (void)r;
        printf("{\"success\":true,\"accent_key\":\"%s\"}\n", key);
        return 0;
    }

    // 8. Subcomando 'appearance': status rápido de ícones e cursor ativos
    if (strcmp(argv[1], "appearance") == 0) {
        print_appearance_json(home);
        return 0;
    }

    // 9. Subcomando 'get-icon': retorna o tema de ícones resolvido para o modo atual
    if (strcmp(argv[1], "get-icon") == 0) {
        char mode[32];
        read_active_mode(home, mode, sizeof(mode));
        int is_light = (strcmp(mode, "light") == 0);
        const IconFamily *ifam = resolve_current_icon_family(home);
        printf("%s\n", is_light ? ifam->light_theme : ifam->dark_theme);
        return 0;
    }

    // 10. Subcomando 'get-cursor': retorna o cursor resolvido para o modo atual
    if (strcmp(argv[1], "get-cursor") == 0) {
        char mode[32];
        read_active_mode(home, mode, sizeof(mode));
        int is_light = (strcmp(mode, "light") == 0);
        const CursorFamily *cfam = resolve_current_cursor_family(home);
        printf("%s\n", is_light ? cfam->light_theme : cfam->dark_theme);
        return 0;
    }

    // 11. Subcomando 'set-icon <family>': aplica tema de ícones em tempo real
    if (strcmp(argv[1], "set-icon") == 0 && argc >= 3) {
        const IconFamily *ifam = find_icon_family(argv[2]);
        if (!ifam || !icon_theme_exists(home, ifam->dark_theme)) {
            printf("{\"success\":false,\"error\":\"icon_family_not_found\"}\n");
            return 1;
        }
        apply_icon_family_live(home, ifam);
        return 0;
    }

    // 12. Subcomando 'set-cursor <family>': aplica tema de cursor (claro/escuro) em tempo real
    if (strcmp(argv[1], "set-cursor") == 0 && argc >= 3) {
        const CursorFamily *cfam = find_cursor_family(argv[2]);
        if (!cfam || !cursor_theme_exists(home, cfam->dark_theme) || !cursor_theme_exists(home, cfam->light_theme)) {
            printf("{\"success\":false,\"error\":\"cursor_family_not_found\"}\n");
            return 1;
        }
        apply_cursor_family_live(home, cfam);
        return 0;
    }

    // Fallback: se passar comando desconhecido
    print_colors_json(home);
    return 0;
}
