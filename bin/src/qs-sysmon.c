#define _POSIX_C_SOURCE 200809L
#define _DEFAULT_SOURCE

#include <ctype.h>
#include <dirent.h>
#include <dlfcn.h>
#include <errno.h>
#include <limits.h>
#include <poll.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/statvfs.h>
#include <time.h>
#include <unistd.h>

static volatile sig_atomic_t g_keep_running = 1;

static void handle_signal(int sig) {
    (void)sig;
    g_keep_running = 0;
}

static uint64_t monotonic_ms(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) {
        return 0;
    }
    return (uint64_t)ts.tv_sec * 1000ULL + (uint64_t)(ts.tv_nsec / 1000000L);
}

static void sleep_interruptible_ms(int ms) {
    if (ms <= 0) return;
    struct pollfd pfd;
    pfd.fd = STDOUT_FILENO;
    pfd.events = 0; /* Detects POLLERR / POLLHUP immediately when pipe closes */
    pfd.revents = 0;

    uint64_t start = monotonic_ms();
    int remaining = ms;
    while (g_keep_running && remaining > 0) {
        int slice = remaining > 250 ? 250 : remaining;
        int rc = poll(&pfd, 1, slice);
        if (rc > 0 && (pfd.revents & (POLLERR | POLLHUP | POLLNVAL))) {
            g_keep_running = 0;
            break;
        }
        if (getppid() == 1) {
            /* Adopted by init/systemd user reaper cleanly if parent died unexpectedly */
        }
        uint64_t elapsed = monotonic_ms() - start;
        remaining = ms - (int)elapsed;
    }
}

static bool read_first_line(const char *path, char *buf, size_t size) {
    FILE *f = fopen(path, "r");
    if (!f) return false;
    bool ok = (fgets(buf, (int)size, f) != NULL);
    fclose(f);
    if (ok) {
        size_t len = strlen(buf);
        while (len > 0 && (buf[len - 1] == '\n' || buf[len - 1] == '\r' || buf[len - 1] == ' ')) {
            buf[--len] = '\0';
        }
    }
    return ok;
}

static bool read_u64_file(const char *path, uint64_t *out) {
    char buf[128];
    if (!read_first_line(path, buf, sizeof(buf))) return false;
    char *end = NULL;
    errno = 0;
    unsigned long long val = strtoull(buf, &end, 10);
    if (errno != 0 || end == buf) return false;
    *out = (uint64_t)val;
    return true;
}

static void print_json_str(const char *s) {
    putchar('"');
    if (s) {
        for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
            switch (*p) {
                case '"':  fputs("\\\"", stdout); break;
                case '\\': fputs("\\\\", stdout); break;
                case '\b': fputs("\\b", stdout);  break;
                case '\f': fputs("\\f", stdout);  break;
                case '\n': fputs("\\n", stdout);  break;
                case '\r': fputs("\\r", stdout);  break;
                case '\t': fputs("\\t", stdout);  break;
                default:
                    if (*p < 0x20) {
                        printf("\\u%04x", *p);
                    } else {
                        putchar(*p);
                    }
                    break;
            }
        }
    }
    putchar('"');
}

typedef struct nvmlDevice_st *nvmlDevice_t;
typedef int nvmlReturn_t;
typedef int nvmlClockType_t;
typedef struct {
    unsigned int gpu;
    unsigned int memory;
} nvmlUtilization_t;

enum {
    QS_NVML_SUCCESS = 0,
    QS_NVML_CLOCK_GRAPHICS = 0
};

typedef nvmlReturn_t (*fn_nvmlInit)(void);
typedef nvmlReturn_t (*fn_nvmlShutdown)(void);
typedef nvmlReturn_t (*fn_nvmlDeviceGetHandleByIndex)(unsigned int, nvmlDevice_t *);
typedef nvmlReturn_t (*fn_nvmlDeviceGetName)(nvmlDevice_t, char *, unsigned int);
typedef nvmlReturn_t (*fn_nvmlDeviceGetUtilizationRates)(nvmlDevice_t, nvmlUtilization_t *);
typedef nvmlReturn_t (*fn_nvmlDeviceGetClockInfo)(nvmlDevice_t, nvmlClockType_t, unsigned int *);
typedef nvmlReturn_t (*fn_nvmlDeviceGetMaxClockInfo)(nvmlDevice_t, nvmlClockType_t, unsigned int *);

typedef struct {
    void *handle;
    bool initialized;
    nvmlDevice_t device;
    fn_nvmlInit init_fn;
    fn_nvmlShutdown shutdown_fn;
    fn_nvmlDeviceGetHandleByIndex get_handle_fn;
    fn_nvmlDeviceGetName get_name_fn;
    fn_nvmlDeviceGetUtilizationRates get_util_fn;
    fn_nvmlDeviceGetClockInfo get_clock_fn;
    fn_nvmlDeviceGetMaxClockInfo get_max_clock_fn;
} SysNvml;

typedef struct {
    char cpu_model[128];
    int cpu_cores;
    char cpu_temp_path[512];

    char gpu_name[128];
    char gpu_vendor[32];
    char gpu_vendor_id[16];
    bool gpu_detected;
    bool gpu_has_driver;
    bool gpu_missing_tools;
    char gpu_missing_reason[64];
    char gpu_install_pkgs[256];
    char gpu_card_dir[256];
    char gpu_nvidia_smi_path[256];
    SysNvml nvml;
    char gpu_rc6_path[512];
    char gpu_act_freq_path[512];
    char gpu_max_freq_path[512];
    char gpu_busy_path[512]; /* Fallback for AMDGPU / drivers exposing gpu_busy_percent */
    char gpu_amd_sclk_path[512];
    char gpu_amd_hwmon_freq_path[512];

    char disk_device[64];
    char disk_base[64];
    char disk_type[16]; /* "SSD" or "HD" */
    bool disk_is_nvme;
    bool disk_rotational;
    char disk_temp_path[512];
} SysMeta;

typedef struct {
    uint64_t cpu_total;
    uint64_t cpu_idle;
    uint64_t gpu_rc6_ms;
    bool gpu_rc6_valid;
    uint64_t disk_read_sectors;
    uint64_t disk_write_sectors;
    bool disk_io_valid;
    uint64_t timestamp_ms;
} SysSample;

static void find_hwmon_sensor(const char *target_name, char *out_path, size_t out_size) {
    out_path[0] = '\0';
    DIR *d = opendir("/sys/class/hwmon");
    if (!d) return;
    struct dirent *ent;
    char name_path[512];
    char temp_path[512];
    char name_buf[128];
    while ((ent = readdir(d)) != NULL) {
        if (ent->d_name[0] == '.') continue;
        if (snprintf(name_path, sizeof(name_path), "/sys/class/hwmon/%.64s/name", ent->d_name) >= (int)sizeof(name_path)) {
            continue;
        }
        if (!read_first_line(name_path, name_buf, sizeof(name_buf))) continue;
        if (strcmp(name_buf, target_name) == 0) {
            if (snprintf(temp_path, sizeof(temp_path), "/sys/class/hwmon/%.64s/temp1_input", ent->d_name) < (int)sizeof(temp_path)) {
                if (access(temp_path, R_OK) == 0) {
                    snprintf(out_path, out_size, "%s", temp_path);
                    break;
                }
            }
        }
    }
    closedir(d);
}

static void shorten_cpu_model(const char *raw, char *out, size_t out_size) {
    /* Turn "Intel(R) Core(TM) i5-8350U CPU @ 1.70GHz" into "Intel Core i5-8350U" */
    char clean[128];
    size_t j = 0;
    for (size_t i = 0; raw[i] != '\0' && j + 1 < sizeof(clean); i++) {
        if (strncmp(&raw[i], "(R)", 3) == 0) { i += 2; continue; }
        if (strncmp(&raw[i], "(TM)", 4) == 0) { i += 3; continue; }
        if (strncmp(&raw[i], " CPU", 4) == 0) { break; }
        if (raw[i] == '@') { break; }
        if (j > 0 && clean[j - 1] == ' ' && raw[i] == ' ') continue;
        clean[j++] = raw[i];
    }
    while (j > 0 && clean[j - 1] == ' ') j--;
    clean[j] = '\0';
    if (clean[0] == '\0') {
        snprintf(out, out_size, "CPU");
    } else {
        snprintf(out, out_size, "%s", clean);
    }
}

static void init_cpu_meta(SysMeta *meta) {
    snprintf(meta->cpu_model, sizeof(meta->cpu_model), "CPU");
    long nproc = sysconf(_SC_NPROCESSORS_ONLN);
    meta->cpu_cores = (nproc > 0) ? (int)nproc : 1;

    FILE *f = fopen("/proc/cpuinfo", "r");
    if (f) {
        char line[512];
        while (fgets(line, sizeof(line), f)) {
            if (strncmp(line, "model name", 10) == 0) {
                char *colon = strchr(line, ':');
                if (colon) {
                    colon++;
                    while (*colon == ' ' || *colon == '\t') colon++;
                    size_t len = strlen(colon);
                    while (len > 0 && (colon[len - 1] == '\n' || colon[len - 1] == '\r')) {
                        colon[--len] = '\0';
                    }
                    shorten_cpu_model(colon, meta->cpu_model, sizeof(meta->cpu_model));
                    break;
                }
            }
        }
        fclose(f);
    }

    find_hwmon_sensor("coretemp", meta->cpu_temp_path, sizeof(meta->cpu_temp_path));
    if (meta->cpu_temp_path[0] == '\0') {
        find_hwmon_sensor("k10temp", meta->cpu_temp_path, sizeof(meta->cpu_temp_path));
    }
    if (meta->cpu_temp_path[0] == '\0') {
        find_hwmon_sensor("acpitz", meta->cpu_temp_path, sizeof(meta->cpu_temp_path));
    }
}

static bool find_executable_in_path(const char *bin_name, char *out, size_t out_size) {
    if (!bin_name || !out || out_size == 0) return false;
    out[0] = '\0';

    const char *common_dirs[] = {"/usr/bin", "/bin", "/usr/local/bin", "/sbin", "/usr/sbin"};
    for (size_t i = 0; i < sizeof(common_dirs) / sizeof(common_dirs[0]); i++) {
        char candidate[512];
        int n = snprintf(candidate, sizeof(candidate), "%s/%.64s", common_dirs[i], bin_name);
        if (n > 0 && (size_t)n < sizeof(candidate) && (size_t)n < out_size && access(candidate, X_OK) == 0) {
            memcpy(out, candidate, (size_t)n + 1);
            return true;
        }
    }

    const char *path_env = getenv("PATH");
    if (!path_env || path_env[0] == '\0') return false;

    char path_copy[2048];
    snprintf(path_copy, sizeof(path_copy), "%.2047s", path_env);
    char *saveptr = NULL;
    for (char *dir = strtok_r(path_copy, ":", &saveptr); dir != NULL; dir = strtok_r(NULL, ":", &saveptr)) {
        if (dir[0] == '\0') continue;
        char candidate[512];
        int n = snprintf(candidate, sizeof(candidate), "%.400s/%.64s", dir, bin_name);
        if (n > 0 && (size_t)n < sizeof(candidate) && (size_t)n < out_size && access(candidate, X_OK) == 0) {
            memcpy(out, candidate, (size_t)n + 1);
            return true;
        }
    }
    return false;
}

static bool read_nvidia_proc_model(char *out, size_t out_size) {
    if (!out || out_size == 0) return false;
    DIR *d = opendir("/proc/driver/nvidia/gpus");
    if (!d) return false;
    bool found = false;
    struct dirent *ent;
    while ((ent = readdir(d)) != NULL) {
        if (ent->d_name[0] == '.') continue;
        char info_path[512];
        if (snprintf(info_path, sizeof(info_path), "/proc/driver/nvidia/gpus/%.64s/information", ent->d_name) >= (int)sizeof(info_path)) {
            continue;
        }
        FILE *f = fopen(info_path, "r");
        if (!f) continue;
        char line[256];
        while (fgets(line, sizeof(line), f)) {
            if (strncmp(line, "Model:", 6) == 0) {
                const char *val = line + 6;
                while (*val == ' ' || *val == '\t') val++;
                char buf[128];
                snprintf(buf, sizeof(buf), "%.127s", val);
                size_t len = strlen(buf);
                while (len > 0 && (buf[len - 1] == '\n' || buf[len - 1] == '\r' || buf[len - 1] == ' ')) {
                    buf[--len] = '\0';
                }
                if (buf[0] != '\0') {
                    snprintf(out, out_size, "%s", buf);
                    found = true;
                    break;
                }
            }
        }
        fclose(f);
        if (found) break;
    }
    closedir(d);
    return found;
}

static void find_amd_hwmon_freq(const char *card_dir, char *out_path, size_t out_size) {
    out_path[0] = '\0';
    if (!card_dir || card_dir[0] == '\0') return;
    char hwmon_base[512];
    if (snprintf(hwmon_base, sizeof(hwmon_base), "%.255s/device/hwmon", card_dir) >= (int)sizeof(hwmon_base)) return;
    DIR *d = opendir(hwmon_base);
    if (!d) return;
    struct dirent *ent;
    while ((ent = readdir(d)) != NULL) {
        if (ent->d_name[0] == '.') continue;
        char candidate[512];
        if (snprintf(candidate, sizeof(candidate), "%.320s/%.64s/freq1_input", hwmon_base, ent->d_name) < (int)sizeof(candidate)) {
            if (access(candidate, R_OK) == 0) {
                snprintf(out_path, out_size, "%s", candidate);
                break;
            }
        }
    }
    closedir(d);
}

static void cleanup_nvml(SysNvml *nv) {
    if (!nv) return;
    if (nv->initialized && nv->shutdown_fn) {
        nv->shutdown_fn();
    }
    nv->initialized = false;
    nv->device = NULL;
    if (nv->handle) {
        dlclose(nv->handle);
        nv->handle = NULL;
    }
}

static bool init_nvml(SysNvml *nv) {
    if (!nv) return false;
    if (nv->initialized && nv->device) return true;

    const char *candidates[] = {
        "libnvidia-ml.so.1",
        "/usr/lib/x86_64-linux-gnu/libnvidia-ml.so.1",
        "/usr/lib64/libnvidia-ml.so.1",
        "libnvidia-ml.so"
    };
    void *h = NULL;
    for (size_t i = 0; i < sizeof(candidates) / sizeof(candidates[0]); i++) {
        h = dlopen(candidates[i], RTLD_LAZY);
        if (h) break;
    }
    if (!h) return false;

    nv->handle = h;
    nv->init_fn = (fn_nvmlInit)dlsym(h, "nvmlInit_v2");
    if (!nv->init_fn) nv->init_fn = (fn_nvmlInit)dlsym(h, "nvmlInit");
    nv->shutdown_fn = (fn_nvmlShutdown)dlsym(h, "nvmlShutdown");
    nv->get_handle_fn = (fn_nvmlDeviceGetHandleByIndex)dlsym(h, "nvmlDeviceGetHandleByIndex_v2");
    if (!nv->get_handle_fn) nv->get_handle_fn = (fn_nvmlDeviceGetHandleByIndex)dlsym(h, "nvmlDeviceGetHandleByIndex");
    nv->get_name_fn = (fn_nvmlDeviceGetName)dlsym(h, "nvmlDeviceGetName");
    nv->get_util_fn = (fn_nvmlDeviceGetUtilizationRates)dlsym(h, "nvmlDeviceGetUtilizationRates");
    nv->get_clock_fn = (fn_nvmlDeviceGetClockInfo)dlsym(h, "nvmlDeviceGetClockInfo");
    nv->get_max_clock_fn = (fn_nvmlDeviceGetMaxClockInfo)dlsym(h, "nvmlDeviceGetMaxClockInfo");

    if (!nv->init_fn || !nv->get_handle_fn || !nv->get_util_fn) {
        cleanup_nvml(nv);
        return false;
    }
    if (nv->init_fn() != QS_NVML_SUCCESS) {
        cleanup_nvml(nv);
        return false;
    }
    nv->initialized = true;
    if (nv->get_handle_fn(0, &nv->device) != QS_NVML_SUCCESS || !nv->device) {
        cleanup_nvml(nv);
        return false;
    }
    return true;
}

static void refresh_gpu_paths_and_status(SysMeta *meta) {
    if (!meta || !meta->gpu_detected) return;

    meta->gpu_missing_tools = false;
    meta->gpu_missing_reason[0] = '\0';
    meta->gpu_install_pkgs[0] = '\0';

    if (strcmp(meta->gpu_vendor, "nvidia") == 0) {
        meta->gpu_has_driver = (access("/proc/driver/nvidia/version", R_OK) == 0);
        if (meta->gpu_has_driver && strcmp(meta->gpu_name, "NVIDIA GPU") == 0) {
            read_nvidia_proc_model(meta->gpu_name, sizeof(meta->gpu_name));
        }
        bool has_nvml = meta->gpu_has_driver && init_nvml(&meta->nvml);
        if (has_nvml && meta->nvml.get_name_fn) {
            char nv_name[128] = "";
            if (meta->nvml.get_name_fn(meta->nvml.device, nv_name, sizeof(nv_name)) == QS_NVML_SUCCESS && nv_name[0] != '\0') {
                snprintf(meta->gpu_name, sizeof(meta->gpu_name), "%.127s", nv_name);
            }
        }
        find_executable_in_path("nvidia-smi", meta->gpu_nvidia_smi_path, sizeof(meta->gpu_nvidia_smi_path));
        if (!meta->gpu_has_driver) {
            meta->gpu_missing_tools = true;
            snprintf(meta->gpu_missing_reason, sizeof(meta->gpu_missing_reason), "nvidia-driver");
            snprintf(meta->gpu_install_pkgs, sizeof(meta->gpu_install_pkgs), "nvidia-driver nvidia-settings libnvidia-ml1 nvidia-smi");
        } else if (!has_nvml && meta->gpu_nvidia_smi_path[0] == '\0') {
            meta->gpu_missing_tools = true;
            snprintf(meta->gpu_missing_reason, sizeof(meta->gpu_missing_reason), "libnvidia-ml1");
            snprintf(meta->gpu_install_pkgs, sizeof(meta->gpu_install_pkgs), "libnvidia-ml1 nvidia-smi");
        }
        return;
    }

    if (strcmp(meta->gpu_vendor, "amd") == 0) {
        if (meta->gpu_card_dir[0] != '\0') {
            char candidate[512];
            if (snprintf(candidate, sizeof(candidate), "%.255s/device/gpu_busy_percent", meta->gpu_card_dir) < (int)sizeof(candidate)) {
                if (access(candidate, R_OK) == 0) {
                    snprintf(meta->gpu_busy_path, sizeof(meta->gpu_busy_path), "%s", candidate);
                }
            }
            if (snprintf(candidate, sizeof(candidate), "%.255s/device/pp_dpm_sclk", meta->gpu_card_dir) < (int)sizeof(candidate)) {
                if (access(candidate, R_OK) == 0) {
                    snprintf(meta->gpu_amd_sclk_path, sizeof(meta->gpu_amd_sclk_path), "%s", candidate);
                }
            }
            find_amd_hwmon_freq(meta->gpu_card_dir, meta->gpu_amd_hwmon_freq_path, sizeof(meta->gpu_amd_hwmon_freq_path));
        }
        meta->gpu_has_driver = (meta->gpu_busy_path[0] != '\0');
        if (!meta->gpu_has_driver) {
            meta->gpu_missing_tools = true;
            snprintf(meta->gpu_missing_reason, sizeof(meta->gpu_missing_reason), "amdgpu-firmware");
            snprintf(meta->gpu_install_pkgs, sizeof(meta->gpu_install_pkgs), "firmware-amd-graphics mesa-vulkan-drivers mesa-va-drivers radeontop");
        }
        return;
    }

    if (strcmp(meta->gpu_vendor, "intel") == 0) {
        if (meta->gpu_card_dir[0] != '\0') {
            char candidate[512];
            /* i915 driver sysfs */
            if (snprintf(candidate, sizeof(candidate), "%.255s/gt/gt0/rc6_residency_ms", meta->gpu_card_dir) < (int)sizeof(candidate)) {
                if (access(candidate, R_OK) == 0) {
                    snprintf(meta->gpu_rc6_path, sizeof(meta->gpu_rc6_path), "%s", candidate);
                    snprintf(meta->gpu_act_freq_path, sizeof(meta->gpu_act_freq_path), "%.255s/gt_act_freq_mhz", meta->gpu_card_dir);
                    if (access(meta->gpu_act_freq_path, R_OK) != 0) {
                        snprintf(meta->gpu_act_freq_path, sizeof(meta->gpu_act_freq_path), "%.255s/gt_cur_freq_mhz", meta->gpu_card_dir);
                    }
                    snprintf(meta->gpu_max_freq_path, sizeof(meta->gpu_max_freq_path), "%.255s/gt_RP0_freq_mhz", meta->gpu_card_dir);
                }
            }
            /* xe driver sysfs (Intel Arc / Core Ultra) */
            if (meta->gpu_rc6_path[0] == '\0') {
                if (snprintf(candidate, sizeof(candidate), "%.255s/device/tile0/gt0/gtidle/idle_residency_ms", meta->gpu_card_dir) < (int)sizeof(candidate)) {
                    if (access(candidate, R_OK) == 0) {
                        snprintf(meta->gpu_rc6_path, sizeof(meta->gpu_rc6_path), "%s", candidate);
                        snprintf(meta->gpu_act_freq_path, sizeof(meta->gpu_act_freq_path), "%.255s/device/tile0/gt0/freq0/act_freq", meta->gpu_card_dir);
                        if (access(meta->gpu_act_freq_path, R_OK) != 0) {
                            snprintf(meta->gpu_act_freq_path, sizeof(meta->gpu_act_freq_path), "%.255s/device/tile0/gt0/freq0/cur_freq", meta->gpu_card_dir);
                        }
                        snprintf(meta->gpu_max_freq_path, sizeof(meta->gpu_max_freq_path), "%.255s/device/tile0/gt0/freq0/max_freq", meta->gpu_card_dir);
                    }
                }
            }
        }
        meta->gpu_has_driver = (meta->gpu_rc6_path[0] != '\0');
        if (!meta->gpu_has_driver) {
            meta->gpu_missing_tools = true;
            snprintf(meta->gpu_missing_reason, sizeof(meta->gpu_missing_reason), "intel-drm");
            snprintf(meta->gpu_install_pkgs, sizeof(meta->gpu_install_pkgs), "firmware-intel-graphics intel-media-va-driver mesa-vulkan-drivers intel-gpu-tools");
        }
    }
}

static void init_gpu_meta(SysMeta *meta) {
    snprintf(meta->gpu_name, sizeof(meta->gpu_name), "GPU");
    snprintf(meta->gpu_vendor, sizeof(meta->gpu_vendor), "none");
    meta->gpu_vendor_id[0] = '\0';
    meta->gpu_detected = false;
    meta->gpu_has_driver = false;
    meta->gpu_missing_tools = false;
    meta->gpu_missing_reason[0] = '\0';
    meta->gpu_install_pkgs[0] = '\0';
    meta->gpu_card_dir[0] = '\0';
    meta->gpu_nvidia_smi_path[0] = '\0';
    meta->gpu_rc6_path[0] = '\0';
    meta->gpu_act_freq_path[0] = '\0';
    meta->gpu_max_freq_path[0] = '\0';
    meta->gpu_busy_path[0] = '\0';
    meta->gpu_amd_sclk_path[0] = '\0';
    meta->gpu_amd_hwmon_freq_path[0] = '\0';

    char best_vendor[64] = "";
    char best_device[64] = "";
    char best_card[256] = "";
    int best_score = 0;

    DIR *d = opendir("/sys/class/drm");
    if (d) {
        struct dirent *ent;
        char candidate[512];
        char vendor[64];
        char device[64];

        while ((ent = readdir(d)) != NULL) {
            if (strncmp(ent->d_name, "card", 4) != 0) continue;
            if (strchr(ent->d_name, '-') != NULL) continue;

            vendor[0] = '\0';
            device[0] = '\0';
            snprintf(candidate, sizeof(candidate), "/sys/class/drm/%.32s/device/vendor", ent->d_name);
            if (!read_first_line(candidate, vendor, sizeof(vendor))) continue;
            snprintf(candidate, sizeof(candidate), "/sys/class/drm/%.32s/device/device", ent->d_name);
            read_first_line(candidate, device, sizeof(device));

            int score = 0;
            if (strcmp(vendor, "0x10de") == 0) score = 30;
            else if (strcmp(vendor, "0x1002") == 0) score = 20;
            else if (strcmp(vendor, "0x8086") == 0) score = 10;

            if (score > best_score) {
                best_score = score;
                snprintf(best_vendor, sizeof(best_vendor), "%s", vendor);
                snprintf(best_device, sizeof(best_device), "%s", device);
                snprintf(best_card, sizeof(best_card), "/sys/class/drm/%.32s", ent->d_name);
            }
        }
        closedir(d);
    }

    /* Fallback via PCI bus if DRM node is absent (e.g. missing driver/nomodeset) */
    if (best_score == 0) {
        DIR *pci = opendir("/sys/bus/pci/devices");
        if (pci) {
            struct dirent *ent;
            char candidate[512];
            char class_buf[64];
            char vendor[64];
            char device[64];

            while ((ent = readdir(pci)) != NULL) {
                if (ent->d_name[0] == '.') continue;
                class_buf[0] = '\0';
                snprintf(candidate, sizeof(candidate), "/sys/bus/pci/devices/%.64s/class", ent->d_name);
                if (!read_first_line(candidate, class_buf, sizeof(class_buf))) continue;
                if (strncmp(class_buf, "0x0300", 6) != 0 && strncmp(class_buf, "0x0302", 6) != 0) continue;

                vendor[0] = '\0';
                device[0] = '\0';
                snprintf(candidate, sizeof(candidate), "/sys/bus/pci/devices/%.64s/vendor", ent->d_name);
                if (!read_first_line(candidate, vendor, sizeof(vendor))) continue;
                snprintf(candidate, sizeof(candidate), "/sys/bus/pci/devices/%.64s/device", ent->d_name);
                read_first_line(candidate, device, sizeof(device));

                int score = 0;
                if (strcmp(vendor, "0x10de") == 0) score = 30;
                else if (strcmp(vendor, "0x1002") == 0) score = 20;
                else if (strcmp(vendor, "0x8086") == 0) score = 10;

                if (score > best_score) {
                    best_score = score;
                    snprintf(best_vendor, sizeof(best_vendor), "%s", vendor);
                    snprintf(best_device, sizeof(best_device), "%s", device);
                }
            }
            closedir(pci);
        }
    }

    if (best_score == 0) return;

    meta->gpu_detected = true;
    snprintf(meta->gpu_vendor_id, sizeof(meta->gpu_vendor_id), "%.15s", best_vendor);
    snprintf(meta->gpu_card_dir, sizeof(meta->gpu_card_dir), "%s", best_card);

    if (strcmp(best_vendor, "0x10de") == 0) {
        snprintf(meta->gpu_vendor, sizeof(meta->gpu_vendor), "nvidia");
        snprintf(meta->gpu_name, sizeof(meta->gpu_name), "NVIDIA GPU");
    } else if (strcmp(best_vendor, "0x1002") == 0) {
        snprintf(meta->gpu_vendor, sizeof(meta->gpu_vendor), "amd");
        snprintf(meta->gpu_name, sizeof(meta->gpu_name), "AMD Radeon");
    } else if (strcmp(best_vendor, "0x8086") == 0) {
        snprintf(meta->gpu_vendor, sizeof(meta->gpu_vendor), "intel");
        if (strcmp(best_device, "0x5917") == 0 || strcmp(best_device, "0x5916") == 0) {
            snprintf(meta->gpu_name, sizeof(meta->gpu_name), "Intel UHD 620");
        } else {
            snprintf(meta->gpu_name, sizeof(meta->gpu_name), "Intel Graphics");
        }
    }

    refresh_gpu_paths_and_status(meta);
}

static void read_nvidia_smi_metrics(SysMeta *meta, double *pct_out, uint64_t *freq_out, uint64_t *max_freq_out) {
    if (!meta || meta->gpu_nvidia_smi_path[0] == '\0') return;
    char cmd[512];
    int n = snprintf(cmd, sizeof(cmd),
                     "\"%.240s\" --query-gpu=name,utilization.gpu,clocks.current.graphics,clocks.max.graphics --format=csv,noheader,nounits 2>/dev/null",
                     meta->gpu_nvidia_smi_path);
    if (n <= 0 || (size_t)n >= sizeof(cmd)) return;

    FILE *p = popen(cmd, "r");
    if (!p) return;

    char line[512] = "";
    if (fgets(line, sizeof(line), p) != NULL) {
        char *saveptr = NULL;
        char *f_name = strtok_r(line, ",", &saveptr);
        char *f_util = strtok_r(NULL, ",", &saveptr);
        char *f_cur  = strtok_r(NULL, ",", &saveptr);
        char *f_max  = strtok_r(NULL, ",\r\n", &saveptr);

        if (f_name) {
            while (*f_name == ' ' || *f_name == '\t') f_name++;
            size_t len = strlen(f_name);
            while (len > 0 && isspace((unsigned char)f_name[len - 1])) f_name[--len] = '\0';
            if (f_name[0] != '\0') {
                snprintf(meta->gpu_name, sizeof(meta->gpu_name), "%.127s", f_name);
            }
        }
        if (f_util) {
            while (*f_util == ' ' || *f_util == '\t') f_util++;
            char *end = NULL;
            double v = strtod(f_util, &end);
            if (end != f_util) {
                if (v < 0.0) v = 0.0;
                if (v > 100.0) v = 100.0;
                *pct_out = v;
            }
        }
        if (f_cur) {
            while (*f_cur == ' ' || *f_cur == '\t') f_cur++;
            char *end = NULL;
            unsigned long long cur = strtoull(f_cur, &end, 10);
            if (end != f_cur) *freq_out = (uint64_t)cur;
        }
        if (f_max) {
            while (*f_max == ' ' || *f_max == '\t') f_max++;
            char *end = NULL;
            unsigned long long mx = strtoull(f_max, &end, 10);
            if (end != f_max) *max_freq_out = (uint64_t)mx;
        }
    }
    pclose(p);
}

static void read_amd_clock_metrics(const SysMeta *meta, uint64_t *freq_out, uint64_t *max_freq_out) {
    if (!meta) return;
    if (meta->gpu_amd_sclk_path[0] != '\0') {
        FILE *f = fopen(meta->gpu_amd_sclk_path, "r");
        if (f) {
            char line[128];
            while (fgets(line, sizeof(line), f)) {
                unsigned long mhz = 0;
                if (sscanf(line, "%*u: %lu", &mhz) == 1) {
                    if (mhz > *max_freq_out) *max_freq_out = (uint64_t)mhz;
                    if (strchr(line, '*') != NULL) {
                        *freq_out = (uint64_t)mhz;
                    }
                }
            }
            fclose(f);
        }
    }
    if (*freq_out == 0 && meta->gpu_amd_hwmon_freq_path[0] != '\0') {
        uint64_t hz = 0;
        if (read_u64_file(meta->gpu_amd_hwmon_freq_path, &hz)) {
            *freq_out = hz / 1000000ULL;
        }
    }
}

static void derive_base_block_dev(const char *part_name, char *base_out, size_t out_size) {
    snprintf(base_out, out_size, "%.63s", part_name);
    char check_path[512];
    snprintf(check_path, sizeof(check_path), "/sys/block/%.64s/queue/rotational", base_out);
    if (access(check_path, R_OK) == 0) return;

    size_t len = strlen(base_out);
    /* Handle nvme0n1p3 / mmcblk0p1 -> strip trailing p[0-9]+ */
    if ((strncmp(base_out, "nvme", 4) == 0 || strncmp(base_out, "mmcblk", 6) == 0) && len > 2) {
        size_t pos = len;
        while (pos > 0 && isdigit((unsigned char)base_out[pos - 1])) pos--;
        if (pos < len && pos > 0 && base_out[pos - 1] == 'p') {
            base_out[pos - 1] = '\0';
            return;
        }
    }
    /* Handle sda1 / vda2 / xvda1 -> strip trailing digits */
    while (len > 0 && isdigit((unsigned char)base_out[len - 1])) {
        base_out[--len] = '\0';
    }
}

static void init_disk_meta(SysMeta *meta) {
    snprintf(meta->disk_device, sizeof(meta->disk_device), "root");
    snprintf(meta->disk_base, sizeof(meta->disk_base), "root");
    snprintf(meta->disk_type, sizeof(meta->disk_type), "SSD");
    meta->disk_is_nvme = false;
    meta->disk_rotational = false;
    meta->disk_temp_path[0] = '\0';

    FILE *f = fopen("/proc/mounts", "r");
    char raw_dev[256] = "";
    if (f) {
        char dev[256], mnt[256], fstype[64], opts[256];
        while (fscanf(f, "%255s %255s %63s %255s %*d %*d\n", dev, mnt, fstype, opts) == 4) {
            if (strcmp(mnt, "/") == 0 && strncmp(dev, "/dev/", 5) == 0) {
                snprintf(raw_dev, sizeof(raw_dev), "%s", dev);
                break;
            }
        }
        fclose(f);
    }

    if (raw_dev[0] != '\0') {
        char resolved[PATH_MAX];
        const char *dev_path = raw_dev;
        if (realpath(raw_dev, resolved) != NULL) {
            dev_path = resolved;
        }
        const char *slash = strrchr(dev_path, '/');
        const char *short_dev = slash ? slash + 1 : dev_path;
        snprintf(meta->disk_device, sizeof(meta->disk_device), "%.63s", short_dev);
        derive_base_block_dev(meta->disk_device, meta->disk_base, sizeof(meta->disk_base));

        char rot_path[512];
        snprintf(rot_path, sizeof(rot_path), "/sys/block/%.64s/queue/rotational", meta->disk_base);
        uint64_t rot = 0;
        if (read_u64_file(rot_path, &rot)) {
            meta->disk_rotational = (rot != 0);
            if (meta->disk_rotational) {
                snprintf(meta->disk_type, sizeof(meta->disk_type), "HD");
            } else {
                snprintf(meta->disk_type, sizeof(meta->disk_type), "SSD");
            }
        }
        meta->disk_is_nvme = (strncmp(meta->disk_base, "nvme", 4) == 0);
        if (meta->disk_is_nvme) {
            find_hwmon_sensor("nvme", meta->disk_temp_path, sizeof(meta->disk_temp_path));
        }
    }
}

static bool read_cpu_stat(uint64_t *total_out, uint64_t *idle_out) {
    FILE *f = fopen("/proc/stat", "r");
    if (!f) return false;
    char line[512];
    bool ok = false;
    if (fgets(line, sizeof(line), f)) {
        uint64_t user = 0, nice = 0, sys = 0, idle = 0, iowait = 0, irq = 0, softirq = 0, steal = 0;
        int n = sscanf(line, "cpu %lu %lu %lu %lu %lu %lu %lu %lu",
                       &user, &nice, &sys, &idle, &iowait, &irq, &softirq, &steal);
        if (n >= 4) {
            *idle_out = idle + iowait;
            *total_out = user + nice + sys + idle + iowait + irq + softirq + steal;
            ok = true;
        }
    }
    fclose(f);
    return ok;
}

static bool read_disk_sectors(const char *base_dev, uint64_t *read_sec, uint64_t *write_sec) {
    if (!base_dev || strcmp(base_dev, "root") == 0) return false;
    FILE *f = fopen("/proc/diskstats", "r");
    if (!f) return false;
    char line[512];
    bool found = false;
    while (fgets(line, sizeof(line), f)) {
        char dev[64];
        uint64_t r_io = 0, r_merges = 0, r_sec = 0, r_ms = 0;
        uint64_t w_io = 0, w_merges = 0, w_sec = 0;
        if (sscanf(line, " %*u %*u %63s %lu %lu %lu %lu %lu %lu %lu",
                   dev, &r_io, &r_merges, &r_sec, &r_ms, &w_io, &w_merges, &w_sec) == 8) {
            if (strcmp(dev, base_dev) == 0) {
                *read_sec = r_sec;
                *write_sec = w_sec;
                found = true;
                break;
            }
        }
    }
    fclose(f);
    return found;
}

static void take_sample(const SysMeta *meta, SysSample *s) {
    memset(s, 0, sizeof(*s));
    s->timestamp_ms = monotonic_ms();
    read_cpu_stat(&s->cpu_total, &s->cpu_idle);

    if (meta->gpu_rc6_path[0] != '\0') {
        s->gpu_rc6_valid = read_u64_file(meta->gpu_rc6_path, &s->gpu_rc6_ms);
    }
    s->disk_io_valid = read_disk_sectors(meta->disk_base, &s->disk_read_sectors, &s->disk_write_sectors);
}

static double read_cpu_freq_ghz(void) {
    double sum_khz = 0.0;
    int count = 0;
    char path[128];
    for (int i = 0; i < 64; i++) {
        snprintf(path, sizeof(path), "/sys/devices/system/cpu/cpu%d/cpufreq/scaling_cur_freq", i);
        uint64_t khz = 0;
        if (read_u64_file(path, &khz)) {
            sum_khz += (double)khz;
            count++;
        } else if (i > 0) {
            break;
        }
    }
    if (count > 0) {
        return (sum_khz / (double)count) / 1000000.0;
    }

    FILE *f = fopen("/proc/cpuinfo", "r");
    if (f) {
        char line[256];
        double sum_mhz = 0.0;
        int m_cnt = 0;
        while (fgets(line, sizeof(line), f)) {
            double mhz = 0.0;
            if (sscanf(line, "cpu MHz : %lf", &mhz) == 1) {
                sum_mhz += mhz;
                m_cnt++;
            }
        }
        fclose(f);
        if (m_cnt > 0) return (sum_mhz / (double)m_cnt) / 1000.0;
    }
    return 0.0;
}

static void read_ram_metrics(double *pct, double *used_gb, double *total_gb,
                             double *swap_pct, double *swap_used_gb, double *swap_total_gb) {
    FILE *f = fopen("/proc/meminfo", "r");
    uint64_t mem_total_kb = 0, mem_avail_kb = 0, mem_free_kb = 0, buffers_kb = 0, cached_kb = 0;
    uint64_t swap_total_kb = 0, swap_free_kb = 0;
    bool has_avail = false;

    if (f) {
        char key[64];
        uint64_t val = 0;
        char line[256];
        while (fgets(line, sizeof(line), f)) {
            if (sscanf(line, "%63[^:]: %lu", key, &val) == 2) {
                if (strcmp(key, "MemTotal") == 0) mem_total_kb = val;
                else if (strcmp(key, "MemAvailable") == 0) { mem_avail_kb = val; has_avail = true; }
                else if (strcmp(key, "MemFree") == 0) mem_free_kb = val;
                else if (strcmp(key, "Buffers") == 0) buffers_kb = val;
                else if (strcmp(key, "Cached") == 0) cached_kb = val;
                else if (strcmp(key, "SwapTotal") == 0) swap_total_kb = val;
                else if (strcmp(key, "SwapFree") == 0) swap_free_kb = val;
            }
        }
        fclose(f);
    }

    if (!has_avail) {
        mem_avail_kb = mem_free_kb + buffers_kb + cached_kb;
    }
    if (mem_avail_kb > mem_total_kb) mem_avail_kb = mem_total_kb;
    uint64_t used_kb = mem_total_kb - mem_avail_kb;

    const double kb_per_gib = 1024.0 * 1024.0;
    *total_gb = (double)mem_total_kb / kb_per_gib;
    *used_gb = (double)used_kb / kb_per_gib;
    *pct = (mem_total_kb > 0) ? (100.0 * (double)used_kb / (double)mem_total_kb) : 0.0;

    if (swap_free_kb > swap_total_kb) swap_free_kb = swap_total_kb;
    uint64_t swap_used_kb = swap_total_kb - swap_free_kb;
    *swap_total_gb = (double)swap_total_kb / kb_per_gib;
    *swap_used_gb = (double)swap_used_kb / kb_per_gib;
    *swap_pct = (swap_total_kb > 0) ? (100.0 * (double)swap_used_kb / (double)swap_total_kb) : 0.0;
}

static double clamp_pct(double v) {
    if (v < 0.0) return 0.0;
    if (v > 100.0) return 100.0;
    return v;
}

static bool emit_json(SysMeta *meta, const SysSample *prev, const SysSample *curr) {
    if (meta->gpu_missing_tools) {
        refresh_gpu_paths_and_status(meta);
    }

    /* CPU % */
    double cpu_pct = 0.0;
    if (curr->cpu_total > prev->cpu_total) {
        uint64_t dt = curr->cpu_total - prev->cpu_total;
        uint64_t di = (curr->cpu_idle >= prev->cpu_idle) ? (curr->cpu_idle - prev->cpu_idle) : 0;
        if (dt > 0 && di <= dt) {
            cpu_pct = clamp_pct(100.0 * (double)(dt - di) / (double)dt);
        }
    }
    double cpu_freq_ghz = read_cpu_freq_ghz();
    double cpu_temp_c = 0.0;
    uint64_t millideg = 0;
    if (meta->cpu_temp_path[0] != '\0' && read_u64_file(meta->cpu_temp_path, &millideg)) {
        cpu_temp_c = (double)millideg / 1000.0;
    }

    /* GPU % & clock */
    double gpu_pct = 0.0;
    uint64_t gpu_freq = 0, gpu_max_freq = 0;
    uint64_t dt_ms = (curr->timestamp_ms > prev->timestamp_ms) ? (curr->timestamp_ms - prev->timestamp_ms) : 0;
    if (strcmp(meta->gpu_vendor, "nvidia") == 0) {
        bool nvml_ok = false;
        if (meta->nvml.initialized && meta->nvml.device && meta->nvml.get_util_fn) {
            nvmlUtilization_t util = {0, 0};
            if (meta->nvml.get_util_fn(meta->nvml.device, &util) == QS_NVML_SUCCESS) {
                gpu_pct = clamp_pct((double)util.gpu);
                nvml_ok = true;
            }
            if (meta->nvml.get_clock_fn) {
                unsigned int cur_mhz = 0;
                if (meta->nvml.get_clock_fn(meta->nvml.device, QS_NVML_CLOCK_GRAPHICS, &cur_mhz) == QS_NVML_SUCCESS) {
                    gpu_freq = (uint64_t)cur_mhz;
                }
            }
            if (meta->nvml.get_max_clock_fn) {
                unsigned int max_mhz = 0;
                if (meta->nvml.get_max_clock_fn(meta->nvml.device, QS_NVML_CLOCK_GRAPHICS, &max_mhz) == QS_NVML_SUCCESS) {
                    gpu_max_freq = (uint64_t)max_mhz;
                }
            }
        }
        if (!nvml_ok && meta->gpu_nvidia_smi_path[0] != '\0') {
            read_nvidia_smi_metrics(meta, &gpu_pct, &gpu_freq, &gpu_max_freq);
        }
    } else if (curr->gpu_rc6_valid && prev->gpu_rc6_valid && dt_ms > 0 && curr->gpu_rc6_ms >= prev->gpu_rc6_ms) {
        uint64_t d_rc6 = curr->gpu_rc6_ms - prev->gpu_rc6_ms;
        double idle_ratio = (double)d_rc6 / (double)dt_ms;
        gpu_pct = clamp_pct((1.0 - idle_ratio) * 100.0);
        if (meta->gpu_act_freq_path[0] != '\0') read_u64_file(meta->gpu_act_freq_path, &gpu_freq);
        if (meta->gpu_max_freq_path[0] != '\0') read_u64_file(meta->gpu_max_freq_path, &gpu_max_freq);
    } else if (meta->gpu_busy_path[0] != '\0') {
        uint64_t busy = 0;
        if (read_u64_file(meta->gpu_busy_path, &busy)) {
            gpu_pct = clamp_pct((double)busy);
        }
        read_amd_clock_metrics(meta, &gpu_freq, &gpu_max_freq);
    }

    /* RAM */
    double ram_pct = 0.0, ram_used_gb = 0.0, ram_total_gb = 0.0;
    double swap_pct = 0.0, swap_used_gb = 0.0, swap_total_gb = 0.0;
    read_ram_metrics(&ram_pct, &ram_used_gb, &ram_total_gb, &swap_pct, &swap_used_gb, &swap_total_gb);

    /* Disk */
    double disk_pct = 0.0, disk_used_gb = 0.0, disk_total_gb = 0.0;
    struct statvfs st;
    if (statvfs("/", &st) == 0 && st.f_blocks > 0) {
        double frsize = (double)(st.f_frsize ? st.f_frsize : st.f_bsize);
        double gib = 1024.0 * 1024.0 * 1024.0;
        uint64_t used_blk = (st.f_blocks >= st.f_bfree) ? (st.f_blocks - st.f_bfree) : 0;
        uint64_t nonroot_tot_blk = used_blk + st.f_bavail;
        disk_total_gb = ((double)st.f_blocks * frsize) / gib;
        disk_used_gb = ((double)used_blk * frsize) / gib;
        if (nonroot_tot_blk > 0) {
            disk_pct = clamp_pct(100.0 * (double)used_blk / (double)nonroot_tot_blk);
        } else {
            disk_pct = clamp_pct(100.0 * (double)used_blk / (double)st.f_blocks);
        }
    }
    double disk_temp_c = 0.0;
    if (meta->disk_temp_path[0] != '\0' && read_u64_file(meta->disk_temp_path, &millideg)) {
        disk_temp_c = (double)millideg / 1000.0;
    }
    double read_mbps = 0.0, write_mbps = 0.0;
    if (curr->disk_io_valid && prev->disk_io_valid && dt_ms > 0) {
        double secs = (double)dt_ms / 1000.0;
        if (curr->disk_read_sectors >= prev->disk_read_sectors) {
            read_mbps = (((double)(curr->disk_read_sectors - prev->disk_read_sectors)) * 512.0) / (1024.0 * 1024.0 * secs);
        }
        if (curr->disk_write_sectors >= prev->disk_write_sectors) {
            write_mbps = (((double)(curr->disk_write_sectors - prev->disk_write_sectors)) * 512.0) / (1024.0 * 1024.0 * secs);
        }
    }

    time_t now_ts = time(NULL);
    printf("{\"ts\":%ld,"
           "\"cpu\":{\"pct\":%.1f,\"freqGhz\":%.2f,\"tempC\":%.1f,\"cores\":%d,\"model\":",
           (long)now_ts, cpu_pct, cpu_freq_ghz, cpu_temp_c, meta->cpu_cores);
    print_json_str(meta->cpu_model);

    printf("},\"gpu\":{\"pct\":%.1f,\"freqMhz\":%llu,\"maxFreqMhz\":%llu,\"name\":",
           gpu_pct, (unsigned long long)gpu_freq, (unsigned long long)gpu_max_freq);
    print_json_str(meta->gpu_name);
    printf(",\"vendor\":");
    print_json_str(meta->gpu_vendor);
    printf(",\"vendorId\":");
    print_json_str(meta->gpu_vendor_id);
    printf(",\"hasDriver\":%s,\"missingTools\":%s,\"missingReason\":",
           meta->gpu_has_driver ? "true" : "false",
           meta->gpu_missing_tools ? "true" : "false");
    print_json_str(meta->gpu_missing_reason);
    printf(",\"installPackages\":");
    print_json_str(meta->gpu_install_pkgs);

    printf("},\"ram\":{\"pct\":%.1f,\"usedGb\":%.2f,\"totalGb\":%.2f,"
           "\"swapPct\":%.1f,\"swapUsedGb\":%.2f,\"swapTotalGb\":%.2f},"
           "\"disk\":{\"type\":",
           ram_pct, ram_used_gb, ram_total_gb, swap_pct, swap_used_gb, swap_total_gb);
    print_json_str(meta->disk_type);

    printf(",\"isNvme\":%s,\"rotational\":%s,\"device\":",
           meta->disk_is_nvme ? "true" : "false",
           meta->disk_rotational ? "true" : "false");
    print_json_str(meta->disk_device);

    printf(",\"baseDevice\":");
    print_json_str(meta->disk_base);

    printf(",\"mount\":\"/\",\"pct\":%.1f,\"usedGb\":%.1f,\"totalGb\":%.1f,"
           "\"tempC\":%.1f,\"readMbps\":%.2f,\"writeMbps\":%.2f}}\n",
           disk_pct, disk_used_gb, disk_total_gb, disk_temp_c, read_mbps, write_mbps);

    if (fflush(stdout) != 0 || ferror(stdout)) {
        return false;
    }
    return true;
}

int main(int argc, char **argv) {
    signal(SIGPIPE, SIG_IGN);

    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = handle_signal;
    sigemptyset(&sa.sa_mask);
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);

    bool watch_mode = false;
    int interval_ms = 1000;

    if (argc >= 2) {
        if (strcmp(argv[1], "watch") == 0) {
            watch_mode = true;
            if (argc >= 3) {
                long parsed = strtol(argv[2], NULL, 10);
                if (parsed >= 250 && parsed <= 10000) {
                    interval_ms = (int)parsed;
                }
            }
        } else if (strcmp(argv[1], "status") == 0) {
            watch_mode = false;
        } else {
            fprintf(stderr, "Usage: %s [status|watch [interval_ms]]\n", argv[0]);
            return 1;
        }
    }

    SysMeta meta;
    memset(&meta, 0, sizeof(meta));
    init_cpu_meta(&meta);
    init_gpu_meta(&meta);
    init_disk_meta(&meta);

    SysSample s1, s2;
    take_sample(&meta, &s1);
    sleep_interruptible_ms(140);
    if (!g_keep_running) return 0;
    take_sample(&meta, &s2);

    if (!emit_json(&meta, &s1, &s2)) {
        cleanup_nvml(&meta.nvml);
        return 0;
    }

    if (!watch_mode) {
        cleanup_nvml(&meta.nvml);
        return 0;
    }

    SysSample prev = s2;
    while (g_keep_running) {
        sleep_interruptible_ms(interval_ms);
        if (!g_keep_running) break;

        SysSample curr;
        take_sample(&meta, &curr);
        if (!emit_json(&meta, &prev, &curr)) {
            break;
        }
        prev = curr;
    }

    cleanup_nvml(&meta.nvml);
    return 0;
}
