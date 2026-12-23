/*
 * qs-games.c
 *
 * Microserviço nativo em C para descoberta e lançamento de jogos instalados
 * (.desktop com categoria Game, bibliotecas Steam e capas em cache) para o Quickshell.
 *
 * Compilação: gcc -O2 -march=native -s -Wall -Wextra qs-games.c -o qs-games
 */

#define _GNU_SOURCE
#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <limits.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#include "qs-paths.h"

#define MAX_GAMES 256
#define MAX_STEAM_LIBS 16
#define CACHE_DIR (qs_cache_dir())
#define COVERS_DIR (qs_cpath("game_covers"))
#define HISTORY_FILE (qs_cpath("games_history.json"))

typedef struct {
    char id[128];
    char name[256];
    char source[32];
    char exec_cmd[512];
    char workdir[512];
    char icon[512];
    char cover[512];
    char comment[256];
    char steam_appid[32];
    long last_played;
} GameEntry;

typedef struct {
    char id[128];
    long last_played;
} HistoryEntry;

static void copy_str(char *dst, size_t max_len, const char *src) {
    if (!dst || max_len == 0) return;
    if (!src) {
        dst[0] = '\0';
        return;
    }
    size_t len = strlen(src);
    if (len >= max_len) len = max_len - 1;
    memcpy(dst, src, len);
    dst[len] = '\0';
}

static void ensure_cache_dirs(void) {
    qs_ensure_cache_dir();
    mkdir(COVERS_DIR, 0755);
}

static void trim_inplace(char *s) {
    if (!s) return;
    size_t len = strlen(s);
    while (len > 0 && (s[len - 1] == '\n' || s[len - 1] == '\r' || s[len - 1] == ' ' || s[len - 1] == '\t')) {
        s[--len] = '\0';
    }
    char *start = s;
    while (*start == ' ' || *start == '\t') start++;
    if (start != s) {
        memmove(s, start, strlen(start) + 1);
    }
}

static void json_escape_print(const char *s) {
    if (!s) return;
    for (const char *p = s; *p; p++) {
        unsigned char c = (unsigned char)*p;
        if (c == '"') printf("\\\"");
        else if (c == '\\') printf("\\\\");
        else if (c == '\n') printf("\\n");
        else if (c == '\r') printf("\\r");
        else if (c == '\t') printf("\\t");
        else if (c >= 0x20) putchar(c);
    }
}

static bool contains_ci(const char *haystack, const char *needle) {
    if (!needle || needle[0] == '\0') return true;
    if (!haystack || haystack[0] == '\0') return false;
    return strcasestr(haystack, needle) != NULL;
}

static bool file_exists(const char *path) {
    struct stat st;
    return (path && path[0] != '\0' && stat(path, &st) == 0 && S_ISREG(st.st_mode));
}

static bool is_dark_theme_active(void) {
    FILE *f = fopen(qs_wal_cpath("current_mode"), "r");
    if (!f) return true;
    char buf[32] = {0};
    bool dark = true;
    if (fgets(buf, sizeof(buf), f)) {
        trim_inplace(buf);
        if (strcasecmp(buf, "light") == 0) dark = false;
    }
    fclose(f);
    return dark;
}

static void resolve_icon_path(const char *icon_name, char *out, size_t max_len) {
    out[0] = '\0';
    if (!icon_name || icon_name[0] == '\0') return;

    if (icon_name[0] == '/' && file_exists(icon_name)) {
        copy_str(out, max_len, icon_name);
        return;
    }

    const char *home = qs_get_home();
    bool dark = is_dark_theme_active();

    char family[64] = "slot";
    char fam_path[512];
    snprintf(fam_path, sizeof(fam_path), "%.200s/.cache/quickshell/icon_family", home);
    FILE *ff = fopen(fam_path, "r");
    if (ff) {
        char buf[64] = {0};
        if (fgets(buf, sizeof(buf), ff)) {
            buf[strcspn(buf, "\r\n ")] = '\0';
            if (buf[0] != '\0') copy_str(family, sizeof(family), buf);
        }
        fclose(ff);
    }

    const char *primary_theme = dark ? "Slot-Dark-Icons" : "Slot-Light-Icons";
    const char *secondary_theme = dark ? "Slot-Light-Icons" : "Slot-Dark-Icons";
    const char *exts[] = { "svg", "png", "webp", "jpg", "xpm", NULL };

    char dirs[16][512];
    int dcount = 0;
    if (strcmp(family, "papirus") == 0) {
        snprintf(dirs[dcount++], 512, "%.200s/.local/share/icons/%s/48x48/apps", home, dark ? "Papirus-Dark" : "Papirus-Light");
        snprintf(dirs[dcount++], 512, "%.200s/.local/share/icons/Papirus/48x48/apps", home);
        snprintf(dirs[dcount++], 512, "%.200s/.local/share/icons/Papirus/64x64/apps", home);
    } else if (strcmp(family, "whitesur") == 0) {
        snprintf(dirs[dcount++], 512, "%.200s/.local/share/icons/%s/apps/scalable", home, dark ? "WhiteSur-dark" : "WhiteSur-light");
        snprintf(dirs[dcount++], 512, "%.200s/.local/share/icons/WhiteSur/apps/scalable", home);
    }
    snprintf(dirs[dcount++], 512, "%.200s/.local/share/icons/%s/apps/48", home, primary_theme);
    snprintf(dirs[dcount++], 512, "%.200s/.local/share/icons/%s/apps/64", home, primary_theme);
    snprintf(dirs[dcount++], 512, "%.200s/.local/share/icons/%s/apps/48", home, secondary_theme);
    snprintf(dirs[dcount++], 512, "%.200s/.local/share/icons/hicolor/256x256/apps", home);
    snprintf(dirs[dcount++], 512, "%.200s/.local/share/icons/hicolor/128x128/apps", home);
    snprintf(dirs[dcount++], 512, "%.200s/.local/share/icons/hicolor/scalable/apps", home);
    snprintf(dirs[dcount++], 512, "%.200s/.local/share/icons", home);
    copy_str(dirs[dcount++], 512, "/usr/share/icons/hicolor/256x256/apps");
    copy_str(dirs[dcount++], 512, "/usr/share/icons/hicolor/128x128/apps");
    copy_str(dirs[dcount++], 512, "/usr/share/icons/hicolor/scalable/apps");
    copy_str(dirs[dcount++], 512, "/usr/share/pixmaps");

    for (int d = 0; d < dcount; d++) {
        char candidate[PATH_MAX];
        snprintf(candidate, sizeof(candidate), "%.511s/%.255s", dirs[d], icon_name);
        if (file_exists(candidate)) {
            copy_str(out, max_len, candidate);
            return;
        }
        for (int e = 0; exts[e] != NULL; e++) {
            snprintf(candidate, sizeof(candidate), "%.511s/%.255s.%s", dirs[d], icon_name, exts[e]);
            if (file_exists(candidate)) {
                copy_str(out, max_len, candidate);
                return;
            }
        }
    }
}

static void resolve_steam_cover(const char *appid, char *out, size_t max_len) {
    out[0] = '\0';
    if (!appid || appid[0] == '\0') return;

    const char *home = qs_get_home();

    const char *roots[] = {
        "%.200s/.steam/steam/appcache/librarycache",
        "%.200s/.local/share/Steam/appcache/librarycache",
        NULL
    };
    const char *names[] = {
        "header.jpg",
        "library_hero.jpg",
        "capsule_616x353.jpg",
        "library_capsule.jpg",
        NULL
    };

    for (int r = 0; roots[r] != NULL; r++) {
        char base[512];
        snprintf(base, sizeof(base), roots[r], home);

        for (int n = 0; names[n] != NULL; n++) {
            char cand[PATH_MAX];
            snprintf(cand, sizeof(cand), "%.511s/%.31s/%s", base, appid, names[n]);
            if (file_exists(cand)) {
                copy_str(out, max_len, cand);
                return;
            }
        }

        char legacy[PATH_MAX];
        snprintf(legacy, sizeof(legacy), "%.511s/%.31s_header.jpg", base, appid);
        if (file_exists(legacy)) {
            copy_str(out, max_len, legacy);
            return;
        }
        snprintf(legacy, sizeof(legacy), "%.511s/%.31s_library_hero.jpg", base, appid);
        if (file_exists(legacy)) {
            copy_str(out, max_len, legacy);
            return;
        }

        char app_dir[PATH_MAX];
        snprintf(app_dir, sizeof(app_dir), "%.511s/%.31s", base, appid);
        DIR *d = opendir(app_dir);
        if (d) {
            struct dirent *ent;
            while ((ent = readdir(d)) != NULL) {
                if (ent->d_name[0] == '.') continue;
                for (int n = 0; names[n] != NULL; n++) {
                    char cand[PATH_MAX];
                    snprintf(cand, sizeof(cand), "%.600s/%.255s/%s", app_dir, ent->d_name, names[n]);
                    if (file_exists(cand)) {
                        copy_str(out, max_len, cand);
                        closedir(d);
                        return;
                    }
                }
            }
            closedir(d);
        }
    }
}

static void resolve_game_cover(const char *id, const char *workdir, const char *steam_appid, char *out, size_t max_len) {
    out[0] = '\0';
    const char *exts[] = { "jpg", "jpeg", "png", "webp", NULL };

    // 1. Capa personalizada em ~/.cache/quickshell/game_covers/<id>.*
    if (id && id[0] != '\0') {
        for (int e = 0; exts[e] != NULL; e++) {
            char cand[PATH_MAX];
            snprintf(cand, sizeof(cand), "%s/%.127s.%s", COVERS_DIR, id, exts[e]);
            if (file_exists(cand)) {
                copy_str(out, max_len, cand);
                return;
            }
        }
    }

    // 2. Capa na pasta do jogo (cover/banner/header)
    if (workdir && workdir[0] != '\0') {
        const char *cnames[] = { "cover", "banner", "header", NULL };
        for (int c = 0; cnames[c] != NULL; c++) {
            for (int e = 0; exts[e] != NULL; e++) {
                char cand[PATH_MAX];
                snprintf(cand, sizeof(cand), "%.511s/%s.%s", workdir, cnames[c], exts[e]);
                if (file_exists(cand)) {
                    copy_str(out, max_len, cand);
                    return;
                }
            }
        }
    }

    // 3. Capa nativa do Steam librarycache
    if (steam_appid && steam_appid[0] != '\0') {
        resolve_steam_cover(steam_appid, out, max_len);
    }
}

static void strip_desktop_field_codes(const char *src, char *dst, size_t max_len) {
    size_t j = 0;
    for (size_t i = 0; src[i] != '\0' && j + 1 < max_len; i++) {
        if (src[i] == '%' && src[i + 1] != '\0') {
            char next = src[i + 1];
            if (next == '%') {
                dst[j++] = '%';
            }
            i++;
            continue;
        }
        dst[j++] = src[i];
    }
    dst[j] = '\0';
    trim_inplace(dst);
}

static bool is_excluded_launcher_desktop(const char *filename, const char *name) {
    const char *excluded_files[] = {
        "steam.desktop",
        "steam-native.desktop",
        "lutris.desktop",
        "net.lutris.Lutris.desktop",
        "com.heroicgameslauncher.hgl.desktop",
        "com.usebottles.bottles.desktop",
        NULL
    };
    for (int i = 0; excluded_files[i] != NULL; i++) {
        if (strcasecmp(filename, excluded_files[i]) == 0) return true;
    }
    if (name && strcasecmp(name, "Steam") == 0) return true;
    return false;
}

static bool has_game_category(const char *cats) {
    if (!cats || cats[0] == '\0') return false;
    const char *p = cats;
    while (*p) {
        const char *semi = strchr(p, ';');
        size_t len = semi ? (size_t)(semi - p) : strlen(p);
        if (len == 4 && strncasecmp(p, "Game", 4) == 0) {
            return true;
        }
        if (!semi) break;
        p = semi + 1;
    }
    return false;
}

static void extract_steam_appid_from_exec(const char *exec_cmd, char *out, size_t max_len) {
    out[0] = '\0';
    if (!exec_cmd) return;
    const char *p = strstr(exec_cmd, "rungameid/");
    if (!p) return;
    p += 10;
    size_t i = 0;
    while (isdigit((unsigned char)p[i]) && i + 1 < max_len) {
        out[i] = p[i];
        i++;
    }
    out[i] = '\0';
}

static bool game_exists_in_list(const GameEntry *games, int count, const char *id, const char *steam_appid, const char *name) {
    for (int i = 0; i < count; i++) {
        if (id && id[0] != '\0' && strcmp(games[i].id, id) == 0) return true;
        if (steam_appid && steam_appid[0] != '\0' && strcmp(games[i].steam_appid, steam_appid) == 0) return true;
        if (name && name[0] != '\0' && strcasecmp(games[i].name, name) == 0) return true;
    }
    return false;
}

static void scan_desktop_dir(const char *dir_path, const char *default_source, GameEntry *games, int *count) {
    DIR *dir = opendir(dir_path);
    if (!dir) return;

    struct dirent *ent;
    while ((ent = readdir(dir)) != NULL && *count < MAX_GAMES) {
        size_t nlen = strlen(ent->d_name);
        if (nlen <= 8 || strcmp(ent->d_name + nlen - 8, ".desktop") != 0) continue;

        char full_path[1024];
        snprintf(full_path, sizeof(full_path), "%s/%s", dir_path, ent->d_name);

        FILE *f = fopen(full_path, "r");
        if (!f) continue;

        bool in_entry = false;
        bool no_display = false;
        bool hidden = false;
        char name[256] = {0};
        char exec_raw[512] = {0};
        char workdir[512] = {0};
        char icon_raw[256] = {0};
        char categories[512] = {0};
        char comment[256] = {0};
        char type[64] = {0};

        char line[1024];
        while (fgets(line, sizeof(line), f)) {
            trim_inplace(line);
            if (line[0] == '\0' || line[0] == '#') continue;
            if (line[0] == '[') {
                in_entry = (strcmp(line, "[Desktop Entry]") == 0);
                continue;
            }
            if (!in_entry) continue;

            if (strncmp(line, "Name=", 5) == 0 && name[0] == '\0') {
                copy_str(name, sizeof(name), line + 5);
            } else if (strncmp(line, "Exec=", 5) == 0 && exec_raw[0] == '\0') {
                copy_str(exec_raw, sizeof(exec_raw), line + 5);
            } else if (strncmp(line, "Path=", 5) == 0 && workdir[0] == '\0') {
                copy_str(workdir, sizeof(workdir), line + 5);
            } else if (strncmp(line, "Icon=", 5) == 0 && icon_raw[0] == '\0') {
                copy_str(icon_raw, sizeof(icon_raw), line + 5);
            } else if (strncmp(line, "Categories=", 11) == 0) {
                copy_str(categories, sizeof(categories), line + 11);
            } else if (strncmp(line, "Comment=", 8) == 0 && comment[0] == '\0') {
                copy_str(comment, sizeof(comment), line + 8);
            } else if (strncmp(line, "Type=", 5) == 0) {
                copy_str(type, sizeof(type), line + 5);
            } else if (strcasecmp(line, "NoDisplay=true") == 0) {
                no_display = true;
            } else if (strcasecmp(line, "Hidden=true") == 0) {
                hidden = true;
            }
        }
        fclose(f);

        if (no_display || hidden) continue;
        if (type[0] != '\0' && strcasecmp(type, "Application") != 0) continue;
        if (name[0] == '\0' || exec_raw[0] == '\0') continue;
        if (!has_game_category(categories)) continue;
        if (is_excluded_launcher_desktop(ent->d_name, name)) continue;

        char id[128];
        size_t stem_len = nlen - 8;
        if (stem_len >= sizeof(id)) stem_len = sizeof(id) - 1;
        memcpy(id, ent->d_name, stem_len);
        id[stem_len] = '\0';

        char steam_appid[32] = {0};
        extract_steam_appid_from_exec(exec_raw, steam_appid, sizeof(steam_appid));

        if (game_exists_in_list(games, *count, id, steam_appid, name)) continue;

        GameEntry *g = &games[*count];
        memset(g, 0, sizeof(*g));
        snprintf(g->id, sizeof(g->id), "%s", id);
        snprintf(g->name, sizeof(g->name), "%s", name);
        snprintf(g->source, sizeof(g->source), "%s", (steam_appid[0] != '\0') ? "steam" : default_source);
        strip_desktop_field_codes(exec_raw, g->exec_cmd, sizeof(g->exec_cmd));
        snprintf(g->workdir, sizeof(g->workdir), "%s", workdir);
        snprintf(g->comment, sizeof(g->comment), "%s", comment);
        snprintf(g->steam_appid, sizeof(g->steam_appid), "%s", steam_appid);
        resolve_icon_path(icon_raw, g->icon, sizeof(g->icon));
        resolve_game_cover(g->id, g->workdir, g->steam_appid, g->cover, sizeof(g->cover));

        (*count)++;
    }
    closedir(dir);
}

static bool is_steam_runtime_tool(const char *name) {
    if (!name || name[0] == '\0') return true;
    if (strncasecmp(name, "Proton", 6) == 0) return true;
    if (strncasecmp(name, "Steam Linux Runtime", 19) == 0) return true;
    if (strncasecmp(name, "Steamworks", 10) == 0) return true;
    return false;
}

static void scan_steam_library_apps(const char *lib_root, GameEntry *games, int *count) {
    char steamapps[PATH_MAX];
    snprintf(steamapps, sizeof(steamapps), "%.511s/steamapps", lib_root);
    DIR *dir = opendir(steamapps);
    if (!dir) return;

    struct dirent *ent;
    while ((ent = readdir(dir)) != NULL && *count < MAX_GAMES) {
        if (strncmp(ent->d_name, "appmanifest_", 12) != 0) continue;
        size_t len = strlen(ent->d_name);
        if (len <= 16 || strcmp(ent->d_name + len - 4, ".acf") != 0) continue;

        char full_path[PATH_MAX];
        snprintf(full_path, sizeof(full_path), "%.600s/%.255s", steamapps, ent->d_name);

        FILE *f = fopen(full_path, "r");
        if (!f) continue;

        char appid[32] = {0};
        char name[256] = {0};
        char line[1024];
        while (fgets(line, sizeof(line), f)) {
            char k[128] = {0}, v[512] = {0};
            if (sscanf(line, " \"%127[^\"]\" \"%511[^\"]\"", k, v) == 2) {
                if (strcmp(k, "appid") == 0 && appid[0] == '\0') {
                    copy_str(appid, sizeof(appid), v);
                } else if (strcmp(k, "name") == 0 && name[0] == '\0') {
                    copy_str(name, sizeof(name), v);
                }
            }
        }
        fclose(f);

        if (appid[0] == '\0' || name[0] == '\0') continue;
        if (is_steam_runtime_tool(name)) continue;

        char id[128];
        snprintf(id, sizeof(id), "steam_%s", appid);
        if (game_exists_in_list(games, *count, id, appid, name)) continue;

        GameEntry *g = &games[*count];
        memset(g, 0, sizeof(*g));
        snprintf(g->id, sizeof(g->id), "%s", id);
        snprintf(g->name, sizeof(g->name), "%s", name);
        snprintf(g->source, sizeof(g->source), "steam");
        snprintf(g->exec_cmd, sizeof(g->exec_cmd), "steam steam://rungameid/%s", appid);
        snprintf(g->steam_appid, sizeof(g->steam_appid), "%s", appid);
        resolve_icon_path("steam", g->icon, sizeof(g->icon));
        resolve_game_cover(g->id, "", g->steam_appid, g->cover, sizeof(g->cover));

        (*count)++;
    }
    closedir(dir);
}

static void scan_steam_libraries(GameEntry *games, int *count) {
    const char *home = qs_get_home();

    char libs[MAX_STEAM_LIBS][512];
    int lib_count = 0;

    snprintf(libs[lib_count++], 512, "%s/.steam/steam", home);
    snprintf(libs[lib_count++], 512, "%s/.local/share/Steam", home);

    const char *vdf_candidates[2] = {
        "%s/.steam/steam/steamapps/libraryfolders.vdf",
        "%s/.local/share/Steam/steamapps/libraryfolders.vdf"
    };

    for (int v = 0; v < 2; v++) {
        char vdf_path[512];
        snprintf(vdf_path, sizeof(vdf_path), vdf_candidates[v], home);
        FILE *f = fopen(vdf_path, "r");
        if (!f) continue;

        char line[1024];
        while (fgets(line, sizeof(line), f) && lib_count < MAX_STEAM_LIBS) {
            char k[128] = {0}, val[512] = {0};
            if (sscanf(line, " \"%127[^\"]\" \"%511[^\"]\"", k, val) == 2 && strcmp(k, "path") == 0) {
                bool dup = false;
                for (int i = 0; i < lib_count; i++) {
                    if (strcmp(libs[i], val) == 0) {
                        dup = true;
                        break;
                    }
                }
                if (!dup) {
                    snprintf(libs[lib_count++], 512, "%s", val);
                }
            }
        }
        fclose(f);
    }

    for (int i = 0; i < lib_count; i++) {
        scan_steam_library_apps(libs[i], games, count);
    }
}

static int load_history(HistoryEntry *hist, int max_items) {
    FILE *f = fopen(HISTORY_FILE, "r");
    if (!f) return 0;

    int count = 0;
    char line[512];
    while (fgets(line, sizeof(line), f) && count < max_items) {
        char *id_p = strstr(line, "\"id\":\"");
        char *ts_p = strstr(line, "\"lastPlayed\":");
        if (!id_p || !ts_p) continue;
        id_p += 6;
        char *id_end = strchr(id_p, '"');
        if (!id_end) continue;

        size_t len = (size_t)(id_end - id_p);
        if (len >= sizeof(hist[count].id)) len = sizeof(hist[count].id) - 1;
        memcpy(hist[count].id, id_p, len);
        hist[count].id[len] = '\0';
        hist[count].last_played = strtol(ts_p + 13, NULL, 10);
        count++;
    }
    fclose(f);
    return count;
}

static void record_game_played(const char *id) {
    if (!id || id[0] == '\0') return;
    ensure_cache_dirs();

    HistoryEntry hist[MAX_GAMES];
    int count = load_history(hist, MAX_GAMES);
    long now = (long)time(NULL);

    bool found = false;
    for (int i = 0; i < count; i++) {
        if (strcmp(hist[i].id, id) == 0) {
            hist[i].last_played = now;
            found = true;
            break;
        }
    }
    if (!found && count < MAX_GAMES) {
        snprintf(hist[count].id, sizeof(hist[count].id), "%s", id);
        hist[count].last_played = now;
        count++;
    }

    char tmp[512];
    snprintf(tmp, sizeof(tmp), "%s.tmp", HISTORY_FILE);
    FILE *f = fopen(tmp, "w");
    if (!f) return;
    fprintf(f, "[\n");
    for (int i = 0; i < count; i++) {
        fprintf(f, "  {\"id\":\"%s\",\"lastPlayed\":%ld}%s\n",
                hist[i].id, hist[i].last_played, (i + 1 < count) ? "," : "");
    }
    fprintf(f, "]\n");
    fclose(f);
    rename(tmp, HISTORY_FILE);
}

static int compare_games(const void *a, const void *b) {
    const GameEntry *ga = (const GameEntry *)a;
    const GameEntry *gb = (const GameEntry *)b;
    if (ga->last_played != gb->last_played) {
        return (ga->last_played > gb->last_played) ? -1 : 1;
    }
    return strcasecmp(ga->name, gb->name);
}

static int discover_all_games(GameEntry *games) {
    const char *home = qs_get_home();

    int count = 0;
    char user_apps[512];
    char user_flatpak[512];
    snprintf(user_apps, sizeof(user_apps), "%s/.local/share/applications", home);
    snprintf(user_flatpak, sizeof(user_flatpak), "%s/.local/share/flatpak/exports/share/applications", home);

    scan_desktop_dir(user_apps, "native", games, &count);
    scan_desktop_dir(user_flatpak, "flatpak", games, &count);
    scan_desktop_dir("/var/lib/flatpak/exports/share/applications", "flatpak", games, &count);
    scan_desktop_dir("/usr/share/applications", "native", games, &count);
    scan_steam_libraries(games, &count);

    HistoryEntry hist[MAX_GAMES];
    int hcount = load_history(hist, MAX_GAMES);
    for (int i = 0; i < count; i++) {
        for (int h = 0; h < hcount; h++) {
            if (strcmp(games[i].id, hist[h].id) == 0) {
                games[i].last_played = hist[h].last_played;
                break;
            }
        }
    }

    if (count > 1) {
        qsort(games, (size_t)count, sizeof(GameEntry), compare_games);
    }
    return count;
}

static int cmd_list(const char *query) {
    GameEntry *games = calloc(MAX_GAMES, sizeof(GameEntry));
    if (!games) return 1;

    int total = discover_all_games(games);
    int matched = 0;
    for (int i = 0; i < total; i++) {
        if (contains_ci(games[i].name, query) || contains_ci(games[i].id, query) || contains_ci(games[i].source, query)) {
            matched++;
        }
    }

    printf("{\"count\":%d,\"games\":[", matched);
    int printed = 0;
    for (int i = 0; i < total; i++) {
        const GameEntry *g = &games[i];
        if (!contains_ci(g->name, query) && !contains_ci(g->id, query) && !contains_ci(g->source, query)) {
            continue;
        }
        printf("%s{\"id\":\"", (printed > 0) ? "," : "");
        json_escape_print(g->id);
        printf("\",\"name\":\"");
        json_escape_print(g->name);
        printf("\",\"source\":\"");
        json_escape_print(g->source);
        printf("\",\"exec\":\"");
        json_escape_print(g->exec_cmd);
        printf("\",\"workdir\":\"");
        json_escape_print(g->workdir);
        printf("\",\"icon\":\"");
        json_escape_print(g->icon);
        printf("\",\"cover\":\"");
        json_escape_print(g->cover);
        printf("\",\"comment\":\"");
        json_escape_print(g->comment);
        printf("\",\"lastPlayed\":%ld}", g->last_played);
        printed++;
    }
    printf("]}\n");

    free(games);
    return 0;
}

static bool is_game_mode_active(void) {
    FILE *f = fopen(qs_cpath("game_mode"), "r");
    if (!f) return false;
    char buf[16] = {0};
    bool active = false;
    if (fgets(buf, sizeof(buf), f) != NULL) {
        active = (atoi(buf) == 1);
    }
    fclose(f);
    return active;
}

static void set_game_mode_state(bool enable) {
    char gm_cmd[1024] = {0};
    int n = snprintf(gm_cmd, sizeof(gm_cmd),
                     "quickshell ipc call gameMode set %s >/dev/null 2>&1 || %s set-game-mode %d >/dev/null 2>&1",
                     enable ? "true" : "false",
                     qs_tool_cpath("qs-control"),
                     enable ? 1 : 0);
    if (n > 0 && (size_t)n < sizeof(gm_cmd)) {
        int r = system(gm_cmd);
        (void)r;
    }
}

static int cmd_launch(const char *target_id, bool enable_gamemode) {
    if (!target_id || target_id[0] == '\0') return 1;

    GameEntry *games = calloc(MAX_GAMES, sizeof(GameEntry));
    if (!games) return 1;

    int total = discover_all_games(games);
    int idx = -1;
    for (int i = 0; i < total; i++) {
        if (strcmp(games[i].id, target_id) == 0) {
            idx = i;
            break;
        }
    }

    if (idx < 0) {
        free(games);
        fprintf(stderr, "Jogo não encontrado: %s\n", target_id);
        return 1;
    }

    char exec_cmd[512] = {0};
    char workdir[512] = {0};
    bool is_steam = (strcmp(games[idx].source, "steam") == 0);
    snprintf(exec_cmd, sizeof(exec_cmd), "%.511s", games[idx].exec_cmd);
    snprintf(workdir, sizeof(workdir), "%.511s", games[idx].workdir);
    record_game_played(games[idx].id);
    free(games);

    bool auto_restore_gm = false;
    if (enable_gamemode) {
        if (!is_game_mode_active()) {
            set_game_mode_state(true);
            auto_restore_gm = !is_steam;
        }
    }

    pid_t pid = fork();
    if (pid < 0) {
        if (auto_restore_gm) set_game_mode_state(false);
        return 1;
    }
    if (pid == 0) {
        setsid();
        FILE *devnull = fopen("/dev/null", "r+");
        if (devnull) {
            dup2(fileno(devnull), STDIN_FILENO);
            dup2(fileno(devnull), STDOUT_FILENO);
            dup2(fileno(devnull), STDERR_FILENO);
            fclose(devnull);
        }

        if (!auto_restore_gm) {
            if (workdir[0] != '\0') {
                int ch = chdir(workdir);
                (void)ch;
            }
            execl("/bin/sh", "sh", "-c", exec_cmd, (char *)NULL);
            _exit(127);
        }

        pid_t game_pid = fork();
        if (game_pid == 0) {
            if (workdir[0] != '\0') {
                int ch = chdir(workdir);
                (void)ch;
            }
            execl("/bin/sh", "sh", "-c", exec_cmd, (char *)NULL);
            _exit(127);
        }
        if (game_pid > 0) {
            int status = 0;
            while (waitpid(game_pid, &status, 0) < 0 && errno == EINTR) {
                // aguarda término real do processo do jogo
            }
        }
        if (is_game_mode_active()) {
            set_game_mode_state(false);
        }
        _exit(0);
    }

    printf("{\"status\":\"ok\",\"launched\":\"");
    json_escape_print(target_id);
    printf("\",\"gameMode\":%s}\n", enable_gamemode ? "true" : "false");
    return 0;
}

/* -------------------------------------------------------------------------
 * Coleta Automática de Capas de Jogos (Lutris/IGDB 2x -> Steam -> Wikipedia)
 * Cache estrito em ~/.cache/quickshell/game_covers/ (Regra 6)
 * ------------------------------------------------------------------------- */
static void url_encode(const char *src, char *dst, size_t max_len) {
    static const char hex[] = "0123456789ABCDEF";
    size_t j = 0;
    for (size_t i = 0; src[i] != '\0' && j + 4 < max_len; i++) {
        unsigned char c = (unsigned char)src[i];
        if (isalnum(c) || c == '-' || c == '_' || c == '.' || c == '~') {
            dst[j++] = (char)c;
        } else if (c == ' ') {
            dst[j++] = '+';
        } else {
            dst[j++] = '%';
            dst[j++] = hex[(c >> 4) & 0x0F];
            dst[j++] = hex[c & 0x0F];
        }
    }
    dst[j] = '\0';
}

static bool is_valid_image_file(const char *path, const char **ext_out) {
    FILE *f = fopen(path, "rb");
    if (!f) return false;
    fseek(f, 0, SEEK_END);
    long sz = ftell(f);
    fseek(f, 0, SEEK_SET);
    if (sz < 2048) {
        fclose(f);
        return false;
    }
    unsigned char hdr[12] = {0};
    size_t n = fread(hdr, 1, sizeof(hdr), f);
    fclose(f);
    if (n < 8) return false;

    if (hdr[0] == 0xFF && hdr[1] == 0xD8 && hdr[2] == 0xFF) {
        if (ext_out) *ext_out = "jpg";
        return true;
    }
    if (hdr[0] == 0x89 && hdr[1] == 0x50 && hdr[2] == 0x4E && hdr[3] == 0x47) {
        if (ext_out) *ext_out = "png";
        return true;
    }
    if (memcmp(hdr, "RIFF", 4) == 0 && n >= 12 && memcmp(hdr + 8, "WEBP", 4) == 0) {
        if (ext_out) *ext_out = "webp";
        return true;
    }
    return false;
}

static bool download_cover_url(const char *url, const char *game_id) {
    if (!url || url[0] == '\0' || !game_id || game_id[0] == '\0') return false;
    ensure_cache_dirs();

    char tmp_path[PATH_MAX];
    snprintf(tmp_path, sizeof(tmp_path), "%s/%.127s.tmp", COVERS_DIR, game_id);
    unlink(tmp_path);

    char cmd[PATH_MAX + 1024];
    snprintf(cmd, sizeof(cmd),
             "curl -4 -fsSL --connect-timeout 6 --max-time 15 -A 'QuickshellGames/1.0' '%.511s' -o '%s' 2>/dev/null",
             url, tmp_path);
    int rc = system(cmd);
    if (rc != 0) {
        unlink(tmp_path);
        return false;
    }

    const char *ext = "jpg";
    if (!is_valid_image_file(tmp_path, &ext)) {
        unlink(tmp_path);
        return false;
    }

    char final_path[PATH_MAX];
    snprintf(final_path, sizeof(final_path), "%s/%.127s.%s", COVERS_DIR, game_id, ext);
    if (rename(tmp_path, final_path) != 0) {
        unlink(tmp_path);
        return false;
    }
    return true;
}

static char *curl_fetch_json_alloc(const char *url) {
    char cmd[2048];
    snprintf(cmd, sizeof(cmd),
             "curl -4 -fsSL --connect-timeout 6 --max-time 15 -A 'QuickshellGames/1.0' '%s' 2>/dev/null",
             url);
    FILE *fp = popen(cmd, "r");
    if (!fp) return NULL;

    size_t cap = 65536;
    size_t total = 0;
    char *buf = malloc(cap);
    if (!buf) {
        pclose(fp);
        return NULL;
    }

    while (1) {
        if (total + 4096 >= cap) {
            if (cap >= 1024 * 1024) break;
            cap *= 2;
            char *nb = realloc(buf, cap);
            if (!nb) break;
            buf = nb;
        }
        size_t n = fread(buf + total, 1, cap - 1 - total, fp);
        if (n == 0) break;
        total += n;
    }
    buf[total] = '\0';
    pclose(fp);
    return buf;
}

static bool extract_json_str_field(const char *start, const char *end, const char *key, char *out, size_t max_len) {
    out[0] = '\0';
    char pat[128];
    snprintf(pat, sizeof(pat), "\"%s\":", key);
    const char *p = strstr(start, pat);
    if (!p || p >= end) return false;
    p += strlen(pat);
    while (p < end && (*p == ' ' || *p == '\t')) p++;
    if (p >= end || *p != '"') return false;
    p++;
    size_t i = 0;
    while (p < end && *p != '"') {
        if (*p == '\\' && p + 1 < end) {
            char esc = p[1];
            if (esc == '/' || esc == '"' || esc == '\\') {
                if (i + 1 < max_len) out[i++] = esc;
            }
            p += 2;
        } else {
            if (i + 1 < max_len) out[i++] = *p;
            p++;
        }
    }
    out[i] = '\0';
    return (i > 0);
}

typedef enum {
    PLAT_NONE = 0,
    PLAT_PS1,
    PLAT_SNES,
    PLAT_N64,
    PLAT_GB,
    PLAT_GBA,
    PLAT_PC
} TargetPlatform;

static TargetPlatform detect_target_platform(const char *comment, const char *name) {
    const char *sources[2] = { comment, name };
    for (int i = 0; i < 2; i++) {
        const char *s = sources[i];
        if (!s || s[0] == '\0') continue;
        if (contains_ci(s, "PS1") || contains_ci(s, "PSX") || contains_ci(s, "PlayStation")) return PLAT_PS1;
        if (contains_ci(s, "SNES") || contains_ci(s, "Super Nintendo")) return PLAT_SNES;
        if (contains_ci(s, "N64") || contains_ci(s, "Nintendo 64")) return PLAT_N64;
        if (contains_ci(s, "GBA") || contains_ci(s, "Game Boy Advance")) return PLAT_GBA;
        if (contains_ci(s, "Game Boy") || contains_ci(s, "GBC")) return PLAT_GB;
        if (contains_ci(s, "Windows") || contains_ci(s, "Linux")) return PLAT_PC;
    }
    return PLAT_NONE;
}

static bool is_ps1_platform_text(const char *text) {
    if (!contains_ci(text, "PlayStation")) return false;
    // Evita confundir entrada exclusiva de PS2/PS3/PS4/PS5/PSP com PS1 quando avaliamos plataforma única
    if (contains_ci(text, "PlayStation 2") || contains_ci(text, "PlayStation 3")
        || contains_ci(text, "PlayStation 4") || contains_ci(text, "PlayStation 5")
        || contains_ci(text, "Portable") || contains_ci(text, "Vita")) {
        return contains_ci(text, "\"Sony PlayStation\"") || contains_ci(text, "\"PlayStation\"");
    }
    return true;
}

static bool platform_matches_target(const char *plat_text, TargetPlatform target) {
    if (!plat_text || plat_text[0] == '\0') return false;
    switch (target) {
        case PLAT_PS1:  return is_ps1_platform_text(plat_text);
        case PLAT_SNES: return contains_ci(plat_text, "Super Nintendo") || contains_ci(plat_text, "SNES");
        case PLAT_N64:  return contains_ci(plat_text, "Nintendo 64");
        case PLAT_GBA:  return contains_ci(plat_text, "Game Boy Advance");
        case PLAT_GB:   return contains_ci(plat_text, "Game Boy") && !contains_ci(plat_text, "Game Boy Advance");
        case PLAT_PC:   return contains_ci(plat_text, "Windows") || contains_ci(plat_text, "Linux");
        case PLAT_NONE: return false;
    }
    return false;
}

static bool has_unrequested_handheld_platform(const char *plat_text, TargetPlatform target) {
    if (!plat_text || plat_text[0] == '\0') return false;
    if (target == PLAT_GB || target == PLAT_GBA) return false;
    return contains_ci(plat_text, "Game Boy")
        || contains_ci(plat_text, "Game Gear")
        || contains_ci(plat_text, "WonderSwan")
        || contains_ci(plat_text, "Android")
        || contains_ci(plat_text, "iOS");
}

static bool fetch_cover_from_lutris_igdb(const char *game_name, const char *game_comment, const char *game_id) {
    char encoded[512];
    url_encode(game_name, encoded, sizeof(encoded));

    char url[1024];
    snprintf(url, sizeof(url), "https://lutris.net/api/games?search=%s", encoded);
    char *json = curl_fetch_json_alloc(url);
    if (!json || json[0] == '\0') {
        free(json);
        return false;
    }

    const char *results = strstr(json, "\"results\":[");
    if (!results) {
        free(json);
        return false;
    }

    char best_cover[512] = {0};
    int best_score = -10000;
    size_t qlen = strlen(game_name);
    TargetPlatform target_plat = detect_target_platform(game_comment, game_name);

    const char *p = results + 11;
    while ((p = strstr(p, "{\"id\":")) != NULL) {
        const char *next_obj = strstr(p + 6, "{\"id\":");
        const char *end = next_obj ? next_obj : (json + strlen(json));

        char name[256] = {0};
        char cover[512] = {0};
        char banner[512] = {0};
        extract_json_str_field(p, end, "name", name, sizeof(name));
        extract_json_str_field(p, end, "coverart", cover, sizeof(cover));
        extract_json_str_field(p, end, "banner_url", banner, sizeof(banner));

        if (cover[0] != '\0' && strncmp(cover, "http", 4) == 0) {
            int score = 0;
            if (strcasecmp(name, game_name) == 0) {
                score += 120;
            } else if (strncasecmp(name, game_name, qlen) == 0) {
                score += 75;
            } else if (contains_ci(name, game_name)) {
                score += 35;
            }

            if (strstr(cover, "/cover_big/") != NULL) score += 40;
            if (banner[0] != '\0') score += 25;

            // Avalia plataformas cadastradas, plataforma primária e evita capas de portáteis/clones quando o jogo é de console/PC
            const char *plats_p = strstr(p, "\"platforms\":[");
            if (plats_p && plats_p < end) {
                const char *plats_end = strchr(plats_p, ']');
                if (plats_end && plats_end < end) {
                    size_t plen = (size_t)(plats_end - plats_p);
                    if (plen > 14) {
                        score += 45;
                        char plat_buf[512];
                        if (plen >= sizeof(plat_buf)) plen = sizeof(plat_buf) - 1;
                        memcpy(plat_buf, plats_p, plen);
                        plat_buf[plen] = '\0';

                        char first_plat[128] = {0};
                        extract_json_str_field(plats_p, plats_end, "name", first_plat, sizeof(first_plat));

                        if (target_plat != PLAT_NONE) {
                            if (platform_matches_target(plat_buf, target_plat)) {
                                score += 70;
                            } else {
                                score -= 40;
                            }
                            if (first_plat[0] != '\0' && platform_matches_target(first_plat, target_plat)) {
                                score += 80;
                            }
                            if (has_unrequested_handheld_platform(plat_buf, target_plat)) {
                                score -= 90;
                            }
                        } else if (first_plat[0] != '\0' && has_unrequested_handheld_platform(first_plat, PLAT_NONE)) {
                            score -= 35;
                        }
                    }
                }
            }

            const char *prov_p = strstr(p, "\"provider_games\":[");
            if (prov_p && prov_p < end) {
                const char *prov_end = strchr(prov_p, ']');
                if (prov_end && prov_end < end) {
                    size_t vlen = (size_t)(prov_end - prov_p);
                    char prov_buf[512];
                    if (vlen >= sizeof(prov_buf)) vlen = sizeof(prov_buf) - 1;
                    memcpy(prov_buf, prov_p, vlen);
                    prov_buf[vlen] = '\0';
                    if (contains_ci(prov_buf, "\"steam\"") || contains_ci(prov_buf, "\"gog\"")) {
                        score += 15;
                    }
                }
            }

            size_t nlen = strlen(name);
            int diff = (int)((nlen > qlen) ? (nlen - qlen) : (qlen - nlen));
            score -= (diff > 30) ? 30 : diff;

            if (score > best_score) {
                best_score = score;
                copy_str(best_cover, sizeof(best_cover), cover);
            }
        }

        if (!next_obj) break;
        p = next_obj;
    }
    free(json);

    if (best_cover[0] == '\0') return false;

    // Eleva capas IGDB de 264x352 (cover_big) para 528x704 Retina (t_cover_big_2x)
    const char *igdb_hash = strstr(best_cover, "/cover_big/");
    if (igdb_hash) {
        char hd_url[512];
        snprintf(hd_url, sizeof(hd_url),
                 "https://images.igdb.com/igdb/image/upload/t_cover_big_2x/%.127s",
                 igdb_hash + 11);
        if (download_cover_url(hd_url, game_id)) {
            return true;
        }
    }

    return download_cover_url(best_cover, game_id);
}

static bool fetch_cover_from_wikipedia(const char *game_name, const char *game_id) {
    char query[320];
    snprintf(query, sizeof(query), "%.255s video game", game_name);
    char encoded[640];
    url_encode(query, encoded, sizeof(encoded));

    char url[1024];
    snprintf(url, sizeof(url),
             "https://en.wikipedia.org/w/api.php?action=query&generator=search&gsrsearch=%s&gsrlimit=2&prop=pageimages&pilicense=any&pithumbsize=640&format=json",
             encoded);
    char *json = curl_fetch_json_alloc(url);
    if (!json || json[0] == '\0') {
        free(json);
        return false;
    }

    char thumb_url[512] = {0};
    const char *src = strstr(json, "\"source\":\"https://upload.wikimedia.org/");
    if (src) {
        extract_json_str_field(src, json + strlen(json), "source", thumb_url, sizeof(thumb_url));
    }
    free(json);

    if (thumb_url[0] == '\0') return false;
    return download_cover_url(thumb_url, game_id);
}

static bool is_recently_missed(const char *game_id) {
    char miss_path[PATH_MAX];
    snprintf(miss_path, sizeof(miss_path), "%s/.miss_%.127s", COVERS_DIR, game_id);
    struct stat st;
    if (stat(miss_path, &st) != 0) return false;
    return ((time(NULL) - st.st_mtime) < 21600); // 6h de cooldown para não repetir buscas falhas
}

static void mark_cover_missed(const char *game_id) {
    ensure_cache_dirs();
    char miss_path[PATH_MAX];
    snprintf(miss_path, sizeof(miss_path), "%s/.miss_%.127s", COVERS_DIR, game_id);
    FILE *f = fopen(miss_path, "w");
    if (f) fclose(f);
}

static int cmd_fetch_covers(bool force) {
    ensure_cache_dirs();
    GameEntry *games = calloc(MAX_GAMES, sizeof(GameEntry));
    if (!games) return 1;

    int total = discover_all_games(games);
    int fetched = 0;

    for (int i = 0; i < total; i++) {
        if (!force && games[i].cover[0] != '\0') continue;
        if (!force && is_recently_missed(games[i].id)) continue;

        bool ok = false;
        if (games[i].steam_appid[0] != '\0') {
            char steam_url[512];
            snprintf(steam_url, sizeof(steam_url),
                     "https://shared.fastly.steamstatic.com/store_item_assets/steam/apps/%.31s/library_600x900_2x.jpg",
                     games[i].steam_appid);
            ok = download_cover_url(steam_url, games[i].id);
            if (!ok) {
                snprintf(steam_url, sizeof(steam_url),
                         "https://shared.fastly.steamstatic.com/store_item_assets/steam/apps/%.31s/header.jpg",
                         games[i].steam_appid);
                ok = download_cover_url(steam_url, games[i].id);
            }
        }

        if (!ok) {
            ok = fetch_cover_from_lutris_igdb(games[i].name, games[i].comment, games[i].id);
        }
        if (!ok) {
            ok = fetch_cover_from_wikipedia(games[i].name, games[i].id);
        }

        if (ok) {
            char miss_path[PATH_MAX];
            snprintf(miss_path, sizeof(miss_path), "%s/.miss_%.127s", COVERS_DIR, games[i].id);
            unlink(miss_path);
            fetched++;
        } else {
            mark_cover_missed(games[i].id);
        }
    }

    free(games);
    printf("{\"fetched\":%d}\n", fetched);
    return 0;
}

int main(int argc, char *argv[]) {
    if (argc < 2 || strcmp(argv[1], "list") == 0) {
        const char *query = "";
        for (int i = 2; i < argc; i++) {
            if (strcmp(argv[i], "--query") == 0 && i + 1 < argc) {
                query = argv[++i];
            } else if (i == 2 && argv[i][0] != '-') {
                query = argv[i];
            }
        }
        return cmd_list(query);
    }

    if (strcmp(argv[1], "fetch-covers") == 0) {
        bool force = (argc >= 3 && strcmp(argv[2], "--force") == 0);
        return cmd_fetch_covers(force);
    }

    if (strcmp(argv[1], "launch") == 0 && argc >= 3) {
        bool gm = false;
        for (int i = 3; i < argc; i++) {
            if (strcmp(argv[i], "--gamemode") == 0) {
                gm = true;
            }
        }
        return cmd_launch(argv[2], gm);
    }

    fprintf(stderr, "Uso: qs-games [list [--query <texto>]|fetch-covers [--force]|launch <id> [--gamemode]]\n");
    return 1;
}
