#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <dirent.h>
#include <pwd.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <ctype.h>
#include <sys/wait.h>
#include "qs-paths.h"

#define SYS_THEMES_DIR "/usr/share/sddm/themes"
#define THEME_NAME "quickshell-dynamic"
#define TARGET_THEME_DIR SYS_THEMES_DIR "/" THEME_NAME
#define SYS_ICONS_DIR "/usr/share/icons"
#define SYS_FONTS_DIR "/usr/share/fonts/truetype/nerd-fonts"
#define CONF_DIR "/etc/sddm.conf.d"
#define CONF_FILE CONF_DIR "/10-theme.conf"

// Garante criação de diretório com permissões específicas
static int ensure_dir(const char *path, mode_t mode) {
    char tmp[PATH_MAX];
    snprintf(tmp, sizeof(tmp), "%s", path);
    size_t len = strlen(tmp);
    if (len == 0) return -1;
    if (tmp[len - 1] == '/') tmp[len - 1] = '\0';

    for (char *p = tmp + 1; *p; p++) {
        if (*p == '/') {
            *p = '\0';
            if (mkdir(tmp, mode) != 0 && errno != EEXIST) {
                return -1;
            }
            *p = '/';
        }
    }
    if (mkdir(tmp, mode) != 0 && errno != EEXIST) {
        return -1;
    }
    return 0;
}

// Cópia atômica de arquivo regular com preservação de permissões
static int copy_file(const char *src, const char *dst, mode_t mode) {
    int sfd = open(src, O_RDONLY);
    if (sfd < 0) return -1;

    char tmp_dst[PATH_MAX];
    snprintf(tmp_dst, sizeof(tmp_dst), "%s.tmp.%d", dst, getpid());

    int dfd = open(tmp_dst, O_WRONLY | O_CREAT | O_TRUNC, mode);
    if (dfd < 0) {
        close(sfd);
        return -1;
    }

    char buf[65536];
    ssize_t bytes;
    int success = 1;

    while ((bytes = read(sfd, buf, sizeof(buf))) > 0) {
        ssize_t written = 0;
        while (written < bytes) {
            ssize_t w = write(dfd, buf + written, bytes - written);
            if (w <= 0) {
                success = 0;
                break;
            }
            written += w;
        }
        if (!success) break;
    }

    if (bytes < 0) success = 0;

    close(sfd);
    close(dfd);

    if (success) {
        chmod(tmp_dst, mode);
        if (rename(tmp_dst, dst) != 0) {
            unlink(tmp_dst);
            return -1;
        }
        return 0;
    } else {
        unlink(tmp_dst);
        return -1;
    }
}

// Cópia recursiva de diretórios ignorando links circulares
static int copy_dir_recursive(const char *src, const char *dst, mode_t dir_mode, mode_t file_mode) {
    if (ensure_dir(dst, dir_mode) != 0) return -1;

    DIR *d = opendir(src);
    if (!d) return -1;

    struct dirent *entry;
    while ((entry = readdir(d)) != NULL) {
        if (strcmp(entry->d_name, ".") == 0 || strcmp(entry->d_name, "..") == 0) continue;

        char s_path[PATH_MAX];
        char d_path[PATH_MAX];
        snprintf(s_path, sizeof(s_path), "%s/%s", src, entry->d_name);
        snprintf(d_path, sizeof(d_path), "%s/%s", dst, entry->d_name);

        struct stat st;
        if (lstat(s_path, &st) != 0) continue;

        if (S_ISDIR(st.st_mode)) {
            copy_dir_recursive(s_path, d_path, dir_mode, file_mode);
        } else if (S_ISREG(st.st_mode)) {
            copy_file(s_path, d_path, file_mode);
        }
    }

    closedir(d);
    return 0;
}

// Alteração recursiva de proprietário (UID/GID)
static void chown_recursive(const char *path, uid_t uid, gid_t gid) {
    struct stat st;
    if (lstat(path, &st) != 0) return;

    chown(path, uid, gid);

    if (S_ISDIR(st.st_mode)) {
        chmod(path, 0775);
        DIR *d = opendir(path);
        if (!d) return;

        struct dirent *entry;
        while ((entry = readdir(d)) != NULL) {
            if (strcmp(entry->d_name, ".") == 0 || strcmp(entry->d_name, "..") == 0) continue;

            char sub[PATH_MAX];
            snprintf(sub, sizeof(sub), "%s/%s", path, entry->d_name);
            chown_recursive(sub, uid, gid);
        }
        closedir(d);
    } else {
        chmod(path, 0664);
    }
}

// Leitura de arquivo de texto simples para buffer
static int read_file_line(const char *path, char *out, size_t max_len) {
    FILE *f = fopen(path, "r");
    if (!f) return 0;
    if (fgets(out, max_len, f)) {
        size_t l = strlen(out);
        while (l > 0 && (out[l - 1] == '\n' || out[l - 1] == '\r')) {
            out[--l] = '\0';
        }
        fclose(f);
        return 1;
    }
    fclose(f);
    return 0;
}

// Extração segura de string JSON dentro de um limite [json, limit)
static int json_get_string_bounded(const char *json, const char *limit, const char *key, char *out, size_t max_len) {
    if (!json || !key || !out || max_len == 0) return 0;
    char pattern[128] = {0};
    int n = snprintf(pattern, sizeof(pattern), "\"%.120s\"", key);
    if (n < 0 || (size_t)n >= sizeof(pattern)) return 0;

    const char *pos = strstr(json, pattern);
    if (!pos || (limit && pos >= limit)) return 0;

    pos += strlen(pattern);
    while (*pos && (!limit || pos < limit) && (*pos == ' ' || *pos == ':' || *pos == '\t' || *pos == '\n' || *pos == '\r')) pos++;
    if ((limit && pos >= limit) || *pos != '"') return 0;
    pos++;

    size_t i = 0;
    while (*pos && (!limit || pos < limit) && *pos != '"' && i < max_len - 1) {
        if (*pos == '\\' && *(pos + 1) && (!limit || (pos + 1) < limit)) pos++;
        out[i++] = *pos++;
    }
    out[i] = '\0';
    return i > 0;
}

static int json_get_string(const char *json, const char *key, char *out, size_t max_len) {
    return json_get_string_bounded(json, NULL, key, out, max_len);
}

static int json_get_bool_bounded(const char *json, const char *limit, const char *key, int *out_val) {
    if (!json || !key || !out_val) return 0;
    char pattern[128] = {0};
    int n = snprintf(pattern, sizeof(pattern), "\"%.120s\"", key);
    if (n < 0 || (size_t)n >= sizeof(pattern)) return 0;

    const char *pos = strstr(json, pattern);
    if (!pos || (limit && pos >= limit)) return 0;

    pos += strlen(pattern);
    while (*pos && (!limit || pos < limit) && (*pos == ' ' || *pos == ':' || *pos == '\t' || *pos == '\n' || *pos == '\r')) pos++;
    if (limit && pos >= limit) return 0;

    if (strncmp(pos, "true", 4) == 0) {
        *out_val = 1;
        return 1;
    }
    if (strncmp(pos, "false", 5) == 0) {
        *out_val = 0;
        return 1;
    }
    return 0;
}

static int json_get_double_bounded(const char *json, const char *limit, const char *key, double *out_val) {
    if (!json || !key || !out_val) return 0;
    char pattern[128] = {0};
    int n = snprintf(pattern, sizeof(pattern), "\"%.120s\"", key);
    if (n < 0 || (size_t)n >= sizeof(pattern)) return 0;

    const char *pos = strstr(json, pattern);
    if (!pos || (limit && pos >= limit)) return 0;

    pos += strlen(pattern);
    while (*pos && (!limit || pos < limit) && (*pos == ' ' || *pos == ':' || *pos == '\t' || *pos == '\n' || *pos == '\r')) pos++;
    if (limit && pos >= limit) return 0;

    errno = 0;
    char *end = NULL;
    double v = strtod(pos, &end);
    if (end == pos || errno == ERANGE) return 0;
    *out_val = v;
    return 1;
}

static void resolve_active_wallpaper_path(const char *home_dir, const char *custom_path, char *out, size_t out_sz) {
    if (!out || out_sz == 0) return;
    out[0] = '\0';
    if (custom_path && custom_path[0] != '\0') {
        const char *p = custom_path;
        if (strncmp(p, "file://", 7) == 0) p += 7;
        snprintf(out, out_sz, "%s", p);
        return;
    }
    char cache_file[PATH_MAX];
    snprintf(cache_file, sizeof(cache_file), "%s/.cache/quickshell/current_wallpaper", home_dir);
    if (!read_file_line(cache_file, out, out_sz)) {
        snprintf(cache_file, sizeof(cache_file), "%s/.cache/wal/wal", home_dir);
        read_file_line(cache_file, out, out_sz);
    }
}

static void sync_depth_mask(const char *home_dir, int depth_enabled, int depth_level, int *has_mask_out) {
    if (has_mask_out) *has_mask_out = 0;

    char user_mask[PATH_MAX + 128];
    char sys_mask[PATH_MAX + 128];
    snprintf(user_mask, sizeof(user_mask), "%s/.config/quickshell/sddm/depth_mask.png", home_dir);
    snprintf(sys_mask, sizeof(sys_mask), "%s/depth_mask.png", TARGET_THEME_DIR);

    if (!depth_enabled) {
        unlink(user_mask);
        if (access(TARGET_THEME_DIR, W_OK) == 0) unlink(sys_mask);
        return;
    }

    char wall_path[PATH_MAX] = {0};
    resolve_active_wallpaper_path(home_dir, NULL, wall_path, sizeof(wall_path));
    if (wall_path[0] == '\0' || access(wall_path, R_OK) != 0) return;

    char depth_bin[PATH_MAX];
    snprintf(depth_bin, sizeof(depth_bin), "%s/.local/bin/qs-depth", home_dir);
    if (access(depth_bin, X_OK) != 0) return;

    char lvl_arg[16];
    if (depth_level < 0) snprintf(lvl_arg, sizeof(lvl_arg), "auto");
    else snprintf(lvl_arg, sizeof(lvl_arg), "%d", depth_level);

    int pipefd[2] = {-1, -1};
    if (pipe(pipefd) != 0) return;

    pid_t pid = fork();
    if (pid == 0) {
        close(pipefd[0]);
        dup2(pipefd[1], STDOUT_FILENO);
        int devnull = open("/dev/null", O_WRONLY);
        if (devnull >= 0) {
            dup2(devnull, STDERR_FILENO);
            close(devnull);
        }
        close(pipefd[1]);
        execl(depth_bin, "qs-depth", "ensure", wall_path, lvl_arg, (char *)NULL);
        _exit(127);
    }
    if (pid < 0) {
        close(pipefd[0]);
        close(pipefd[1]);
        return;
    }

    close(pipefd[1]);
    char json_out[4096] = {0};
    size_t total = 0;
    while (total < sizeof(json_out) - 1) {
        ssize_t r = read(pipefd[0], json_out + total, sizeof(json_out) - 1 - total);
        if (r <= 0) break;
        total += (size_t)r;
    }
    json_out[total] = '\0';
    close(pipefd[0]);

    int status = 0;
    (void)waitpid(pid, &status, 0);

    int has_subj = 0;
    char mask_path[PATH_MAX] = {0};
    if (json_get_bool_bounded(json_out, NULL, "has_subject", &has_subj)
        && has_subj
        && json_get_string_bounded(json_out, NULL, "mask", mask_path, sizeof(mask_path))
        && access(mask_path, R_OK) == 0) {
        if (copy_file(mask_path, user_mask, 0644) == 0) {
            if (access(TARGET_THEME_DIR, W_OK) == 0) {
                copy_file(mask_path, sys_mask, 0664);
            }
            if (has_mask_out) *has_mask_out = 1;
        }
    } else {
        unlink(user_mask);
        if (access(TARGET_THEME_DIR, W_OK) == 0) unlink(sys_mask);
    }
}

// Obtém o usuário real e sua home mesmo quando executado via sudo
static void get_target_user(char *user_out, size_t user_sz, char *home_out, size_t home_sz, uid_t *uid_out, gid_t *gid_out) {
    const char *u = getenv("SUDO_USER");
    if (!u || u[0] == '\0' || strcmp(u, "root") == 0) {
        u = getlogin();
    }
    struct passwd *pw = (u && u[0] != '\0' && strcmp(u, "root") != 0) ? getpwnam(u) : NULL;
    if (!pw && getuid() != 0) {
        pw = getpwuid(getuid());
    }
    if (!pw) {
        pw = getpwuid(1000);
    }
    if (pw) {
        snprintf(user_out, user_sz, "%s", pw->pw_name);
        snprintf(home_out, home_sz, "%s", pw->pw_dir);
        if (uid_out) *uid_out = pw->pw_uid;
        if (gid_out) *gid_out = pw->pw_gid;
    } else {
        snprintf(user_out, user_sz, "root");
        snprintf(home_out, home_sz, "%s", qs_get_home());
        if (uid_out) *uid_out = getuid();
        if (gid_out) *gid_out = getgid();
    }
}

static void str_tolower_buf(char *s) {
    if (!s) return;
    for (size_t i = 0; s[i] != '\0'; i++) {
        s[i] = (char)tolower((unsigned char)s[i]);
    }
}

static int detect_fingerprint_hardware(void) {
    DIR *d = opendir("/sys/bus/usb/devices");
    if (d) {
        struct dirent *ent;
        while ((ent = readdir(d)) != NULL) {
            if (ent->d_name[0] == '.') continue;
            char vp[PATH_MAX], pp[PATH_MAX];
            char vid[16] = {0}, pid[16] = {0};
            if (snprintf(vp, sizeof(vp), "/sys/bus/usb/devices/%.120s/idVendor", ent->d_name) >= (int)sizeof(vp)) continue;
            if (snprintf(pp, sizeof(pp), "/sys/bus/usb/devices/%.120s/idProduct", ent->d_name) >= (int)sizeof(pp)) continue;
            if (!read_file_line(vp, vid, sizeof(vid)) || !read_file_line(pp, pid, sizeof(pid))) continue;
            str_tolower_buf(vid);
            str_tolower_buf(pid);
            if (strcmp(vid, "1d6b") == 0) continue;

            if ((strcmp(vid, "06cb") == 0 && (strncmp(pid, "009", 3) == 0 || strncmp(pid, "00b", 3) == 0 ||
                                              strncmp(pid, "00d", 3) == 0 || strncmp(pid, "00f", 3) == 0)) ||
                strcmp(vid, "138a") == 0 ||
                (strcmp(vid, "27c6") == 0 && (pid[0] == '5' || pid[0] == '6')) ||
                strcmp(vid, "10a5") == 0 || strcmp(vid, "08ff") == 0 || strcmp(vid, "147e") == 0 ||
                (strcmp(vid, "04f3") == 0 && strncmp(pid, "0c", 2) == 0) ||
                (strcmp(vid, "0bda") == 0 && strncmp(pid, "58", 2) == 0) ||
                strcmp(vid, "2808") == 0 ||
                (strcmp(vid, "0483") == 0 && (strcmp(pid, "2015") == 0 || strcmp(pid, "2016") == 0)) ||
                strcmp(vid, "1c7a") == 0 || strcmp(vid, "1162") == 0) {
                closedir(d);
                return 1;
            }
        }
        closedir(d);
    }

    DIR *ad = opendir("/sys/bus/acpi/devices");
    if (ad) {
        struct dirent *ent;
        while ((ent = readdir(ad)) != NULL) {
            if (ent->d_name[0] == '.') continue;
            char mp[PATH_MAX];
            char mod[128] = {0};
            if (snprintf(mp, sizeof(mp), "/sys/bus/acpi/devices/%.120s/modalias", ent->d_name) >= (int)sizeof(mp)) continue;
            if (read_file_line(mp, mod, sizeof(mod))) {
                if (strstr(mod, "ELAN7001") != NULL || strstr(mod, "ELAN70A1") != NULL) {
                    closedir(ad);
                    return 1;
                }
            }
        }
        closedir(ad);
    }
    return 0;
}

static int has_sddm_pam_fingerprint(void) {
    FILE *f = fopen("/etc/pam.d/sddm", "r");
    if (!f) return 0;

    int found = 0;
    char line[512];
    while (fgets(line, sizeof(line), f)) {
        const char *p = line;
        while (*p == ' ' || *p == '\t') p++;
        if (*p == '#' || *p == '\0' || *p == '\n') continue;
        if (strstr(p, "pam_qs_fprint.so") != NULL) {
            if (access("/usr/lib/x86_64-linux-gnu/security/pam_qs_fprint.so", R_OK) == 0 ||
                access("/usr/lib64/security/pam_qs_fprint.so", R_OK) == 0 ||
                access("/usr/lib/security/pam_qs_fprint.so", R_OK) == 0) {
                found = 1;
                break;
            }
        }
        if (strstr(p, "pam_fprintd.so") != NULL) {
            if (access("/usr/lib/x86_64-linux-gnu/security/pam_fprintd.so", R_OK) == 0 ||
                access("/usr/lib64/security/pam_fprintd.so", R_OK) == 0 ||
                access("/usr/lib/security/pam_fprintd.so", R_OK) == 0) {
                found = 1;
                break;
            }
        }
    }
    fclose(f);
    return found;
}

// Sincronização do tema (Theme.qml, theme.conf, cursor e modo)
static int sync_theme(const char *home_dir, const char *forced_mode) {
    char mode[32] = "dark";
    if (forced_mode && (strcmp(forced_mode, "light") == 0 || strcmp(forced_mode, "dark") == 0)) {
        snprintf(mode, sizeof(mode), "%s", forced_mode);
    } else {
        char mode_path[PATH_MAX];
        snprintf(mode_path, sizeof(mode_path), "%s/.cache/wal/current_mode", home_dir);
        if (!read_file_line(mode_path, mode, sizeof(mode))) {
            snprintf(mode, sizeof(mode), "dark");
        }
    }

    int is_light = (strcmp(mode, "light") == 0);
    char cursor_family[64] = "bibata-modern";
    char cfam_path[PATH_MAX];
    snprintf(cfam_path, sizeof(cfam_path), "%s/.cache/quickshell/cursor_family", home_dir);
    read_file_line(cfam_path, cursor_family, sizeof(cursor_family));

    const char *cursor_theme;
    if (strcmp(cursor_family, "macos") == 0) {
        cursor_theme = is_light ? "macOS" : "macOS-White";
    } else if (strcmp(cursor_family, "bibata-original") == 0) {
        cursor_theme = is_light ? "Bibata-Original-Classic" : "Bibata-Original-Ice";
    } else {
        cursor_theme = is_light ? "Bibata-Modern-Classic" : "Bibata-Modern-Ice";
    }

    // Cores padrão seguras + Pywal color1..color7 e accent_key selecionado
    char bg[32] = "#1e1e2e";
    char fg[32] = "#cdd6f4";
    char c1[32] = "#f38ba8";
    char c2[32] = "#a6e3a1";
    char c3[32] = "#f9e2af";
    char c4[32] = "#89b4fa";
    char c5[32] = "#f5c2e7";
    char c6[32] = "#94e2d5";
    char c7[32] = "#bac2de";
    char accent[32] = "#89b4fa";
    char power_off[32] = "#f38ba8";
    char reboot[32] = "#a6e3a1";
    char suspend[32] = "#89b4fa";
    char lock_clr[32] = "#f9e2af";

    if (is_light) {
        snprintf(bg, sizeof(bg), "#eff1f5");
        snprintf(fg, sizeof(fg), "#4c4f69");
        snprintf(c1, sizeof(c1), "#d20f39");
        snprintf(c2, sizeof(c2), "#40a02b");
        snprintf(c3, sizeof(c3), "#df8e1d");
        snprintf(c4, sizeof(c4), "#1e66f5");
        snprintf(c5, sizeof(c5), "#ea76cb");
        snprintf(c6, sizeof(c6), "#179299");
        snprintf(c7, sizeof(c7), "#5c5f77");
        snprintf(accent, sizeof(accent), "#1e66f5");
        snprintf(power_off, sizeof(power_off), "#d20f39");
        snprintf(reboot, sizeof(reboot), "#40a02b");
        snprintf(suspend, sizeof(suspend), "#1e66f5");
        snprintf(lock_clr, sizeof(lock_clr), "#df8e1d");
    }

    char accent_key[32] = "color4";
    char accent_path[PATH_MAX];
    snprintf(accent_path, sizeof(accent_path), "%s/.cache/quickshell/accent", home_dir);
    read_file_line(accent_path, accent_key, sizeof(accent_key));
    if (accent_key[0] == '\0') snprintf(accent_key, sizeof(accent_key), "color4");

    char locale_str[32] = "en-US";
    char locale_path[PATH_MAX];
    snprintf(locale_path, sizeof(locale_path), "%s/.cache/quickshell/locale", home_dir);
    if (read_file_line(locale_path, locale_str, sizeof(locale_str))) {
        if (strcmp(locale_str, "pt-BR") != 0) snprintf(locale_str, sizeof(locale_str), "en-US");
    }

    // Tenta carregar as cores do Pywal (~/.cache/wal/colors.json)
    char colors_path[PATH_MAX];
    snprintf(colors_path, sizeof(colors_path), "%s/.cache/wal/colors.json", home_dir);
    FILE *cf = fopen(colors_path, "r");
    if (cf) {
        fseek(cf, 0, SEEK_END);
        long sz = ftell(cf);
        fseek(cf, 0, SEEK_SET);
        if (sz > 0 && sz < 262144) {
            char *json_buf = malloc((size_t)sz + 1);
            if (json_buf) {
                size_t read_bytes = fread(json_buf, 1, (size_t)sz, cf);
                json_buf[read_bytes] = '\0';

                char val[32];
                if (json_get_string(json_buf, "background", val, sizeof(val))) snprintf(bg, sizeof(bg), "%s", val);
                if (json_get_string(json_buf, "foreground", val, sizeof(val))) snprintf(fg, sizeof(fg), "%s", val);
                if (json_get_string(json_buf, "color1", val, sizeof(val))) snprintf(c1, sizeof(c1), "%s", val);
                if (json_get_string(json_buf, "color2", val, sizeof(val))) snprintf(c2, sizeof(c2), "%s", val);
                if (json_get_string(json_buf, "color3", val, sizeof(val))) snprintf(c3, sizeof(c3), "%s", val);
                if (json_get_string(json_buf, "color4", val, sizeof(val))) snprintf(c4, sizeof(c4), "%s", val);
                if (json_get_string(json_buf, "color5", val, sizeof(val))) snprintf(c5, sizeof(c5), "%s", val);
                if (json_get_string(json_buf, "color6", val, sizeof(val))) snprintf(c6, sizeof(c6), "%s", val);
                if (json_get_string(json_buf, "color7", val, sizeof(val))) snprintf(c7, sizeof(c7), "%s", val);

                if (json_get_string(json_buf, accent_key, val, sizeof(val))) {
                    snprintf(accent, sizeof(accent), "%s", val);
                } else {
                    snprintf(accent, sizeof(accent), "%s", c4);
                }

                free(json_buf);
            }
        }
        fclose(cf);
    }

    // Lê configurações do Relógio de Profundidade (~/.cache/quickshell/depth_clock.json)
    int lock_clock_enabled = 1;
    int depth_effect_enabled = 1;
    char clock_model[32] = "ios";
    char clock_font[64] = "Quicksand";
    double clock_scale = 1.0;
    char clock_color_key[32] = "glass";
    char date_color_key[32] = "same";
    int clock_translucent = 1;
    double clock_glass_opacity = 0.36;
    double clock_solid_opacity = 0.65;
    char date_position[32] = "above";
    char date_format[32] = "full";
    double clock_x_ratio = 0.50;
    double clock_y_ratio = 0.20;
    int depth_level = -1;

    char dc_path[PATH_MAX];
    snprintf(dc_path, sizeof(dc_path), "%s/.cache/quickshell/depth_clock.json", home_dir);
    FILE *dcf = fopen(dc_path, "r");
    if (dcf) {
        fseek(dcf, 0, SEEK_END);
        long sz = ftell(dcf);
        fseek(dcf, 0, SEEK_SET);
        if (sz > 0 && sz < 524288) {
            char *dc_buf = malloc((size_t)sz + 1);
            if (dc_buf) {
                size_t rb = fread(dc_buf, 1, (size_t)sz, dcf);
                dc_buf[rb] = '\0';
                const char *profiles_pos = strstr(dc_buf, "\"profiles\"");
                const char *limit = profiles_pos ? profiles_pos : (dc_buf + rb);

                json_get_bool_bounded(dc_buf, limit, "lockEnabled", &lock_clock_enabled);
                json_get_bool_bounded(dc_buf, limit, "depthEffectEnabled", &depth_effect_enabled);
                json_get_string_bounded(dc_buf, limit, "clockModel", clock_model, sizeof(clock_model));
                json_get_string_bounded(dc_buf, limit, "clockFont", clock_font, sizeof(clock_font));
                json_get_double_bounded(dc_buf, limit, "clockScale", &clock_scale);
                json_get_string_bounded(dc_buf, limit, "clockColorKey", clock_color_key, sizeof(clock_color_key));
                json_get_string_bounded(dc_buf, limit, "dateColorKey", date_color_key, sizeof(date_color_key));
                json_get_bool_bounded(dc_buf, limit, "clockTranslucent", &clock_translucent);
                json_get_double_bounded(dc_buf, limit, "clockGlassOpacity", &clock_glass_opacity);
                json_get_double_bounded(dc_buf, limit, "clockSolidOpacity", &clock_solid_opacity);
                json_get_string_bounded(dc_buf, limit, "datePosition", date_position, sizeof(date_position));
                json_get_string_bounded(dc_buf, limit, "dateFormat", date_format, sizeof(date_format));
                json_get_double_bounded(dc_buf, limit, "clockXRatio", &clock_x_ratio);
                json_get_double_bounded(dc_buf, limit, "clockYRatio", &clock_y_ratio);
                double dl = -1.0;
                if (json_get_double_bounded(dc_buf, limit, "depthLevel", &dl)) {
                    depth_level = (int)dl;
                }
                free(dc_buf);
            }
        }
        fclose(dcf);
    }

    if (clock_scale < 0.45) clock_scale = 0.45;
    if (clock_scale > 2.20) clock_scale = 2.20;
    if (clock_glass_opacity < 0.05) clock_glass_opacity = 0.05;
    if (clock_glass_opacity > 0.90) clock_glass_opacity = 0.90;
    if (clock_solid_opacity < 0.15) clock_solid_opacity = 0.15;
    if (clock_solid_opacity > 1.00) clock_solid_opacity = 1.00;
    if (clock_x_ratio < 0.08) clock_x_ratio = 0.08;
    if (clock_x_ratio > 0.92) clock_x_ratio = 0.92;
    if (clock_y_ratio < 0.06) clock_y_ratio = 0.06;
    if (clock_y_ratio > 0.85) clock_y_ratio = 0.85;

    int has_depth_mask = 0;
    sync_depth_mask(home_dir, lock_clock_enabled && depth_effect_enabled, depth_level, &has_depth_mask);

    int has_fingerprint = (detect_fingerprint_hardware() && has_sddm_pam_fingerprint()) ? 1 : 0;

    // Lê estado de transparência e economia de energia (~/.cache/quickshell/bar_translucent + power_profile)
    int is_bar_translucent = 1;
    char trans_buf[16] = {0};
    char trans_path[PATH_MAX];
    snprintf(trans_path, sizeof(trans_path), "%s/.cache/quickshell/bar_translucent", home_dir);
    if (read_file_line(trans_path, trans_buf, sizeof(trans_buf)) && trans_buf[0] == '0') {
        is_bar_translucent = 0;
    }
    char pwr_buf[16] = {0};
    char pwr_path[PATH_MAX];
    snprintf(pwr_path, sizeof(pwr_path), "%s/.cache/quickshell/power_profile", home_dir);
    if (read_file_line(pwr_path, pwr_buf, sizeof(pwr_buf)) && pwr_buf[0] == '0') {
        is_bar_translucent = 0;
    }

    // Conteúdo gerado para Theme.qml (paridade óptica 1:1 com Theme.qml + DepthClockService do Quickshell)
    char theme_qml[12288];
    snprintf(theme_qml, sizeof(theme_qml),
        "pragma Singleton\n"
        "import QtQuick\n"
        "\n"
        "QtObject {\n"
        "    id: root\n"
        "\n"
        "    readonly property string mode: \"%s\"\n"
        "    readonly property string locale: \"%s\"\n"
        "    readonly property string cursorTheme: \"%s\"\n"
        "    readonly property bool isBarTranslucent: %s\n"
        "\n"
        "    readonly property color bg: \"%s\"\n"
        "    readonly property color rawFg: \"%s\"\n"
        "    readonly property bool isDark: (bg.r * 0.299 + bg.g * 0.587 + bg.b * 0.114) < 0.5\n"
        "    readonly property color fg: isBarTranslucent\n"
        "        ? (isDark ? mixOpaque(rawFg, Qt.rgba(1.0, 1.0, 1.0, 1.0), 0.80) : mixOpaque(rawFg, Qt.rgba(0.043, 0.043, 0.063, 1.0), 0.65))\n"
        "        : rawFg\n"
        "    readonly property color accent: \"%s\"\n"
        "\n"
        "    readonly property color color1: \"%s\"\n"
        "    readonly property color color2: \"%s\"\n"
        "    readonly property color color3: \"%s\"\n"
        "    readonly property color color4: \"%s\"\n"
        "    readonly property color color5: \"%s\"\n"
        "    readonly property color color6: \"%s\"\n"
        "    readonly property color color7: \"%s\"\n"
        "\n"
        "    readonly property color barGlassBg: Qt.rgba(bg.r, bg.g, bg.b, isDark ? 0.34 : 0.26)\n"
        "    readonly property color barGlassFrost: isDark ? Qt.rgba(fg.r, fg.g, fg.b, 0.035) : Qt.rgba(1.0, 1.0, 1.0, 0.10)\n"
        "    readonly property color barGlassRim: isDark ? Qt.rgba(fg.r, fg.g, fg.b, 0.18) : Qt.rgba(1.0, 1.0, 1.0, 0.52)\n"
        "    readonly property color barGlassSheenLine: isDark ? Qt.rgba(fg.r, fg.g, fg.b, 0.14) : Qt.rgba(1.0, 1.0, 1.0, 0.56)\n"
        "    readonly property color barGlassSpecularBottom: isDark ? Qt.rgba(accent.r, accent.g, accent.b, 0.05) : Qt.rgba(1.0, 1.0, 1.0, 0.12)\n"
        "    readonly property real barGlassRimWidth: 1\n"
        "\n"
        "    readonly property color surface: isBarTranslucent ? barGlassBg : bg\n"
        "    readonly property color surfaceBorder: Qt.rgba(fg.r, fg.g, fg.b, 0.14)\n"
        "    readonly property color surfaceHover: Qt.rgba(fg.r, fg.g, fg.b, 0.08)\n"
        "    readonly property color muted: isBarTranslucent\n"
        "        ? (isDark ? mixOpaque(fg, bg, 0.16) : mixOpaque(fg, bg, 0.30))\n"
        "        : mixOpaque(fg, bg, 0.42)\n"
        "    readonly property color powerOff: \"%s\"\n"
        "    readonly property color reboot: \"%s\"\n"
        "    readonly property color suspend: \"%s\"\n"
        "    readonly property color lock: \"%s\"\n"
        "    readonly property color dangerRed: \"#ff5f56\"\n"
        "    readonly property color dangerRedInk: \"#4d0000\"\n"
        "\n"
        "    readonly property bool lockClockEnabled: %s\n"
        "    readonly property bool depthEffectEnabled: %s\n"
        "    readonly property bool hasDepthMask: %s\n"
        "    readonly property bool hasFingerprint: %s\n"
        "    readonly property string clockModel: \"%s\"\n"
        "    readonly property string clockFont: \"%s\"\n"
        "    readonly property real clockScale: %.4f\n"
        "    readonly property string clockColorKey: \"%s\"\n"
        "    readonly property string dateColorKey: \"%s\"\n"
        "    readonly property bool clockTranslucent: %s\n"
        "    readonly property real clockGlassOpacity: %.2f\n"
        "    readonly property real clockSolidOpacity: %.2f\n"
        "    readonly property string datePosition: \"%s\"\n"
        "    readonly property string dateFormat: \"%s\"\n"
        "    readonly property real clockXRatio: %.4f\n"
        "    readonly property real clockYRatio: %.4f\n"
        "\n"
        "    function mixOpaque(c1, c2, ratio) {\n"
        "        let t = Math.max(0.0, Math.min(1.0, ratio));\n"
        "        return Qt.rgba(\n"
        "            c1.r + (c2.r - c1.r) * t,\n"
        "            c1.g + (c2.g - c1.g) * t,\n"
        "            c1.b + (c2.b - c1.b) * t,\n"
        "            1.0\n"
        "        );\n"
        "    }\n"
        "}\n",
        mode, locale_str, cursor_theme, is_bar_translucent ? "true" : "false",
        bg, fg, accent, c1, c2, c3, c4, c5, c6, c7,
        power_off, reboot, suspend, lock_clr,
        lock_clock_enabled ? "true" : "false",
        depth_effect_enabled ? "true" : "false",
        has_depth_mask ? "true" : "false",
        has_fingerprint ? "true" : "false",
        clock_model, clock_font, clock_scale, clock_color_key, date_color_key,
        clock_translucent ? "true" : "false", clock_glass_opacity, clock_solid_opacity,
        date_position, date_format, clock_x_ratio, clock_y_ratio);

    // Conteúdo gerado para theme.conf
    char theme_conf[1024];
    snprintf(theme_conf, sizeof(theme_conf),
        "[General]\n"
        "background=background.jpg\n"
        "type=image\n"
        "color=%s\n"
        "cursorTheme=%s\n"
        "cursorSize=24\n"
        "fontSize=10\n",
        bg, cursor_theme);

    // 1. Atualiza no diretório local do usuário (~/.config/quickshell/sddm/)
    char user_sddm[PATH_MAX + 128];
    snprintf(user_sddm, sizeof(user_sddm), "%s/.config/quickshell/sddm", home_dir);
    ensure_dir(user_sddm, 0755);

    char path[PATH_MAX + 256];
    snprintf(path, sizeof(path), "%s/Theme.qml", user_sddm);
    FILE *f = fopen(path, "w");
    if (f) { fputs(theme_qml, f); fclose(f); }

    snprintf(path, sizeof(path), "%s/theme.conf", user_sddm);
    f = fopen(path, "w");
    if (f) { fputs(theme_conf, f); fclose(f); }

    // 2. Atualiza no diretório do sistema (/usr/share/sddm/themes/quickshell-dynamic/) se existir e for gravável
    if (access(TARGET_THEME_DIR, W_OK) == 0) {
        snprintf(path, sizeof(path), "%s/Theme.qml", TARGET_THEME_DIR);
        f = fopen(path, "w");
        if (f) { fputs(theme_qml, f); fclose(f); chmod(path, 0664); }

        snprintf(path, sizeof(path), "%s/theme.conf", TARGET_THEME_DIR);
        f = fopen(path, "w");
        if (f) { fputs(theme_conf, f); fclose(f); chmod(path, 0664); }

        char src_main[PATH_MAX + 256];
        snprintf(src_main, sizeof(src_main), "%s/Main.qml", user_sddm);
        snprintf(path, sizeof(path), "%s/Main.qml", TARGET_THEME_DIR);
        if (access(src_main, R_OK) == 0) {
            copy_file(src_main, path, 0664);
        }
    }

    // 3. Atualiza /etc/sddm.conf.d/10-theme.conf se for gravável
    if (access(CONF_FILE, W_OK) == 0 || (geteuid() == 0 && access(CONF_DIR, W_OK) == 0)) {
        char sddm_conf[512];
        snprintf(sddm_conf, sizeof(sddm_conf),
            "[Theme]\n"
            "Current=%s\n"
            "CursorTheme=%s\n"
            "CursorSize=24\n"
            "\n"
            "[General]\n"
            "InputMethod=qtvirtualkeyboard\n",
            THEME_NAME, cursor_theme);

        f = fopen(CONF_FILE, "w");
        if (f) { fputs(sddm_conf, f); fclose(f); chmod(CONF_FILE, 0664); }
    }

    return 0;
}

// Sincronização do papel de parede ativo para o SDDM
static int sync_wallpaper(const char *home_dir, const char *custom_path) {
    char wall_path[PATH_MAX] = {0};

    if (custom_path && custom_path[0] != '\0') {
        const char *p = custom_path;
        if (strncmp(p, "file://", 7) == 0) p += 7;
        snprintf(wall_path, sizeof(wall_path), "%s", p);
    } else {
        char cache_file[PATH_MAX];
        snprintf(cache_file, sizeof(cache_file), "%s/.cache/quickshell/current_wallpaper", home_dir);
        if (!read_file_line(cache_file, wall_path, sizeof(wall_path))) {
            snprintf(cache_file, sizeof(cache_file), "%s/.cache/wal/wal", home_dir);
            read_file_line(cache_file, wall_path, sizeof(wall_path));
        }
    }

    if (wall_path[0] == '\0' || access(wall_path, R_OK) != 0) {
        return -1;
    }

    // 1. Copia para o tema local (~/.config/quickshell/sddm/background.jpg)
    char dst[PATH_MAX];
    snprintf(dst, sizeof(dst), "%s/.config/quickshell/sddm/background.jpg", home_dir);
    copy_file(wall_path, dst, 0644);

    // 2. Copia para o tema de sistema (/usr/share/sddm/themes/quickshell-dynamic/background.jpg) se for gravável
    if (access(TARGET_THEME_DIR, W_OK) == 0) {
        snprintf(dst, sizeof(dst), "%s/background.jpg", TARGET_THEME_DIR);
        copy_file(wall_path, dst, 0664);
    }

    // Garante que clock profile e depth_mask.png também acompanhem o novo papel de parede
    sync_theme(home_dir, NULL);

    return 0;
}

// Rotina completa de instalação e configuração do sistema (requer root / sudo)
static int do_install(void) {
    if (geteuid() != 0) {
        printf("⚠️  qs-sddm: Privilégios de superusuário (sudo) necessários para instalação do sistema.\n");
        printf("   Elevando processo via sudo...\n");

        char self_path[PATH_MAX];
        ssize_t len = readlink("/proc/self/exe", self_path, sizeof(self_path) - 1);
        if (len > 0) self_path[len] = '\0';
        else snprintf(self_path, sizeof(self_path), "%s", qs_bin_cpath("qs-sddm"));

        char *args[] = {"sudo", self_path, "install", NULL};
        execvp("sudo", args);
        perror("Falha ao invocar sudo");
        return 1;
    }

    char target_user[64];
    char target_home[PATH_MAX];
    uid_t user_uid = 1000;
    gid_t user_gid = 1000;
    get_target_user(target_user, sizeof(target_user), target_home, sizeof(target_home), &user_uid, &user_gid);

    printf("🌟 Instalando Tema SDDM Quickshell DynamicBar para o usuário '%s' (%s)...\n", target_user, target_home);

    // 1. Instalação dos cursores Bibata-Modern
    printf("🖱️  Instalando cursores Bibata-Modern em %s...\n", SYS_ICONS_DIR);
    ensure_dir(SYS_ICONS_DIR, 0755);

    const char *cursors[] = {"Bibata-Modern-Ice", "Bibata-Modern-Classic", NULL};
    for (int i = 0; cursors[i]; i++) {
        char src[PATH_MAX + 128];
        char dst[PATH_MAX + 128];
        snprintf(src, sizeof(src), "%s/.local/share/icons/%s", target_home, cursors[i]);
        snprintf(dst, sizeof(dst), "%s/%s", SYS_ICONS_DIR, cursors[i]);

        if (access(src, R_OK) == 0) {
            printf("   -> Copiando %s...\n", cursors[i]);
            copy_dir_recursive(src, dst, 0755, 0644);
            chmod(dst, 0755);
        } else if (access(dst, R_OK) == 0) {
            printf("   -> %s já presente no sistema.\n", cursors[i]);
        } else {
            printf("   ⚠️  Aviso: cursor %s não encontrado em %s\n", cursors[i], src);
        }
    }

    // 2. Instalação das fontes JetBrainsMono Nerd Font
    printf("🔤 Instalando fontes JetBrainsMono Nerd Font em %s...\n", SYS_FONTS_DIR);
    ensure_dir(SYS_FONTS_DIR, 0755);

    char fonts_src[PATH_MAX + 128];
    snprintf(fonts_src, sizeof(fonts_src), "%s/.config/quickshell/sddm/fonts", target_home);
    DIR *fd = opendir(fonts_src);
    if (fd) {
        struct dirent *fe;
        while ((fe = readdir(fd)) != NULL) {
            if (strstr(fe->d_name, ".ttf")) {
                char s[PATH_MAX * 2], d[PATH_MAX * 2];
                snprintf(s, sizeof(s), "%s/%s", fonts_src, fe->d_name);
                snprintf(d, sizeof(d), "%s/%s", SYS_FONTS_DIR, fe->d_name);
                copy_file(s, d, 0644);
            }
        }
        closedir(fd);
        printf("   -> Atualizando cache fontconfig (fc-cache)...\n");
        int r = system("fc-cache -f /usr/share/fonts/truetype/nerd-fonts >/dev/null 2>&1");
        (void)r;
    }

    // 3. Instalação dos arquivos do tema SDDM
    printf("🎨 Instalando arquivos do tema em %s...\n", TARGET_THEME_DIR);
    ensure_dir(TARGET_THEME_DIR, 0775);

    char theme_src[PATH_MAX + 128];
    snprintf(theme_src, sizeof(theme_src), "%s/.config/quickshell/sddm", target_home);
    copy_dir_recursive(theme_src, TARGET_THEME_DIR, 0775, 0664);

    // Ajusta propriedade de /usr/share/sddm/themes/quickshell-dynamic para o usuário normal
    // Isso viabiliza sincronizações posteriores de papel de parede e cores sem requerer sudo!
    chown_recursive(TARGET_THEME_DIR, user_uid, user_gid);

    // 4. Configuração do SDDM (/etc/sddm.conf.d/10-theme.conf)
    printf("⚙️  Configurando %s...\n", CONF_FILE);
    ensure_dir(CONF_DIR, 0755);

    FILE *cf = fopen(CONF_FILE, "w");
    if (cf) {
        fprintf(cf,
            "[Theme]\n"
            "Current=%s\n"
            "CursorTheme=Bibata-Modern-Ice\n"
            "CursorSize=24\n"
            "\n"
            "[General]\n"
            "InputMethod=qtvirtualkeyboard\n",
            THEME_NAME);
        fclose(cf);
        chown(CONF_FILE, user_uid, user_gid);
        chmod(CONF_FILE, 0664);
    }

    // 5. Link global em /usr/local/bin para suporte a comandos via sudo direto
    unlink("/usr/local/bin/qs-sddm");
    char bin_path[PATH_MAX + 128];
    snprintf(bin_path, sizeof(bin_path), "%s/.local/bin/qs-sddm", target_home);
    if (symlink(bin_path, "/usr/local/bin/qs-sddm") != 0) {}

    // 6. Helper PAM para autenticar no SDDM via senha instantânea OU impressão digital (quando senha vazia)
    if (access("/usr/lib/x86_64-linux-gnu/security/pam_fprintd.so", R_OK) == 0) {
        ensure_dir("/usr/lib/sddm", 0755);
        FILE *ef = fopen("/usr/lib/sddm/sddm-empty-authtok", "w");
        if (ef) {
            fputs("#!/bin/sh\n"
                  "b=$(dd bs=1 count=4 2>/dev/null | tr -d '\\000')\n"
                  "[ -z \"$b\" ]\n", ef);
            fclose(ef);
            chmod("/usr/lib/sddm/sddm-empty-authtok", 0755);
        }
    }

    // 7. Sincroniza papel de parede e temas atuais imediatamente
    sync_wallpaper(target_home, NULL);
    sync_theme(target_home, NULL);

    printf("✅ Instalação concluída com sucesso!\n");
    printf("   Tema ativo: %s\n", THEME_NAME);
    printf("   Propriedade atribuída a: %s:%s\n", target_user, target_user);
    printf("   Permissões de sincronização dinâmica sem sudo: ativadas.\n");
    return 0;
}

int main(int argc, char *argv[]) {
    char target_user[64];
    char target_home[PATH_MAX];
    get_target_user(target_user, sizeof(target_user), target_home, sizeof(target_home), NULL, NULL);

    // Se nenhum argumento for passado, executa sincronização padrão
    if (argc <= 1 || strcmp(argv[1], "sync") == 0) {
        sync_wallpaper(target_home, NULL);
        sync_theme(target_home, NULL);
        printf("{\"status\":\"ok\",\"action\":\"sync\",\"user\":\"%s\"}\n", target_user);
        return 0;
    }

    // Subcomando 'install': instalação com elevação para o sistema
    if (strcmp(argv[1], "install") == 0 || strcmp(argv[1], "setup") == 0) {
        return do_install();
    }

    // Subcomando 'sync-wallpaper [path]': atualiza apenas o papel de parede
    if (strcmp(argv[1], "sync-wallpaper") == 0 || strcmp(argv[1], "wallpaper") == 0) {
        const char *p = (argc >= 3) ? argv[2] : NULL;
        int r = sync_wallpaper(target_home, p);
        if (r == 0) {
            printf("{\"status\":\"ok\",\"action\":\"sync-wallpaper\"}\n");
            return 0;
        } else {
            printf("{\"status\":\"error\",\"message\":\"Falha ao sincronizar papel de parede\"}\n");
            return 1;
        }
    }

    // Subcomando 'sync-theme [mode]': atualiza cores e cursores (light/dark)
    if (strcmp(argv[1], "sync-theme") == 0 || strcmp(argv[1], "theme") == 0) {
        const char *m = (argc >= 3) ? argv[2] : NULL;
        sync_theme(target_home, m);
        printf("{\"status\":\"ok\",\"action\":\"sync-theme\",\"mode\":\"%s\"}\n", m ? m : "auto");
        return 0;
    }

    // Subcomando 'status': emite status do SDDM em JSON
    if (strcmp(argv[1], "status") == 0) {
        char current_wall[PATH_MAX + 128] = "none";
        char current_mode[32] = "dark";
        char cache_file[PATH_MAX + 128];

        snprintf(cache_file, sizeof(cache_file), "%s/.cache/quickshell/current_wallpaper", target_home);
        read_file_line(cache_file, current_wall, sizeof(current_wall));

        snprintf(cache_file, sizeof(cache_file), "%s/.cache/wal/current_mode", target_home);
        read_file_line(cache_file, current_mode, sizeof(current_mode));

        int installed = (access(TARGET_THEME_DIR, F_OK) == 0);
        int writable = (access(TARGET_THEME_DIR, W_OK) == 0);
        int has_fp = (detect_fingerprint_hardware() && has_sddm_pam_fingerprint());

        printf("{\"installed\":%s,\"writable\":%s,\"theme\":\"%s\",\"mode\":\"%s\",\"wallpaper\":\"%s\",\"hasFingerprint\":%s}\n",
               installed ? "true" : "false",
               writable ? "true" : "false",
               THEME_NAME, current_mode, current_wall,
               has_fp ? "true" : "false");
        return 0;
    }

    printf("Uso: qs-sddm [install | sync | sync-wallpaper [path] | sync-theme [dark|light] | status]\n");
    return 1;
}
