#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <ctype.h>
#include <dirent.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <fcntl.h>
#include <limits.h>
#include <time.h>
#include "qs-paths.h"

#define CACHE_DIR (qs_cache_dir())
#define WALLPAPER_DIR (qs_cpath("wallpapers"))
#define SAVED_DIR (qs_cpath("wallpapers/saved"))
#define THUMBS_DIR (qs_cpath("wallpapers/thumbs"))
#define CURRENT_WALL_FILE (qs_cpath("current_wallpaper"))
#define LAST_SAVED_WALL_FILE (qs_cpath("last_saved_wallpaper"))
#define SAVED_HISTORY_FILE (qs_cpath("saved_wallpaper_history"))

#define MAX_WALLPAPERS 128
#define MAX_SAVED_HISTORY 64
#define BUFFER_SIZE (1024 * 1024 * 4) // 4MB para payload da API (múltiplas páginas)

typedef struct {
    char id[32];
    char category[32];
    char resolution[32];
    char full_url[256];
    char thumb_url[256];
    char color[16];
} WallpaperItem;

static const char *get_temp_wall_dir(void) {
    static char dir[128] = {0};
    if (dir[0] == '\0') {
        snprintf(dir, sizeof(dir), "/tmp/quickshell-wallpapers-%u", (unsigned)getuid());
    }
    return dir;
}

static int read_trimmed_line(const char *file_path, char *out, size_t out_sz) {
    if (!file_path || !out || out_sz == 0) return 0;
    out[0] = '\0';
    FILE *f = fopen(file_path, "r");
    if (!f) return 0;

    int ok = 0;
    if (fgets(out, (int)out_sz, f) != NULL) {
        size_t len = strlen(out);
        while (len > 0 && (out[len - 1] == '\n' || out[len - 1] == '\r')) {
            out[--len] = '\0';
        }
        ok = (len > 0);
    }
    fclose(f);
    return ok;
}

static void write_line_file(const char *file_path, const char *line) {
    if (!file_path) return;
    FILE *f = fopen(file_path, "w");
    if (!f) return;
    if (line && line[0] != '\0') {
        fprintf(f, "%s\n", line);
    }
    fclose(f);
}

static int is_path_temporary(const char *path) {
    if (!path || path[0] == '\0') return 0;
    if (strncmp(path, "/tmp/", 5) == 0) return 1;
    const char *slash = strrchr(path, '/');
    const char *base = slash ? (slash + 1) : path;
    return (strncmp(base, "temp_", 5) == 0);
}

static int is_supported_image_ext(const char *name) {
    if (!name) return 0;
    const char *ext = strrchr(name, '.');
    if (!ext) return 0;
    return (strcasecmp(ext, ".jpg") == 0 || strcasecmp(ext, ".jpeg") == 0 ||
            strcasecmp(ext, ".png") == 0 || strcasecmp(ext, ".webp") == 0);
}

static void sanitize_id_token(const char *raw_id, char *out, size_t out_sz) {
    if (!out || out_sz == 0) return;
    out[0] = '\0';
    if (!raw_id) return;
    size_t d = 0;
    for (size_t s = 0; raw_id[s] != '\0' && d + 1 < out_sz; s++) {
        unsigned char c = (unsigned char)raw_id[s];
        if (isalnum(c) || c == '_' || c == '-') {
            out[d++] = (char)c;
        }
    }
    out[d] = '\0';
}

static const char *detect_image_ext(const char *url) {
    if (!url) return ".jpg";
    if (strcasestr(url, ".png")) return ".png";
    if (strcasestr(url, ".webp")) return ".webp";
    if (strcasestr(url, ".jpeg")) return ".jpeg";
    return ".jpg";
}

static void cleanup_legacy_temp_files(void) {
    DIR *d = opendir(WALLPAPER_DIR);
    if (!d) return;

    struct dirent *ent = NULL;
    while ((ent = readdir(d)) != NULL) {
        if (strncmp(ent->d_name, "temp_", 5) != 0) continue;
        char legacy_path[PATH_MAX] = {0};
        int n = snprintf(legacy_path, sizeof(legacy_path), "%.3800s/%.255s", WALLPAPER_DIR, ent->d_name);
        if (n > 0 && (size_t)n < sizeof(legacy_path)) {
            unlink(legacy_path);
        }
    }
    closedir(d);
}

static void ensure_directories(void) {
    qs_ensure_cache_dir();
    mkdir(WALLPAPER_DIR, 0755);
    mkdir(SAVED_DIR, 0755);
    mkdir(THUMBS_DIR, 0755);
    mkdir(get_temp_wall_dir(), 0700);
    cleanup_legacy_temp_files();
}

static int copy_file_bytes(const char *src, const char *dst) {
    if (!src || !dst) return -1;
    int in_fd = -1;
    int out_fd = -1;
    int rc = -1;
    char tmp_dst[PATH_MAX] = {0};

    int n = snprintf(tmp_dst, sizeof(tmp_dst), "%.4000s.tmp.%ld", dst, (long)getpid());
    if (n <= 0 || (size_t)n >= sizeof(tmp_dst)) goto cleanup;

    in_fd = open(src, O_RDONLY);
    if (in_fd < 0) goto cleanup;

    out_fd = open(tmp_dst, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (out_fd < 0) goto cleanup;

    char buf[65536];
    ssize_t r = 0;
    while ((r = read(in_fd, buf, sizeof(buf))) > 0) {
        ssize_t off = 0;
        while (off < r) {
            ssize_t w = write(out_fd, buf + off, (size_t)(r - off));
            if (w <= 0) goto cleanup;
            off += w;
        }
    }
    if (r < 0) goto cleanup;

    close(out_fd);
    out_fd = -1;
    if (rename(tmp_dst, dst) != 0) goto cleanup;
    rc = 0;

cleanup:
    if (in_fd >= 0) close(in_fd);
    if (out_fd >= 0) close(out_fd);
    if (rc != 0 && tmp_dst[0] != '\0') unlink(tmp_dst);
    return rc;
}

static int download_url_to_file(const char *url, const char *dst) {
    if (!url || !dst) return -1;
    char tmp_dst[PATH_MAX] = {0};
    int n = snprintf(tmp_dst, sizeof(tmp_dst), "%.4000s.dl.%ld", dst, (long)getpid());
    if (n <= 0 || (size_t)n >= sizeof(tmp_dst)) return -1;

    pid_t pid = fork();
    if (pid == 0) {
        int dn = open("/dev/null", O_RDWR);
        if (dn >= 0) {
            dup2(dn, STDIN_FILENO);
            dup2(dn, STDOUT_FILENO);
            dup2(dn, STDERR_FILENO);
            if (dn > 2) close(dn);
        }
        char *const argv[] = {
            "curl", "-s", "-L", "--fail", "--max-time", "45",
            "-o", tmp_dst, (char *)url, NULL
        };
        execvp("curl", argv);
        _exit(127);
    }
    if (pid < 0) return -1;

    int status = 0;
    if (waitpid(pid, &status, 0) < 0) {
        unlink(tmp_dst);
        return -1;
    }
    if (WIFEXITED(status) && WEXITSTATUS(status) == 0 && access(tmp_dst, R_OK) == 0) {
        struct stat st;
        if (stat(tmp_dst, &st) == 0 && st.st_size > 0 && rename(tmp_dst, dst) == 0) {
            return 0;
        }
    }
    unlink(tmp_dst);
    return -1;
}

static void spawn_detached(char *const argv[]) {
    if (!argv || !argv[0]) return;
    pid_t pid = fork();
    if (pid == 0) {
        int dn = open("/dev/null", O_RDWR);
        if (dn >= 0) {
            dup2(dn, STDIN_FILENO);
            dup2(dn, STDOUT_FILENO);
            dup2(dn, STDERR_FILENO);
            if (dn > 2) close(dn);
        }
        execvp(argv[0], argv);
        _exit(127);
    }
}

static int history_contains(char entries[][PATH_MAX], int count, const char *path) {
    if (!path || path[0] == '\0') return 0;
    for (int i = 0; i < count; i++) {
        if (strcmp(entries[i], path) == 0) return 1;
    }
    return 0;
}

static int load_saved_history(char entries[][PATH_MAX], int max_entries) {
    if (!entries || max_entries <= 0) return 0;
    int count = 0;

    FILE *f = fopen(SAVED_HISTORY_FILE, "r");
    if (f) {
        char line[PATH_MAX] = {0};
        while (count < max_entries && fgets(line, (int)sizeof(line), f) != NULL) {
            size_t len = strlen(line);
            while (len > 0 && (line[len - 1] == '\n' || line[len - 1] == '\r')) {
                line[--len] = '\0';
            }
            if (len == 0 || is_path_temporary(line) || access(line, R_OK) != 0) continue;
            if (!history_contains(entries, count, line)) {
                snprintf(entries[count], PATH_MAX, "%s", line);
                count++;
            }
        }
        fclose(f);
    }

    if (count == 0) {
        char fallback[PATH_MAX] = {0};
        if (read_trimmed_line(LAST_SAVED_WALL_FILE, fallback, sizeof(fallback)) &&
            !is_path_temporary(fallback) && access(fallback, R_OK) == 0) {
            snprintf(entries[0], PATH_MAX, "%s", fallback);
            count = 1;
        }
    }
    return count;
}

static void save_history_list(char entries[][PATH_MAX], int count) {
    FILE *f = fopen(SAVED_HISTORY_FILE, "w");
    if (f) {
        for (int i = 0; i < count; i++) {
            if (entries[i][0] != '\0') {
                fprintf(f, "%s\n", entries[i]);
            }
        }
        fclose(f);
    }
    if (count > 0 && entries[0][0] != '\0') {
        write_line_file(LAST_SAVED_WALL_FILE, entries[0]);
    } else {
        write_line_file(LAST_SAVED_WALL_FILE, "");
    }
}

static void record_saved_history(const char *path) {
    if (!path || path[0] == '\0' || is_path_temporary(path) || access(path, R_OK) != 0) return;
    char (*existing)[PATH_MAX] = calloc(MAX_SAVED_HISTORY, PATH_MAX);
    char (*next)[PATH_MAX] = calloc(MAX_SAVED_HISTORY, PATH_MAX);
    if (!existing || !next) goto cleanup;

    int prev_count = load_saved_history(existing, MAX_SAVED_HISTORY);
    int next_count = 0;
    snprintf(next[next_count++], PATH_MAX, "%s", path);
    for (int i = 0; i < prev_count && next_count < MAX_SAVED_HISTORY; i++) {
        if (strcmp(existing[i], path) != 0) {
            snprintf(next[next_count++], PATH_MAX, "%s", existing[i]);
        }
    }
    save_history_list(next, next_count);

cleanup:
    free(existing);
    free(next);
}

static void remove_from_saved_history(const char *path) {
    if (!path || path[0] == '\0') return;
    char (*existing)[PATH_MAX] = calloc(MAX_SAVED_HISTORY, PATH_MAX);
    char (*next)[PATH_MAX] = calloc(MAX_SAVED_HISTORY, PATH_MAX);
    if (!existing || !next) goto cleanup;

    int prev_count = load_saved_history(existing, MAX_SAVED_HISTORY);
    int next_count = 0;
    for (int i = 0; i < prev_count && next_count < MAX_SAVED_HISTORY; i++) {
        if (strcmp(existing[i], path) != 0) {
            snprintf(next[next_count++], PATH_MAX, "%s", existing[i]);
        }
    }
    save_history_list(next, next_count);

cleanup:
    free(existing);
    free(next);
}

static void replace_in_saved_history(const char *old_path, const char *new_path) {
    if (!old_path || !new_path || old_path[0] == '\0' || new_path[0] == '\0') return;
    char (*existing)[PATH_MAX] = calloc(MAX_SAVED_HISTORY, PATH_MAX);
    char (*next)[PATH_MAX] = calloc(MAX_SAVED_HISTORY, PATH_MAX);
    if (!existing || !next) goto cleanup;

    FILE *f = fopen(SAVED_HISTORY_FILE, "r");
    int prev_count = 0;
    if (f) {
        char line[PATH_MAX] = {0};
        while (prev_count < MAX_SAVED_HISTORY && fgets(line, (int)sizeof(line), f) != NULL) {
            size_t len = strlen(line);
            while (len > 0 && (line[len - 1] == '\n' || line[len - 1] == '\r')) {
                line[--len] = '\0';
            }
            if (len == 0) continue;
            snprintf(existing[prev_count++], PATH_MAX, "%s", line);
        }
        fclose(f);
    }

    int next_count = 0;
    for (int i = 0; i < prev_count && next_count < MAX_SAVED_HISTORY; i++) {
        const char *cand = (strcmp(existing[i], old_path) == 0) ? new_path : existing[i];
        if (!is_path_temporary(cand) && access(cand, R_OK) == 0 && !history_contains(next, next_count, cand)) {
            snprintf(next[next_count++], PATH_MAX, "%s", cand);
        }
    }
    if (next_count > 0) {
        save_history_list(next, next_count);
    }

cleanup:
    free(existing);
    free(next);
}

static void preserve_current_if_saved(void) {
    char cur[PATH_MAX] = {0};
    if (read_trimmed_line(CURRENT_WALL_FILE, cur, sizeof(cur))) {
        if (!is_path_temporary(cur) && access(cur, R_OK) == 0) {
            record_saved_history(cur);
        }
    }
}

static int resolve_previous_saved_wallpaper(char *out, size_t out_sz, const char *exclude_path) {
    if (!out || out_sz == 0) return 0;
    out[0] = '\0';

    char (*history)[PATH_MAX] = calloc(MAX_SAVED_HISTORY, PATH_MAX);
    if (history) {
        int hcount = load_saved_history(history, MAX_SAVED_HISTORY);
        for (int i = 0; i < hcount; i++) {
            if (!is_path_temporary(history[i]) &&
                (!exclude_path || strcmp(history[i], exclude_path) != 0) &&
                access(history[i], R_OK) == 0) {
                int n = snprintf(out, out_sz, "%s", history[i]);
                if (n > 0 && (size_t)n < out_sz) {
                    free(history);
                    return 1;
                }
            }
        }
        free(history);
        history = NULL;
    }

    char last_saved[PATH_MAX] = {0};
    if (read_trimmed_line(LAST_SAVED_WALL_FILE, last_saved, sizeof(last_saved))) {
        if (!is_path_temporary(last_saved) &&
            (!exclude_path || strcmp(last_saved, exclude_path) != 0) &&
            access(last_saved, R_OK) == 0) {
            int n = snprintf(out, out_sz, "%s", last_saved);
            if (n > 0 && (size_t)n < out_sz) return 1;
        }
    }

    DIR *d = opendir(SAVED_DIR);
    if (!d) return 0;

    char best[PATH_MAX] = {0};
    struct dirent *ent = NULL;
    while ((ent = readdir(d)) != NULL) {
        if (ent->d_name[0] == '.') continue;
        if (!is_supported_image_ext(ent->d_name)) continue;
        char candidate[PATH_MAX] = {0};
        int n = snprintf(candidate, sizeof(candidate), "%.3800s/%.255s", SAVED_DIR, ent->d_name);
        if (n <= 0 || (size_t)n >= sizeof(candidate)) continue;
        if (exclude_path && strcmp(candidate, exclude_path) == 0) continue;
        if (access(candidate, R_OK) == 0) {
            if (best[0] == '\0' || strcmp(candidate, best) < 0) {
                snprintf(best, sizeof(best), "%s", candidate);
            }
        }
    }
    closedir(d);

    if (best[0] != '\0') {
        int n = snprintf(out, out_sz, "%s", best);
        return (n > 0 && (size_t)n < out_sz);
    }
    return 0;
}

// Gera miniatura JPEG leve (~10KB, 320x192) para carregamento instantâneo no WallpaperMenuScreen sem decodificar 4K/8K
static int generate_saved_thumb(const char *src_path, const char *filename) {
    if (!src_path || !filename || filename[0] == '\0') return -1;
    if (strchr(filename, '/') != NULL) return -1;

    struct stat src_st;
    if (stat(src_path, &src_st) != 0) return -1;

    char thumb_path[PATH_MAX];
    char tmp_path[PATH_MAX];
    int n1 = snprintf(thumb_path, sizeof(thumb_path), "%.3800s/%.255s.jpg", THUMBS_DIR, filename);
    int n2 = snprintf(tmp_path, sizeof(tmp_path), "%.3790s/.%.255s.tmp.jpg", THUMBS_DIR, filename);
    if (n1 < 0 || (size_t)n1 >= sizeof(thumb_path) || n2 < 0 || (size_t)n2 >= sizeof(tmp_path)) return -1;

    struct stat th_st;
    if (stat(thumb_path, &th_st) == 0 && th_st.st_mtime >= src_st.st_mtime && th_st.st_size > 256) {
        return 0;
    }

    pid_t pid = fork();
    if (pid == 0) {
        int dn = open("/dev/null", O_RDWR);
        if (dn >= 0) {
            dup2(dn, STDIN_FILENO);
            dup2(dn, STDOUT_FILENO);
            dup2(dn, STDERR_FILENO);
            if (dn > 2) close(dn);
        }
        char *const argv[] = {
            "ffmpeg", "-y", "-loglevel", "error",
            "-i", (char *)src_path,
            "-vf", "scale=320:192:force_original_aspect_ratio=increase,crop=320:192",
            "-frames:v", "1", "-q:v", "4",
            tmp_path, NULL
        };
        execvp("ffmpeg", argv);
        _exit(127);
    } else if (pid > 0) {
        int status = 0;
        waitpid(pid, &status, 0);
        if (WIFEXITED(status) && WEXITSTATUS(status) == 0 && access(tmp_path, R_OK) == 0) {
            if (rename(tmp_path, thumb_path) == 0) return 0;
        }
        unlink(tmp_path);
    }
    return -1;
}

static int prewarm_saved_thumbs(void) {
    ensure_directories();
    DIR *d = opendir(SAVED_DIR);
    if (!d) return 0;

    int generated = 0;
    struct dirent *ent;
    while ((ent = readdir(d)) != NULL) {
        if (ent->d_name[0] == '.') continue;
        const char *ext = strrchr(ent->d_name, '.');
        if (!ext) continue;
        if (strcasecmp(ext, ".jpg") != 0 && strcasecmp(ext, ".jpeg") != 0 &&
            strcasecmp(ext, ".png") != 0 && strcasecmp(ext, ".webp") != 0) {
            continue;
        }
        char full_path[PATH_MAX];
        int n = snprintf(full_path, sizeof(full_path), "%.3800s/%.255s", SAVED_DIR, ent->d_name);
        if (n > 0 && (size_t)n < sizeof(full_path)) {
            if (generate_saved_thumb(full_path, ent->d_name) == 0) {
                generated++;
            }
        }
    }
    closedir(d);

    // Remove miniaturas órfãs cujos papéis de parede foram apagados ou renomeados
    DIR *td = opendir(THUMBS_DIR);
    if (td) {
        struct dirent *tent;
        while ((tent = readdir(td)) != NULL) {
            if (tent->d_name[0] == '.') continue;
            size_t len = strlen(tent->d_name);
            if (len <= 4 || strcmp(tent->d_name + len - 4, ".jpg") != 0) continue;
            char orig_name[256];
            size_t base_len = (len - 4 < sizeof(orig_name) - 1) ? (len - 4) : (sizeof(orig_name) - 1);
            memcpy(orig_name, tent->d_name, base_len);
            orig_name[base_len] = '\0';

            char orig_path[PATH_MAX];
            int n1 = snprintf(orig_path, sizeof(orig_path), "%.3800s/%.255s", SAVED_DIR, orig_name);
            if (n1 > 0 && (size_t)n1 < sizeof(orig_path) && access(orig_path, F_OK) != 0) {
                char stale_thumb[PATH_MAX];
                int n2 = snprintf(stale_thumb, sizeof(stale_thumb), "%.3800s/%.255s", THUMBS_DIR, tent->d_name);
                if (n2 > 0 && (size_t)n2 < sizeof(stale_thumb)) {
                    unlink(stale_thumb);
                }
            }
        }
        closedir(td);
    }

    printf("{\"status\":\"ok\",\"thumbs\":%d}\n", generated);
    return 0;
}

// Codifica caracteres para URL
static void url_encode(const char *src, char *dest, size_t dest_size) {
    size_t d = 0;
    for (size_t s = 0; src[s] != '\0' && d + 4 < dest_size; s++) {
        unsigned char c = (unsigned char)src[s];
        if (isalnum(c) || c == '-' || c == '_' || c == '.' || c == '~') {
            dest[d++] = c;
        } else if (c == ' ') {
            dest[d++] = '+';
        } else {
            snprintf(&dest[d], 4, "%%%02X", c);
            d += 3;
        }
    }
    dest[d] = '\0';
}

// Desescapa barras inclinadas no JSON (\/ -> /)
static void unescape_slashes(char *str) {
    char *src = str;
    char *dst = str;
    while (*src) {
        if (src[0] == '\\' && src[1] == '/') {
            src++;
        }
        *dst++ = *src++;
    }
    *dst = '\0';
}

// Extrai valor de string em um campo JSON
static int json_extract_string(const char *json_obj, const char *key, char *out, size_t max_len) {
    char search_pattern[64];
    snprintf(search_pattern, sizeof(search_pattern), "\"%s\":", key);
    const char *pos = strstr(json_obj, search_pattern);
    if (!pos) return 0;

    pos += strlen(search_pattern);
    while (*pos == ' ' || *pos == '\t' || *pos == '\n' || *pos == '\r') pos++;

    if (*pos != '"') return 0;
    pos++; // Pula aspas iniciais

    size_t i = 0;
    while (*pos && *pos != '"' && i + 1 < max_len) {
        if (*pos == '\\' && *(pos + 1)) {
            pos++;
        }
        out[i++] = *pos++;
    }
    out[i] = '\0';
    unescape_slashes(out);
    return 1;
}

// Extrai valor numérico em um campo JSON
static int json_extract_int(const char *json_obj, const char *key, int *out) {
    char search_pattern[64];
    snprintf(search_pattern, sizeof(search_pattern), "\"%s\":", key);
    const char *pos = strstr(json_obj, search_pattern);
    if (!pos) return 0;

    pos += strlen(search_pattern);
    while (*pos == ' ' || *pos == '\t' || *pos == '\n' || *pos == '\r') pos++;

    if (*pos == '-' || isdigit((unsigned char)*pos)) {
        *out = atoi(pos);
        return 1;
    }
    return 0;
}

// Notifica o Quickshell e sincroniza o papel de parede no SDDM
static void notify_quickshell_wallpaper(const char *path, int notify_ipc) {
    char sddm_bin[512] = {0};
    qs_tool_cmd(sddm_bin, sizeof(sddm_bin), "qs-sddm");

    if (path && path[0] != '\0') {
        if (notify_ipc) {
            char *const ipc_argv[] = {
                "quickshell", "ipc", "call", "wallpaper", "set", (char *)path, NULL
            };
            spawn_detached(ipc_argv);
        }

        char *const sddm_argv[] = {
            sddm_bin, "sync-wallpaper", (char *)path, NULL
        };
        spawn_detached(sddm_argv);
    } else {
        if (notify_ipc) {
            char *const ipc_argv[] = {
                "quickshell", "ipc", "call", "wallpaper", "reload", NULL
            };
            spawn_detached(ipc_argv);
        }

        char *const sddm_argv[] = {
            sddm_bin, "sync", NULL
        };
        spawn_detached(sddm_argv);
    }

    // Se o tema ativo do sistema for "wallpaper", regenera as cores automaticamente a partir do novo papel de parede
    char active_theme[64] = {0};
    if (!read_trimmed_line(qs_cpath("theme"), active_theme, sizeof(active_theme))) {
        read_trimmed_line(qs_wal_cpath("active_theme_name"), active_theme, sizeof(active_theme));
    }

    if (strcmp(active_theme, "wallpaper") == 0) {
        char mode[32] = "dark";
        if (!read_trimmed_line(qs_cpath("mode"), mode, sizeof(mode))) {
            if (!read_trimmed_line(qs_wal_cpath("current_mode"), mode, sizeof(mode))) {
                snprintf(mode, sizeof(mode), "dark");
            }
        }
        char wal_bin[512] = {0};
        qs_tool_cmd(wal_bin, sizeof(wal_bin), "wal-theme");
        char *const wal_argv[] = {
            wal_bin, mode, "wallpaper", NULL
        };
        spawn_detached(wal_argv);
    }
}

typedef struct {
    char filename[256];
    char path[PATH_MAX];
    time_t mtime;
} SavedFile;

static int compare_saved(const void *a, const void *b) {
    const SavedFile *fa = (const SavedFile *)a;
    const SavedFile *fb = (const SavedFile *)b;
    return strcasecmp(fa->filename, fb->filename);
}

static void extract_clean_id_from_path(const char *path, char *out, size_t out_sz) {
    if (!out || out_sz == 0) return;
    out[0] = '\0';
    if (!path || path[0] == '\0') return;
    const char *slash = strrchr(path, '/');
    const char *base = slash ? (slash + 1) : path;
    if (strncmp(base, "temp_", 5) == 0) {
        base += 5;
    }
    snprintf(out, out_sz, "%s", base);
    char *dot = strrchr(out, '.');
    if (dot && is_supported_image_ext(out)) {
        *dot = '\0';
    }
}

// Lista papéis de parede baixados localmente (coloca o papel de parede atual no índice 0, inclusive temporário em /tmp)
static int list_saved(const char *query) {
    ensure_directories();

    char current_wall[PATH_MAX] = {0};
    read_trimmed_line(CURRENT_WALL_FILE, current_wall, sizeof(current_wall));
    if (current_wall[0] == '\0' || access(current_wall, R_OK) != 0) {
        resolve_previous_saved_wallpaper(current_wall, sizeof(current_wall), NULL);
    }

    SavedFile files[MAX_WALLPAPERS];
    int count = 0;
    DIR *d = opendir(SAVED_DIR);
    if (d) {
        struct dirent *ent;
        while ((ent = readdir(d)) != NULL && count < MAX_WALLPAPERS) {
            if (ent->d_name[0] == '.') continue;
            if (!is_supported_image_ext(ent->d_name)) continue;

            if (query && query[0] != '\0' && !strcasestr(ent->d_name, query)) {
                continue;
            }

            char full_path[PATH_MAX];
            snprintf(full_path, sizeof(full_path), "%s/%s", SAVED_DIR, ent->d_name);

            struct stat st;
            if (stat(full_path, &st) == 0) {
                snprintf(files[count].filename, sizeof(files[count].filename), "%s", ent->d_name);
                snprintf(files[count].path, sizeof(files[count].path), "%s", full_path);
                files[count].mtime = st.st_mtime;
                count++;
            }
        }
        closedir(d);
    }

    if (count > 1) {
        qsort(files, count, sizeof(SavedFile), compare_saved);
    }

    int include_active_temp = 0;
    char temp_filename[256] = {0};
    char temp_display[256] = {0};

    if (current_wall[0] != '\0' && access(current_wall, R_OK) == 0) {
        if (is_path_temporary(current_wall)) {
            const char *slash = strrchr(current_wall, '/');
            const char *base = slash ? (slash + 1) : current_wall;
            snprintf(temp_filename, sizeof(temp_filename), "%s", base);
            extract_clean_id_from_path(current_wall, temp_display, sizeof(temp_display));
            if (temp_display[0] == '\0') {
                snprintf(temp_display, sizeof(temp_display), "temp");
            }
            if (!query || query[0] == '\0' || strcasestr(temp_display, query) || strcasestr(temp_filename, query)) {
                include_active_temp = 1;
            }
        } else {
            int match_idx = -1;
            for (int i = 0; i < count; i++) {
                if (strcmp(files[i].path, current_wall) == 0) {
                    match_idx = i;
                    break;
                }
            }
            if (match_idx > 0) {
                SavedFile active_item = files[match_idx];
                memmove(&files[1], &files[0], (size_t)match_idx * sizeof(SavedFile));
                files[0] = active_item;
            }
        }
    }

    int total_out = count + (include_active_temp ? 1 : 0);
    printf("{\"page\":1,\"last_page\":1,\"count\":%d,\"wallpapers\":[", total_out);

    int emitted = 0;
    if (include_active_temp) {
        printf("{\"id\":\"%s\",\"temp_id\":\"%s\",\"name\":\"%s\",\"category\":\"saved\","
               "\"is_temp\":true,\"is_current\":true,\"resolution\":\"Temp\","
               "\"full_url\":\"%s\",\"thumb_url\":\"file://%s\",\"color\":\"#1e1e2e\"}",
               temp_filename, temp_display, temp_display, current_wall, current_wall);
        emitted++;
    }

    for (int i = 0; i < count; i++) {
        char display_name[sizeof(files[0].filename)];
        memcpy(display_name, files[i].filename, sizeof(display_name));
        display_name[sizeof(display_name) - 1] = '\0';
        char *dot = strrchr(display_name, '.');
        if (dot) *dot = '\0';

        char thumb_path[PATH_MAX];
        const char *thumb_src = files[i].path;
        int tn = snprintf(thumb_path, sizeof(thumb_path), "%.3800s/%.255s.jpg", THUMBS_DIR, files[i].filename);
        if (tn > 0 && (size_t)tn < sizeof(thumb_path) && access(thumb_path, R_OK) == 0) {
            thumb_src = thumb_path;
        }

        int is_cur = (!include_active_temp && current_wall[0] != '\0' && strcmp(files[i].path, current_wall) == 0);
        printf("%s{\"id\":\"%s\",\"name\":\"%s\",\"category\":\"saved\","
               "\"is_temp\":false,\"is_current\":%s,\"resolution\":\"Local\","
               "\"full_url\":\"%s\",\"thumb_url\":\"file://%s\",\"color\":\"#1e1e2e\"}",
               (emitted > 0) ? "," : "",
               files[i].filename, display_name, is_cur ? "true" : "false", files[i].path, thumb_src);
        emitted++;
    }
    printf("]}\n");
    return 0;
}

// Busca na API do Wallhaven
static int do_search(const char *query, const char *category, const char *sort, const char *autoria, int page) {
    ensure_directories();

    // Categoria especial: baixadas localmente
    if (category && strcmp(category, "saved") == 0) {
        return list_saved(query);
    }

    // Mapeamento de categorias (Wallhaven 3-bit: General/Anime/People)
    const char *cat_code = "100"; // Padrão: Geral
    if (category && strcmp(category, "all") == 0) cat_code = "111";
    else if (category && strcmp(category, "general") == 0) cat_code = "100";
    else if (category && strcmp(category, "anime") == 0) cat_code = "010";
    else if (category && strcmp(category, "people") == 0) cat_code = "001";
    else if (category && strcmp(category, "general_anime") == 0) cat_code = "110";

    // Mapeamento de ordenação (suporte a mais recentes para sincronização em tempo real com o site)
    const char *sort_code = "date_added";
    const char *extra_params = "";
    if (strcmp(sort, "date_added") == 0 || strcmp(sort, "latest") == 0) {
        sort_code = "date_added";
        extra_params = "";
    } else if (strcmp(sort, "toplist") == 0) {
        sort_code = "toplist";
        extra_params = "&topRange=1M";
    } else if (strcmp(sort, "hot") == 0) {
        sort_code = "hot";
        extra_params = "";
    } else if (strcmp(sort, "views") == 0) {
        sort_code = "views";
        extra_params = "";
    } else if (strcmp(sort, "favorites") == 0) {
        sort_code = "favorites";
        extra_params = "";
    } else if (strcmp(sort, "random") == 0) {
        sort_code = "random";
        extra_params = "";
    }

    char effective_query[512] = "";
    if (query && query[0] != '\0') {
        snprintf(effective_query, sizeof(effective_query), "%s", query);
    }

    // Filtro de conteúdo criativo vs franquias comerciais (filmes, séries, jogos, quadrinhos)
    if (autoria && (strcmp(autoria, "creative") == 0 || strcmp(autoria, "autoral") == 0)) {
        const char *exclusion = (category && strcmp(category, "anime") == 0)
            ? "-movie -game -series -comics"
            : "-movie -game -series -comics -anime -manga";
        if (effective_query[0] != '\0') {
            strncat(effective_query, " ", sizeof(effective_query) - strlen(effective_query) - 1);
            strncat(effective_query, exclusion, sizeof(effective_query) - strlen(effective_query) - 1);
        } else {
            snprintf(effective_query, sizeof(effective_query), "%s", exclusion);
        }
    } else if (autoria && (strcmp(autoria, "franchise") == 0 || strcmp(autoria, "non_autoral") == 0)) {
        const char *inclusion = "movie|game|series|comics";
        if (effective_query[0] != '\0') {
            strncat(effective_query, " ", sizeof(effective_query) - strlen(effective_query) - 1);
            strncat(effective_query, inclusion, sizeof(effective_query) - strlen(effective_query) - 1);
        } else {
            snprintf(effective_query, sizeof(effective_query), "%s", inclusion);
        }
    }

    char encoded_query[256] = "";
    char query_param[300] = "";
    if (effective_query[0] != '\0') {
        url_encode(effective_query, encoded_query, sizeof(encoded_query));
        snprintf(query_param, sizeof(query_param), "&q=%s", encoded_query);
    }

    // Mapeamento em lotes de 48-50 papéis de parede (2 páginas consecutivas da API por requisição)
    int wh_page1 = (page - 1) * 2 + 1;
    int wh_page2 = (page - 1) * 2 + 2;

    char url1[1024];
    char url2[1024];
    snprintf(url1, sizeof(url1),
             "https://wallhaven.cc/api/v1/search?categories=%s&purity=100&sorting=%s%s&page=%d%s",
             cat_code, sort_code, extra_params, wh_page1, query_param);
    snprintf(url2, sizeof(url2),
             "https://wallhaven.cc/api/v1/search?categories=%s&purity=100&sorting=%s%s&page=%d%s",
             cat_code, sort_code, extra_params, wh_page2, query_param);

    char curl_cmd[2400];
    snprintf(curl_cmd, sizeof(curl_cmd), "curl -s -L -H 'Cache-Control: no-cache' --max-time 20 '%s' '%s'", url1, url2);

    FILE *fp = popen(curl_cmd, "r");
    if (!fp) {
        printf("{\"page\":%d,\"last_page\":1,\"count\":0,\"wallpapers\":[]}\n", page);
        return 1;
    }

    char *buffer = malloc(BUFFER_SIZE);
    if (!buffer) {
        pclose(fp);
        printf("{\"page\":%d,\"last_page\":1,\"count\":0,\"wallpapers\":[]}\n", page);
        return 1;
    }

    size_t bytes_read = fread(buffer, 1, BUFFER_SIZE - 1, fp);
    buffer[bytes_read] = '\0';
    pclose(fp);

    int current_page = page;
    int last_page = page;

    // Extrai meta informação de paginação adaptada para lotes duplos
    const char *meta_pos = strstr(buffer, "\"meta\":");
    if (meta_pos) {
        int raw_last = 1;
        json_extract_int(meta_pos, "last_page", &raw_last);
        last_page = (raw_last + 1) / 2;
    }

    // Processa array de dados
    const char *data_pos = strstr(buffer, "\"data\":");
    if (!data_pos) {
        free(buffer);
        printf("{\"page\":%d,\"last_page\":1,\"count\":0,\"wallpapers\":[]}\n", page);
        return 0;
    }

    WallpaperItem items[MAX_WALLPAPERS];
    int count = 0;

    const char *ptr = data_pos;
    while ((ptr = strstr(ptr, "{\"id\":")) != NULL && count < MAX_WALLPAPERS) {
        const char *obj_start = ptr;
        // Encontra o fim deste item observando as chaves
        const char *obj_end = strchr(obj_start + 1, '}');
        if (!obj_end) break;
        // Pula até o fim completo do objeto (incluindo sub-objeto thumbs)
        const char *next_item = strstr(obj_start + 1, "{\"id\":");
        if (next_item) {
            obj_end = next_item - 1;
        } else {
            obj_end = obj_start + strlen(obj_start);
        }

        size_t obj_len = obj_end - obj_start;
        char *obj_buf = malloc(obj_len + 1);
        if (obj_buf) {
            memcpy(obj_buf, obj_start, obj_len);
            obj_buf[obj_len] = '\0';

            WallpaperItem *it = &items[count];
            memset(it, 0, sizeof(*it));

            json_extract_string(obj_buf, "id", it->id, sizeof(it->id));
            json_extract_string(obj_buf, "category", it->category, sizeof(it->category));
            json_extract_string(obj_buf, "resolution", it->resolution, sizeof(it->resolution));
            json_extract_string(obj_buf, "path", it->full_url, sizeof(it->full_url));

            // Extrai thumbnail (small ou large)
            const char *thumbs_pos = strstr(obj_buf, "\"thumbs\":");
            if (thumbs_pos) {
                if (!json_extract_string(thumbs_pos, "small", it->thumb_url, sizeof(it->thumb_url))) {
                    json_extract_string(thumbs_pos, "large", it->thumb_url, sizeof(it->thumb_url));
                }
            } else {
                char id_copy[32];
                strncpy(id_copy, it->id, sizeof(id_copy) - 1);
                id_copy[sizeof(id_copy) - 1] = '\0';
                snprintf(it->thumb_url, sizeof(it->thumb_url), "https://th.wallhaven.cc/small/%c%c/%s.jpg",
                         id_copy[0], id_copy[1], id_copy);
            }

            // Extrai cor de destaque se presente
            const char *colors_pos = strstr(obj_buf, "\"colors\":");
            if (colors_pos) {
                const char *hex = strstr(colors_pos, "#");
                if (hex && strlen(hex) >= 7) {
                    snprintf(it->color, sizeof(it->color), "%.7s", hex);
                } else {
                    snprintf(it->color, sizeof(it->color), "#1e1e2e");
                }
            } else {
                snprintf(it->color, sizeof(it->color), "#1e1e2e");
            }

            if (it->id[0] != '\0' && it->full_url[0] != '\0') {
                count++;
            }
            free(obj_buf);
        }

        ptr = obj_start + 6;
    }

    free(buffer);

    // Emite JSON formatado para consumo do Quickshell
    printf("{\"page\":%d,\"last_page\":%d,\"count\":%d,\"wallpapers\":[",
           current_page, last_page, count);

    for (int i = 0; i < count; i++) {
        WallpaperItem *it = &items[i];
        printf("%s{\"id\":\"%s\",\"category\":\"%s\",\"resolution\":\"%s\","
               "\"full_url\":\"%s\",\"thumb_url\":\"%s\",\"color\":\"%s\"}",
               (i > 0) ? "," : "",
               it->id, it->category, it->resolution,
               it->full_url, it->thumb_url, it->color);
    }
    printf("]}\n");
    return 0;
}

// Aplica papel de parede temporário (imagens online não salvas vão exclusivamente para /tmp)
static int set_temp_wallpaper(const char *url, const char *id) {
    ensure_directories();

    if (!url || url[0] == '\0') {
        printf("{\"status\":\"error\",\"message\":\"URL inválida\"}\n");
        return 1;
    }

    const char *local_candidate = url;
    if (strncmp(local_candidate, "file://", 7) == 0) {
        local_candidate += 7;
    }

    // Se já for um arquivo local legível (ex: imagem baixada em saved/ ou já existente em /tmp)
    if (local_candidate[0] == '/' && access(local_candidate, R_OK) == 0) {
        int is_temp = is_path_temporary(local_candidate);
        if (is_temp) {
            preserve_current_if_saved();
        } else {
            record_saved_history(local_candidate);
        }
        write_line_file(CURRENT_WALL_FILE, local_candidate);
        notify_quickshell_wallpaper(local_candidate, 1);

        char wall_id[128] = {0};
        if (is_temp) {
            extract_clean_id_from_path(local_candidate, wall_id, sizeof(wall_id));
        } else {
            const char *slash = strrchr(local_candidate, '/');
            snprintf(wall_id, sizeof(wall_id), "%s", slash ? (slash + 1) : local_candidate);
        }
        printf("{\"status\":\"ok\",\"path\":\"%s\",\"is_temp\":%s,\"wall_id\":\"%s\"}\n",
               local_candidate, is_temp ? "true" : "false", wall_id);
        return 0;
    }

    // Guarda o papel de parede baixado anterior antes de trocar para o temporário em /tmp
    preserve_current_if_saved();

    char safe_id[64] = {0};
    sanitize_id_token(id, safe_id, sizeof(safe_id));
    const char *ext = detect_image_ext(url);

    char filename[128] = {0};
    if (safe_id[0] != '\0') {
        snprintf(filename, sizeof(filename), "temp_%s%s", safe_id, ext);
    } else {
        snprintf(filename, sizeof(filename), "temp_current%s", ext);
    }

    char target_path[PATH_MAX] = {0};
    int pn = snprintf(target_path, sizeof(target_path), "%s/%s", get_temp_wall_dir(), filename);
    if (pn <= 0 || (size_t)pn >= sizeof(target_path)) {
        printf("{\"status\":\"error\",\"message\":\"Caminho temporário inválido\"}\n");
        return 1;
    }

    // Baixa apenas para /tmp se ainda não existir nesta sessão
    if (access(target_path, R_OK) != 0) {
        if (download_url_to_file(url, target_path) != 0) {
            printf("{\"status\":\"error\",\"message\":\"Falha no download\"}\n");
            return 1;
        }
    }

    write_line_file(CURRENT_WALL_FILE, target_path);
    notify_quickshell_wallpaper(target_path, 1);
    printf("{\"status\":\"ok\",\"path\":\"%s\",\"is_temp\":true,\"wall_id\":\"%s\"}\n", target_path, safe_id);
    return 0;
}

// Salva papel de parede permanentemente com nome customizado e extensão preservada
static int set_permanent_wallpaper(const char *url, const char *id, const char *custom_name) {
    ensure_directories();

    if (!url || url[0] == '\0') {
        printf("{\"status\":\"error\",\"message\":\"URL inválida\"}\n");
        return 1;
    }

    const char *local_candidate = url;
    if (strncmp(local_candidate, "file://", 7) == 0) {
        local_candidate += 7;
    }

    const char *ext = detect_image_ext(url);

    char clean_name[128] = {0};
    if (custom_name && custom_name[0] != '\0') {
        size_t d = 0;
        for (size_t s = 0; custom_name[s] != '\0' && d + 1 < sizeof(clean_name); s++) {
            char c = custom_name[s];
            if (isalnum((unsigned char)c) || c == '_' || c == '-' || c == ' ') {
                clean_name[d++] = (c == ' ') ? '_' : c;
            }
        }
        clean_name[d] = '\0';

        // Remove sufixo caso o usuário tenha digitado a extensão manualmente
        char *dot = strrchr(clean_name, '.');
        if (dot && (strcasecmp(dot, ".jpg") == 0 || strcasecmp(dot, ".png") == 0 ||
                    strcasecmp(dot, ".webp") == 0 || strcasecmp(dot, ".jpeg") == 0)) {
            *dot = '\0';
        }
    }

    char safe_id[64] = {0};
    sanitize_id_token(id, safe_id, sizeof(safe_id));

    char filename[160] = {0};
    if (clean_name[0] != '\0') {
        snprintf(filename, sizeof(filename), "%s%s", clean_name, ext);
    } else if (safe_id[0] != '\0') {
        snprintf(filename, sizeof(filename), "wallhaven_%s%s", safe_id, ext);
    } else {
        snprintf(filename, sizeof(filename), "wallhaven_saved_%ld%s", (long)time(NULL), ext);
    }

    char target_path[PATH_MAX] = {0};
    int pn = snprintf(target_path, sizeof(target_path), "%.3800s/%.255s", SAVED_DIR, filename);
    if (pn <= 0 || (size_t)pn >= sizeof(target_path)) {
        printf("{\"status\":\"error\",\"message\":\"Caminho de destino inválido\"}\n");
        return 1;
    }

    // Se a fonte já for um arquivo local legível
    if (local_candidate[0] == '/' && access(local_candidate, R_OK) == 0) {
        if (strcmp(local_candidate, target_path) != 0) {
            if (copy_file_bytes(local_candidate, target_path) != 0) {
                printf("{\"status\":\"error\",\"message\":\"Falha ao copiar imagem\"}\n");
                return 1;
            }
        }
    } else {
        // Se arquivo temporário em /tmp já existir com o mesmo id, copia localmente para acelerar
        int copied = 0;
        if (safe_id[0] != '\0') {
            const char *try_exts[] = { ext, ".jpg", ".png", ".webp", ".jpeg" };
            for (size_t ei = 0; ei < sizeof(try_exts) / sizeof(try_exts[0]); ei++) {
                char temp_candidate[PATH_MAX] = {0};
                snprintf(temp_candidate, sizeof(temp_candidate), "%s/temp_%s%s",
                         get_temp_wall_dir(), safe_id, try_exts[ei]);
                if (access(temp_candidate, R_OK) == 0) {
                    if (copy_file_bytes(temp_candidate, target_path) == 0) {
                        copied = 1;
                    }
                    break;
                }
            }
        }
        if (!copied && access(target_path, R_OK) != 0) {
            if (download_url_to_file(url, target_path) != 0) {
                printf("{\"status\":\"error\",\"message\":\"Falha ao baixar imagem permanente\"}\n");
                return 1;
            }
        }
    }

    generate_saved_thumb(target_path, filename);
    write_line_file(CURRENT_WALL_FILE, target_path);
    record_saved_history(target_path);

    notify_quickshell_wallpaper(target_path, 1);
    printf("{\"status\":\"ok\",\"saved\":true,\"is_temp\":false,\"wall_id\":\"%s\",\"filename\":\"%s\",\"path\":\"%s\"}\n",
           filename, filename, target_path);
    return 0;
}

// Exclui papel de parede salvo localmente
static int delete_saved_wallpaper(const char *name_or_path) {
    ensure_directories();

    if (!name_or_path || name_or_path[0] == '\0') {
        printf("{\"status\":\"error\",\"message\":\"Nome inválido\"}\n");
        return 1;
    }

    const char *base = name_or_path;
    if (strncmp(base, "file://", 7) == 0) {
        base += 7;
    }

    const char *slash = strrchr(base, '/');
    if (slash) {
        base = slash + 1;
    }

    if (strstr(base, "..") || base[0] == '.') {
        printf("{\"status\":\"error\",\"message\":\"Caminho não permitido\"}\n");
        return 1;
    }

    char target_path[PATH_MAX] = {0};
    int tn = snprintf(target_path, sizeof(target_path), "%.3800s/%.255s", SAVED_DIR, base);
    if (tn <= 0 || (size_t)tn >= sizeof(target_path)) {
        printf("{\"status\":\"error\",\"message\":\"Caminho inválido\"}\n");
        return 1;
    }

    if (access(target_path, F_OK) != 0) {
        printf("{\"status\":\"error\",\"message\":\"Arquivo não encontrado\"}\n");
        return 1;
    }

    if (unlink(target_path) != 0) {
        printf("{\"status\":\"error\",\"message\":\"Falha ao excluir arquivo\"}\n");
        return 1;
    }

    char thumb_path[PATH_MAX] = {0};
    int thn = snprintf(thumb_path, sizeof(thumb_path), "%.3800s/%.255s.jpg", THUMBS_DIR, base);
    if (thn > 0 && (size_t)thn < sizeof(thumb_path)) {
        unlink(thumb_path);
    }

    remove_from_saved_history(target_path);

    // Se o papel de parede excluído era o ativo atualmente, retorna ao anterior do histórico salvo
    char current[PATH_MAX] = {0};
    read_trimmed_line(CURRENT_WALL_FILE, current, sizeof(current));

    if (strcmp(current, target_path) == 0) {
        char next_candidate[PATH_MAX] = {0};
        resolve_previous_saved_wallpaper(next_candidate, sizeof(next_candidate), target_path);
        write_line_file(CURRENT_WALL_FILE, next_candidate);
        if (next_candidate[0] != '\0') {
            record_saved_history(next_candidate);
        }
        notify_quickshell_wallpaper(next_candidate, 1);
    }

    printf("{\"status\":\"ok\",\"deleted\":true,\"filename\":\"%s\"}\n", base);
    return 0;
}

// Renomeia papel de parede salvo localmente
static int rename_saved_wallpaper(const char *old_name_or_path, const char *new_custom_name) {
    ensure_directories();

    if (!old_name_or_path || old_name_or_path[0] == '\0' || !new_custom_name || new_custom_name[0] == '\0') {
        printf("{\"status\":\"error\",\"message\":\"Parâmetros inválidos\"}\n");
        return 1;
    }

    const char *base = old_name_or_path;
    if (strncmp(base, "file://", 7) == 0) {
        base += 7;
    }
    const char *slash = strrchr(base, '/');
    if (slash) {
        base = slash + 1;
    }

    if (strstr(base, "..") || base[0] == '.') {
        printf("{\"status\":\"error\",\"message\":\"Caminho antigo não permitido\"}\n");
        return 1;
    }

    char old_path[PATH_MAX] = {0};
    int on = snprintf(old_path, sizeof(old_path), "%.3800s/%.255s", SAVED_DIR, base);
    if (on <= 0 || (size_t)on >= sizeof(old_path)) {
        printf("{\"status\":\"error\",\"message\":\"Caminho antigo inválido\"}\n");
        return 1;
    }

    if (access(old_path, F_OK) != 0) {
        printf("{\"status\":\"error\",\"message\":\"Arquivo antigo não encontrado\"}\n");
        return 1;
    }

    // Extrai e preserva a extensão original
    const char *ext = strrchr(base, '.');
    if (!ext || ext[1] == '\0') {
        ext = ".jpg";
    }

    // Sanitiza novo nome
    char clean_name[128] = {0};
    size_t d = 0;
    for (size_t s = 0; new_custom_name[s] != '\0' && d + 1 < sizeof(clean_name); s++) {
        char c = new_custom_name[s];
        if (isalnum((unsigned char)c) || c == '_' || c == '-' || c == ' ') {
            clean_name[d++] = (c == ' ') ? '_' : c;
        }
    }
    clean_name[d] = '\0';

    if (clean_name[0] == '\0') {
        printf("{\"status\":\"error\",\"message\":\"Novo nome inválido\"}\n");
        return 1;
    }

    // Remove extensão caso digitada pelo usuário
    char *dot = strrchr(clean_name, '.');
    if (dot && (strcasecmp(dot, ".jpg") == 0 || strcasecmp(dot, ".png") == 0 ||
                strcasecmp(dot, ".webp") == 0 || strcasecmp(dot, ".jpeg") == 0)) {
        *dot = '\0';
    }

    char new_filename[160] = {0};
    snprintf(new_filename, sizeof(new_filename), "%.127s%.16s", clean_name, ext);

    char new_path[PATH_MAX] = {0};
    int nn = snprintf(new_path, sizeof(new_path), "%.3800s/%.255s", SAVED_DIR, new_filename);
    if (nn <= 0 || (size_t)nn >= sizeof(new_path)) {
        printf("{\"status\":\"error\",\"message\":\"Novo caminho inválido\"}\n");
        return 1;
    }

    if (strcmp(old_path, new_path) != 0) {
        if (rename(old_path, new_path) != 0) {
            printf("{\"status\":\"error\",\"message\":\"Falha ao renomear arquivo no disco\"}\n");
            return 1;
        }

        char old_thumb[PATH_MAX] = {0};
        int otn = snprintf(old_thumb, sizeof(old_thumb), "%.3800s/%.255s.jpg", THUMBS_DIR, base);
        if (otn > 0 && (size_t)otn < sizeof(old_thumb)) {
            unlink(old_thumb);
        }
        generate_saved_thumb(new_path, new_filename);

        replace_in_saved_history(old_path, new_path);

        // Se o arquivo renomeado era o papel de parede ativo, atualiza CURRENT_WALL_FILE
        char current[PATH_MAX] = {0};
        read_trimmed_line(CURRENT_WALL_FILE, current, sizeof(current));

        if (strcmp(current, old_path) == 0) {
            write_line_file(CURRENT_WALL_FILE, new_path);
            notify_quickshell_wallpaper(new_path, 1);
        }
    }

    printf("{\"status\":\"ok\",\"renamed\":true,\"filename\":\"%s\",\"path\":\"%s\"}\n", new_filename, new_path);
    return 0;
}

// Retorna o caminho do papel de parede ativo; se o temporário em /tmp sumiu (ex.: após reiniciar), restaura o último baixado
static int get_current_wallpaper(void) {
    ensure_directories();

    char path[PATH_MAX] = {0};
    read_trimmed_line(CURRENT_WALL_FILE, path, sizeof(path));

    // Se o arquivo atual existe e é legível
    if (path[0] != '\0' && access(path, R_OK) == 0) {
        int is_temp = is_path_temporary(path);
        char wall_id[128] = {0};
        if (is_temp) {
            extract_clean_id_from_path(path, wall_id, sizeof(wall_id));
        } else {
            const char *slash = strrchr(path, '/');
            snprintf(wall_id, sizeof(wall_id), "%s", slash ? (slash + 1) : path);
            char recorded[PATH_MAX] = {0};
            if (!read_trimmed_line(LAST_SAVED_WALL_FILE, recorded, sizeof(recorded)) ||
                strcmp(recorded, path) != 0 ||
                access(SAVED_HISTORY_FILE, F_OK) != 0) {
                record_saved_history(path);
            }
        }
        printf("{\"status\":\"ok\",\"path\":\"%s\",\"is_temp\":%s,\"wall_id\":\"%s\"}\n",
               path, is_temp ? "true" : "false", wall_id);
        return 0;
    }

    // Fallback: restaura o papel de parede baixado anterior ao temporário (ou o primeiro salvo disponível)
    char restored[PATH_MAX] = {0};
    if (resolve_previous_saved_wallpaper(restored, sizeof(restored), NULL)) {
        write_line_file(CURRENT_WALL_FILE, restored);
        record_saved_history(restored);
        notify_quickshell_wallpaper(restored, 0);
        const char *slash = strrchr(restored, '/');
        const char *wall_id = slash ? (slash + 1) : restored;
        printf("{\"status\":\"ok\",\"path\":\"%s\",\"is_temp\":false,\"wall_id\":\"%s\",\"restored\":true}\n",
               restored, wall_id);
        return 0;
    }

    write_line_file(CURRENT_WALL_FILE, "");
    printf("{\"status\":\"ok\",\"path\":\"\",\"is_temp\":false,\"wall_id\":\"\"}\n");
    return 0;
}

int main(int argc, char *argv[]) {
    if (argc < 2) {
        get_current_wallpaper();
        return 0;
    }

    if (strcmp(argv[1], "get-current") == 0 || strcmp(argv[1], "current") == 0) {
        return get_current_wallpaper();
    }

    if (strcmp(argv[1], "prewarm-thumbs") == 0) {
        return prewarm_saved_thumbs();
    }

    if (strcmp(argv[1], "list-saved") == 0) {
        const char *query = "";
        for (int i = 2; i < argc; i++) {
            if (strcmp(argv[i], "--query") == 0 && i + 1 < argc) {
                query = argv[++i];
            } else if (i == 2 && argv[i][0] != '-') {
                query = argv[i];
            }
        }
        return list_saved(query);
    }

    if (strcmp(argv[1], "search") == 0) {
        const char *query = "";
        const char *category = "general";
        const char *sort = "date_added";
        const char *autoria = "all";
        int page = 1;

        for (int i = 2; i < argc; i++) {
            if (strcmp(argv[i], "--query") == 0 && i + 1 < argc) {
                query = argv[++i];
            } else if (strcmp(argv[i], "--category") == 0 && i + 1 < argc) {
                category = argv[++i];
            } else if (strcmp(argv[i], "--sort") == 0 && i + 1 < argc) {
                sort = argv[++i];
            } else if (strcmp(argv[i], "--autoria") == 0 && i + 1 < argc) {
                autoria = argv[++i];
            } else if (strcmp(argv[i], "--page") == 0 && i + 1 < argc) {
                page = atoi(argv[++i]);
                if (page < 1) page = 1;
            }
        }
        return do_search(query, category, sort, autoria, page);
    }

    if ((strcmp(argv[1], "delete-saved") == 0 || strcmp(argv[1], "delete") == 0) && argc >= 3) {
        return delete_saved_wallpaper(argv[2]);
    }

    if ((strcmp(argv[1], "rename-saved") == 0 || strcmp(argv[1], "rename") == 0) && argc >= 4) {
        return rename_saved_wallpaper(argv[2], argv[3]);
    }

    if (strcmp(argv[1], "set-temp") == 0 && argc >= 3) {
        const char *url = argv[2];
        const char *id = (argc >= 4) ? argv[3] : "";
        return set_temp_wallpaper(url, id);
    }

    if (strcmp(argv[1], "set-permanent") == 0 && argc >= 3) {
        const char *url = argv[2];
        const char *id = (argc >= 4) ? argv[3] : "";
        const char *custom_name = (argc >= 5) ? argv[4] : "";
        return set_permanent_wallpaper(url, id, custom_name);
    }

    fprintf(stderr, "Uso: qs-wallpaper [search|list-saved|delete-saved|rename-saved|get-current|set-temp|set-permanent]\n");
    return 1;
}
