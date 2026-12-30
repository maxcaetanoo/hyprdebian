#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <dirent.h>
#include <fcntl.h>
#include <signal.h>
#include <ctype.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <limits.h>
#include "qs-paths.h"

// Garante que ~/.local/bin esteja no PATH do processo e de qualquer filho (ex.: quickshell -d)
static void ensure_user_bin_in_path(void) {
    char bin_dir[256] = {0};
    int bn = snprintf(bin_dir, sizeof(bin_dir), "%.190s/.local/bin", qs_get_home());
    if (bn <= 0 || (size_t)bn >= sizeof(bin_dir)) return;

    const char *cur_path = getenv("PATH");
    if (cur_path && cur_path[0] != '\0') {
        size_t bin_len = strlen(bin_dir);
        const char *p = cur_path;
        while (*p != '\0') {
            const char *colon = strchr(p, ':');
            size_t seg_len = colon ? (size_t)(colon - p) : strlen(p);
            if (seg_len == bin_len && strncmp(p, bin_dir, bin_len) == 0) {
                return;
            }
            if (!colon) break;
            p = colon + 1;
        }
        char new_path[4096] = {0};
        int n = snprintf(new_path, sizeof(new_path), "%s:%s", bin_dir, cur_path);
        if (n > 0 && (size_t)n < sizeof(new_path)) {
            setenv("PATH", new_path, 1);
        }
    } else {
        char new_path[1024] = {0};
        int n = snprintf(new_path, sizeof(new_path), "%s:/usr/local/bin:/usr/bin:/bin", bin_dir);
        if (n > 0 && (size_t)n < sizeof(new_path)) {
            setenv("PATH", new_path, 1);
        }
    }
}

// Garante que HYPRLAND_INSTANCE_SIGNATURE esteja configurado para hyprctl
static void ensure_hyprland_signature(void) {
    if (getenv("HYPRLAND_INSTANCE_SIGNATURE") != NULL) {
        return;
    }

    const char *runtime_dir = getenv("XDG_RUNTIME_DIR");
    char path[PATH_MAX];
    if (runtime_dir && runtime_dir[0] != '\0') {
        snprintf(path, sizeof(path), "%s/hypr", runtime_dir);
    } else {
        snprintf(path, sizeof(path), "/run/user/%d/hypr", getuid());
    }

    DIR *dir = opendir(path);
    if (!dir) return;

    struct dirent *entry;
    while ((entry = readdir(dir)) != NULL) {
        if (entry->d_name[0] == '.') continue;
        char sock_path[PATH_MAX + 512];
        snprintf(sock_path, sizeof(sock_path), "%s/%s/.socket.sock", path, entry->d_name);
        if (access(sock_path, F_OK) == 0) {
            setenv("HYPRLAND_INSTANCE_SIGNATURE", entry->d_name, 1);
            break;
        }
    }
    closedir(dir);
}

// Executa comandos em segundo plano totalmente desanexados (double-fork / daemon)
// Isso impede que a finalização do processo ou fechamento da janela QML mate a ação
static int run_detached(const char *cmd) {
    pid_t pid = fork();
    if (pid < 0) {
        return -1;
    }

    if (pid == 0) {
        // Primeiro filho cria nova sessão
        if (setsid() < 0) {
            _exit(1);
        }

        pid_t pid2 = fork();
        if (pid2 < 0) {
            _exit(1);
        }

        if (pid2 == 0) {
            // Processo neto órfão (adotado pelo init/systemd)
            int devnull = open("/dev/null", O_RDONLY);
            if (devnull >= 0) {
                dup2(devnull, STDIN_FILENO);
                if (devnull > 2) close(devnull);
            }

            // Redireciona saídas para log centralizado em ~/.cache/quickshell/session.log (Regra 6)
            qs_ensure_cache_dir();
            int log_fd = open(qs_cpath("session.log"), O_WRONLY | O_CREAT | O_APPEND, 0644);
            if (log_fd >= 0) {
                dup2(log_fd, STDOUT_FILENO);
                dup2(log_fd, STDERR_FILENO);
                if (log_fd > 2) close(log_fd);
            } else {
                int outnull = open("/dev/null", O_WRONLY);
                if (outnull >= 0) {
                    dup2(outnull, STDOUT_FILENO);
                    dup2(outnull, STDERR_FILENO);
                    if (outnull > 2) close(outnull);
                }
            }

            execl("/bin/sh", "sh", "-c", cmd, (char *)NULL);
            _exit(127);
        }

        // Primeiro filho sai imediatamente
        _exit(0);
    }

    // Processo pai aguarda o primeiro filho para não deixar zumbi
    waitpid(pid, NULL, 0);
    return 0;
}

// Lê /proc/<pid>/cmdline separando argumentos por espaço em buf
static int read_proc_cmdline(pid_t pid, char *buf, size_t buf_sz) {
    char path[64];
    snprintf(path, sizeof(path), "/proc/%d/cmdline", (int)pid);
    int fd = open(path, O_RDONLY);
    if (fd < 0) return 0;

    ssize_t n = read(fd, buf, buf_sz - 1);
    close(fd);
    if (n <= 0) return 0;

    for (ssize_t i = 0; i < n; i++) {
        if (buf[i] == '\0') buf[i] = ' ';
    }
    buf[n] = '\0';
    while (n > 0 && buf[n - 1] == ' ') {
        buf[--n] = '\0';
    }
    return 1;
}

static int read_proc_comm(pid_t pid, char *buf, size_t buf_sz) {
    char path[64];
    snprintf(path, sizeof(path), "/proc/%d/comm", (int)pid);
    FILE *f = fopen(path, "r");
    if (!f) return 0;
    if (!fgets(buf, (int)buf_sz, f)) {
        fclose(f);
        return 0;
    }
    fclose(f);
    size_t len = strlen(buf);
    while (len > 0 && (buf[len - 1] == '\n' || buf[len - 1] == '\r')) {
        buf[--len] = '\0';
    }
    return len > 0;
}

static int is_proc_owned_by_me(pid_t pid, uid_t my_uid) {
    char path[64];
    snprintf(path, sizeof(path), "/proc/%d", (int)pid);
    struct stat st;
    if (stat(path, &st) != 0) return 0;
    return st.st_uid == my_uid;
}

static int collect_quickshell_pids(pid_t *out, int max_out) {
    uid_t my_uid = getuid();
    pid_t my_pid = getpid();
    DIR *dir = opendir("/proc");
    if (!dir) return 0;

    int count = 0;
    struct dirent *ent;
    while ((ent = readdir(dir)) != NULL && count < max_out) {
        if (!isdigit((unsigned char)ent->d_name[0])) continue;
        pid_t pid = (pid_t)atoi(ent->d_name);
        if (pid <= 1 || pid == my_pid) continue;
        if (!is_proc_owned_by_me(pid, my_uid)) continue;

        char comm[64];
        if (!read_proc_comm(pid, comm, sizeof(comm))) continue;
        if (strcmp(comm, "quickshell") == 0) {
            out[count++] = pid;
        }
    }
    closedir(dir);
    return count;
}

// Identifica exclusivamente watchers filhos transitórios do Quickshell.
// NUNCA toca em qs-timer (timers em andamento), qs-clipboard daemon-loop ou qs-tray daemon!
static int is_quickshell_orphan_watcher(const char *cmdline) {
    if (!cmdline || cmdline[0] == '\0') return 0;

    // Proteção explícita incondicional para daemons persistentes do usuário
    if (strstr(cmdline, "qs-timer") != NULL) return 0;
    if (strstr(cmdline, "qs-tray") != NULL) return 0;
    if (strstr(cmdline, "qs-brightness") != NULL) return 0;
    if (strstr(cmdline, "qs-calendar") != NULL) return 0;
    if (strstr(cmdline, "daemon-loop") != NULL) return 0;

    if (strstr(cmdline, "qs-media watch") != NULL) return 1;
    if (strstr(cmdline, "qs-bluetooth watch") != NULL) return 1;
    if (strstr(cmdline, "qs-sysmon watch") != NULL) return 1;
    if (strstr(cmdline, "qs-clipboard watch") != NULL) return 1;
    if (strstr(cmdline, "pactl subscribe") != NULL) return 1;

    return 0;
}

static void kill_orphan_watchers(void) {
    uid_t my_uid = getuid();
    pid_t my_pid = getpid();
    DIR *dir = opendir("/proc");
    if (!dir) return;

    pid_t victims[64];
    int vcount = 0;

    struct dirent *ent;
    while ((ent = readdir(dir)) != NULL && vcount < 64) {
        if (!isdigit((unsigned char)ent->d_name[0])) continue;
        pid_t pid = (pid_t)atoi(ent->d_name);
        if (pid <= 1 || pid == my_pid) continue;
        if (!is_proc_owned_by_me(pid, my_uid)) continue;

        char cmdline[512];
        if (!read_proc_cmdline(pid, cmdline, sizeof(cmdline))) continue;
        if (is_quickshell_orphan_watcher(cmdline)) {
            victims[vcount++] = pid;
        }
    }
    closedir(dir);

    for (int i = 0; i < vcount; i++) {
        kill(victims[i], SIGTERM);
    }
    if (vcount > 0) {
        usleep(120000);
        for (int i = 0; i < vcount; i++) {
            if (kill(victims[i], 0) == 0) {
                kill(victims[i], SIGKILL);
            }
        }
    }
}

static void remove_dir_shallow(const char *dirpath) {
    DIR *d = opendir(dirpath);
    if (!d) return;
    struct dirent *e;
    while ((e = readdir(d)) != NULL) {
        if (strcmp(e->d_name, ".") == 0 || strcmp(e->d_name, "..") == 0) continue;
        char child[PATH_MAX];
        int n = snprintf(child, sizeof(child), "%s/%s", dirpath, e->d_name);
        if (n > 0 && (size_t)n < sizeof(child)) {
            unlink(child);
        }
    }
    closedir(d);
    rmdir(dirpath);
}

// Limpa diretórios mortos acumulados em /run/user/<uid>/quickshell/by-id/
static void prune_dead_quickshell_runtime_dirs(void) {
    const char *runtime_dir = getenv("XDG_RUNTIME_DIR");
    char base[512];
    if (runtime_dir && runtime_dir[0] != '\0') {
        snprintf(base, sizeof(base), "%.460s/quickshell/by-id", runtime_dir);
    } else {
        snprintf(base, sizeof(base), "/run/user/%d/quickshell/by-id", (int)getuid());
    }

    DIR *d = opendir(base);
    if (!d) return;
    struct dirent *e;
    while ((e = readdir(d)) != NULL) {
        if (e->d_name[0] == '.') continue;
        char sub[1024];
        int n = snprintf(sub, sizeof(sub), "%.511s/%.255s", base, e->d_name);
        if (n > 0 && (size_t)n < sizeof(sub)) {
            remove_dir_shallow(sub);
        }
    }
    closedir(d);
}

static void stop_quickshell_cleanly(void) {
    if (system("quickshell kill >/dev/null 2>&1 || true") == -1) {}

    pid_t pids[32];
    int count = 0;

    // Aguarda até 1.5s pela saída limpa de todas as instâncias do quickshell
    for (int step = 0; step < 30; step++) {
        count = collect_quickshell_pids(pids, 32);
        if (count == 0) break;
        usleep(50000);
    }

    // Se ainda restar instância travada, força SIGTERM -> SIGKILL
    if (count > 0) {
        for (int i = 0; i < count; i++) {
            kill(pids[i], SIGTERM);
        }
        for (int step = 0; step < 10; step++) {
            count = collect_quickshell_pids(pids, 32);
            if (count == 0) break;
            usleep(50000);
        }
        if (count > 0) {
            for (int i = 0; i < count; i++) {
                kill(pids[i], SIGKILL);
            }
            usleep(80000);
        }
    }

    // Elimina eventuais watchers órfãos (preservando qs-timer, qs-clipboard daemon e qs-tray)
    kill_orphan_watchers();

    // Limpa diretórios temporários mortos em /run/user/<uid>/quickshell/by-id/
    prune_dead_quickshell_runtime_dirs();
}

int main(int argc, char *argv[]) {
    if (argc < 2) {
        fprintf(stderr, "Uso: %s <shutdown|reboot|suspend|logout|lock|reload|kill-quickshell>\n", argv[0]);
        return 1;
    }

    const char *action = argv[1];
    ensure_user_bin_in_path();

    if (strcmp(action, "reload") == 0) {
        ensure_hyprland_signature();
        stop_quickshell_cleanly();
        if (system("hyprctl reload >/dev/null 2>&1 || true") == -1) {}
        usleep(150000);
        // Renderização acelerada via OpenGL (QSG_RHI_BACKEND=opengl) para curvas analíticas suaves sem serrilhado,
        // com rasterização nativa FreeType nos textos (QML_DISABLE_DISTANCEFIELD=1) eliminando serrilhado em fontes pequenas
        return run_detached("exec env -u QT_QUICK_BACKEND QSG_RHI_BACKEND=opengl QML_DISABLE_DISTANCEFIELD=1 quickshell -d");
    } else if (strcmp(action, "kill-quickshell") == 0) {
        stop_quickshell_cleanly();
        return 0;
    } else if (strcmp(action, "shutdown") == 0) {
        // Prioriza desligamento padrão da sessão ativa (sem exigir senha admin Polkit) com fallback -i
        return run_detached("systemctl poweroff || systemctl poweroff -i");
    } else if (strcmp(action, "reboot") == 0) {
        // Prioriza reinicialização padrão da sessão ativa (sem exigir senha admin Polkit) com fallback -i
        return run_detached("systemctl reboot || systemctl reboot -i");
    } else if (strcmp(action, "suspend") == 0) {
        // Prioriza suspensão padrão da sessão ativa (sem exigir senha admin Polkit) com fallback -i
        return run_detached("systemctl suspend || systemctl suspend -i");
    } else if (strcmp(action, "logout") == 0) {
        // Garante assinatura do Hyprland para comunicação do hyprctl
        ensure_hyprland_signature();

        // Encerra sessão do compositor Hyprland / gerenciador uwsm / logind
        return run_detached(
            "uwsm stop || "
            "hyprctl dispatch 'hl.dsp.exit()' || "
            "loginctl terminate-session ${XDG_SESSION_ID:-3} || "
            "loginctl terminate-user $USER"
        );
    } else if (strcmp(action, "lock") == 0) {
        return run_detached("quickshell ipc call lockScreen lock");
    } else {
        fprintf(stderr, "Ação desconhecida: %s\n", action);
        return 1;
    }
}
