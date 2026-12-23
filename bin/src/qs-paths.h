#ifndef QS_PATHS_H
#define QS_PATHS_H

#include <dirent.h>
#include <pwd.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static inline const char *qs_get_home(void) {
    static char cached_home[192] = {0};
    if (cached_home[0] != '\0') {
        return cached_home;
    }

    const char *env_home = getenv("HOME");
    if (env_home && env_home[0] == '/') {
        snprintf(cached_home, sizeof(cached_home), "%.190s", env_home);
        return cached_home;
    }

    struct passwd *pw = getpwuid(getuid());
    if (pw && pw->pw_dir && pw->pw_dir[0] == '/') {
        snprintf(cached_home, sizeof(cached_home), "%.190s", pw->pw_dir);
        return cached_home;
    }

    snprintf(cached_home, sizeof(cached_home), "/tmp");
    return cached_home;
}

static inline const char *qs_cache_dir(void) {
    static char dir[224] = {0};
    if (dir[0] == '\0') {
        snprintf(dir, sizeof(dir), "%.190s/.cache/quickshell", qs_get_home());
    }
    return dir;
}

static inline void qs_ensure_cache_dir(void) {
    char base_cache[224] = {0};
    snprintf(base_cache, sizeof(base_cache), "%.190s/.cache", qs_get_home());
    mkdir(base_cache, 0755);
    mkdir(qs_cache_dir(), 0755);
}

static inline char *qs_ring_slot(void) {
    static __thread char ring[16][512];
    static __thread unsigned int idx = 0;
    char *slot = ring[idx & 15U];
    idx++;
    slot[0] = '\0';
    return slot;
}

static inline int qs_cache_path(char *buf, size_t sz, const char *rel) {
    if (!buf || sz == 0 || !rel) return -1;
    int n = snprintf(buf, sz, "%s/%s", qs_cache_dir(), rel);
    return (n > 0 && (size_t)n < sz) ? 0 : -1;
}

static inline const char *qs_cpath(const char *rel) {
    char *slot = qs_ring_slot();
    if (!rel || rel[0] == '\0') {
        snprintf(slot, 512, "%.223s", qs_cache_dir());
    } else {
        snprintf(slot, 512, "%.223s/%.200s", qs_cache_dir(), rel);
    }
    return slot;
}

static inline int qs_wal_path(char *buf, size_t sz, const char *rel) {
    if (!buf || sz == 0 || !rel) return -1;
    int n = snprintf(buf, sz, "%s/.cache/wal/%s", qs_get_home(), rel);
    return (n > 0 && (size_t)n < sz) ? 0 : -1;
}

static inline const char *qs_wal_cpath(const char *rel) {
    char *slot = qs_ring_slot();
    snprintf(slot, 512, "%.190s/.cache/wal/%.200s", qs_get_home(), rel ? rel : "");
    return slot;
}

static inline int qs_bin_path(char *buf, size_t sz, const char *name) {
    if (!buf || sz == 0 || !name) return -1;
    int n = snprintf(buf, sz, "%s/.local/bin/%s", qs_get_home(), name);
    return (n > 0 && (size_t)n < sz) ? 0 : -1;
}

static inline const char *qs_bin_cpath(const char *name) {
    char *slot = qs_ring_slot();
    snprintf(slot, 512, "%.190s/.local/bin/%.200s", qs_get_home(), name ? name : "");
    return slot;
}

static inline int qs_home_path(char *buf, size_t sz, const char *rel) {
    if (!buf || sz == 0 || !rel) return -1;
    int n = snprintf(buf, sz, "%s/%s", qs_get_home(), rel);
    return (n > 0 && (size_t)n < sz) ? 0 : -1;
}

static inline const char *qs_hpath(const char *rel) {
    char *slot = qs_ring_slot();
    snprintf(slot, 512, "%.190s/%.200s", qs_get_home(), rel ? rel : "");
    return slot;
}

static inline int qs_tool_cmd(char *buf, size_t sz, const char *name) {
    if (!buf || sz == 0 || !name) return -1;
    char local_bin[512] = {0};
    if (qs_bin_path(local_bin, sizeof(local_bin), name) == 0 && access(local_bin, X_OK) == 0) {
        int n = snprintf(buf, sz, "%s", local_bin);
        return (n > 0 && (size_t)n < sz) ? 0 : -1;
    }
    int n = snprintf(buf, sz, "%s", name);
    return (n > 0 && (size_t)n < sz) ? 0 : -1;
}

static inline const char *qs_tool_cpath(const char *name) {
    char *slot = qs_ring_slot();
    if (qs_tool_cmd(slot, 512, name ? name : "") != 0) {
        snprintf(slot, 512, "%.200s", name ? name : "");
    }
    return slot;
}

static inline int qs_find_backlight(char *name_out, size_t sz) {
    if (!name_out || sz == 0) return -1;
    name_out[0] = '\0';

    static const char *preferred[] = {
        "intel_backlight",
        "amdgpu_bl0",
        "amdgpu_bl1",
        "nvidia_0",
        "nvidia_wmi_ec_backlight",
        "acpi_video0",
        NULL
    };
    for (int i = 0; preferred[i] != NULL; i++) {
        char p[256] = {0};
        snprintf(p, sizeof(p), "/sys/class/backlight/%s/max_brightness", preferred[i]);
        if (access(p, R_OK) == 0) {
            snprintf(name_out, sz, "%.*s", (int)(sz - 1), preferred[i]);
            return 0;
        }
    }

    DIR *d = opendir("/sys/class/backlight");
    if (!d) return -1;
    struct dirent *ent = NULL;
    while ((ent = readdir(d)) != NULL) {
        if (ent->d_name[0] == '.') continue;
        char p[512] = {0};
        snprintf(p, sizeof(p), "/sys/class/backlight/%.200s/max_brightness", ent->d_name);
        if (access(p, R_OK) == 0) {
            snprintf(name_out, sz, "%.*s", (int)(sz - 1), ent->d_name);
            closedir(d);
            return 0;
        }
    }
    closedir(d);
    return -1;
}

static inline int qs_read_battery_power_uw(void) {
    DIR *d = opendir("/sys/class/power_supply");
    if (!d) return -1;
    struct dirent *ent = NULL;
    int total = 0;
    while ((ent = readdir(d)) != NULL) {
        if (strncmp(ent->d_name, "BAT", 3) != 0) continue;
        char p[512] = {0};
        snprintf(p, sizeof(p), "/sys/class/power_supply/%.200s/power_now", ent->d_name);
        FILE *f = fopen(p, "r");
        if (!f) continue;
        int v = 0;
        if (fscanf(f, "%d", &v) == 1 && v > 0) {
            total += v;
        }
        fclose(f);
    }
    closedir(d);
    return (total > 0) ? total : -1;
}

#endif /* QS_PATHS_H */
