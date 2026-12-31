#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>
#include "qs-paths.h"

#define QS_FONTCONF_REL ".config/fontconfig/conf.d/10-jetbrains-nerd.conf"
#define QS_MAX_CONF_SIZE (64U * 1024U)

static const char *FONTCONFIG_CONF_CONTENT =
    "<?xml version=\"1.0\"?>\n"
    "<!DOCTYPE fontconfig SYSTEM \"urn:fontconfig:fonts.dtd\">\n"
    "<fontconfig>\n"
    "  <match target=\"font\">\n"
    "    <edit name=\"antialias\" mode=\"assign\"><bool>true</bool></edit>\n"
    "    <edit name=\"hinting\" mode=\"assign\"><bool>true</bool></edit>\n"
    "    <edit name=\"hintstyle\" mode=\"assign\"><const>hintslight</const></edit>\n"
    "    <edit name=\"rgba\" mode=\"assign\"><const>rgb</const></edit>\n"
    "    <edit name=\"lcdfilter\" mode=\"assign\"><const>lcddefault</const></edit>\n"
    "  </match>\n"
    "  <match target=\"font\">\n"
    "    <test name=\"family\" compare=\"contains\">\n"
    "      <string>JetBrainsMono</string>\n"
    "    </test>\n"
    "    <edit name=\"antialias\" mode=\"assign\"><bool>true</bool></edit>\n"
    "    <edit name=\"hinting\" mode=\"assign\"><bool>true</bool></edit>\n"
    "    <edit name=\"hintstyle\" mode=\"assign\"><const>hintmedium</const></edit>\n"
    "  </match>\n"
    "  <alias>\n"
    "    <family>monospace</family>\n"
    "    <prefer>\n"
    "      <family>JetBrainsMono Nerd Font</family>\n"
    "      <family>JetBrainsMono Nerd Font Mono</family>\n"
    "      <family>Noto Color Emoji</family>\n"
    "    </prefer>\n"
    "  </alias>\n"
    "</fontconfig>\n";

/* Cria diretórios pai necessários de forma idempotente (mkdir -p seguro) */
static int ensure_parent_dirs(void) {
    const char *subdirs[] = {
        ".config",
        ".config/fontconfig",
        ".config/fontconfig/conf.d"
    };
    char path[512] = {0};

    for (size_t i = 0; i < sizeof(subdirs) / sizeof(subdirs[0]); i++) {
        if (qs_home_path(path, sizeof(path), subdirs[i]) != 0) {
            return -1;
        }
        if (mkdir(path, 0755) != 0 && errno != EEXIST) {
            return -1;
        }
    }
    return 0;
}

/* Verifica se o arquivo existe e possui exatamente o conteúdo esperado */
static int check_matches_expected(const char *conf_path, const char *expected, size_t expected_len, bool *exists_out, bool *matches_out) {
    FILE *f = NULL;
    char *buf = NULL;
    struct stat st;
    int rc = -1;

    if (exists_out) *exists_out = false;
    if (matches_out) *matches_out = false;
    if (!conf_path || !expected) return -1;

    f = fopen(conf_path, "rb");
    if (!f) {
        if (errno == ENOENT) {
            rc = 0;
        }
        goto cleanup;
    }

    if (exists_out) *exists_out = true;

    if (fstat(fileno(f), &st) != 0) {
        goto cleanup;
    }
    if (st.st_size < 0 || (uint64_t)st.st_size > QS_MAX_CONF_SIZE) {
        rc = 0;
        goto cleanup;
    }
    if ((size_t)st.st_size != expected_len) {
        rc = 0;
        goto cleanup;
    }

    size_t alloc_sz = expected_len > 0 ? expected_len : 1U;
    buf = malloc(alloc_sz);
    if (!buf) {
        goto cleanup;
    }

    if (expected_len > 0) {
        size_t read_n = fread(buf, 1, expected_len, f);
        if (read_n != expected_len || ferror(f)) {
            goto cleanup;
        }
        if (memcmp(buf, expected, expected_len) == 0 && matches_out) {
            *matches_out = true;
        }
    } else if (matches_out) {
        *matches_out = true;
    }

    rc = 0;

cleanup:
    if (buf) {
        free(buf);
        buf = NULL;
    }
    if (f) {
        fclose(f);
        f = NULL;
    }
    return rc;
}

/* Grava o arquivo de configuração atomicamente via arquivo temporário + rename */
static int write_file_atomic(const char *conf_path, const char *content, size_t len) {
    char tmp_path[560] = {0};
    FILE *f = NULL;
    int rc = -1;

    if (!conf_path || !content) return -1;

    int n = snprintf(tmp_path, sizeof(tmp_path), "%.510s.tmp.%ld", conf_path, (long)getpid());
    if (n < 0 || (size_t)n >= sizeof(tmp_path)) {
        return -1;
    }

    f = fopen(tmp_path, "wb");
    if (!f) {
        goto cleanup;
    }

    if (len > 0 && fwrite(content, 1, len, f) != len) {
        goto cleanup;
    }
    if (fflush(f) != 0) {
        goto cleanup;
    }
    (void)fsync(fileno(f));

    if (fclose(f) != 0) {
        f = NULL;
        goto cleanup;
    }
    f = NULL;

    if (chmod(tmp_path, 0644) != 0) {
        goto cleanup;
    }
    if (rename(tmp_path, conf_path) != 0) {
        goto cleanup;
    }

    rc = 0;

cleanup:
    if (f) {
        fclose(f);
        f = NULL;
    }
    if (rc != 0) {
        unlink(tmp_path);
    }
    return rc;
}

/* Atualiza o cache do Fontconfig sem invocar shell */
static int refresh_font_cache(bool quiet) {
    pid_t pid = fork();
    if (pid < 0) {
        return -1;
    }

    if (pid == 0) {
        if (quiet) {
            int devnull = open("/dev/null", O_WRONLY);
            if (devnull >= 0) {
                (void)dup2(devnull, STDOUT_FILENO);
                (void)dup2(devnull, STDERR_FILENO);
                if (devnull > STDERR_FILENO) {
                    close(devnull);
                }
            }
        }
        char *const argv[] = {"fc-cache", "-f", NULL};
        execvp("fc-cache", argv);
        _exit(127);
    }

    int status = 0;
    while (waitpid(pid, &status, 0) < 0) {
        if (errno != EINTR) {
            return -1;
        }
    }

    return (WIFEXITED(status) && WEXITSTATUS(status) == 0) ? 0 : -1;
}

static void print_json_escaped(const char *s) {
    if (!s) return;
    for (const unsigned char *p = (const unsigned char *)s; *p != '\0'; p++) {
        switch (*p) {
            case '"':  fputs("\\\"", stdout); break;
            case '\\': fputs("\\\\", stdout); break;
            case '\n': fputs("\\n", stdout); break;
            case '\r': fputs("\\r", stdout); break;
            case '\t': fputs("\\t", stdout); break;
            default:
                if (*p < 0x20U) {
                    fprintf(stdout, "\\u%04x", (unsigned int)*p);
                } else {
                    fputc(*p, stdout);
                }
                break;
        }
    }
}

static void print_usage(void) {
    printf("Uso: qs-fontconfig [sync [--force] [--quiet] | status]\n");
}

int main(int argc, char **argv) {
    bool is_status = false;
    bool force = false;
    bool quiet = false;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "status") == 0) {
            is_status = true;
        } else if (strcmp(argv[i], "sync") == 0) {
            is_status = false;
        } else if (strcmp(argv[i], "--force") == 0 || strcmp(argv[i], "-f") == 0) {
            force = true;
        } else if (strcmp(argv[i], "--quiet") == 0 || strcmp(argv[i], "-q") == 0) {
            quiet = true;
        } else if (strcmp(argv[i], "--help") == 0 || strcmp(argv[i], "-h") == 0) {
            print_usage();
            return 0;
        } else {
            fprintf(stderr, "qs-fontconfig: opção inválida: %s\n", argv[i]);
            print_usage();
            return 2;
        }
    }

    char conf_path[512] = {0};
    if (qs_home_path(conf_path, sizeof(conf_path), QS_FONTCONF_REL) != 0) {
        fprintf(stderr, "qs-fontconfig: caminho HOME muito longo.\n");
        return 1;
    }

    const size_t expected_len = strlen(FONTCONFIG_CONF_CONTENT);
    bool exists = false;
    bool matches = false;
    if (check_matches_expected(conf_path, FONTCONFIG_CONF_CONTENT, expected_len, &exists, &matches) != 0) {
        fprintf(stderr, "qs-fontconfig: falha ao verificar %s (%s)\n", conf_path, strerror(errno));
        return 1;
    }

    if (is_status) {
        printf("{\"configured\":%s,\"matches\":%s,\"hintstyle\":\"hintmedium\",\"path\":\"",
               exists ? "true" : "false",
               matches ? "true" : "false");
        print_json_escaped(conf_path);
        printf("\"}\n");
        return 0;
    }

    if (matches && !force) {
        if (!quiet) {
            printf("✓ fontconfig já sincronizado em %s (hintmedium)\n", conf_path);
        }
        return 0;
    }

    if (ensure_parent_dirs() != 0) {
        fprintf(stderr, "qs-fontconfig: falha ao criar diretório fontconfig (%s)\n", strerror(errno));
        return 1;
    }

    if (write_file_atomic(conf_path, FONTCONFIG_CONF_CONTENT, expected_len) != 0) {
        fprintf(stderr, "qs-fontconfig: falha ao gravar %s (%s)\n", conf_path, strerror(errno));
        return 1;
    }

    int cache_rc = refresh_font_cache(quiet);
    if (!quiet) {
        if (cache_rc == 0) {
            printf("✓ fontconfig configurado (hintmedium) e cache atualizado em %s\n", conf_path);
        } else {
            printf("✓ fontconfig configurado em %s (fc-cache indisponível ou ignorado)\n", conf_path);
        }
    }

    return 0;
}
