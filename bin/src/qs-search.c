#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <dirent.h>
#include <sys/stat.h>
#include <unistd.h>
#include <ctype.h>
#include <fcntl.h>
#include <sys/wait.h>
#include "qs-paths.h"

#define MAX_APPS 256
#define MAX_FILES 64

typedef struct {
    char name[512];
    char exec[512];
    char icon[512];
    char comment[512];
    int terminal;
} AppEntry;

typedef struct {
    char name[256];
    char path[1024];
    char ext[64];
} FileEntry;

static AppEntry g_apps[MAX_APPS];
static int g_app_count = 0;

static FileEntry g_files[MAX_FILES];
static int g_file_count = 0;

// Escape de strings para JSON válido
static void json_escape_print(const char *s) {
    if (!s) return;
    for (const char *p = s; *p; p++) {
        if (*p == '"') printf("\\\"");
        else if (*p == '\\') printf("\\\\");
        else if (*p == '\n') printf("\\n");
        else if (*p == '\r') printf("\\r");
        else if (*p == '\t') printf("\\t");
        else putchar(*p);
    }
}

// Limpeza de argumentos como %u, %F na linha Exec
static void clean_exec(char *dest, const char *src, size_t max_len) {
    size_t d = 0;
    size_t s = 0;
    while (src[s] && d + 1 < max_len) {
        if (src[s] == '%' && src[s+1] != '\0') {
            s += 2;
            continue;
        }
        dest[d++] = src[s++];
    }
    dest[d] = '\0';
    while (d > 0 && isspace((unsigned char)dest[d-1])) {
        dest[--d] = '\0';
    }
}

static int g_cached_icon_env_ready = 0;
static int g_cached_is_light = 0;
static char g_cached_family[64] = "slot";
static char g_cached_home[512] = "";
static char g_existing_icon_dirs[64][512];
static int g_existing_icon_dir_count = 0;

static void ensure_icon_env_cached(void) {
    if (g_cached_icon_env_ready) return;
    g_cached_icon_env_ready = 1;

    const char *home = qs_get_home();
    if (home && home[0] != '\0') {
        snprintf(g_cached_home, sizeof(g_cached_home), "%.255s", home);
    }

    char mode_path[512];
    snprintf(mode_path, sizeof(mode_path), "%.255s/.cache/quickshell/mode", g_cached_home);
    FILE *mf = fopen(mode_path, "r");
    if (!mf) {
        snprintf(mode_path, sizeof(mode_path), "%.255s/.cache/wal/current_mode", g_cached_home);
        mf = fopen(mode_path, "r");
    }
    if (mf) {
        char buf[32] = {0};
        if (fgets(buf, sizeof(buf), mf) && strstr(buf, "light")) {
            g_cached_is_light = 1;
        }
        fclose(mf);
    }

    char fam_path[512];
    snprintf(fam_path, sizeof(fam_path), "%.255s/.cache/quickshell/icon_family", g_cached_home);
    FILE *ff = fopen(fam_path, "r");
    if (ff) {
        char buf[64] = {0};
        if (fgets(buf, sizeof(buf), ff)) {
            buf[strcspn(buf, "\r\n ")] = '\0';
            if (buf[0] != '\0') snprintf(g_cached_family, sizeof(g_cached_family), "%.63s", buf);
        }
        fclose(ff);
    }

    // Pré-filtra uma única vez apenas os diretórios de ícones realmente existentes (elimina ~80% dos syscalls access())
    const char *themes[3];
    if (strcmp(g_cached_family, "papirus") == 0) {
        themes[0] = g_cached_is_light ? "Papirus-Light" : "Papirus-Dark";
        themes[1] = "Papirus";
        themes[2] = g_cached_is_light ? "Slot-Light-Icons" : "Slot-Dark-Icons";
    } else if (strcmp(g_cached_family, "whitesur") == 0) {
        themes[0] = g_cached_is_light ? "WhiteSur-light" : "WhiteSur-dark";
        themes[1] = "WhiteSur";
        themes[2] = g_cached_is_light ? "Slot-Light-Icons" : "Slot-Dark-Icons";
    } else {
        themes[0] = g_cached_is_light ? "Slot-Light-Icons" : "Slot-Dark-Icons";
        themes[1] = g_cached_is_light ? "Slot-Dark-Icons" : "Slot-Light-Icons";
        themes[2] = "Papirus";
    }

    const char *subdirs[] = {
        "apps/scalable", "48x48/apps", "64x64/apps", "32x32/apps",
        "apps/48", "apps/32", "apps/64", "apps/24", "apps/16",
        "categories/22", "categories/32", "categories/24",
        "places/scalable", "48x48/places", "places/48", "places/32",
        "status/24", "status/22"
    };

    for (int t = 0; t < 3 && g_existing_icon_dir_count < 64; t++) {
        for (size_t i = 0; i < sizeof(subdirs) / sizeof(subdirs[0]) && g_existing_icon_dir_count < 64; i++) {
            char dir_path[512];
            snprintf(dir_path, sizeof(dir_path), "%.255s/.local/share/icons/%s/%s", g_cached_home, themes[t], subdirs[i]);
            if (access(dir_path, X_OK) == 0) {
                snprintf(g_existing_icon_dirs[g_existing_icon_dir_count], sizeof(g_existing_icon_dirs[0]), "%s", dir_path);
                g_existing_icon_dir_count++;
            }
        }
    }

    const char *sys_dirs[] = {
        "/usr/share/icons/hicolor/scalable/apps",
        "/usr/share/icons/hicolor/48x48/apps",
        "/usr/share/icons/hicolor/256x256/apps",
        "/usr/share/icons/hicolor/128x128/apps",
        "/usr/share/icons/hicolor/64x64/apps",
        "/usr/share/icons/hicolor/32x32/apps",
        "/usr/share/pixmaps"
    };

    for (size_t i = 0; i < sizeof(sys_dirs) / sizeof(sys_dirs[0]) && g_existing_icon_dir_count < 64; i++) {
        if (access(sys_dirs[i], X_OK) == 0) {
            snprintf(g_existing_icon_dirs[g_existing_icon_dir_count], sizeof(g_existing_icon_dirs[0]), "%s", sys_dirs[i]);
            g_existing_icon_dir_count++;
        }
    }
}

// Resolução ultra-rápida do ícone usando apenas diretórios pré-validados
static void resolve_icon_path(char *dest, size_t dest_size, const char *icon_name) {
    if (!icon_name || icon_name[0] == '\0') {
        dest[0] = '\0';
        return;
    }
    if (icon_name[0] == '/') {
        if (access(icon_name, R_OK) == 0) {
            snprintf(dest, dest_size, "%s", icon_name);
            return;
        }
    }

    ensure_icon_env_cached();
    char test_path[1024];

    for (int i = 0; i < g_existing_icon_dir_count; i++) {
        snprintf(test_path, sizeof(test_path), "%.511s/%.255s.svg", g_existing_icon_dirs[i], icon_name);
        if (access(test_path, R_OK) == 0) {
            snprintf(dest, dest_size, "%.*s", (int)(dest_size - 1), test_path);
            return;
        }
        snprintf(test_path, sizeof(test_path), "%.511s/%.255s.png", g_existing_icon_dirs[i], icon_name);
        if (access(test_path, R_OK) == 0) {
            snprintf(dest, dest_size, "%.*s", (int)(dest_size - 1), test_path);
            return;
        }
    }

    snprintf(dest, dest_size, "%.*s", (int)(dest_size - 1), icon_name);
}

static void parse_desktop_file(const char *filepath) {
    if (g_app_count >= MAX_APPS) return;

    FILE *f = fopen(filepath, "r");
    if (!f) return;

    char line[512];
    int in_entry = 0;
    char name[512] = {0};
    char exec[512] = {0};
    char icon[512] = {0};
    char comment[512] = {0};
    int no_display = 0;
    int terminal = 0;

    while (fgets(line, sizeof(line), f)) {
        char *nl = strchr(line, '\n');
        if (nl) *nl = '\0';
        char *cr = strchr(line, '\r');
        if (cr) *cr = '\0';

        if (line[0] == '[') {
            if (strcmp(line, "[Desktop Entry]") == 0) {
                in_entry = 1;
            } else {
                in_entry = 0;
            }
            continue;
        }
        if (!in_entry) continue;

        if (strncmp(line, "Name=", 5) == 0 && name[0] == '\0') {
            snprintf(name, sizeof(name), "%s", line + 5);
        } else if (strncmp(line, "Exec=", 5) == 0 && exec[0] == '\0') {
            clean_exec(exec, line + 5, sizeof(exec));
        } else if (strncmp(line, "Icon=", 5) == 0 && icon[0] == '\0') {
            snprintf(icon, sizeof(icon), "%s", line + 5);
        } else if (strncmp(line, "Comment=", 8) == 0 && comment[0] == '\0') {
            snprintf(comment, sizeof(comment), "%s", line + 8);
        } else if (strncmp(line, "NoDisplay=true", 14) == 0) {
            no_display = 1;
        } else if (strncmp(line, "Terminal=true", 13) == 0) {
            terminal = 1;
        }
    }
    fclose(f);

    if (no_display || name[0] == '\0' || exec[0] == '\0') return;

    // Evita duplicatas por nome
    for (int i = 0; i < g_app_count; i++) {
        if (strcasecmp(g_apps[i].name, name) == 0) return;
    }

    // Armazena o nome bruto do ícone; a resolução no disco acontece APENAS nos apps que casarem com a busca!
    snprintf(g_apps[g_app_count].name, sizeof(g_apps[g_app_count].name), "%s", name);
    snprintf(g_apps[g_app_count].exec, sizeof(g_apps[g_app_count].exec), "%s", exec);
    snprintf(g_apps[g_app_count].icon, sizeof(g_apps[g_app_count].icon), "%s", icon);
    snprintf(g_apps[g_app_count].comment, sizeof(g_apps[g_app_count].comment), "%s", comment);
    g_apps[g_app_count].terminal = terminal;
    g_app_count++;
}

static void scan_desktop_dir(const char *dirpath) {
    DIR *dir = opendir(dirpath);
    if (!dir) return;

    struct dirent *entry;
    while ((entry = readdir(dir)) != NULL) {
        if (entry->d_name[0] == '.') continue;
        size_t len = strlen(entry->d_name);
        if (len > 8 && strcmp(entry->d_name + len - 8, ".desktop") == 0) {
            char fullpath[1024];
            snprintf(fullpath, sizeof(fullpath), "%s/%s", dirpath, entry->d_name);
            parse_desktop_file(fullpath);
        }
    }
    closedir(dir);
}

static int is_heavy_skip_dir(const char *name) {
    return (
        strcmp(name, ".local") == 0 ||
        strcmp(name, ".config") == 0 ||
        strcmp(name, ".cache") == 0 ||
        strcmp(name, ".gemini") == 0 ||
        strcmp(name, ".git") == 0 ||
        strcmp(name, "node_modules") == 0 ||
        strcmp(name, ".cargo") == 0 ||
        strcmp(name, ".rustup") == 0 ||
        strcmp(name, ".npm") == 0 ||
        strcmp(name, ".mozilla") == 0 ||
        strcmp(name, ".steam") == 0 ||
        strcmp(name, ".var") == 0 ||
        strcmp(name, ".wine") == 0 ||
        strcmp(name, ".vscode") == 0 ||
        strcmp(name, ".venv") == 0 ||
        strcmp(name, "venv") == 0 ||
        strcmp(name, "__pycache__") == 0 ||
        strcmp(name, ".thumbnails") == 0 ||
        strcmp(name, ".pki") == 0 ||
        strcmp(name, ".gnupg") == 0 ||
        strcmp(name, ".ssh") == 0 ||
        strcmp(name, ".dbus") == 0 ||
        strcmp(name, ".gradle") == 0 ||
        strcmp(name, ".m2") == 0 ||
        strcmp(name, "Trash") == 0
    );
}

// Varredura estrita e ultra-rápida de arquivos do usuário usando d_type (zero lstat() em arquivos que não casam!)
static void scan_user_files(const char *dirpath, const char *query, int depth) {
    if (g_file_count >= MAX_FILES || depth > 3) return;

    DIR *dir = opendir(dirpath);
    if (!dir) return;

    uid_t user_uid = getuid();

    struct dirent *entry;
    while ((entry = readdir(dir)) != NULL && g_file_count < MAX_FILES) {
        const char *dname = entry->d_name;
        if (dname[0] == '.' && (dname[1] == '\0' || (dname[1] == '.' && dname[2] == '\0'))) continue;

        if (is_heavy_skip_dir(dname)) continue;

        unsigned char dt = entry->d_type;

        // Caminho rápido para arquivos regulares: filtra pelo nome ANTES de qualquer syscall lstat()
        if (dt == DT_REG) {
            if (strcasestr(dname, query) == NULL) continue;
        } else if (dt == DT_LNK || dt == DT_FIFO || dt == DT_SOCK || dt == DT_CHR || dt == DT_BLK) {
            continue;
        } else if (dt == DT_DIR && depth >= 3) {
            continue;
        }

        char fullpath[1024];
        snprintf(fullpath, sizeof(fullpath), "%.750s/%.255s", dirpath, dname);

        struct stat st;
        if (lstat(fullpath, &st) != 0) continue;

        // Estritamente arquivos pertencentes ao usuário (NUNCA root)
        if (st.st_uid != user_uid) continue;

        if (S_ISDIR(st.st_mode)) {
            scan_user_files(fullpath, query, depth + 1);
        } else if (S_ISREG(st.st_mode)) {
            if (dt != DT_REG && strcasestr(dname, query) == NULL) continue;

            char ext[64] = "file";
            const char *dot = strrchr(dname, '.');
            if (dot && dot != dname && strlen(dot + 1) < sizeof(ext)) {
                snprintf(ext, sizeof(ext), "%s", dot + 1);
            } else if (dname[0] == '.') {
                snprintf(ext, sizeof(ext), "dotfile");
            }

            snprintf(g_files[g_file_count].name, sizeof(g_files[g_file_count].name), "%s", dname);
            snprintf(g_files[g_file_count].path, sizeof(g_files[g_file_count].path), "%s", fullpath);
            snprintf(g_files[g_file_count].ext, sizeof(g_files[g_file_count].ext), "%s", ext);
            g_file_count++;
        }
    }
    closedir(dir);
}

static void do_query(const char *query) {
    scan_desktop_dir("/usr/share/applications");
    char user_app_dir[512];
    const char *home = qs_get_home();
    snprintf(user_app_dir, sizeof(user_app_dir), "%s/.local/share/applications", home);
    scan_desktop_dir(user_app_dir);

    int query_len = query ? (int)strlen(query) : 0;

    AppEntry matched_apps[MAX_APPS];
    int matched_app_count = 0;

    for (int i = 0; i < g_app_count && matched_app_count < 100; i++) {
        if (query_len == 0 ||
            strcasestr(g_apps[i].name, query) != NULL ||
            strcasestr(g_apps[i].exec, query) != NULL) {
            matched_apps[matched_app_count] = g_apps[i];
            char resolved_icon[512] = {0};
            resolve_icon_path(resolved_icon, sizeof(resolved_icon), matched_apps[matched_app_count].icon);
            snprintf(matched_apps[matched_app_count].icon, sizeof(matched_apps[matched_app_count].icon), "%s", resolved_icon);
            matched_app_count++;
        }
    }

    if (query_len > 0) {
        scan_user_files(home, query, 0);
    }

    printf("{\"apps\":[");
    for (int i = 0; i < matched_app_count; i++) {
        if (i > 0) printf(",");
        printf("{\"name\":\"");
        json_escape_print(matched_apps[i].name);
        printf("\",\"exec\":\"");
        json_escape_print(matched_apps[i].exec);
        printf("\",\"icon\":\"");
        json_escape_print(matched_apps[i].icon);
        printf("\",\"terminal\":%d}", matched_apps[i].terminal);
    }
    printf("],\"files\":[");
    for (int i = 0; i < g_file_count && i < 50; i++) {
        if (i > 0) printf(",");
        printf("{\"name\":\"");
        json_escape_print(g_files[i].name);
        printf("\",\"path\":\"");
        json_escape_print(g_files[i].path);
        printf("\",\"ext\":\"");
        json_escape_print(g_files[i].ext);
        printf("\"}");
    }
    printf("]}\n");
}

static void do_openers(const char *filepath) {
    char nvim_icon[512] = {0};
    char sys_icon[512] = {0};
    char dolphin_icon[512] = {0};
    resolve_icon_path(nvim_icon, sizeof(nvim_icon), "nvim");
    resolve_icon_path(sys_icon, sizeof(sys_icon), "preferences-system");
    resolve_icon_path(dolphin_icon, sizeof(dolphin_icon), "org.kde.dolphin");

    printf("{\"file\":\"");
    json_escape_print(filepath);
    printf("\",\"openers\":[");
    // Regra 4: Neovim sempre em primeiro no topo!
    printf("{\"name\":\"Neovim\",\"cmd\":\"kitty -e nvim \\\"%s\\\"\",\"icon\":\"", filepath);
    json_escape_print(nvim_icon);
    printf("\"}");
    printf(",{\"name\":\"Padrão do Sistema\",\"cmd\":\"xdg-open \\\"%s\\\"\",\"icon\":\"", filepath);
    json_escape_print(sys_icon);
    printf("\"}");
    printf(",{\"name\":\"Gerenciador Dolphin\",\"cmd\":\"dolphin --select \\\"%s\\\"\",\"icon\":\"", filepath);
    json_escape_print(dolphin_icon);
    printf("\"}");
    printf("]}\n");
}

static void do_launch(const char *cmd) {
    if (!cmd || cmd[0] == '\0') return;

    pid_t pid = fork();
    if (pid == 0) {
        setsid();
        pid_t pid2 = fork();
        if (pid2 == 0) {
            const char *home = getenv("HOME");
            if (home && home[0] != '\0') {
                if (chdir(home) != 0) {
                    // ignora erro de chdir
                }
            }

            int devnull = open("/dev/null", O_RDWR);
            if (devnull >= 0) {
                dup2(devnull, STDIN_FILENO);
                dup2(devnull, STDOUT_FILENO);
                dup2(devnull, STDERR_FILENO);
                if (devnull > 2) close(devnull);
            }

            if (home && home[0] != '\0') {
                char ld_path[512] = {0};
                char qt_plugins[768] = {0};
                snprintf(ld_path, sizeof(ld_path), "%.480s/.local/lib", home);
                snprintf(qt_plugins, sizeof(qt_plugins),
                         "%.480s/.local/lib/qt6/plugins:/usr/lib/x86_64-linux-gnu/qt6/plugins:/usr/lib/qt6/plugins:/usr/lib64/qt6/plugins", home);
                setenv("LD_LIBRARY_PATH", ld_path, 1);
                setenv("QT_PLUGIN_PATH", qt_plugins, 1);
            }
            setenv("QT_QPA_PLATFORMTHEME", "kde", 1);
            setenv("QT_QPA_PLATFORM", "wayland;xcb", 0);

            execl("/bin/sh", "sh", "-c", cmd, (char *)NULL);
            _exit(1);
        }
        _exit(0);
    }
    if (pid > 0) {
        waitpid(pid, NULL, 0);
    }
}

int main(int argc, char *argv[]) {
    if (argc < 2) {
        do_query("");
        return 0;
    }

    const char *subcmd = argv[1];
    if (strcmp(subcmd, "query") == 0) {
        const char *q = (argc >= 3) ? argv[2] : "";
        do_query(q);
    } else if (strcmp(subcmd, "openers") == 0) {
        const char *path = (argc >= 3) ? argv[2] : "";
        do_openers(path);
    } else if (strcmp(subcmd, "launch") == 0) {
        if (argc >= 3) {
            do_launch(argv[2]);
        }
    } else {
        do_query(subcmd);
    }

    return 0;
}
