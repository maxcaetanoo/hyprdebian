#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

#include "qs-paths.h"

#define AUTO_ECO_THRESHOLD 30

static int read_int_file(const char *path) {
    if (!path) return -1;
    FILE *f = fopen(path, "r");
    if (!f) return -1;
    int val = -1;
    if (fscanf(f, "%d", &val) != 1) val = -1;
    fclose(f);
    return val;
}

static void write_int_file(const char *path, int val) {
    if (!path) return;
    FILE *f = fopen(path, "w");
    if (!f) return;
    fprintf(f, "%d\n", val);
    fclose(f);
}

// Dispara qs-control set-power-profile <profile> --auto de forma desacoplada (double-fork, sem zumbis, sem segurar stdout)
static void spawn_power_profile_async(int target_profile) {
    char ctrl_bin[512] = {0};
    if (qs_bin_path(ctrl_bin, sizeof(ctrl_bin), "qs-control") != 0 || access(ctrl_bin, X_OK) != 0) {
        return;
    }

    char arg_prof[16] = {0};
    snprintf(arg_prof, sizeof(arg_prof), "%d", target_profile);

    pid_t pid = fork();
    if (pid < 0) {
        return;
    }
    if (pid == 0) {
        setsid();
        pid_t pid2 = fork();
        if (pid2 != 0) {
            _exit(0);
        }
        int devnull = open("/dev/null", O_RDWR);
        if (devnull >= 0) {
            dup2(devnull, STDIN_FILENO);
            dup2(devnull, STDOUT_FILENO);
            dup2(devnull, STDERR_FILENO);
            if (devnull > STDERR_FILENO) {
                close(devnull);
            }
        }
        execl(ctrl_bin, "qs-control", "set-power-profile", arg_prof, "--auto", (char *)NULL);
        _exit(127);
    }

    // Recolhe imediatamente o filho intermediário (evita processo zumbi)
    int status = 0;
    while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {
    }
}

// Gerencia a transição automática de Economia de Energia (< 30% entra automaticamente; > 30% sai e restaura o perfil anterior)
static void handle_auto_power_saver(int pct, int has_battery) {
    if (!has_battery) return;

    qs_ensure_cache_dir();

    // Não interfere enquanto o Modo Jogo estiver ativo
    if (read_int_file(qs_cpath("game_mode")) == 1) return;

    const char *prev_path = qs_cpath("auto_eco_prev");
    const char *dismiss_path = qs_cpath("auto_eco_dismissed");
    const char *prof_path = qs_cpath("power_profile");

    int cur_prof = read_int_file(prof_path);
    if (cur_prof < 0 || cur_prof > 2) cur_prof = 1;

    if (pct < AUTO_ECO_THRESHOLD) {
        // Abaixo de 30%: entra automaticamente em Economia (0) preservando o perfil anterior
        if (access(prev_path, F_OK) == 0 || access(dismiss_path, F_OK) == 0) {
            return;
        }
        if (cur_prof != 0) {
            write_int_file(prev_path, cur_prof);
            spawn_power_profile_async(0);
        }
    } else if (pct > AUTO_ECO_THRESHOLD) {
        // Acima de 30%: rearma detecção e sai automaticamente da Economia se foi ativada por bateria baixa
        if (access(dismiss_path, F_OK) == 0) {
            unlink(dismiss_path);
        }
        int prev_prof = read_int_file(prev_path);
        if (prev_prof >= 0) {
            unlink(prev_path);
            if (prev_prof < 1 || prev_prof > 2) prev_prof = 1;
            if (cur_prof == 0) {
                spawn_power_profile_async(prev_prof);
            }
        }
    }
}

int main(int argc, char **argv) {
    int simulate_pct = -1;
    if (argc >= 3 && strcmp(argv[1], "--simulate") == 0) {
        errno = 0;
        char *end = NULL;
        long v = strtol(argv[2], &end, 10);
        if (end != argv[2] && errno == 0 && v >= 0 && v <= 100) {
            simulate_pct = (int)v;
        }
    }

    long long now = 0, full = 0;
    int ac = 0;
    int is_charging = 0;

    // 1. Sondagem de Fontes de Alimentação (AC / Mains / Baterias)
    DIR *dir = opendir("/sys/class/power_supply");
    if (!dir) {
        if (simulate_pct >= 0) {
            handle_auto_power_saver(simulate_pct, 1);
            printf("{\"percent\":%d,\"charging\":0,\"ac\":0,\"status\":\"Simulated\"}\n", simulate_pct);
        } else {
            printf("{\"percent\":100,\"charging\":0,\"ac\":0,\"status\":\"Unknown\"}\n");
        }
        return 0;
    }

    struct dirent *entry = NULL;
    while ((entry = readdir(dir)) != NULL) {
        if (entry->d_name[0] == '.') continue;

        // Adaptador de Energia AC
        if (strncmp(entry->d_name, "AC", 2) == 0 ||
            strncmp(entry->d_name, "A", 1) == 0 ||
            strncmp(entry->d_name, "Mains", 5) == 0) {
            char path[512] = {0};
            snprintf(path, sizeof(path), "/sys/class/power_supply/%.200s/online", entry->d_name);
            int online = read_int_file(path);
            if (online == 1) ac = 1;
        }

        // Baterias (BAT0, BAT1, etc. - Suporte a ThinkPad)
        if (strncmp(entry->d_name, "BAT", 3) == 0) {
            char path[512] = {0};

            // Status de carga
            snprintf(path, sizeof(path), "/sys/class/power_supply/%.200s/status", entry->d_name);
            FILE *fs = fopen(path, "r");
            if (fs) {
                char st[32] = {0};
                if (fgets(st, sizeof(st), fs)) {
                    if (strncmp(st, "Charging", 8) == 0) {
                        is_charging = 1;
                    }
                }
                fclose(fs);
            }

            // Energia em microwatt-hora (energy_now / energy_full)
            snprintf(path, sizeof(path), "/sys/class/power_supply/%.200s/energy_now", entry->d_name);
            int en_now = read_int_file(path);
            snprintf(path, sizeof(path), "/sys/class/power_supply/%.200s/energy_full", entry->d_name);
            int en_full = read_int_file(path);

            if (en_now >= 0 && en_full > 0) {
                now += en_now;
                full += en_full;
            } else {
                // Fallback para microampere-hora (charge_now / charge_full)
                snprintf(path, sizeof(path), "/sys/class/power_supply/%.200s/charge_now", entry->d_name);
                int ch_now = read_int_file(path);
                snprintf(path, sizeof(path), "/sys/class/power_supply/%.200s/charge_full", entry->d_name);
                int ch_full = read_int_file(path);
                if (ch_now >= 0 && ch_full > 0) {
                    now += ch_now;
                    full += ch_full;
                }
            }
        }
    }
    closedir(dir);

    int has_battery = (full > 0) ? 1 : 0;
    int pct = 100;
    if (has_battery) {
        pct = (int)((now * 100 + full / 2) / full);
    }
    if (pct > 100) pct = 100;
    if (pct < 0) pct = 0;

    if (simulate_pct >= 0) {
        pct = simulate_pct;
        has_battery = 1;
    }

    // Conectado na tomada é considerado em carga
    if (ac == 1) is_charging = 1;

    handle_auto_power_saver(pct, has_battery);

    printf("{\"percent\":%d,\"charging\":%d,\"ac\":%d,\"status\":\"%s\"}\n",
           pct, is_charging, ac, is_charging ? "Charging" : "Discharging");
    return 0;
}
