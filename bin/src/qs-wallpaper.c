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
#include <stdint.h>
#include <time.h>
#include <errno.h>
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
    char id[64];
    char name[128];
    char category[32];
    char resolution[32];
    char full_url[768];
    char thumb_url[512];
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
            "curl", "-s", "-L", "--fail", "-A", "qs-wallpaper/1.0",
            "--max-time", "45", "-o", tmp_dst, (char *)url, NULL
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

static int hex_nibble(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return 10 + (c - 'a');
    if (c >= 'A' && c <= 'F') return 10 + (c - 'A');
    return -1;
}

static int parse_hex4(const char *p, uint32_t *out) {
    if (!p || !out) return 0;
    uint32_t val = 0;
    for (int k = 0; k < 4; k++) {
        int h = hex_nibble(p[k]);
        if (h < 0) return 0;
        val = (val << 4) | (uint32_t)h;
    }
    *out = val;
    return 1;
}

static void append_utf8_cp(uint32_t cp, char *out, size_t *pi, size_t max_len) {
    size_t i = *pi;
    if (cp < 0x80) {
        if (i + 1 < max_len) out[i++] = (char)(cp < 0x20 ? ' ' : cp);
    } else if (cp < 0x800) {
        if (i + 2 < max_len) {
            out[i++] = (char)(0xC0 | (cp >> 6));
            out[i++] = (char)(0x80 | (cp & 0x3F));
        }
    } else if (cp < 0x10000) {
        if (i + 3 < max_len) {
            out[i++] = (char)(0xE0 | (cp >> 12));
            out[i++] = (char)(0x80 | ((cp >> 6) & 0x3F));
            out[i++] = (char)(0x80 | (cp & 0x3F));
        }
    } else if (cp <= 0x10FFFF) {
        if (i + 4 < max_len) {
            out[i++] = (char)(0xF0 | (cp >> 18));
            out[i++] = (char)(0x80 | ((cp >> 12) & 0x3F));
            out[i++] = (char)(0x80 | ((cp >> 6) & 0x3F));
            out[i++] = (char)(0x80 | (cp & 0x3F));
        }
    }
    *pi = i;
}

static void clean_display_title(char *str) {
    if (!str) return;
    size_t d = 0;
    int prev_space = 1;
    for (size_t s = 0; str[s] != '\0'; s++) {
        unsigned char c = (unsigned char)str[s];
        if (c == '_') c = ' ';
        if (c < 0x20) c = ' ';
        if (c == ' ') {
            if (!prev_space) {
                str[d++] = ' ';
                prev_space = 1;
            }
        } else {
            str[d++] = (char)c;
            prev_space = 0;
        }
    }
    while (d > 0 && str[d - 1] == ' ') d--;
    str[d] = '\0';
}

// Extrai valor de string em um campo JSON decodificando escapes e \uXXXX em UTF-8
static int json_extract_string(const char *json_obj, const char *key, char *out, size_t max_len) {
    if (!out || max_len == 0) return 0;
    out[0] = '\0';
    if (!json_obj || !key) return 0;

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
            char esc = *pos++;
            if (esc == 'n' || esc == 'r' || esc == 't' || esc == 'b' || esc == 'f') {
                out[i++] = ' ';
            } else if (esc == 'u') {
                uint32_t cp = 0;
                if (parse_hex4(pos, &cp)) {
                    pos += 4;
                    if (cp >= 0xD800 && cp <= 0xDBFF && pos[0] == '\\' && pos[1] == 'u') {
                        uint32_t lo = 0;
                        if (parse_hex4(pos + 2, &lo) && lo >= 0xDC00 && lo <= 0xDFFF) {
                            cp = 0x10000 + (((cp - 0xD800) << 10) | (lo - 0xDC00));
                            pos += 6;
                        }
                    }
                    append_utf8_cp(cp, out, &i, max_len);
                }
            } else {
                out[i++] = esc;
            }
        } else {
            out[i++] = *pos++;
        }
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

static const char *find_matching_brace(const char *obj_start) {
    if (!obj_start || *obj_start != '{') return NULL;
    int depth = 0;
    int in_string = 0;
    int escaped = 0;
    for (const char *p = obj_start; *p != '\0'; p++) {
        char c = *p;
        if (in_string) {
            if (escaped) {
                escaped = 0;
            } else if (c == '\\') {
                escaped = 1;
            } else if (c == '"') {
                in_string = 0;
            }
            continue;
        }
        if (c == '"') {
            in_string = 1;
        } else if (c == '{') {
            depth++;
        } else if (c == '}') {
            depth--;
            if (depth == 0) return p;
        }
    }
    return NULL;
}

static char *fetch_urls_to_buffer(const char *url1, const char *url2) {
    if (!url1 || url1[0] == '\0') return NULL;

    int pipefd[2] = {-1, -1};
    if (pipe(pipefd) != 0) return NULL;

    pid_t pid = fork();
    if (pid < 0) {
        close(pipefd[0]);
        close(pipefd[1]);
        return NULL;
    }

    if (pid == 0) {
        close(pipefd[0]);
        dup2(pipefd[1], STDOUT_FILENO);
        close(pipefd[1]);

        int dn = open("/dev/null", O_RDWR);
        if (dn >= 0) {
            dup2(dn, STDIN_FILENO);
            dup2(dn, STDERR_FILENO);
            if (dn > 2) close(dn);
        }

        if (url2 && url2[0] != '\0') {
            char *const argv[] = {
                "curl", "-s", "-L", "-Z", "--parallel-max", "4",
                "-A", "qs-wallpaper/1.0", "--max-time", "15",
                (char *)url1, (char *)url2, NULL
            };
            execvp("curl", argv);
        } else {
            char *const argv[] = {
                "curl", "-s", "-L",
                "-A", "qs-wallpaper/1.0", "--max-time", "15",
                (char *)url1, NULL
            };
            execvp("curl", argv);
        }
        _exit(127);
    }

    close(pipefd[1]);
    char *buffer = malloc(BUFFER_SIZE);
    if (!buffer) {
        close(pipefd[0]);
        waitpid(pid, NULL, 0);
        return NULL;
    }

    size_t total = 0;
    while (total + 1 < BUFFER_SIZE) {
        ssize_t n = read(pipefd[0], buffer + total, BUFFER_SIZE - 1 - total);
        if (n <= 0) break;
        total += (size_t)n;
    }
    buffer[total] = '\0';
    close(pipefd[0]);
    waitpid(pid, NULL, 0);
    return buffer;
}

static uint64_t fnv1a_64(const char *s) {
    uint64_t h = 14695981039346656037ULL;
    if (!s) return h;
    for (size_t i = 0; s[i] != '\0'; i++) {
        h ^= (uint8_t)s[i];
        h *= 1099511628211ULL;
    }
    return h;
}

static int is_safe_curl_config_str(const char *s) {
    if (!s || s[0] == '\0') return 0;
    for (size_t i = 0; s[i] != '\0'; i++) {
        unsigned char c = (unsigned char)s[i];
        if (c < 0x20 || c == '"' || c == '\\') return 0;
    }
    return 1;
}

static void prefetch_online_thumbs(WallpaperItem *items, int count) {
    if (!items || count <= 0) return;

    char thumbs_dir[PATH_MAX] = {0};
    int dn = snprintf(thumbs_dir, sizeof(thumbs_dir), "%s/net-thumbs", get_temp_wall_dir());
    if (dn <= 0 || (size_t)dn >= sizeof(thumbs_dir)) return;
    mkdir(thumbs_dir, 0700);

    char cfg_path[PATH_MAX] = {0};
    int cn = snprintf(cfg_path, sizeof(cfg_path), "%s/.thumbs_%ld.cfg", get_temp_wall_dir(), (long)getpid());
    if (cn <= 0 || (size_t)cn >= sizeof(cfg_path)) return;

    char (*local_paths)[PATH_MAX] = calloc(MAX_WALLPAPERS, PATH_MAX);
    char (*tmp_paths)[PATH_MAX] = calloc(MAX_WALLPAPERS, PATH_MAX);
    int queued[MAX_WALLPAPERS];
    int qcount = 0;
    memset(queued, 0, sizeof(queued));
    if (!local_paths || !tmp_paths) {
        free(local_paths);
        free(tmp_paths);
        return;
    }

    FILE *cfg = fopen(cfg_path, "w");
    for (int i = 0; i < count && i < MAX_WALLPAPERS; i++) {
        if (items[i].thumb_url[0] == '\0' || strncmp(items[i].thumb_url, "http", 4) != 0) continue;

        char safe_id[64] = {0};
        sanitize_id_token(items[i].id, safe_id, sizeof(safe_id));
        if (safe_id[0] == '\0') {
            snprintf(safe_id, sizeof(safe_id), "item_%d", i);
        }

        int ln = snprintf(local_paths[i], PATH_MAX, "%s/%s.jpg", thumbs_dir, safe_id);
        if (ln <= 0 || (size_t)ln >= PATH_MAX) continue;

        struct stat st;
        if (stat(local_paths[i], &st) == 0 && st.st_size > 256) {
            snprintf(items[i].thumb_url, sizeof(items[i].thumb_url), "file://%.500s", local_paths[i]);
            continue;
        }

        if (!cfg || !is_safe_curl_config_str(items[i].thumb_url)) continue;

        int tn = snprintf(tmp_paths[i], PATH_MAX, "%s/.%s.%ld.part", thumbs_dir, safe_id, (long)getpid());
        if (tn <= 0 || (size_t)tn >= PATH_MAX || !is_safe_curl_config_str(tmp_paths[i])) continue;

        fprintf(cfg, "url = \"%s\"\noutput = \"%s\"\n", items[i].thumb_url, tmp_paths[i]);
        queued[i] = 1;
        qcount++;
    }
    if (cfg) fclose(cfg);

    if (qcount > 0) {
        pid_t pid = fork();
        if (pid == 0) {
            int dn_fd = open("/dev/null", O_RDWR);
            if (dn_fd >= 0) {
                dup2(dn_fd, STDIN_FILENO);
                dup2(dn_fd, STDOUT_FILENO);
                dup2(dn_fd, STDERR_FILENO);
                if (dn_fd > 2) close(dn_fd);
            }
            char *const argv[] = {
                "curl", "-s", "-L", "-Z", "--parallel-max", "24",
                "--max-time", "7", "-A", "qs-wallpaper/1.0",
                "-K", cfg_path, NULL
            };
            execvp("curl", argv);
            _exit(127);
        }
        if (pid > 0) {
            waitpid(pid, NULL, 0);
        }

        for (int i = 0; i < count && i < MAX_WALLPAPERS; i++) {
            if (!queued[i]) continue;
            struct stat st;
            if (stat(tmp_paths[i], &st) == 0 && st.st_size > 256 && rename(tmp_paths[i], local_paths[i]) == 0) {
                snprintf(items[i].thumb_url, sizeof(items[i].thumb_url), "file://%.500s", local_paths[i]);
            } else {
                unlink(tmp_paths[i]);
            }
        }
    }
    unlink(cfg_path);
    free(local_paths);
    free(tmp_paths);
}

static char g_api_cache_path[PATH_MAX] = {0};

static void write_json_escaped_to(FILE *out, const char *s) {
    fputc('"', out);
    if (s) {
        for (size_t i = 0; s[i] != '\0'; i++) {
            unsigned char c = (unsigned char)s[i];
            if (c == '"') fputs("\\\"", out);
            else if (c == '\\') fputs("\\\\", out);
            else if (c == '\n') fputs("\\n", out);
            else if (c == '\r') fputs("\\r", out);
            else if (c == '\t') fputs("\\t", out);
            else if (c >= 0x20) fputc((int)c, out);
        }
    }
    fputc('"', out);
}

static void emit_wallpapers_to_stream(FILE *out, int page, int last_page, const WallpaperItem *items, int count) {
    fprintf(out, "{\"page\":%d,\"last_page\":%d,\"count\":%d,\"wallpapers\":[", page, last_page, count);
    for (int i = 0; i < count; i++) {
        const WallpaperItem *it = &items[i];
        if (i > 0) fputc(',', out);
        fputs("{\"id\":", out);
        write_json_escaped_to(out, it->id);
        if (it->name[0] != '\0') {
            fputs(",\"name\":", out);
            write_json_escaped_to(out, it->name);
        }
        fputs(",\"category\":", out);
        write_json_escaped_to(out, it->category);
        fputs(",\"resolution\":", out);
        write_json_escaped_to(out, it->resolution);
        fputs(",\"full_url\":", out);
        write_json_escaped_to(out, it->full_url);
        fputs(",\"thumb_url\":", out);
        write_json_escaped_to(out, it->thumb_url);
        fputs(",\"color\":", out);
        write_json_escaped_to(out, it->color[0] != '\0' ? it->color : "#1e1e2e");
        fputc('}', out);
    }
    fputs("]}\n", out);
}

#define MAX_ALL_PER_SITE 20

typedef struct {
    int last_page;
    int count;
    WallpaperItem items[MAX_WALLPAPERS];
} SearchBatch;

static SearchBatch *g_collect_batch = NULL;

static void emit_wallpapers_json(int page, int last_page, WallpaperItem *items, int count) {
    if (g_collect_batch) {
        g_collect_batch->last_page = last_page;
        int n = (items && count > 0) ? count : 0;
        if (n > MAX_WALLPAPERS) n = MAX_WALLPAPERS;
        g_collect_batch->count = n;
        if (n > 0) {
            memcpy(g_collect_batch->items, items, (size_t)n * sizeof(WallpaperItem));
        }
        return;
    }

    if (items && count > 0) {
        prefetch_online_thumbs(items, count);
    }
    emit_wallpapers_to_stream(stdout, page, last_page, items, count);

    if (count > 0 && g_api_cache_path[0] != '\0') {
        char tmp_cache[PATH_MAX] = {0};
        int tn = snprintf(tmp_cache, sizeof(tmp_cache), "%.4000s.tmp.%ld", g_api_cache_path, (long)getpid());
        if (tn > 0 && (size_t)tn < sizeof(tmp_cache)) {
            FILE *cf = fopen(tmp_cache, "w");
            if (cf) {
                emit_wallpapers_to_stream(cf, page, last_page, items, count);
                fclose(cf);
                rename(tmp_cache, g_api_cache_path);
            }
        }
    }
}

static int is_valid_token_list(const char *s, const char *allowed_extra) {
    if (!s || s[0] == '\0') return 0;
    size_t len = 0;
    for (size_t i = 0; s[i] != '\0'; i++) {
        unsigned char c = (unsigned char)s[i];
        int ok = isalnum(c) || (allowed_extra && strchr(allowed_extra, c) != NULL);
        if (!ok) return 0;
        len++;
        if (len > 48) return 0;
    }
    return len > 0;
}

static const char *resolve_from_list(const char *val, const char *const *allowed, size_t n, const char *fallback) {
    if (val && val[0] != '\0') {
        for (size_t i = 0; i < n; i++) {
            if (strcmp(val, allowed[i]) == 0) return allowed[i];
        }
    }
    return fallback;
}

static void build_tag_display_name(const char *prefix, const char *tags, const char *id_str, char *out, size_t out_sz) {
    if (!out || out_sz == 0) return;
    out[0] = '\0';
    if (tags && tags[0] != '\0') {
        size_t d = 0;
        int words = 0;
        int in_word = 0;
        for (size_t i = 0; tags[i] != '\0' && d + 1 < out_sz && d < 64; i++) {
            unsigned char c = (unsigned char)tags[i];
            if (c == ' ' || c == '\t') {
                if (in_word) {
                    words++;
                    if (words >= 3) break;
                    out[d++] = ' ';
                    in_word = 0;
                }
            } else {
                out[d++] = (c == '_') ? ' ' : (char)c;
                in_word = 1;
            }
        }
        while (d > 0 && out[d - 1] == ' ') d--;
        out[d] = '\0';
    }
    if (out[0] == '\0') {
        snprintf(out, out_sz, "%.24s #%.24s", prefix ? prefix : "Wallpaper", id_str ? id_str : "");
    }
}

static void build_wildcard_query(const char *src, char *dst, size_t dst_sz) {
    if (!dst || dst_sz == 0) return;
    dst[0] = '\0';
    if (!src || src[0] == '\0') return;

    size_t d = 0;
    size_t s = 0;
    while (src[s] != '\0' && d + 3 < dst_sz) {
        while (src[s] == ' ' || src[s] == '\t') s++;
        if (src[s] == '\0') break;

        if (d > 0 && d + 2 < dst_sz) {
            dst[d++] = ' ';
        }

        size_t tok_start = s;
        int has_op = 0;
        while (src[s] != '\0' && src[s] != ' ' && src[s] != '\t' && d + 2 < dst_sz) {
            char ch = src[s];
            if (ch == '*' || ch == '?' || ch == ':' || ch == '"' || ch == '+' || ch == '-') {
                has_op = 1;
            }
            dst[d++] = ch;
            s++;
        }
        if (!has_op && (s - tok_start) >= 2 && d + 1 < dst_sz) {
            dst[d++] = '*';
        }
    }
    dst[d] = '\0';
}

static int search_wallhaven(const char *query, const char *category, const char *topic, const char *sort,
                            const char *top_range, const char *atleast, const char *ratios, int page) {
    const char *cat_code = "111";
    if (category && strcmp(category, "general") == 0) cat_code = "100";
    else if (category && strcmp(category, "anime") == 0) cat_code = "010";
    else if (category && strcmp(category, "people") == 0) cat_code = "001";
    else if (category && strcmp(category, "general_anime") == 0) cat_code = "110";

    const char *sort_allowed[] = { "date_added", "toplist", "hot", "views", "favorites", "random", "relevance" };
    const char *sort_code = resolve_from_list(
        (sort && strcmp(sort, "latest") == 0) ? "date_added" : sort,
        sort_allowed, sizeof(sort_allowed) / sizeof(sort_allowed[0]), "date_added");

    const char *range_allowed[] = { "1d", "3d", "1w", "1M", "3M", "6M", "1y" };
    char extra_params[192] = "";
    if (strcmp(sort_code, "toplist") == 0) {
        const char *r = resolve_from_list(top_range, range_allowed, sizeof(range_allowed) / sizeof(range_allowed[0]), "1M");
        snprintf(extra_params, sizeof(extra_params), "&topRange=%.8s", r);
    }

    if (atleast && is_valid_token_list(atleast, "x")) {
        size_t cur_len = strlen(extra_params);
        snprintf(extra_params + cur_len, sizeof(extra_params) - cur_len, "&atleast=%.32s", atleast);
    }

    if (ratios && is_valid_token_list(ratios, "x,")) {
        size_t cur_len = strlen(extra_params);
        snprintf(extra_params + cur_len, sizeof(extra_params) - cur_len, "&ratios=%.32s", ratios);
    }

    char wild_query[256] = {0};
    if (query && query[0] != '\0') {
        build_wildcard_query(query, wild_query, sizeof(wild_query));
    }

    char combined_query[384] = "";
    int has_topic = (topic && topic[0] != '\0');
    int has_query = (wild_query[0] != '\0');
    if (has_topic && has_query) {
        snprintf(combined_query, sizeof(combined_query), "%.96s %.240s", topic, wild_query);
    } else if (has_topic) {
        snprintf(combined_query, sizeof(combined_query), "%.96s", topic);
    } else if (has_query) {
        snprintf(combined_query, sizeof(combined_query), "%.240s", wild_query);
    }

    char encoded_query[384] = "";
    char query_param[420] = "";
    if (combined_query[0] != '\0') {
        url_encode(combined_query, encoded_query, sizeof(encoded_query));
        snprintf(query_param, sizeof(query_param), "&q=%.360s", encoded_query);
    }

    int wh_page1 = (page - 1) * 2 + 1;
    int wh_page2 = (page - 1) * 2 + 2;
    char url1[1024] = {0};
    char url2[1024] = {0};
    int u1 = snprintf(url1, sizeof(url1),
             "https://wallhaven.cc/api/v1/search?categories=%s&purity=100&sorting=%s%s&page=%d%s",
             cat_code, sort_code, extra_params, wh_page1, query_param);
    int u2 = snprintf(url2, sizeof(url2),
             "https://wallhaven.cc/api/v1/search?categories=%s&purity=100&sorting=%s%s&page=%d%s",
             cat_code, sort_code, extra_params, wh_page2, query_param);
    if (u1 < 0 || (size_t)u1 >= sizeof(url1) || u2 < 0 || (size_t)u2 >= sizeof(url2)) {
        emit_wallpapers_json(page, 1, NULL, 0);
        return 1;
    }

    char *buffer = fetch_urls_to_buffer(url1, url2);
    if (!buffer) {
        emit_wallpapers_json(page, 1, NULL, 0);
        return 1;
    }

    int last_page = page;
    const char *meta_pos = strstr(buffer, "\"meta\":");
    if (meta_pos) {
        int raw_last = 1;
        json_extract_int(meta_pos, "last_page", &raw_last);
        last_page = (raw_last > 1) ? ((raw_last + 1) / 2) : 1;
    }

    const char *data_pos = strstr(buffer, "\"data\":");
    if (!data_pos) {
        free(buffer);
        emit_wallpapers_json(page, 1, NULL, 0);
        return 0;
    }

    WallpaperItem items[MAX_WALLPAPERS];
    int count = 0;

    const char *ptr = data_pos;
    while ((ptr = strstr(ptr, "{\"id\":")) != NULL && count < MAX_WALLPAPERS) {
        const char *obj_end = find_matching_brace(ptr);
        if (!obj_end) break;

        size_t obj_len = (size_t)(obj_end - ptr + 1);
        char *obj_buf = malloc(obj_len + 1);
        if (obj_buf) {
            memcpy(obj_buf, ptr, obj_len);
            obj_buf[obj_len] = '\0';

            WallpaperItem *it = &items[count];
            memset(it, 0, sizeof(*it));

            json_extract_string(obj_buf, "id", it->id, sizeof(it->id));
            json_extract_string(obj_buf, "category", it->category, sizeof(it->category));
            json_extract_string(obj_buf, "resolution", it->resolution, sizeof(it->resolution));
            json_extract_string(obj_buf, "path", it->full_url, sizeof(it->full_url));

            const char *thumbs_pos = strstr(obj_buf, "\"thumbs\":");
            if (thumbs_pos) {
                if (!json_extract_string(thumbs_pos, "small", it->thumb_url, sizeof(it->thumb_url))) {
                    json_extract_string(thumbs_pos, "large", it->thumb_url, sizeof(it->thumb_url));
                }
            } else if (strlen(it->id) >= 2) {
                char id_copy[64] = {0};
                snprintf(id_copy, sizeof(id_copy), "%.24s", it->id);
                snprintf(it->thumb_url, sizeof(it->thumb_url), "https://th.wallhaven.cc/small/%c%c/%s.jpg",
                         id_copy[0], id_copy[1], id_copy);
            }

            const char *colors_pos = strstr(obj_buf, "\"colors\":");
            if (colors_pos) {
                const char *hex = strstr(colors_pos, "#");
                if (hex && strlen(hex) >= 7) {
                    snprintf(it->color, sizeof(it->color), "%.7s", hex);
                }
            }
            if (it->color[0] == '\0') {
                snprintf(it->color, sizeof(it->color), "#1e1e2e");
            }

            if (it->id[0] != '\0' && it->full_url[0] != '\0') {
                count++;
            }
            free(obj_buf);
        }
        ptr = obj_end + 1;
    }

    free(buffer);
    emit_wallpapers_json(page, last_page, items, count);
    return 0;
}

static int search_moebooru(const char *site, const char *query, const char *category, const char *sort,
                           const char *atleast, int page) {
    int is_yandere = (strcmp(site, "yandere") == 0);
    const char *base_url = is_yandere
        ? "https://yande.re/post.json"
        : "https://konachan.net/post.json";
    const char *prefix = is_yandere ? "yd" : "kn";
    const char *site_label = is_yandere ? "Yande.re" : "Konachan";

    typedef struct {
        const char *key;
        const char *kn_tag;
        const char *yd_tag;
    } BooruCatMap;

    static const BooruCatMap moe_cats[] = {
        { "scenery",     "scenic",      "landscape"   },
        { "wallpaper",   "wallpaper",   "wallpaper"   },
        { "landscape",   "scenic",      "landscape"   },
        { "original",    "original",    "dress"       },
        { "sky",         "sky",         "landscape"   },
        { "sunset",      "sunset",      "landscape"   },
        { "night",       "night",       "wings"       },
        { "moon",        "moon",        "moon"        },
        { "city",        "city",        "city"        },
        { "forest",      "forest",      "tree"        },
        { "tree",        "forest",      "tree"        },
        { "water",       "water",       "landscape"   },
        { "snow",        "snow",        "landscape"   },
        { "autumn",      "autumn",      "tree"        },
        { "flowers",     "flowers",     "flowers"     },
        { "wings",       "wings",       "wings"       },
        { "weapon",      "weapon",      "weapon"      },
        { "dress",       "dress",       "dress"       },
        { "animal_ears", "animal_ears", "animal_ears" }
    };

    char raw_tags[512] = "rating:safe";
    if (category && category[0] != '\0') {
        for (size_t i = 0; i < sizeof(moe_cats) / sizeof(moe_cats[0]); i++) {
            if (strcmp(category, moe_cats[i].key) == 0) {
                const char *tag = is_yandere ? moe_cats[i].yd_tag : moe_cats[i].kn_tag;
                if (tag && tag[0] != '\0') {
                    size_t cur = strlen(raw_tags);
                    snprintf(raw_tags + cur, sizeof(raw_tags) - cur, " %.32s", tag);
                }
                break;
            }
        }
    }
    if (query && query[0] != '\0') {
        char wild_query[256] = {0};
        build_wildcard_query(query, wild_query, sizeof(wild_query));
        if (wild_query[0] != '\0') {
            size_t cur = strlen(raw_tags);
            snprintf(raw_tags + cur, sizeof(raw_tags) - cur, " %.240s", wild_query);
        }
    }

    if (sort && sort[0] != '\0') {
        if (strcmp(sort, "score") == 0) {
            size_t cur = strlen(raw_tags);
            snprintf(raw_tags + cur, sizeof(raw_tags) - cur, " order:score");
        } else if (strcmp(sort, "landscape") == 0) {
            size_t cur = strlen(raw_tags);
            snprintf(raw_tags + cur, sizeof(raw_tags) - cur, " order:landscape");
        } else if (strcmp(sort, "portrait") == 0) {
            size_t cur = strlen(raw_tags);
            snprintf(raw_tags + cur, sizeof(raw_tags) - cur, " order:portrait");
        } else if (strcmp(sort, "random") == 0) {
            size_t cur = strlen(raw_tags);
            snprintf(raw_tags + cur, sizeof(raw_tags) - cur, " order:random");
        }
    }

    if (atleast && atleast[0] != '\0') {
        int min_w = atoi(atleast);
        if (min_w >= 1280 && min_w <= 7680) {
            size_t cur = strlen(raw_tags);
            snprintf(raw_tags + cur, sizeof(raw_tags) - cur, " width:>=%d", min_w);
        }
    }

    char encoded_tags[768] = {0};
    url_encode(raw_tags, encoded_tags, sizeof(encoded_tags));

    char url[1200] = {0};
    snprintf(url, sizeof(url), "%s?limit=50&page=%d&tags=%s", base_url, page, encoded_tags);

    char *buffer = fetch_urls_to_buffer(url, NULL);
    if (!buffer) {
        emit_wallpapers_json(page, 1, NULL, 0);
        return 1;
    }

    WallpaperItem items[MAX_WALLPAPERS];
    int count = 0;
    int raw_objects = 0;

    const char *ptr = buffer;
    while ((ptr = strchr(ptr, '{')) != NULL && count < MAX_WALLPAPERS) {
        const char *obj_end = find_matching_brace(ptr);
        if (!obj_end) break;

        size_t obj_len = (size_t)(obj_end - ptr + 1);
        char *obj_buf = malloc(obj_len + 1);
        if (obj_buf) {
            raw_objects++;
            memcpy(obj_buf, ptr, obj_len);
            obj_buf[obj_len] = '\0';

            int post_id = 0;
            int w = 0;
            int h = 0;
            json_extract_int(obj_buf, "id", &post_id);
            json_extract_int(obj_buf, "width", &w);
            json_extract_int(obj_buf, "height", &h);

            WallpaperItem *it = &items[count];
            memset(it, 0, sizeof(*it));

            if (post_id > 0) {
                snprintf(it->id, sizeof(it->id), "%s_%d", prefix, post_id);
            }
            snprintf(it->category, sizeof(it->category), "%s", site);
            if (w > 0 && h > 0) {
                snprintf(it->resolution, sizeof(it->resolution), "%dx%d", w, h);
            }

            if (!json_extract_string(obj_buf, "jpeg_url", it->full_url, sizeof(it->full_url)) || it->full_url[0] == '\0') {
                if (!json_extract_string(obj_buf, "file_url", it->full_url, sizeof(it->full_url)) || it->full_url[0] == '\0') {
                    json_extract_string(obj_buf, "sample_url", it->full_url, sizeof(it->full_url));
                }
            }
            json_extract_string(obj_buf, "preview_url", it->thumb_url, sizeof(it->thumb_url));
            if (it->thumb_url[0] == '\0') {
                size_t flen = strlen(it->full_url);
                if (flen >= sizeof(it->thumb_url)) flen = sizeof(it->thumb_url) - 1;
                memcpy(it->thumb_url, it->full_url, flen);
                it->thumb_url[flen] = '\0';
            }

            char tags_buf[256] = {0};
            json_extract_string(obj_buf, "tags", tags_buf, sizeof(tags_buf));
            char num_str[24] = {0};
            snprintf(num_str, sizeof(num_str), "%d", post_id);
            build_tag_display_name(site_label, tags_buf, num_str, it->name, sizeof(it->name));
            snprintf(it->color, sizeof(it->color), "#1e1e2e");

            if (it->id[0] != '\0' && it->full_url[0] != '\0') {
                count++;
            }
            free(obj_buf);
        }
        ptr = obj_end + 1;
    }

    free(buffer);
    int last_page = (raw_objects >= 50) ? (page + 1) : page;
    emit_wallpapers_json(page, last_page, items, count);
    return 0;
}

static int search_safebooru(const char *query, const char *category, const char *sort, const char *atleast, int page) {
    const char *sb_cats[] = {
        "scenery", "original", "sky", "sunset", "night", "moon", "city",
        "forest", "water", "snow", "autumn", "flowers", "wings", "weapon"
    };
    char raw_tags[512] = "";
    if (category && category[0] != '\0') {
        const char *valid_cat = resolve_from_list(category, sb_cats, sizeof(sb_cats) / sizeof(sb_cats[0]), "");
        if (valid_cat && valid_cat[0] != '\0') {
            snprintf(raw_tags, sizeof(raw_tags), "%.32s", valid_cat);
        }
    }
    if (query && query[0] != '\0') {
        char wild_query[256] = {0};
        build_wildcard_query(query, wild_query, sizeof(wild_query));
        if (wild_query[0] != '\0') {
            size_t cur = strlen(raw_tags);
            snprintf(raw_tags + cur, sizeof(raw_tags) - cur, "%s%.240s", cur > 0 ? " " : "", wild_query);
        }
    }

    if (sort && sort[0] != '\0') {
        const char *sort_tag = NULL;
        if (strcmp(sort, "score") == 0) sort_tag = "sort:score:desc";
        else if (strcmp(sort, "updated") == 0) sort_tag = "sort:updated:desc";
        if (sort_tag) {
            size_t cur = strlen(raw_tags);
            snprintf(raw_tags + cur, sizeof(raw_tags) - cur, "%s%s", cur > 0 ? " " : "", sort_tag);
        }
    }

    if (atleast && atleast[0] != '\0') {
        int min_w = atoi(atleast);
        if (min_w >= 1280 && min_w <= 7680) {
            size_t cur = strlen(raw_tags);
            snprintf(raw_tags + cur, sizeof(raw_tags) - cur, "%swidth:>=%d", cur > 0 ? " " : "", min_w);
        }
    }

    char encoded_tags[768] = {0};
    if (raw_tags[0] != '\0') {
        url_encode(raw_tags, encoded_tags, sizeof(encoded_tags));
    }

    char url[1200] = {0};
    int pid = (page > 0) ? (page - 1) : 0;
    if (encoded_tags[0] != '\0') {
        snprintf(url, sizeof(url),
                 "https://safebooru.org/index.php?page=dapi&s=post&q=index&json=1&limit=50&pid=%d&tags=%s",
                 pid, encoded_tags);
    } else {
        snprintf(url, sizeof(url),
                 "https://safebooru.org/index.php?page=dapi&s=post&q=index&json=1&limit=50&pid=%d",
                 pid);
    }

    char *buffer = fetch_urls_to_buffer(url, NULL);
    if (!buffer) {
        emit_wallpapers_json(page, 1, NULL, 0);
        return 1;
    }

    WallpaperItem items[MAX_WALLPAPERS];
    int count = 0;
    int raw_objects = 0;

    const char *ptr = buffer;
    while ((ptr = strchr(ptr, '{')) != NULL && count < MAX_WALLPAPERS) {
        const char *obj_end = find_matching_brace(ptr);
        if (!obj_end) break;

        size_t obj_len = (size_t)(obj_end - ptr + 1);
        char *obj_buf = malloc(obj_len + 1);
        if (obj_buf) {
            raw_objects++;
            memcpy(obj_buf, ptr, obj_len);
            obj_buf[obj_len] = '\0';

            int post_id = 0;
            int w = 0;
            int h = 0;
            json_extract_int(obj_buf, "id", &post_id);
            json_extract_int(obj_buf, "width", &w);
            json_extract_int(obj_buf, "height", &h);

            WallpaperItem *it = &items[count];
            memset(it, 0, sizeof(*it));

            if (post_id > 0) {
                snprintf(it->id, sizeof(it->id), "sb_%d", post_id);
            }
            snprintf(it->category, sizeof(it->category), "safebooru");
            if (w > 0 && h > 0) {
                snprintf(it->resolution, sizeof(it->resolution), "%dx%d", w, h);
            }

            json_extract_string(obj_buf, "file_url", it->full_url, sizeof(it->full_url));
            json_extract_string(obj_buf, "preview_url", it->thumb_url, sizeof(it->thumb_url));
            if (it->thumb_url[0] == '\0') {
                size_t flen = strlen(it->full_url);
                if (flen >= sizeof(it->thumb_url)) flen = sizeof(it->thumb_url) - 1;
                memcpy(it->thumb_url, it->full_url, flen);
                it->thumb_url[flen] = '\0';
            }

            char tags_buf[256] = {0};
            json_extract_string(obj_buf, "tags", tags_buf, sizeof(tags_buf));
            char num_str[24] = {0};
            snprintf(num_str, sizeof(num_str), "%d", post_id);
            build_tag_display_name("Safebooru", tags_buf, num_str, it->name, sizeof(it->name));
            snprintf(it->color, sizeof(it->color), "#1e1e2e");

            if (it->id[0] != '\0' && it->full_url[0] != '\0') {
                count++;
            }
            free(obj_buf);
        }
        ptr = obj_end + 1;
    }

    free(buffer);
    int last_page = (raw_objects >= 50) ? (page + 1) : page;
    emit_wallpapers_json(page, last_page, items, count);
    return 0;
}

static int search_wikimedia(const char *query, const char *category, const char *atleast, int page) {
    typedef struct {
        const char *key;
        const char *title;
    } WmCatMap;

    static const WmCatMap wm_cats[] = {
        { "featured",     "Category:Featured_pictures_on_Wikimedia_Commons" },
        { "quality",      "Category:Quality_images" },
        { "landscapes",   "Category:Landscapes" },
        { "mountains",    "Category:Mountains" },
        { "seascapes",    "Category:Seascapes" },
        { "forests",      "Category:Forests" },
        { "waterfalls",   "Category:Waterfalls" },
        { "lakes",        "Category:Lakes" },
        { "rivers",       "Category:Rivers" },
        { "autumn",       "Category:Autumn" },
        { "sunsets",      "Category:Sunsets" },
        { "night",        "Category:Night_sky" },
        { "space",        "Category:Outer_space" },
        { "galaxies",     "Category:Milky_Way_Galaxy" },
        { "architecture", "Category:Architecture" }
    };

    const char *cat_title = wm_cats[0].title;
    const char *cat_key = wm_cats[0].key;
    if (category && category[0] != '\0') {
        for (size_t i = 0; i < sizeof(wm_cats) / sizeof(wm_cats[0]); i++) {
            if (strcmp(category, wm_cats[i].key) == 0) {
                cat_title = wm_cats[i].title;
                cat_key = wm_cats[i].key;
                break;
            }
        }
    }

    int has_query = (query && query[0] != '\0');
    char url[1400] = {0};
    char next_cont[512] = {0};

    if (has_query) {
        char wild_query[256] = {0};
        char enc_query[512] = {0};
        build_wildcard_query(query, wild_query, sizeof(wild_query));
        url_encode(wild_query[0] ? wild_query : query, enc_query, sizeof(enc_query));
        int offset = (page > 1) ? ((page - 1) * 50) : 0;
        snprintf(url, sizeof(url),
                 "https://commons.wikimedia.org/w/api.php?action=query&generator=search"
                 "&gsrnamespace=6&gsrsearch=%.511s&gsrlimit=50&gsroffset=%d"
                 "&prop=imageinfo&iiprop=url|size|mime&iiurlwidth=400&format=json",
                 enc_query, offset);
    } else {
        char cont_token[512] = {0};
        if (page > 1) {
            char cont_path[PATH_MAX] = {0};
            snprintf(cont_path, sizeof(cont_path), "%s/wm-cont-%s-p%d.txt",
                     get_temp_wall_dir(), cat_key, page);
            read_trimmed_line(cont_path, cont_token, sizeof(cont_token));
            if (cont_token[0] == '\0') {
                emit_wallpapers_json(page, page, NULL, 0);
                return 0;
            }
        }

        char enc_title[256] = {0};
        char enc_cont[768] = {0};
        url_encode(cat_title, enc_title, sizeof(enc_title));
        if (cont_token[0] != '\0') {
            url_encode(cont_token, enc_cont, sizeof(enc_cont));
        }

        if (enc_cont[0] != '\0') {
            snprintf(url, sizeof(url),
                     "https://commons.wikimedia.org/w/api.php?action=query&generator=categorymembers"
                     "&gcmtitle=%s&gcmtype=file&gcmlimit=50&gcmcontinue=%s"
                     "&prop=imageinfo&iiprop=url|size|mime&iiurlwidth=400&format=json",
                     enc_title, enc_cont);
        } else {
            snprintf(url, sizeof(url),
                     "https://commons.wikimedia.org/w/api.php?action=query&generator=categorymembers"
                     "&gcmtitle=%s&gcmtype=file&gcmlimit=50"
                     "&prop=imageinfo&iiprop=url|size|mime&iiurlwidth=400&format=json",
                     enc_title);
        }
    }

    char *buffer = fetch_urls_to_buffer(url, NULL);
    if (!buffer) {
        emit_wallpapers_json(page, page, NULL, 0);
        return 1;
    }

    if (!has_query) {
        const char *cont_pos = strstr(buffer, "\"continue\":");
        if (cont_pos) {
            json_extract_string(cont_pos, "gcmcontinue", next_cont, sizeof(next_cont));
            if (next_cont[0] != '\0') {
                char next_path[PATH_MAX] = {0};
                snprintf(next_path, sizeof(next_path), "%s/wm-cont-%s-p%d.txt",
                         get_temp_wall_dir(), cat_key, page + 1);
                write_line_file(next_path, next_cont);
            }
        }
    }

    const char *pages_pos = strstr(buffer, "\"pages\":");
    if (!pages_pos) {
        free(buffer);
        emit_wallpapers_json(page, page, NULL, 0);
        return 0;
    }

    const char *pages_obj = strchr(pages_pos, '{');
    if (!pages_obj) {
        free(buffer);
        emit_wallpapers_json(page, page, NULL, 0);
        return 0;
    }

    int min_w = (atleast && atleast[0] != '\0') ? atoi(atleast) : 0;
    WallpaperItem items[MAX_WALLPAPERS];
    int count = 0;
    int raw_pages = 0;

    const char *ptr = pages_obj + 1;
    while (*ptr != '\0' && *ptr != '}' && count < MAX_WALLPAPERS) {
        const char *brace = strchr(ptr, '{');
        if (!brace) break;
        const char *obj_end = find_matching_brace(brace);
        if (!obj_end) break;

        size_t obj_len = (size_t)(obj_end - brace + 1);
        char *obj_buf = malloc(obj_len + 1);
        if (obj_buf) {
            raw_pages++;
            memcpy(obj_buf, brace, obj_len);
            obj_buf[obj_len] = '\0';

            int pageid = 0;
            int w = 0;
            int h = 0;
            char title[160] = {0};
            char mime[64] = {0};
            json_extract_int(obj_buf, "pageid", &pageid);
            json_extract_string(obj_buf, "title", title, sizeof(title));
            json_extract_string(obj_buf, "mime", mime, sizeof(mime));
            json_extract_int(obj_buf, "width", &w);
            json_extract_int(obj_buf, "height", &h);

            int is_img_mime = (strcmp(mime, "image/jpeg") == 0 ||
                               strcmp(mime, "image/png") == 0 ||
                               strcmp(mime, "image/webp") == 0);

            const char *clean_title = title;
            if (strncmp(clean_title, "File:", 5) == 0) clean_title += 5;

            int matches_q = 1;
            int matches_w = (min_w <= 0 || w >= min_w);

            if (pageid > 0 && is_img_mime && matches_q && matches_w) {
                WallpaperItem *it = &items[count];
                memset(it, 0, sizeof(*it));

                snprintf(it->id, sizeof(it->id), "wm_%d", pageid);
                char name_buf[160] = {0};
                snprintf(name_buf, sizeof(name_buf), "%.159s", clean_title);
                char *ext_dot = strrchr(name_buf, '.');
                if (ext_dot && ext_dot > name_buf && is_supported_image_ext(ext_dot)) {
                    *ext_dot = '\0';
                }
                clean_display_title(name_buf);
                snprintf(it->name, sizeof(it->name), "%.120s", name_buf);
                snprintf(it->category, sizeof(it->category), "wikimedia");
                if (w > 0 && h > 0) {
                    snprintf(it->resolution, sizeof(it->resolution), "%dx%d", w, h);
                }

                json_extract_string(obj_buf, "url", it->full_url, sizeof(it->full_url));
                json_extract_string(obj_buf, "thumburl", it->thumb_url, sizeof(it->thumb_url));
                if (it->thumb_url[0] == '\0') {
                    size_t flen = strlen(it->full_url);
                    if (flen >= sizeof(it->thumb_url)) flen = sizeof(it->thumb_url) - 1;
                    memcpy(it->thumb_url, it->full_url, flen);
                    it->thumb_url[flen] = '\0';
                }
                snprintf(it->color, sizeof(it->color), "#1e1e2e");

                if (it->full_url[0] != '\0') {
                    count++;
                }
            }
            free(obj_buf);
        }
        ptr = obj_end + 1;
    }

    free(buffer);
    int last_page = has_query
        ? ((raw_pages >= 50) ? (page + 1) : page)
        : ((next_cont[0] != '\0') ? (page + 1) : page);
    emit_wallpapers_json(page, last_page, items, count);
    return 0;
}

static void decode_html_entities(const char *src, char *dst, size_t dst_sz) {
    if (!dst || dst_sz == 0) return;
    dst[0] = '\0';
    if (!src) return;

    size_t i = 0;
    while (*src && i + 1 < dst_sz) {
        if (*src == '&') {
            if (strncmp(src, "&quot;", 6) == 0) {
                dst[i++] = '"';
                src += 6;
                continue;
            }
            if (strncmp(src, "&amp;", 5) == 0) {
                dst[i++] = '&';
                src += 5;
                continue;
            }
            if (strncmp(src, "&#39;", 5) == 0) {
                dst[i++] = '\'';
                src += 5;
                continue;
            }
            if (strncmp(src, "&apos;", 6) == 0) {
                dst[i++] = '\'';
                src += 6;
                continue;
            }
            if (strncmp(src, "&lt;", 4) == 0) {
                dst[i++] = '<';
                src += 4;
                continue;
            }
            if (strncmp(src, "&gt;", 4) == 0) {
                dst[i++] = '>';
                src += 4;
                continue;
            }
        }
        dst[i++] = *src++;
    }
    dst[i] = '\0';
}

static int extract_param_int_range(const char *start, const char *end, const char *param_eq) {
    if (!start || !end || end <= start || !param_eq) return 0;
    size_t plen = strlen(param_eq);
    const char *cur = start;
    while (cur < end) {
        const char *hit = strstr(cur, param_eq);
        if (!hit || hit >= end) break;
        if (hit == start || hit[-1] == '&' || hit[-1] == ';' || hit[-1] == '?') {
            long val = strtol(hit + plen, NULL, 10);
            if (val > 0 && val <= 32768) return (int)val;
            return 0;
        }
        cur = hit + plen;
    }
    return 0;
}

static int search_bing_daily(const char *query, const char *valid_mkt, const char *res_suffix, int page) {
    if (page > 1) {
        emit_wallpapers_json(page, 1, NULL, 0);
        return 0;
    }

    char url1[256] = {0};
    char url2[256] = {0};
    snprintf(url1, sizeof(url1), "https://www.bing.com/HPImageArchive.aspx?format=js&idx=0&n=8&mkt=%.12s", valid_mkt);
    snprintf(url2, sizeof(url2), "https://www.bing.com/HPImageArchive.aspx?format=js&idx=8&n=8&mkt=%.12s", valid_mkt);

    char *buffer = fetch_urls_to_buffer(url1, url2);
    if (!buffer) {
        emit_wallpapers_json(1, 1, NULL, 0);
        return 1;
    }

    WallpaperItem items[MAX_WALLPAPERS];
    int count = 0;

    const char *search_pos = buffer;
    while ((search_pos = strstr(search_pos, "\"images\":")) != NULL && count < MAX_WALLPAPERS) {
        const char *arr = strchr(search_pos, '[');
        if (!arr) break;
        const char *ptr = arr + 1;
        while (*ptr != '\0' && *ptr != ']' && count < MAX_WALLPAPERS) {
            if (*ptr != '{') {
                ptr++;
                continue;
            }
            const char *obj_end = find_matching_brace(ptr);
            if (!obj_end) break;

            size_t obj_len = (size_t)(obj_end - ptr + 1);
            char *obj_buf = malloc(obj_len + 1);
            if (obj_buf) {
                memcpy(obj_buf, ptr, obj_len);
                obj_buf[obj_len] = '\0';

                char startdate[32] = {0};
                char urlbase[256] = {0};
                char title[128] = {0};
                char copyright[256] = {0};
                json_extract_string(obj_buf, "startdate", startdate, sizeof(startdate));
                json_extract_string(obj_buf, "urlbase", urlbase, sizeof(urlbase));
                json_extract_string(obj_buf, "title", title, sizeof(title));
                json_extract_string(obj_buf, "copyright", copyright, sizeof(copyright));

                int matches_query = 1;
                if (query && query[0] != '\0') {
                    matches_query = (strcasestr(title, query) != NULL || strcasestr(copyright, query) != NULL);
                }

                if (matches_query && urlbase[0] != '\0') {
                    WallpaperItem *it = &items[count];
                    memset(it, 0, sizeof(*it));

                    snprintf(it->id, sizeof(it->id), "bingd_%.16s_%.8s", startdate[0] ? startdate : "0", valid_mkt);
                    snprintf(it->name, sizeof(it->name), "%.127s", title[0] ? title : copyright);
                    snprintf(it->category, sizeof(it->category), "bing");
                    snprintf(it->resolution, sizeof(it->resolution), "%s", res_suffix);
                    snprintf(it->full_url, sizeof(it->full_url), "https://www.bing.com%.255s_%.16s.jpg", urlbase, res_suffix);
                    snprintf(it->thumb_url, sizeof(it->thumb_url), "https://www.bing.com%.255s_400x240.jpg", urlbase);
                    snprintf(it->color, sizeof(it->color), "#1e1e2e");
                    count++;
                }
                free(obj_buf);
            }
            ptr = obj_end + 1;
        }
        search_pos = arr + 1;
    }

    free(buffer);
    emit_wallpapers_json(1, 1, items, count);
    return 0;
}

static int search_bing(const char *query, const char *category, const char *mkt, const char *atleast, int page) {
    const char *mkt_allowed[] = { "en-US", "pt-BR", "ja-JP", "de-DE", "fr-FR", "zh-CN" };
    const char *valid_mkt = resolve_from_list(mkt, mkt_allowed, sizeof(mkt_allowed) / sizeof(mkt_allowed[0]), "en-US");
    const char *res_suffix = (atleast && strcasecmp(atleast, "UHD") == 0) ? "UHD" : "1920x1080";

    if (category && strcmp(category, "daily") == 0) {
        return search_bing_daily(query, valid_mkt, res_suffix, page);
    }

    typedef struct {
        const char *key;
        const char *terms;
    } BingCatMap;

    static const BingCatMap bing_cats[] = {
        { "all",          "4k desktop wallpaper" },
        { "nature",       "nature landscape 4k wallpaper" },
        { "space",        "space galaxy nebula 4k wallpaper" },
        { "cyberpunk",    "cyberpunk neon city 4k wallpaper" },
        { "minimal",      "minimalist desktop 4k wallpaper" },
        { "abstract",     "abstract digital art 4k wallpaper" },
        { "cityscape",    "cityscape skyline night 4k wallpaper" },
        { "dark",         "dark aesthetic 4k wallpaper" },
        { "anime",        "anime scenery 4k wallpaper" },
        { "mountains",    "mountain peaks 4k wallpaper" },
        { "water",        "ocean coastline 4k wallpaper" },
        { "forest",       "forest mist pine 4k wallpaper" },
        { "sunset",       "sunset horizon 4k wallpaper" },
        { "architecture", "modern architecture 4k wallpaper" },
        { "cars",         "supercar sports car 4k wallpaper" },
        { "fantasy",      "fantasy art 4k wallpaper" },
        { "neon",         "neon synthwave 4k wallpaper" }
    };

    const char *cat_terms = bing_cats[0].terms;
    if (category && category[0] != '\0' && strcmp(category, "bing") != 0) {
        for (size_t i = 0; i < sizeof(bing_cats) / sizeof(bing_cats[0]); i++) {
            if (strcmp(category, bing_cats[i].key) == 0) {
                cat_terms = bing_cats[i].terms;
                break;
            }
        }
    }

    char raw_query[512] = {0};
    if (query && query[0] != '\0') {
        if (category && category[0] != '\0' && strcmp(category, "all") != 0 && strcmp(category, "bing") != 0) {
            snprintf(raw_query, sizeof(raw_query), "%.240s %.48s wallpaper", query, category);
        } else {
            snprintf(raw_query, sizeof(raw_query), "%.240s wallpaper", query);
        }
    } else {
        snprintf(raw_query, sizeof(raw_query), "%.128s", cat_terms);
    }

    int min_w = 0;
    if (atleast && strcasecmp(atleast, "UHD") == 0) {
        min_w = 3840;
    } else if (atleast && atleast[0] != '\0') {
        min_w = atoi(atleast);
    }

    char enc_query[768] = {0};
    url_encode(raw_query, enc_query, sizeof(enc_query));

    int first_offset = (page > 1) ? ((page - 1) * 35 + 1) : 1;
    char url[1400] = {0};
    snprintf(url, sizeof(url),
             "https://www.bing.com/images/async?q=%.700s&first=%d&count=35&relp=35"
             "&qft=+filterui:imagesize-wallpaper&IID=images.as&SFX=%d&mkt=%.12s&setmkt=%.12s",
             enc_query, first_offset, page, valid_mkt, valid_mkt);

    char *buffer = fetch_urls_to_buffer(url, NULL);
    if (!buffer) {
        emit_wallpapers_json(page, page, NULL, 0);
        return 1;
    }

    WallpaperItem items[MAX_WALLPAPERS];
    int count = 0;

    const char *ptr = buffer;
    while ((ptr = strstr(ptr, "class=\"iusc\"")) != NULL && count < MAX_WALLPAPERS) {
        const char *tag_end = strchr(ptr, '>');
        if (!tag_end) break;

        const char *m_attr = strstr(ptr, " m=\"");
        if (!m_attr || m_attr > tag_end) {
            ptr = tag_end + 1;
            continue;
        }
        m_attr += 4;
        const char *m_end = strchr(m_attr, '"');
        if (!m_end || m_end > tag_end) {
            ptr = tag_end + 1;
            continue;
        }

        size_t m_len = (size_t)(m_end - m_attr);
        if (m_len > 0 && m_len < 4096) {
            char *raw_attr = malloc(m_len + 1);
            char *obj_buf = malloc(m_len + 1);
            if (raw_attr && obj_buf) {
                memcpy(raw_attr, m_attr, m_len);
                raw_attr[m_len] = '\0';
                decode_html_entities(raw_attr, obj_buf, m_len + 1);

                WallpaperItem *it = &items[count];
                memset(it, 0, sizeof(*it));

                char mid_buf[64] = {0};
                char md5_buf[64] = {0};
                json_extract_string(obj_buf, "mid", mid_buf, sizeof(mid_buf));
                json_extract_string(obj_buf, "md5", md5_buf, sizeof(md5_buf));
                json_extract_string(obj_buf, "murl", it->full_url, sizeof(it->full_url));
                json_extract_string(obj_buf, "turl", it->thumb_url, sizeof(it->thumb_url));
                json_extract_string(obj_buf, "t", it->name, sizeof(it->name));
                if (it->name[0] == '\0') {
                    json_extract_string(obj_buf, "desc", it->name, sizeof(it->name));
                }

                int w = extract_param_int_range(ptr, tag_end, "expw=");
                int h = extract_param_int_range(ptr, tag_end, "exph=");
                if (w > 0 && h > 0) {
                    snprintf(it->resolution, sizeof(it->resolution), "%dx%d", w, h);
                }

                int matches_w = (min_w <= 0 || w <= 0 || w >= min_w);
                if (matches_w && strncmp(it->full_url, "http", 4) == 0) {
                    const char *id_src = md5_buf[0] ? md5_buf : mid_buf;
                    if (id_src[0] != '\0') {
                        snprintf(it->id, sizeof(it->id), "bing_%.32s", id_src);
                    } else {
                        snprintf(it->id, sizeof(it->id), "bing_%016llx",
                                 (unsigned long long)fnv1a_64(it->full_url));
                    }
                    if (it->thumb_url[0] == '\0') {
                        size_t flen = strlen(it->full_url);
                        if (flen >= sizeof(it->thumb_url)) flen = sizeof(it->thumb_url) - 1;
                        memcpy(it->thumb_url, it->full_url, flen);
                        it->thumb_url[flen] = '\0';
                    }
                    snprintf(it->category, sizeof(it->category), "bing");
                    snprintf(it->color, sizeof(it->color), "#1e1e2e");
                    count++;
                }
            }
            free(raw_attr);
            free(obj_buf);
        }
        ptr = tag_end + 1;
    }

    free(buffer);
    int last_page = (count > 0) ? (page + 1) : page;
    emit_wallpapers_json(page, last_page, items, count);
    return 0;
}

static int search_picsum(const char *query, const char *topic, const char *atleast, int page) {
    char url[256] = {0};
    snprintf(url, sizeof(url), "https://picsum.photos/v2/list?page=%d&limit=50", page);

    char *buffer = fetch_urls_to_buffer(url, NULL);
    if (!buffer) {
        emit_wallpapers_json(page, 1, NULL, 0);
        return 1;
    }

    int is_grayscale = (topic && strcmp(topic, "grayscale") == 0);
    int min_w = (atleast && atleast[0] != '\0') ? atoi(atleast) : 0;
    WallpaperItem items[MAX_WALLPAPERS];
    int count = 0;
    int raw_objects = 0;

    const char *ptr = buffer;
    while ((ptr = strchr(ptr, '{')) != NULL && count < MAX_WALLPAPERS) {
        const char *obj_end = find_matching_brace(ptr);
        if (!obj_end) break;

        size_t obj_len = (size_t)(obj_end - ptr + 1);
        char *obj_buf = malloc(obj_len + 1);
        if (obj_buf) {
            raw_objects++;
            memcpy(obj_buf, ptr, obj_len);
            obj_buf[obj_len] = '\0';

            char pid_str[32] = {0};
            char author[96] = {0};
            char dl_url[512] = {0};
            int w = 0;
            int h = 0;
            json_extract_string(obj_buf, "id", pid_str, sizeof(pid_str));
            json_extract_string(obj_buf, "author", author, sizeof(author));
            json_extract_string(obj_buf, "download_url", dl_url, sizeof(dl_url));
            json_extract_int(obj_buf, "width", &w);
            json_extract_int(obj_buf, "height", &h);

            int matches_q = 1;
            if (query && query[0] != '\0') {
                matches_q = (strcasestr(author, query) != NULL || strcasestr(pid_str, query) != NULL);
            }
            int matches_w = (min_w <= 0 || w >= min_w);

            if (pid_str[0] != '\0' && dl_url[0] != '\0' && matches_q && matches_w) {
                WallpaperItem *it = &items[count];
                memset(it, 0, sizeof(*it));
                snprintf(it->id, sizeof(it->id), "pic_%.24s%s", pid_str, is_grayscale ? "_gs" : "");
                snprintf(it->name, sizeof(it->name), "%.120s", author[0] ? author : pid_str);
                snprintf(it->category, sizeof(it->category), "picsum");
                if (w > 0 && h > 0) {
                    snprintf(it->resolution, sizeof(it->resolution), "%dx%d", w, h);
                }
                snprintf(it->full_url, sizeof(it->full_url), "%.750s%s",
                         dl_url, is_grayscale ? "?grayscale" : "");
                snprintf(it->thumb_url, sizeof(it->thumb_url), "https://picsum.photos/id/%.24s/320/192%s",
                         pid_str, is_grayscale ? "?grayscale" : "");
                snprintf(it->color, sizeof(it->color), "#1e1e2e");
                count++;
            }
            free(obj_buf);
        }
        ptr = obj_end + 1;
    }

    free(buffer);
    int last_page = (raw_objects >= 50) ? (page + 1) : page;
    emit_wallpapers_json(page, last_page, items, count);
    return 0;
}

static int write_all_fd(int fd, const void *buf, size_t len) {
    const unsigned char *p = (const unsigned char *)buf;
    size_t sent = 0;
    while (sent < len) {
        ssize_t n = write(fd, p + sent, len - sent);
        if (n < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        if (n == 0) break;
        sent += (size_t)n;
    }
    return (sent == len) ? 0 : -1;
}

static int read_all_fd(int fd, void *buf, size_t len) {
    unsigned char *p = (unsigned char *)buf;
    size_t got = 0;
    while (got < len) {
        ssize_t n = read(fd, p + got, len - got);
        if (n < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        if (n == 0) break;
        got += (size_t)n;
    }
    return (got == len) ? 0 : -1;
}

static const char *map_all_topic_to_booru_cat(const char *topic) {
    if (!topic || topic[0] == '\0') return "";
    if (strcmp(topic, "nature") == 0 || strcmp(topic, "landscape") == 0) return "scenery";
    if (strcmp(topic, "forest") == 0) return "forest";
    if (strcmp(topic, "sunset") == 0) return "sunset";
    if (strcmp(topic, "dark") == 0) return "night";
    if (strcmp(topic, "cityscape") == 0) return "city";
    if (strcmp(topic, "ocean") == 0) return "water";
    if (strcmp(topic, "space") == 0) return "moon";
    return "";
}

static const char *map_all_topic_to_wm_cat(const char *topic) {
    if (!topic || topic[0] == '\0') return "featured";
    if (strcmp(topic, "nature") == 0 || strcmp(topic, "landscape") == 0) return "landscapes";
    if (strcmp(topic, "space") == 0 || strcmp(topic, "scifi") == 0) return "space";
    if (strcmp(topic, "ocean") == 0) return "seascapes";
    if (strcmp(topic, "forest") == 0) return "forests";
    if (strcmp(topic, "sunset") == 0) return "sunsets";
    if (strcmp(topic, "dark") == 0) return "night";
    if (strcmp(topic, "architecture") == 0) return "architecture";
    return NULL;
}

static void run_single_provider_for_all(int idx, const char *query, const char *topic,
                                        const char *sort, const char *atleast, int page) {
    const char *eff_sort = sort ? sort : "date_added";
    int has_q = (query && query[0] != '\0');
    int has_t = (topic && topic[0] != '\0');

    if (idx == 0) {
        const char *wh_sort = "date_added";
        if (strcmp(eff_sort, "score") == 0) wh_sort = "toplist";
        else if (strcmp(eff_sort, "random") == 0) wh_sort = "random";
        search_wallhaven(query, "all", topic, wh_sort, "1M", atleast, "", page);
        return;
    }
    if (idx == 1) {
        const char *bing_cat = "all";
        if (has_t) {
            if (strcmp(topic, "landscape") == 0) bing_cat = "mountains";
            else if (strcmp(topic, "ocean") == 0) bing_cat = "water";
            else if (strcmp(topic, "scifi") == 0) bing_cat = "cyberpunk";
            else bing_cat = topic;
        }
        search_bing(query, bing_cat, "en-US", atleast, page);
        return;
    }
    if (idx == 2) {
        const char *wm_cat = map_all_topic_to_wm_cat(topic);
        if (!has_q && !wm_cat && has_t) {
            search_wikimedia(topic, "featured", atleast, page);
        } else {
            search_wikimedia(query, wm_cat ? wm_cat : "featured", atleast, page);
        }
        return;
    }
    if (idx == 3 || idx == 5) {
        const char *booru_sort = "";
        if (strcmp(eff_sort, "score") == 0) booru_sort = "score";
        else if (strcmp(eff_sort, "random") == 0 && idx == 3) booru_sort = "random";
        const char *cat = map_all_topic_to_booru_cat(topic);
        const char *eff_q = (!has_q && cat[0] == '\0' && has_t) ? topic : query;
        if (idx == 3) {
            search_moebooru("konachan", eff_q, cat, booru_sort, atleast, page);
        } else {
            search_safebooru(eff_q, cat, booru_sort, atleast, page);
        }
        return;
    }
    if (idx == 4) {
        const char *pic_q = has_q ? query : (has_t ? topic : "");
        search_picsum(pic_q, "", atleast, page);
        return;
    }
    if (idx == 6) {
        const char *yd_sort = "";
        if (strcmp(eff_sort, "score") == 0) yd_sort = "score";
        else if (strcmp(eff_sort, "random") == 0) yd_sort = "random";
        const char *yd_cat = "";
        if (has_t) {
            if (strcmp(topic, "nature") == 0 || strcmp(topic, "landscape") == 0) yd_cat = "landscape";
            else if (strcmp(topic, "forest") == 0) yd_cat = "tree";
            else if (strcmp(topic, "fantasy") == 0) yd_cat = "wings";
            else if (strcmp(topic, "anime") == 0) yd_cat = "wallpaper";
        }
        const char *eff_q = (!has_q && yd_cat[0] == '\0' && has_t) ? topic : query;
        search_moebooru("yandere", eff_q, yd_cat, yd_sort, atleast, page);
        return;
    }
}

static int search_all_sites(const char *query, const char *topic, const char *sort,
                            const char *atleast, int page) {
    const int n_sites = 7;
    int pipefd[7][2];
    pid_t pids[7];
    for (int i = 0; i < n_sites; i++) {
        pipefd[i][0] = -1;
        pipefd[i][1] = -1;
        pids[i] = -1;
    }

    for (int i = 0; i < n_sites; i++) {
        if (pipe(pipefd[i]) != 0) continue;
        pid_t pid = fork();
        if (pid < 0) {
            close(pipefd[i][0]);
            close(pipefd[i][1]);
            pipefd[i][0] = -1;
            pipefd[i][1] = -1;
            continue;
        }
        if (pid == 0) {
            close(pipefd[i][0]);
            for (int j = 0; j < i; j++) {
                if (pipefd[j][0] >= 0) close(pipefd[j][0]);
            }
            SearchBatch *local_batch = calloc(1, sizeof(SearchBatch));
            if (local_batch) {
                g_collect_batch = local_batch;
                run_single_provider_for_all(i, query, topic, sort, atleast, page);
                g_collect_batch = NULL;
                int hdr[2];
                hdr[0] = local_batch->last_page;
                hdr[1] = (local_batch->count > MAX_ALL_PER_SITE) ? MAX_ALL_PER_SITE : local_batch->count;
                if (hdr[1] < 0) hdr[1] = 0;
                write_all_fd(pipefd[i][1], hdr, sizeof(hdr));
                if (hdr[1] > 0) {
                    write_all_fd(pipefd[i][1], local_batch->items, (size_t)hdr[1] * sizeof(WallpaperItem));
                }
                free(local_batch);
            }
            close(pipefd[i][1]);
            _exit(0);
        }
        close(pipefd[i][1]);
        pipefd[i][1] = -1;
        pids[i] = pid;
    }

    SearchBatch *batches = calloc((size_t)n_sites, sizeof(SearchBatch));
    if (!batches) {
        for (int i = 0; i < n_sites; i++) {
            if (pipefd[i][0] >= 0) close(pipefd[i][0]);
            if (pids[i] > 0) waitpid(pids[i], NULL, 0);
        }
        emit_wallpapers_json(page, page, NULL, 0);
        return 1;
    }

    for (int i = 0; i < n_sites; i++) {
        if (pipefd[i][0] >= 0) {
            int hdr[2] = { page, 0 };
            if (read_all_fd(pipefd[i][0], hdr, sizeof(hdr)) == 0) {
                batches[i].last_page = hdr[0];
                int cnt = hdr[1];
                if (cnt < 0) cnt = 0;
                if (cnt > MAX_ALL_PER_SITE) cnt = MAX_ALL_PER_SITE;
                if (cnt > 0 && read_all_fd(pipefd[i][0], batches[i].items, (size_t)cnt * sizeof(WallpaperItem)) == 0) {
                    batches[i].count = cnt;
                }
            }
            close(pipefd[i][0]);
        }
        if (pids[i] > 0) {
            waitpid(pids[i], NULL, 0);
        }
    }

    WallpaperItem merged[MAX_WALLPAPERS];
    int total_count = 0;
    int any_more = 0;
    const int target_per_page = 84;

    for (int i = 0; i < n_sites; i++) {
        if (batches[i].last_page > page) {
            any_more = 1;
            break;
        }
    }

    for (int r = 0; r < MAX_ALL_PER_SITE && total_count < target_per_page; r++) {
        for (int i = 0; i < n_sites && total_count < target_per_page; i++) {
            if (r < batches[i].count) {
                merged[total_count++] = batches[i].items[r];
            }
        }
    }

    free(batches);
    int last_page = (total_count > 0 && any_more) ? (page + 1) : page;
    emit_wallpapers_json(page, last_page, merged, total_count);
    return 0;
}

// Roteia busca local (saved) ou para o provedor online selecionado
static int do_search(const char *site, const char *query, const char *category, const char *topic,
                     const char *sort, const char *top_range, const char *atleast, const char *ratios,
                     const char *license_type, const char *mkt, int page) {
    (void)license_type;
    ensure_directories();

    if (category && strcmp(category, "saved") == 0) {
        return list_saved(query);
    }

    g_api_cache_path[0] = '\0';
    int is_random = (sort && strcmp(sort, "random") == 0);
    if (!is_random) {
        char cache_dir[PATH_MAX] = {0};
        snprintf(cache_dir, sizeof(cache_dir), "%s/api-cache", get_temp_wall_dir());
        mkdir(cache_dir, 0700);

        char key_buf[1024] = {0};
        snprintf(key_buf, sizeof(key_buf), "%.24s|%.24s|%.32s|%.24s|%.12s|%.24s|%.24s|%.24s|%.12s|%d|%.255s",
                 site ? site : "", category ? category : "", topic ? topic : "", sort ? sort : "",
                 top_range ? top_range : "", atleast ? atleast : "", ratios ? ratios : "",
                 license_type ? license_type : "", mkt ? mkt : "", page, query ? query : "");
        uint64_t h = fnv1a_64(key_buf);
        snprintf(g_api_cache_path, sizeof(g_api_cache_path), "%s/%016llx.json",
                 cache_dir, (unsigned long long)h);

        struct stat st;
        if (stat(g_api_cache_path, &st) == 0 && st.st_size > 16 && (time(NULL) - st.st_mtime) < 180) {
            FILE *cf = fopen(g_api_cache_path, "r");
            if (cf) {
                char buf[8192];
                size_t nr = 0;
                while ((nr = fread(buf, 1, sizeof(buf), cf)) > 0) {
                    fwrite(buf, 1, nr, stdout);
                }
                fclose(cf);
                return 0;
            }
        }
    }

    if (site && strcmp(site, "all") == 0) {
        return search_all_sites(query, topic, sort, atleast, page);
    }
    if (site && strcmp(site, "konachan") == 0) {
        return search_moebooru("konachan", query, category, sort, atleast, page);
    }
    if (site && strcmp(site, "yandere") == 0) {
        return search_moebooru("yandere", query, category, sort, atleast, page);
    }
    if (site && strcmp(site, "safebooru") == 0) {
        return search_safebooru(query, category, sort, atleast, page);
    }
    if (site && strcmp(site, "wikimedia") == 0) {
        return search_wikimedia(query, category, atleast, page);
    }
    if (site && strcmp(site, "bing") == 0) {
        return search_bing(query, category, mkt, atleast, page);
    }
    if (site && strcmp(site, "picsum") == 0) {
        return search_picsum(query, topic, atleast, page);
    }
    return search_wallhaven(query, category, topic, sort, top_range, atleast, ratios, page);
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
        const char *site = "wallhaven";
        const char *query = "";
        const char *category = "all";
        const char *topic = "";
        const char *sort = "date_added";
        const char *top_range = "1M";
        const char *atleast = "";
        const char *ratios = "";
        const char *license_type = "";
        const char *mkt = "en-US";
        int page = 1;

        for (int i = 2; i < argc; i++) {
            if (strcmp(argv[i], "--site") == 0 && i + 1 < argc) {
                site = argv[++i];
            } else if (strcmp(argv[i], "--query") == 0 && i + 1 < argc) {
                query = argv[++i];
            } else if (strcmp(argv[i], "--category") == 0 && i + 1 < argc) {
                category = argv[++i];
            } else if (strcmp(argv[i], "--topic") == 0 && i + 1 < argc) {
                topic = argv[++i];
            } else if (strcmp(argv[i], "--sort") == 0 && i + 1 < argc) {
                sort = argv[++i];
            } else if (strcmp(argv[i], "--top-range") == 0 && i + 1 < argc) {
                top_range = argv[++i];
            } else if (strcmp(argv[i], "--atleast") == 0 && i + 1 < argc) {
                atleast = argv[++i];
            } else if (strcmp(argv[i], "--ratios") == 0 && i + 1 < argc) {
                ratios = argv[++i];
            } else if (strcmp(argv[i], "--license") == 0 && i + 1 < argc) {
                license_type = argv[++i];
            } else if (strcmp(argv[i], "--mkt") == 0 && i + 1 < argc) {
                mkt = argv[++i];
            } else if (strcmp(argv[i], "--autoria") == 0 && i + 1 < argc) {
                ++i;
            } else if (strcmp(argv[i], "--page") == 0 && i + 1 < argc) {
                page = atoi(argv[++i]);
                if (page < 1) page = 1;
            }
        }
        return do_search(site, query, category, topic, sort, top_range, atleast, ratios, license_type, mkt, page);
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
