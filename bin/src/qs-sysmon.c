#define _POSIX_C_SOURCE 200809L
#define _DEFAULT_SOURCE

#include <ctype.h>
#include <dirent.h>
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

typedef struct {
    char cpu_model[128];
    int cpu_cores;
    char cpu_temp_path[512];

    char gpu_name[128];
    char gpu_rc6_path[512];
    char gpu_act_freq_path[512];
    char gpu_max_freq_path[512];
    char gpu_busy_path[512]; /* Fallback for AMDGPU / drivers exposing gpu_busy_percent */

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

static void init_gpu_meta(SysMeta *meta) {
    snprintf(meta->gpu_name, sizeof(meta->gpu_name), "GPU");
    meta->gpu_rc6_path[0] = '\0';
    meta->gpu_act_freq_path[0] = '\0';
    meta->gpu_max_freq_path[0] = '\0';
    meta->gpu_busy_path[0] = '\0';

    DIR *d = opendir("/sys/class/drm");
    if (!d) return;
    struct dirent *ent;
    char candidate[512];
    char vendor[64];
    char device[64];

    while ((ent = readdir(d)) != NULL) {
        if (strncmp(ent->d_name, "card", 4) != 0) continue;
        if (strchr(ent->d_name, '-') != NULL) continue; /* skip connectors like card0-eDP-1 */

        snprintf(candidate, sizeof(candidate), "/sys/class/drm/%.32s/gt/gt0/rc6_residency_ms", ent->d_name);
        if (access(candidate, R_OK) == 0) {
            snprintf(meta->gpu_rc6_path, sizeof(meta->gpu_rc6_path), "%s", candidate);
            snprintf(meta->gpu_act_freq_path, sizeof(meta->gpu_act_freq_path), "/sys/class/drm/%.32s/gt_act_freq_mhz", ent->d_name);
            if (access(meta->gpu_act_freq_path, R_OK) != 0) {
                snprintf(meta->gpu_act_freq_path, sizeof(meta->gpu_act_freq_path), "/sys/class/drm/%.32s/gt_cur_freq_mhz", ent->d_name);
            }
            snprintf(meta->gpu_max_freq_path, sizeof(meta->gpu_max_freq_path), "/sys/class/drm/%.32s/gt_RP0_freq_mhz", ent->d_name);
        } else {
            snprintf(candidate, sizeof(candidate), "/sys/class/drm/%.32s/device/gpu_busy_percent", ent->d_name);
            if (access(candidate, R_OK) == 0) {
                snprintf(meta->gpu_busy_path, sizeof(meta->gpu_busy_path), "%s", candidate);
            } else {
                continue;
            }
        }

        vendor[0] = '\0';
        device[0] = '\0';
        snprintf(candidate, sizeof(candidate), "/sys/class/drm/%.32s/device/vendor", ent->d_name);
        read_first_line(candidate, vendor, sizeof(vendor));
        snprintf(candidate, sizeof(candidate), "/sys/class/drm/%.32s/device/device", ent->d_name);
        read_first_line(candidate, device, sizeof(device));

        if (strcmp(vendor, "0x8086") == 0) {
            if (strcmp(device, "0x5917") == 0 || strcmp(device, "0x5916") == 0) {
                snprintf(meta->gpu_name, sizeof(meta->gpu_name), "Intel UHD 620");
            } else {
                snprintf(meta->gpu_name, sizeof(meta->gpu_name), "Intel Graphics");
            }
        } else if (strcmp(vendor, "0x1002") == 0) {
            snprintf(meta->gpu_name, sizeof(meta->gpu_name), "AMD Radeon");
        } else if (strcmp(vendor, "0x10de") == 0) {
            snprintf(meta->gpu_name, sizeof(meta->gpu_name), "NVIDIA GPU");
        }
        break;
    }
    closedir(d);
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

static bool emit_json(const SysMeta *meta, const SysSample *prev, const SysSample *curr) {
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
    uint64_t dt_ms = (curr->timestamp_ms > prev->timestamp_ms) ? (curr->timestamp_ms - prev->timestamp_ms) : 0;
    if (curr->gpu_rc6_valid && prev->gpu_rc6_valid && dt_ms > 0 && curr->gpu_rc6_ms >= prev->gpu_rc6_ms) {
        uint64_t d_rc6 = curr->gpu_rc6_ms - prev->gpu_rc6_ms;
        double idle_ratio = (double)d_rc6 / (double)dt_ms;
        gpu_pct = clamp_pct((1.0 - idle_ratio) * 100.0);
    } else if (meta->gpu_busy_path[0] != '\0') {
        uint64_t busy = 0;
        if (read_u64_file(meta->gpu_busy_path, &busy)) {
            gpu_pct = clamp_pct((double)busy);
        }
    }
    uint64_t gpu_freq = 0, gpu_max_freq = 0;
    if (meta->gpu_act_freq_path[0] != '\0') read_u64_file(meta->gpu_act_freq_path, &gpu_freq);
    if (meta->gpu_max_freq_path[0] != '\0') read_u64_file(meta->gpu_max_freq_path, &gpu_max_freq);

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
        return 0;
    }

    if (!watch_mode) {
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

    return 0;
}
