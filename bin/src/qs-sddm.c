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

// Extração de valor JSON por chave
static int json_get_string(const char *json, const char *key, char *out, size_t max_len) {
    char pattern[128];
    snprintf(pattern, sizeof(pattern), "\"%s\"", key);
    const char *pos = strstr(json, pattern);
    if (!pos) return 0;

    pos += strlen(pattern);
    while (*pos && (*pos == ' ' || *pos == ':' || *pos == '\t' || *pos == '\n' || *pos == '\r')) pos++;
    if (*pos != '"') return 0;
    pos++;

    size_t i = 0;
    while (*pos && *pos != '"' && i < max_len - 1) {
        if (*pos == '\\' && *(pos + 1)) pos++;
        out[i++] = *pos++;
    }
    out[i] = '\0';
    return 1;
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

    // Cores padrão seguras
    char bg[32] = "#1e1e2e";
    char fg[32] = "#cdd6f4";
    char accent[32] = "#89b4fa";
    char power_off[32] = "#f38ba8";
    char reboot[32] = "#a6e3a1";
    char suspend[32] = "#89b4fa";

    if (is_light) {
        snprintf(bg, sizeof(bg), "#eff1f5");
        snprintf(fg, sizeof(fg), "#4c4f69");
        snprintf(accent, sizeof(accent), "#1e66f5");
        snprintf(power_off, sizeof(power_off), "#d20f39");
        snprintf(reboot, sizeof(reboot), "#40a02b");
        snprintf(suspend, sizeof(suspend), "#1e66f5");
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
            char *json_buf = malloc(sz + 1);
            if (json_buf) {
                size_t read_bytes = fread(json_buf, 1, sz, cf);
                json_buf[read_bytes] = '\0';

                char val[32];
                if (json_get_string(json_buf, "background", val, sizeof(val))) snprintf(bg, sizeof(bg), "%s", val);
                if (json_get_string(json_buf, "foreground", val, sizeof(val))) snprintf(fg, sizeof(fg), "%s", val);
                if (json_get_string(json_buf, "color4", val, sizeof(val))) snprintf(accent, sizeof(accent), "%s", val);

                free(json_buf);
            }
        }
        fclose(cf);
    }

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

    // Conteúdo gerado para Theme.qml (paridade óptica 1:1 com Theme.qml do Quickshell)
    char theme_qml[8192];
    snprintf(theme_qml, sizeof(theme_qml),
        "pragma Singleton\n"
        "import QtQuick\n"
        "\n"
        "QtObject {\n"
        "    id: root\n"
        "\n"
        "    readonly property string mode: \"%s\"\n"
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
        mode, cursor_theme, is_bar_translucent ? "true" : "false", bg, fg, accent, power_off, reboot, suspend);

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

        printf("{\"installed\":%s,\"writable\":%s,\"theme\":\"%s\",\"mode\":\"%s\",\"wallpaper\":\"%s\"}\n",
               installed ? "true" : "false",
               writable ? "true" : "false",
               THEME_NAME, current_mode, current_wall);
        return 0;
    }

    printf("Uso: qs-sddm [install | sync | sync-wallpaper [path] | sync-theme [dark|light] | status]\n");
    return 1;
}
