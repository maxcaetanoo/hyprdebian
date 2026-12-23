#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <dirent.h>
#include <errno.h>
#include <signal.h>
#include <sys/types.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <ctype.h>
#include <systemd/sd-bus.h>
#include "qs-paths.h"

#define MAX_BT_DEVICES 64
#define CACHE_DIR (qs_cache_dir())
#define CACHE_FILE (qs_cpath("bluetooth_devices.cache"))

typedef struct {
    char mac[32];
    char name[128];
    char icon[64];
    int connected;
    int paired;
    int trusted;
    int battery; // -1 se indisponível
    int rssi;
} BtDevice;

static void trim(char *s) {
    if (!s) return;
    char *p = s;
    while (*p && isspace((unsigned char)*p)) p++;
    if (p != s) memmove(s, p, strlen(p) + 1);
    size_t len = strlen(s);
    while (len > 0 && isspace((unsigned char)s[len - 1])) {
        s[len - 1] = '\0';
        len--;
    }
}

static void escape_json_print(const char *s) {
    if (!s) return;
    for (const char *p = s; *p; p++) {
        if (*p == '"') printf("\\\"");
        else if (*p == '\\') printf("\\\\");
        else if (*p == '\n') printf("\\n");
        else if (*p == '\r') printf("\\r");
        else if (*p == '\t') printf("\\t");
        else putchar(*p);
    }
}

static void ensure_cache_dir(void) {
    qs_ensure_cache_dir();
}

static int get_rfkill_bluetooth(void) {
    DIR *d = opendir("/sys/class/rfkill");
    if (!d) return 1;
    struct dirent *ent;
    int state = 1;
    while ((ent = readdir(d)) != NULL) {
        if (ent->d_name[0] == '.') continue;
        char type_path[512], state_path[512];
        snprintf(type_path, sizeof(type_path), "/sys/class/rfkill/%s/type", ent->d_name);
        snprintf(state_path, sizeof(state_path), "/sys/class/rfkill/%s/state", ent->d_name);

        FILE *tf = fopen(type_path, "r");
        if (tf) {
            char type_buf[64] = {0};
            if (fgets(type_buf, sizeof(type_buf), tf)) {
                trim(type_buf);
                if (strcmp(type_buf, "bluetooth") == 0) {
                    FILE *sf = fopen(state_path, "r");
                    if (sf) {
                        int st = 1;
                        if (fscanf(sf, "%d", &st) == 1) {
                            if (st == 0) state = 0; // bloqueado/desligado
                        }
                        fclose(sf);
                    }
                }
            }
            fclose(tf);
        }
    }
    closedir(d);
    return state;
}

static void query_controller(int *powered, int *discovering, char *name, size_t name_size) {
    *powered = 0;
    *discovering = 0;
    if (name && name_size > 0) name[0] = '\0';

    if (get_rfkill_bluetooth() == 0) {
        return;
    }

    FILE *fp = popen("bluetoothctl show 2>/dev/null", "r");
    if (!fp) return;

    char line[256];
    int controller_found = 0;
    while (fgets(line, sizeof(line), fp)) {
        char *p = line;
        while (*p && isspace((unsigned char)*p)) p++;

        if (strncmp(p, "Controller ", 11) == 0) {
            controller_found = 1;
        } else if (strncmp(p, "Powered: yes", 12) == 0) {
            *powered = 1;
        } else if (strncmp(p, "Powered: no", 11) == 0) {
            *powered = 0;
        } else if (strncmp(p, "Discovering: yes", 16) == 0) {
            *discovering = 1;
        } else if (strncmp(p, "Discovering: no", 15) == 0) {
            *discovering = 0;
        } else if (strncmp(p, "Name: ", 6) == 0 && name && name_size > 0 && name[0] == '\0') {
            snprintf(name, name_size, "%s", p + 6);
            trim(name);
        }
    }
    pclose(fp);

    if (!controller_found) {
        *powered = 0;
    }
}

static int is_bluetooth_powered(void) {
    if (get_rfkill_bluetooth() == 0) return 0;

    sd_bus *bus = NULL;
    if (sd_bus_open_system(&bus) >= 0 && bus) {
        int val = 0;
        int r = sd_bus_get_property_trivial(bus, "org.bluez", "/org/bluez/hci0",
                                            "org.bluez.Adapter1", "Powered", NULL, 'b', &val);
        sd_bus_unref(bus);
        bus = NULL;
        if (r >= 0) {
            return val ? 1 : 0;
        }
    }

    int powered = 0;
    int discovering = 0;
    char name[64] = {0};
    query_controller(&powered, &discovering, name, sizeof(name));
    return powered;
}

static void auto_connect_paired(void) {
    if (!is_bluetooth_powered()) return;

    // 1. Verifica se já tem algum dispositivo conectado
    FILE *fp_conn = popen("bluetoothctl devices Connected 2>/dev/null", "r");
    if (fp_conn) {
        char line[256];
        int has_connected = 0;
        while (fgets(line, sizeof(line), fp_conn)) {
            if (strstr(line, "Device ")) {
                has_connected = 1;
                break;
            }
        }
        pclose(fp_conn);
        if (has_connected) return;
    }

    // 2. Coleta dispositivos pareados
    FILE *fp_paired = popen("bluetoothctl devices Paired 2>/dev/null", "r");
    if (!fp_paired) return;

    char macs[16][32];
    int count = 0;
    char line[256];
    while (fgets(line, sizeof(line), fp_paired) && count < 16) {
        char *p = line;
        while (*p && isspace((unsigned char)*p)) p++;
        if (strncmp(p, "Device ", 7) == 0) {
            char mac[32] = {0};
            if (sscanf(p + 7, "%31s", mac) == 1) {
                snprintf(macs[count++], sizeof(macs[0]), "%s", mac);
            }
        }
    }
    pclose(fp_paired);

    // 3. Tenta conectar aos pareados com timeout curto
    for (int i = 0; i < count; i++) {
        char cmd[256];
        snprintf(cmd, sizeof(cmd), "timeout 4 bluetoothctl connect %.32s 2>&1", macs[i]);
        FILE *cfp = popen(cmd, "r");
        int connected = 0;
        if (cfp) {
            char cline[256];
            while (fgets(cline, sizeof(cline), cfp)) {
                if (strstr(cline, "Connection successful") || strstr(cline, "Connected: yes")) {
                    connected = 1;
                }
            }
            pclose(cfp);
        }
        if (connected) {
            break;
        }
    }
}

static void trigger_auto_connect_background(void) {
    pid_t pid = fork();
    if (pid == 0) {
        setsid();
        int devnull = open("/dev/null", O_RDWR);
        if (devnull >= 0) {
            dup2(devnull, STDIN_FILENO);
            dup2(devnull, STDOUT_FILENO);
            dup2(devnull, STDERR_FILENO);
            close(devnull);
        }
        usleep(350000);
        auto_connect_paired();
        _exit(0);
    }
}

static void query_device_info(BtDevice *dev) {
    if (!dev || dev->mac[0] == '\0') return;

    char cmd[128];
    snprintf(cmd, sizeof(cmd), "bluetoothctl info %s 2>/dev/null", dev->mac);
    FILE *fp = popen(cmd, "r");
    if (!fp) return;

    char line[256];
    while (fgets(line, sizeof(line), fp)) {
        char *p = line;
        while (*p && isspace((unsigned char)*p)) p++;

        if (strncmp(p, "Name: ", 6) == 0 && (dev->name[0] == '\0' || strcmp(dev->name, dev->mac) == 0)) {
            snprintf(dev->name, sizeof(dev->name), "%s", p + 6);
            trim(dev->name);
        } else if (strncmp(p, "Alias: ", 7) == 0) {
            snprintf(dev->name, sizeof(dev->name), "%s", p + 7);
            trim(dev->name);
        } else if (strncmp(p, "Icon: ", 6) == 0) {
            snprintf(dev->icon, sizeof(dev->icon), "%s", p + 6);
            trim(dev->icon);
        } else if (strncmp(p, "Connected: yes", 14) == 0) {
            dev->connected = 1;
        } else if (strncmp(p, "Connected: no", 13) == 0) {
            dev->connected = 0;
        } else if (strncmp(p, "Paired: yes", 11) == 0) {
            dev->paired = 1;
        } else if (strncmp(p, "Paired: no", 10) == 0) {
            dev->paired = 0;
        } else if (strncmp(p, "Trusted: yes", 12) == 0) {
            dev->trusted = 1;
        } else if (strncmp(p, "Trusted: no", 11) == 0) {
            dev->trusted = 0;
        } else if (strncmp(p, "Battery Percentage:", 19) == 0) {
            char *paren = strchr(p, '(');
            if (paren) {
                dev->battery = atoi(paren + 1);
            } else {
                dev->battery = atoi(p + 19);
            }
        } else if (strncmp(p, "RSSI:", 5) == 0) {
            dev->rssi = atoi(p + 5);
        }
    }
    pclose(fp);
}

static int is_valid_device_name(const char *name) {
    if (!name) return 0;
    while (*name && isspace((unsigned char)*name)) name++;
    size_t len = strlen(name);
    if (len < 2) return 0;

    // Se o formato é exatamente XX-XX-XX-XX-XX-XX ou XX:XX:XX:XX:XX:XX
    if (len == 17 &&
        (name[2] == '-' || name[2] == ':') &&
        (name[5] == '-' || name[5] == ':') &&
        (name[8] == '-' || name[8] == ':') &&
        (name[11] == '-' || name[11] == ':') &&
        (name[14] == '-' || name[14] == ':')) {
        return 0;
    }

    // Verifica se possui pelo menos uma letra que não seja dígito hex (ex: g-z, G-Z)
    int has_non_hex_alpha = 0;
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)name[i];
        if (isalpha(c) && !isxdigit(c)) {
            has_non_hex_alpha = 1;
            break;
        }
    }

    // Se não tem nenhuma letra além de hex, e contém delimitadores de MAC, rejeita
    if (!has_non_hex_alpha && (strchr(name, '-') || strchr(name, ':') || strchr(name, '_'))) {
        return 0;
    }

    // Se é puramente hex com mais de 10 dígitos (ex: 4A42532D283A sem separador)
    int all_hex = 1;
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)name[i];
        if (!isxdigit(c) && c != '-' && c != ':' && c != '_') {
            all_hex = 0;
            break;
        }
    }
    if (all_hex && len >= 10 && !has_non_hex_alpha) {
        return 0;
    }

    return 1;
}

typedef struct {
    char mac[32];
    char name[128];
} CacheEntry;

static CacheEntry g_cache[MAX_BT_DEVICES];
static int g_cache_count = 0;

static void load_cache_lookup(void) {
    g_cache_count = 0;
    FILE *fp = fopen(CACHE_FILE, "r");
    if (!fp) return;

    char line[256];
    while (fgets(line, sizeof(line), fp) && g_cache_count < MAX_BT_DEVICES) {
        trim(line);
        if (line[0] == '\0' || line[0] == '#') continue;
        char mac[32] = {0};
        if (sscanf(line, "%31s", mac) == 1) {
            char *p = line + strlen(mac);
            while (*p && isspace((unsigned char)*p)) p++;
            if (is_valid_device_name(p)) {
                snprintf(g_cache[g_cache_count].mac, sizeof(g_cache[0].mac), "%s", mac);
                snprintf(g_cache[g_cache_count].name, sizeof(g_cache[0].name), "%s", p);
                g_cache_count++;
            }
        }
    }
    fclose(fp);
}

static const char *lookup_cache_name(const char *mac) {
    if (!mac) return NULL;
    for (int i = 0; i < g_cache_count; i++) {
        if (strcasecmp(g_cache[i].mac, mac) == 0) {
            return g_cache[i].name;
        }
    }
    return NULL;
}

static int add_device_unique(BtDevice *devices, int count, int max_devices, const char *mac, const char *name, int is_paired) {
    if (!mac || mac[0] == '\0') return count;

    // Se não for pareado e o nome for inválido (MAC ou beacon anônimo), rejeita
    if (!is_paired && !is_valid_device_name(name)) {
        const char *cached = lookup_cache_name(mac);
        if (cached && is_valid_device_name(cached)) {
            name = cached;
        } else {
            return count; // Ignora beacons com endereços MAC anônimos
        }
    }

    for (int i = 0; i < count; i++) {
        if (strcasecmp(devices[i].mac, mac) == 0) {
            if (name && name[0] != '\0' && (devices[i].name[0] == '\0' || strcmp(devices[i].name, devices[i].mac) == 0)) {
                snprintf(devices[i].name, sizeof(devices[i].name), "%s", name);
                trim(devices[i].name);
            }
            if (is_paired) devices[i].paired = 1;
            return count;
        }
    }
    if (count >= max_devices) return count;

    snprintf(devices[count].mac, sizeof(devices[count].mac), "%s", mac);
    if (name && name[0] != '\0') {
        snprintf(devices[count].name, sizeof(devices[count].name), "%s", name);
    } else {
        const char *cached = lookup_cache_name(mac);
        if (cached) {
            snprintf(devices[count].name, sizeof(devices[count].name), "%s", cached);
        } else {
            snprintf(devices[count].name, sizeof(devices[count].name), "%s", mac);
        }
    }
    trim(devices[count].name);
    snprintf(devices[count].icon, sizeof(devices[count].icon), "%s", "bluetooth");
    devices[count].connected = 0;
    devices[count].paired = is_paired;
    devices[count].trusted = 0;
    devices[count].battery = -1;
    devices[count].rssi = 0;
    return count + 1;
}

static void save_cache_devices(BtDevice *devices, int count) {
    ensure_cache_dir();
    // 1. Recarrega o cache existente para preservar dispositivos conhecidos com nomes válidos
    load_cache_lookup();

    // 2. Mescla os novos dispositivos com nomes válidos
    for (int i = 0; i < count; i++) {
        if (is_valid_device_name(devices[i].name)) {
            int found = 0;
            for (int j = 0; j < g_cache_count; j++) {
                if (strcasecmp(g_cache[j].mac, devices[i].mac) == 0) {
                    snprintf(g_cache[j].name, sizeof(g_cache[j].name), "%.127s", devices[i].name);
                    found = 1;
                    break;
                }
            }
            if (!found && g_cache_count < MAX_BT_DEVICES) {
                snprintf(g_cache[g_cache_count].mac, sizeof(g_cache[0].mac), "%.31s", devices[i].mac);
                snprintf(g_cache[g_cache_count].name, sizeof(g_cache[0].name), "%.127s", devices[i].name);
                g_cache_count++;
            }
        }
    }

    // 3. Grava de volta o cache mesclado (apenas dispositivos válidos)
    FILE *fp = fopen(CACHE_FILE, "w");
    if (!fp) return;

    for (int i = 0; i < g_cache_count; i++) {
        if (is_valid_device_name(g_cache[i].name)) {
            fprintf(fp, "%s %s\n", g_cache[i].mac, g_cache[i].name);
        }
    }
    fclose(fp);
}

static void remove_from_cache(const char *mac) {
    if (!mac) return;
    FILE *fp = fopen(CACHE_FILE, "r");
    if (!fp) return;

    char lines[MAX_BT_DEVICES][256];
    int line_count = 0;
    char buf[256];
    while (fgets(buf, sizeof(buf), fp) && line_count < MAX_BT_DEVICES) {
        trim(buf);
        if (strncasecmp(buf, mac, strlen(mac)) != 0) {
            snprintf(lines[line_count++], sizeof(lines[0]), "%s", buf);
        }
    }
    fclose(fp);

    fp = fopen(CACHE_FILE, "w");
    if (!fp) return;
    for (int i = 0; i < line_count; i++) {
        fprintf(fp, "%s\n", lines[i]);
    }
    fclose(fp);
}

static int collect_devices(BtDevice *devices, int max_devices) {
    // 1. Carrega nomes válidos do cache persistente
    load_cache_lookup();

    int count = 0;

    // 2. Carrega dispositivos com nomes válidos previamente conhecidos do cache
    for (int i = 0; i < g_cache_count; i++) {
        if (is_valid_device_name(g_cache[i].name)) {
            count = add_device_unique(devices, count, max_devices, g_cache[i].mac, g_cache[i].name, 0);
        }
    }

    // 3. Coleta dispositivos pareados (garantia BlueZ)
    FILE *fp_paired = popen("bluetoothctl devices Paired 2>/dev/null", "r");
    if (fp_paired) {
        char line[256];
        while (fgets(line, sizeof(line), fp_paired)) {
            char *p = line;
            while (*p && isspace((unsigned char)*p)) p++;
            if (strncmp(p, "Device ", 7) == 0) {
                char mac[32] = {0};
                if (sscanf(p + 7, "%31s", mac) == 1) {
                    char *name_start = p + 7 + strlen(mac);
                    while (*name_start && isspace((unsigned char)*name_start)) name_start++;
                    count = add_device_unique(devices, count, max_devices, mac, name_start, 1);
                }
            }
        }
        pclose(fp_paired);
    }

    // 4. Marca dispositivos conectados
    FILE *fp_conn = popen("bluetoothctl devices Connected 2>/dev/null", "r");
    if (fp_conn) {
        char line[256];
        while (fgets(line, sizeof(line), fp_conn)) {
            char *p = line;
            while (*p && isspace((unsigned char)*p)) p++;
            if (strncmp(p, "Device ", 7) == 0) {
                char mac[32] = {0};
                if (sscanf(p + 7, "%31s", mac) == 1) {
                    char *name_start = p + 7 + strlen(mac);
                    while (*name_start && isspace((unsigned char)*name_start)) name_start++;
                    count = add_device_unique(devices, count, max_devices, mac, name_start, 1);
                    for (int i = 0; i < count; i++) {
                        if (strcasecmp(devices[i].mac, mac) == 0) {
                            devices[i].connected = 1;
                            break;
                        }
                    }
                }
            }
        }
        pclose(fp_conn);
    }

    // 5. Consulta novos dispositivos disponíveis descobertos no BlueZ
    FILE *fp = popen("bluetoothctl devices 2>/dev/null", "r");
    if (fp) {
        char line[256];
        while (fgets(line, sizeof(line), fp)) {
            char *p = line;
            while (*p && isspace((unsigned char)*p)) p++;
            if (strncmp(p, "Device ", 7) == 0) {
                p += 7;
                char mac[32] = {0};
                if (sscanf(p, "%31s", mac) == 1) {
                    char *name_start = p + strlen(mac);
                    while (*name_start && isspace((unsigned char)*name_start)) name_start++;
                    count = add_device_unique(devices, count, max_devices, mac, name_start, 0);
                }
            }
        }
        pclose(fp);
    }

    // 6. Atualiza detalhes (ícone, bateria, alias) para pareados, conectados ou primeiros itens
    for (int i = 0; i < count; i++) {
        if (devices[i].paired || devices[i].connected || count <= 8) {
            query_device_info(&devices[i]);
        }
    }

    // 7. Atualiza o cache persistente com dispositivos de nome válido
    save_cache_devices(devices, count);

    return count;
}

// Snapshot completo do BlueZ via 1 única chamada D-Bus GetManagedObjects (~2ms, ZERO popen/bluetoothctl)
static int query_bluez_sdbus_snapshot(int *out_powered, int *out_discovering,
                                      char *out_ctrl_name, size_t ctrl_name_sz,
                                      BtDevice *devices, int max_devices, int *out_count,
                                      int include_cache) {
    sd_bus *bus = NULL;
    sd_bus_message *reply = NULL;
    sd_bus_error err = SD_BUS_ERROR_NULL;
    int rc = -1;
    int count = 0;
    int adapter_found = 0;
    int powered = 0;
    int discovering = 0;
    char ctrl_name[64] = "thinkpad";

    if (out_powered) *out_powered = 0;
    if (out_discovering) *out_discovering = 0;
    if (out_count) *out_count = 0;

    if (get_rfkill_bluetooth() == 0) {
        if (out_ctrl_name && ctrl_name_sz > 0) snprintf(out_ctrl_name, ctrl_name_sz, "%s", ctrl_name);
        return 0;
    }

    if (include_cache && devices && max_devices > 0) {
        load_cache_lookup();
        for (int i = 0; i < g_cache_count; i++) {
            if (is_valid_device_name(g_cache[i].name)) {
                count = add_device_unique(devices, count, max_devices, g_cache[i].mac, g_cache[i].name, 0);
            }
        }
    }

    if (sd_bus_open_system(&bus) < 0 || !bus) goto cleanup;

    if (sd_bus_call_method(bus, "org.bluez", "/",
                           "org.freedesktop.DBus.ObjectManager", "GetManagedObjects",
                           &err, &reply, "") < 0) {
        goto cleanup;
    }

    if (sd_bus_message_enter_container(reply, 'a', "{oa{sa{sv}}}") < 0) goto cleanup;

    while (sd_bus_message_enter_container(reply, 'e', "oa{sa{sv}}") > 0) {
        const char *obj_path = NULL;
        if (sd_bus_message_read(reply, "o", &obj_path) < 0) goto cleanup;

        int has_device = 0;
        BtDevice dev;
        memset(&dev, 0, sizeof(dev));
        dev.battery = -1;
        snprintf(dev.icon, sizeof(dev.icon), "%s", "bluetooth");
        char dev_alias[128] = {0};
        char dev_name[128] = {0};
        int dev_battery = -1;

        if (sd_bus_message_enter_container(reply, 'a', "{sa{sv}}") < 0) goto cleanup;

        while (sd_bus_message_enter_container(reply, 'e', "sa{sv}") > 0) {
            const char *iface = NULL;
            if (sd_bus_message_read(reply, "s", &iface) < 0) goto cleanup;

            if (strcmp(iface, "org.bluez.Adapter1") == 0) {
                if (!adapter_found) {
                    adapter_found = 1;
                    if (sd_bus_message_enter_container(reply, 'a', "{sv}") < 0) goto cleanup;
                    while (sd_bus_message_enter_container(reply, 'e', "sv") > 0) {
                        const char *prop = NULL;
                        if (sd_bus_message_read(reply, "s", &prop) < 0) goto cleanup;
                        if (strcmp(prop, "Powered") == 0) {
                            int b = 0;
                            if (sd_bus_message_enter_container(reply, 'v', "b") >= 0) {
                                sd_bus_message_read(reply, "b", &b);
                                sd_bus_message_exit_container(reply);
                                powered = b ? 1 : 0;
                            }
                        } else if (strcmp(prop, "Discovering") == 0) {
                            int b = 0;
                            if (sd_bus_message_enter_container(reply, 'v', "b") >= 0) {
                                sd_bus_message_read(reply, "b", &b);
                                sd_bus_message_exit_container(reply);
                                discovering = b ? 1 : 0;
                            }
                        } else if (strcmp(prop, "Name") == 0 || strcmp(prop, "Alias") == 0) {
                            const char *s = NULL;
                            if (sd_bus_message_enter_container(reply, 'v', "s") >= 0) {
                                if (sd_bus_message_read(reply, "s", &s) >= 0 && s && s[0] != '\0') {
                                    if (strcmp(prop, "Name") == 0 || strcmp(ctrl_name, "thinkpad") == 0) {
                                        snprintf(ctrl_name, sizeof(ctrl_name), "%s", s);
                                    }
                                }
                                sd_bus_message_exit_container(reply);
                            }
                        } else {
                            sd_bus_message_skip(reply, "v");
                        }
                        sd_bus_message_exit_container(reply);
                    }
                    sd_bus_message_exit_container(reply);
                } else {
                    sd_bus_message_skip(reply, "a{sv}");
                }
            } else if (strcmp(iface, "org.bluez.Device1") == 0) {
                has_device = 1;
                if (sd_bus_message_enter_container(reply, 'a', "{sv}") < 0) goto cleanup;
                while (sd_bus_message_enter_container(reply, 'e', "sv") > 0) {
                    const char *prop = NULL;
                    if (sd_bus_message_read(reply, "s", &prop) < 0) goto cleanup;
                    if (strcmp(prop, "Address") == 0) {
                        const char *s = NULL;
                        if (sd_bus_message_enter_container(reply, 'v', "s") >= 0) {
                            if (sd_bus_message_read(reply, "s", &s) >= 0 && s) {
                                snprintf(dev.mac, sizeof(dev.mac), "%s", s);
                            }
                            sd_bus_message_exit_container(reply);
                        }
                    } else if (strcmp(prop, "Alias") == 0) {
                        const char *s = NULL;
                        if (sd_bus_message_enter_container(reply, 'v', "s") >= 0) {
                            if (sd_bus_message_read(reply, "s", &s) >= 0 && s) {
                                snprintf(dev_alias, sizeof(dev_alias), "%s", s);
                            }
                            sd_bus_message_exit_container(reply);
                        }
                    } else if (strcmp(prop, "Name") == 0) {
                        const char *s = NULL;
                        if (sd_bus_message_enter_container(reply, 'v', "s") >= 0) {
                            if (sd_bus_message_read(reply, "s", &s) >= 0 && s) {
                                snprintf(dev_name, sizeof(dev_name), "%s", s);
                            }
                            sd_bus_message_exit_container(reply);
                        }
                    } else if (strcmp(prop, "Icon") == 0) {
                        const char *s = NULL;
                        if (sd_bus_message_enter_container(reply, 'v', "s") >= 0) {
                            if (sd_bus_message_read(reply, "s", &s) >= 0 && s && s[0] != '\0') {
                                snprintf(dev.icon, sizeof(dev.icon), "%s", s);
                            }
                            sd_bus_message_exit_container(reply);
                        }
                    } else if (strcmp(prop, "Paired") == 0) {
                        int b = 0;
                        if (sd_bus_message_enter_container(reply, 'v', "b") >= 0) {
                            sd_bus_message_read(reply, "b", &b);
                            sd_bus_message_exit_container(reply);
                            dev.paired = b ? 1 : 0;
                        }
                    } else if (strcmp(prop, "Trusted") == 0) {
                        int b = 0;
                        if (sd_bus_message_enter_container(reply, 'v', "b") >= 0) {
                            sd_bus_message_read(reply, "b", &b);
                            sd_bus_message_exit_container(reply);
                            dev.trusted = b ? 1 : 0;
                        }
                    } else if (strcmp(prop, "Connected") == 0) {
                        int b = 0;
                        if (sd_bus_message_enter_container(reply, 'v', "b") >= 0) {
                            sd_bus_message_read(reply, "b", &b);
                            sd_bus_message_exit_container(reply);
                            dev.connected = b ? 1 : 0;
                        }
                    } else if (strcmp(prop, "RSSI") == 0) {
                        int16_t rssi = 0;
                        if (sd_bus_message_enter_container(reply, 'v', "n") >= 0) {
                            sd_bus_message_read(reply, "n", &rssi);
                            sd_bus_message_exit_container(reply);
                            dev.rssi = (int)rssi;
                        }
                    } else {
                        sd_bus_message_skip(reply, "v");
                    }
                    sd_bus_message_exit_container(reply);
                }
                sd_bus_message_exit_container(reply);
            } else if (strcmp(iface, "org.bluez.Battery1") == 0) {
                if (sd_bus_message_enter_container(reply, 'a', "{sv}") < 0) goto cleanup;
                while (sd_bus_message_enter_container(reply, 'e', "sv") > 0) {
                    const char *prop = NULL;
                    if (sd_bus_message_read(reply, "s", &prop) < 0) goto cleanup;
                    if (strcmp(prop, "Percentage") == 0) {
                        uint8_t pct = 0;
                        if (sd_bus_message_enter_container(reply, 'v', "y") >= 0) {
                            if (sd_bus_message_read(reply, "y", &pct) >= 0) {
                                dev_battery = (int)pct;
                            }
                            sd_bus_message_exit_container(reply);
                        }
                    } else {
                        sd_bus_message_skip(reply, "v");
                    }
                    sd_bus_message_exit_container(reply);
                }
                sd_bus_message_exit_container(reply);
            } else {
                sd_bus_message_skip(reply, "a{sv}");
            }

            sd_bus_message_exit_container(reply);
        }
        sd_bus_message_exit_container(reply);
        sd_bus_message_exit_container(reply);

        if (has_device && dev.mac[0] != '\0' && devices && max_devices > 0) {
            const char *chosen_name = dev_name[0] ? dev_name : dev_alias;
            if (is_valid_device_name(dev_alias)) chosen_name = dev_alias;
            else if (is_valid_device_name(dev_name)) chosen_name = dev_name;

            count = add_device_unique(devices, count, max_devices, dev.mac, chosen_name, dev.paired || dev.connected);
            for (int i = 0; i < count; i++) {
                if (strcasecmp(devices[i].mac, dev.mac) == 0) {
                    devices[i].connected = dev.connected;
                    devices[i].paired = dev.paired;
                    devices[i].trusted = dev.trusted;
                    devices[i].rssi = dev.rssi;
                    if (dev.icon[0] != '\0' && strcmp(dev.icon, "bluetooth") != 0) {
                        snprintf(devices[i].icon, sizeof(devices[i].icon), "%s", dev.icon);
                    }
                    if (dev_battery >= 0) {
                        devices[i].battery = dev_battery;
                    }
                    break;
                }
            }
        }
    }
    sd_bus_message_exit_container(reply);

    if (!adapter_found) {
        powered = 0;
        discovering = 0;
    }

    if (include_cache && powered && devices && count > 0) {
        save_cache_devices(devices, count);
    }

    if (out_powered) *out_powered = powered;
    if (out_discovering) *out_discovering = discovering;
    if (out_ctrl_name && ctrl_name_sz > 0) snprintf(out_ctrl_name, ctrl_name_sz, "%s", ctrl_name);
    if (out_count) *out_count = powered ? count : 0;
    rc = 0;

cleanup:
    sd_bus_error_free(&err);
    if (reply) sd_bus_message_unref(reply);
    if (bus) sd_bus_unref(bus);
    return rc;
}

static void print_status_json(void) {
    int powered = 0;
    int discovering = 0;
    char controller_name[64] = "thinkpad";
    BtDevice devices[MAX_BT_DEVICES];
    int count = 0;

    if (query_bluez_sdbus_snapshot(&powered, &discovering, controller_name, sizeof(controller_name),
                                   devices, MAX_BT_DEVICES, &count, 1) != 0) {
        query_controller(&powered, &discovering, controller_name, sizeof(controller_name));
        if (powered) {
            count = collect_devices(devices, MAX_BT_DEVICES);
        }
    }

    BtDevice *connected_dev = NULL;
    int paired_count = 0;
    int connected_count = 0;

    for (int i = 0; i < count; i++) {
        if (devices[i].connected) {
            connected_count++;
            if (!connected_dev) connected_dev = &devices[i];
        }
        if (devices[i].paired) {
            paired_count++;
        }
    }

    printf("{\"powered\":%s,\"discovering\":%s,\"controller\":\"",
           powered ? "true" : "false",
           discovering ? "true" : "false");
    escape_json_print(controller_name);
    printf("\",\"connected_count\":%d,\"paired_count\":%d,", connected_count, paired_count);

    // Dispositivo conectado principal
    if (connected_dev) {
        printf("\"connected_device\":{\"mac\":\"");
        escape_json_print(connected_dev->mac);
        printf("\",\"name\":\"");
        escape_json_print(connected_dev->name);
        printf("\",\"icon\":\"");
        escape_json_print(connected_dev->icon);
        printf("\",\"battery\":%d,\"connected\":true,\"paired\":%s,\"trusted\":%s},",
               connected_dev->battery,
               connected_dev->paired ? "true" : "false",
               connected_dev->trusted ? "true" : "false");
    } else {
        printf("\"connected_device\":null,");
    }

    // Dispositivos pareados
    printf("\"paired_devices\":[");
    int p_idx = 0;
    for (int i = 0; i < count; i++) {
        if (devices[i].paired) {
            if (p_idx > 0) printf(",");
            printf("{\"mac\":\"");
            escape_json_print(devices[i].mac);
            printf("\",\"name\":\"");
            escape_json_print(devices[i].name);
            printf("\",\"icon\":\"");
            escape_json_print(devices[i].icon);
            printf("\",\"battery\":%d,\"connected\":%s,\"paired\":true,\"trusted\":%s}",
                   devices[i].battery,
                   devices[i].connected ? "true" : "false",
                   devices[i].trusted ? "true" : "false");
            p_idx++;
        }
    }
    printf("],");

    // Dispositivos disponíveis (não pareados)
    printf("\"available_devices\":[");
    int a_idx = 0;
    for (int i = 0; i < count; i++) {
        if (!devices[i].paired) {
            if (a_idx > 0) printf(",");
            printf("{\"mac\":\"");
            escape_json_print(devices[i].mac);
            printf("\",\"name\":\"");
            escape_json_print(devices[i].name);
            printf("\",\"icon\":\"");
            escape_json_print(devices[i].icon);
            printf("\",\"battery\":%d,\"connected\":%s,\"paired\":false,\"trusted\":%s}",
                   devices[i].battery,
                   devices[i].connected ? "true" : "false",
                   devices[i].trusted ? "true" : "false");
            a_idx++;
        }
    }
    printf("]}\n");
}

static void print_battery_status_json(void) {
    int powered = 0;
    BtDevice all_devs[MAX_BT_DEVICES];
    int all_count = 0;

    if (query_bluez_sdbus_snapshot(&powered, NULL, NULL, 0, all_devs, MAX_BT_DEVICES, &all_count, 0) == 0) {
        if (!powered) {
            printf("{\"powered\":false,\"devices\":[]}\n");
            return;
        }
        printf("{\"powered\":true,\"devices\":[");
        int out_idx = 0;
        for (int i = 0; i < all_count && out_idx < 8; i++) {
            if (!all_devs[i].connected) continue;
            if (out_idx > 0) printf(",");
            const char *icon = (all_devs[i].icon[0] != '\0' && strcmp(all_devs[i].icon, "bluetooth") != 0)
                ? all_devs[i].icon : "audio-headset";
            printf("{\"mac\":\"%s\",\"name\":\"", all_devs[i].mac);
            escape_json_print(all_devs[i].name);
            printf("\",\"icon\":\"%s\",\"battery\":%d,\"connected\":true}", icon, all_devs[i].battery);
            out_idx++;
        }
        printf("]}\n");
        return;
    }

    if (!is_bluetooth_powered()) {
        printf("{\"powered\":false,\"devices\":[]}\n");
        return;
    }

    FILE *fp = popen("bluetoothctl devices Connected 2>/dev/null", "r");
    if (!fp) {
        printf("{\"powered\":true,\"devices\":[]}\n");
        return;
    }

    BtDevice devs[8];
    int count = 0;
    char line[256];
    while (fgets(line, sizeof(line), fp) && count < 8) {
        char *p = line;
        while (*p && isspace((unsigned char)*p)) p++;
        if (strncmp(p, "Device ", 7) == 0) {
            char mac[32] = {0};
            char name[128] = {0};
            if (sscanf(p + 7, "%31s %127[^\n]", mac, name) >= 1) {
                snprintf(devs[count].mac, sizeof(devs[count].mac), "%s", mac);
                snprintf(devs[count].name, sizeof(devs[count].name), "%s", name);
                devs[count].connected = 1;
                devs[count].battery = -1;
                snprintf(devs[count].icon, sizeof(devs[count].icon), "%s", "audio-headset");
                query_device_info(&devs[count]);
                count++;
            }
        }
    }
    pclose(fp);

    printf("{\"powered\":true,\"devices\":[");
    for (int i = 0; i < count; i++) {
        if (i > 0) printf(",");
        printf("{\"mac\":\"%s\",\"name\":\"", devs[i].mac);
        escape_json_print(devs[i].name);
        printf("\",\"icon\":\"%s\",\"battery\":%d,\"connected\":true}",
               devs[i].icon, devs[i].battery);
    }
    printf("]}\n");
}

static void ensure_device_in_bluez(const char *mac) {
    if (!mac || mac[0] == '\0') return;
    char check_cmd[128];
    snprintf(check_cmd, sizeof(check_cmd), "bluetoothctl info %s 2>&1", mac);
    FILE *fp = popen(check_cmd, "r");
    int not_available = 0;
    if (fp) {
        char line[256];
        while (fgets(line, sizeof(line), fp)) {
            if (strstr(line, "not available")) {
                not_available = 1;
                break;
            }
        }
        pclose(fp);
    }
    if (not_available) {
        // Dispara varredura rápida para o BlueZ registrar o dispositivo no D-Bus
        system("bluetoothctl --timeout 4 scan on >/dev/null 2>&1");
    }
}

static int do_pair_device(const char *mac) {
    if (!mac || mac[0] == '\0') return 1;

    // Garante que o dispositivo esteja registrado no D-Bus do BlueZ
    ensure_device_in_bluez(mac);

    // 0. Garante que o adaptador esteja ligado e pairable
    system("bluetoothctl power on >/dev/null 2>&1; bluetoothctl pairable on >/dev/null 2>&1");

    // 1. Executa o pareamento com timeout de 15 segundos e agente NoInputNoOutput
    char pair_cmd[256];
    snprintf(pair_cmd, sizeof(pair_cmd), "timeout 15 bluetoothctl --agent NoInputNoOutput pair %s 2>&1", mac);
    FILE *pfp = popen(pair_cmd, "r");
    int pair_failed = 0;
    if (pfp) {
        char line[256];
        while (fgets(line, sizeof(line), pfp)) {
            if (strstr(line, "Failed to pair") || strstr(line, "not available") || strstr(line, "Authentication Failed")) {
                pair_failed = 1;
            }
        }
        pclose(pfp);
    }

    // 2. Se falhou (ex: resíduo de chave ou erro de autenticação anterior), limpa e tenta novamente
    if (pair_failed) {
        char clean_cmd[256];
        snprintf(clean_cmd, sizeof(clean_cmd), "bluetoothctl untrust %s >/dev/null 2>&1; bluetoothctl remove %s >/dev/null 2>&1", mac, mac);
        system(clean_cmd);
        snprintf(pair_cmd, sizeof(pair_cmd), "timeout 15 bluetoothctl --agent NoInputNoOutput pair %s >/dev/null 2>&1", mac);
        system(pair_cmd);
    }

    // 3. Confia no dispositivo para conexões subsequentes automáticas
    char trust_cmd[256];
    snprintf(trust_cmd, sizeof(trust_cmd), "bluetoothctl trust %s >/dev/null 2>&1", mac);
    system(trust_cmd);

    // 4. Conecta os perfis de áudio (A2DP, AVRCP, HFP)
    char conn_cmd[256];
    snprintf(conn_cmd, sizeof(conn_cmd), "timeout 12 bluetoothctl connect %s >/dev/null 2>&1", mac);
    system(conn_cmd);

    // 5. Validação final de pareamento ou conexão
    char check_cmd[128];
    snprintf(check_cmd, sizeof(check_cmd), "bluetoothctl info %s 2>/dev/null", mac);
    FILE *cfp = popen(check_cmd, "r");
    int paired = 0;
    if (cfp) {
        char line[256];
        while (fgets(line, sizeof(line), cfp)) {
            if (strstr(line, "Paired: yes") || strstr(line, "Bonded: yes") || strstr(line, "Connected: yes")) {
                paired = 1;
                break;
            }
        }
        pclose(cfp);
    }
    return paired ? 0 : 1;
}

static int do_connect_device(const char *mac) {
    if (!mac || mac[0] == '\0') return 1;

    // Garante que o dispositivo esteja registrado no D-Bus do BlueZ
    ensure_device_in_bluez(mac);

    // 0. Garante que o adaptador esteja ligado e pairable
    system("bluetoothctl power on >/dev/null 2>&1; bluetoothctl pairable on >/dev/null 2>&1");

    // 1. Confia previamente no dispositivo
    char cmd_trust[256];
    snprintf(cmd_trust, sizeof(cmd_trust), "bluetoothctl trust %s >/dev/null 2>&1", mac);
    system(cmd_trust);

    // 2. Tenta conectar diretamente via bluetoothctl connect
    char cmd[256];
    snprintf(cmd, sizeof(cmd), "timeout 12 bluetoothctl connect %s 2>&1", mac);
    FILE *fp = popen(cmd, "r");
    int success = 0;
    int key_mismatch = 0;
    if (fp) {
        char line[256];
        while (fgets(line, sizeof(line), fp)) {
            if (strstr(line, "Connection successful")) {
                success = 1;
            }
            if (strstr(line, "br-connection-unknown") ||
                strstr(line, "br-connection-profile-unavailable") ||
                strstr(line, "Software caused connection abort") ||
                strstr(line, "Authentication Failed") ||
                strstr(line, "Authentication Canceled")) {
                key_mismatch = 1;
            }
        }
        pclose(fp);
    }

    // 3. Se falhou por chave desatualizada/mismatched, auto-recupera limpando chaves e refazendo pareamento
    if (!success && key_mismatch) {
        char cmd_repair[512];
        snprintf(cmd_repair, sizeof(cmd_repair),
                 "bluetoothctl untrust %s >/dev/null 2>&1; "
                 "bluetoothctl remove %s >/dev/null 2>&1; "
                 "timeout 15 bluetoothctl --agent NoInputNoOutput pair %s >/dev/null 2>&1; "
                 "bluetoothctl trust %s >/dev/null 2>&1; "
                 "timeout 12 bluetoothctl connect %s >/dev/null 2>&1",
                 mac, mac, mac, mac, mac);
        system(cmd_repair);
    }

    // 4. Checagem final de status
    char check_cmd[128];
    snprintf(check_cmd, sizeof(check_cmd), "bluetoothctl info %s 2>/dev/null", mac);
    FILE *cfp = popen(check_cmd, "r");
    int connected = 0;
    if (cfp) {
        char line[256];
        while (fgets(line, sizeof(line), cfp)) {
            if (strstr(line, "Connected: yes")) {
                connected = 1;
                break;
            }
        }
        pclose(cfp);
    }
    return connected ? 0 : 1;
}

/* ============================================================================
 * Monitoramento BlueZ 100% orientado a eventos D-Bus (sd-bus, 0 polls/s)
 * Emite JSON em tempo real sempre que um dispositivo Bluetooth conecta/desconecta
 * ============================================================================ */

typedef struct {
    char path[128];
    int connected;
} TrackedBtState;

typedef struct {
    sd_bus *bus;
    TrackedBtState items[MAX_BT_DEVICES];
    int count;
} BtWatchCtx;

static volatile sig_atomic_t g_watch_stop = 0;

static void handle_watch_signal(int sig) {
    (void)sig;
    g_watch_stop = 1;
}

static int find_or_add_tracked_bt(BtWatchCtx *ctx, const char *path, int *prev_connected) {
    if (!ctx || !path || path[0] == '\0') return -1;
    for (int i = 0; i < ctx->count; i++) {
        if (strcmp(ctx->items[i].path, path) == 0) {
            if (prev_connected) *prev_connected = ctx->items[i].connected;
            return i;
        }
    }
    if (ctx->count >= MAX_BT_DEVICES) return -1;
    int idx = ctx->count++;
    snprintf(ctx->items[idx].path, sizeof(ctx->items[idx].path), "%.127s", path);
    ctx->items[idx].connected = -1;
    if (prev_connected) *prev_connected = -1;
    return idx;
}

static void emit_bt_device_event(sd_bus *bus, const char *path, int connected) {
    if (!bus || !path || path[0] == '\0') return;

    char name[128] = {0};
    char mac[32] = {0};
    char icon[64] = "bluetooth";
    int battery = -1;

    sd_bus_error err = SD_BUS_ERROR_NULL;
    char *s_alias = NULL;
    char *s_name = NULL;
    char *s_addr = NULL;
    char *s_icon = NULL;

    if (sd_bus_get_property_string(bus, "org.bluez", path, "org.bluez.Device1", "Alias", &err, &s_alias) >= 0 && s_alias) {
        snprintf(name, sizeof(name), "%.127s", s_alias);
    }
    sd_bus_error_free(&err);

    if (name[0] == '\0') {
        if (sd_bus_get_property_string(bus, "org.bluez", path, "org.bluez.Device1", "Name", &err, &s_name) >= 0 && s_name) {
            snprintf(name, sizeof(name), "%.127s", s_name);
        }
        sd_bus_error_free(&err);
    }

    if (sd_bus_get_property_string(bus, "org.bluez", path, "org.bluez.Device1", "Address", &err, &s_addr) >= 0 && s_addr) {
        snprintf(mac, sizeof(mac), "%.31s", s_addr);
    }
    sd_bus_error_free(&err);

    if (sd_bus_get_property_string(bus, "org.bluez", path, "org.bluez.Device1", "Icon", &err, &s_icon) >= 0 && s_icon && s_icon[0] != '\0') {
        snprintf(icon, sizeof(icon), "%.63s", s_icon);
    }
    sd_bus_error_free(&err);

    if (connected) {
        uint8_t pct = 0;
        if (sd_bus_get_property_trivial(bus, "org.bluez", path, "org.bluez.Battery1", "Percentage", &err, 'y', &pct) >= 0) {
            if (pct <= 100) battery = (int)pct;
        }
        sd_bus_error_free(&err);
    }

    free(s_alias);
    free(s_name);
    free(s_addr);
    free(s_icon);

    if (name[0] == '\0') {
        if (mac[0] != '\0') {
            snprintf(name, sizeof(name), "%.31s", mac);
        } else {
            snprintf(name, sizeof(name), "%s", "Bluetooth");
        }
    }

    printf("{\"connected\":%s,\"mac\":\"", connected ? "true" : "false");
    escape_json_print(mac);
    printf("\",\"name\":\"");
    escape_json_print(name);
    printf("\",\"icon\":\"");
    escape_json_print(icon);
    printf("\",\"battery\":%d}\n", battery);
    fflush(stdout);
}

static int extract_connected_from_dict(sd_bus_message *m, int *out_found, int *out_connected) {
    if (out_found) *out_found = 0;
    if (out_connected) *out_connected = 0;

    int r = sd_bus_message_enter_container(m, 'a', "{sv}");
    if (r < 0) return r;

    while ((r = sd_bus_message_enter_container(m, 'e', "sv")) > 0) {
        const char *key = NULL;
        r = sd_bus_message_read_basic(m, 's', &key);
        if (r < 0 || !key) {
            sd_bus_message_skip(m, "v");
            sd_bus_message_exit_container(m);
            continue;
        }

        if (strcmp(key, "Connected") == 0) {
            if (sd_bus_message_enter_container(m, 'v', "b") >= 0) {
                int val = 0;
                if (sd_bus_message_read_basic(m, 'b', &val) >= 0) {
                    if (out_found) *out_found = 1;
                    if (out_connected) *out_connected = val ? 1 : 0;
                }
                sd_bus_message_exit_container(m);
            } else {
                sd_bus_message_skip(m, "v");
            }
        } else {
            sd_bus_message_skip(m, "v");
        }

        sd_bus_message_exit_container(m);
    }

    sd_bus_message_exit_container(m);
    return 0;
}

static void seed_initial_bt_devices(BtWatchCtx *ctx) {
    if (!ctx || !ctx->bus) return;

    sd_bus_error err = SD_BUS_ERROR_NULL;
    sd_bus_message *reply = NULL;

    int r = sd_bus_call_method(ctx->bus,
                               "org.bluez",
                               "/",
                               "org.freedesktop.DBus.ObjectManager",
                               "GetManagedObjects",
                               &err,
                               &reply,
                               "");
    if (r < 0 || !reply) {
        sd_bus_error_free(&err);
        sd_bus_message_unref(reply);
        return;
    }

    if (sd_bus_message_enter_container(reply, 'a', "{oa{sa{sv}}}") >= 0) {
        while (sd_bus_message_enter_container(reply, 'e', "oa{sa{sv}}") > 0) {
            const char *obj_path = NULL;
            if (sd_bus_message_read_basic(reply, 'o', &obj_path) >= 0 && obj_path) {
                if (sd_bus_message_enter_container(reply, 'a', "{sa{sv}}") >= 0) {
                    while (sd_bus_message_enter_container(reply, 'e', "sa{sv}") > 0) {
                        const char *iface = NULL;
                        if (sd_bus_message_read_basic(reply, 's', &iface) >= 0 && iface &&
                            strcmp(iface, "org.bluez.Device1") == 0) {
                            int found = 0;
                            int conn = 0;
                            extract_connected_from_dict(reply, &found, &conn);
                            if (found) {
                                int idx = find_or_add_tracked_bt(ctx, obj_path, NULL);
                                if (idx >= 0) {
                                    ctx->items[idx].connected = conn;
                                }
                            }
                        } else {
                            sd_bus_message_skip(reply, "a{sv}");
                        }
                        sd_bus_message_exit_container(reply);
                    }
                    sd_bus_message_exit_container(reply);
                }
            }
            sd_bus_message_exit_container(reply);
        }
        sd_bus_message_exit_container(reply);
    }

    sd_bus_error_free(&err);
    sd_bus_message_unref(reply);
}

static int on_bt_properties_changed(sd_bus_message *m, void *userdata, sd_bus_error *ret_error) {
    (void)ret_error;
    BtWatchCtx *ctx = (BtWatchCtx *)userdata;
    if (!ctx || !m) return 0;

    const char *path = sd_bus_message_get_path(m);
    if (!path || strstr(path, "/dev_") == NULL) return 0;

    const char *iface = NULL;
    if (sd_bus_message_read_basic(m, 's', &iface) < 0 || !iface) return 0;
    if (strcmp(iface, "org.bluez.Device1") != 0) return 0;

    int found = 0;
    int conn = 0;
    if (extract_connected_from_dict(m, &found, &conn) < 0 || !found) return 0;

    int prev = -1;
    int idx = find_or_add_tracked_bt(ctx, path, &prev);
    if (idx >= 0) {
        if (prev == conn) return 0;
        ctx->items[idx].connected = conn;
    }

    emit_bt_device_event(ctx->bus, path, conn);
    return 0;
}

static int on_bt_interfaces_added(sd_bus_message *m, void *userdata, sd_bus_error *ret_error) {
    (void)ret_error;
    BtWatchCtx *ctx = (BtWatchCtx *)userdata;
    if (!ctx || !m) return 0;

    const char *obj_path = NULL;
    if (sd_bus_message_read_basic(m, 'o', &obj_path) < 0 || !obj_path) return 0;
    if (strstr(obj_path, "/dev_") == NULL) return 0;

    if (sd_bus_message_enter_container(m, 'a', "{sa{sv}}") < 0) return 0;
    while (sd_bus_message_enter_container(m, 'e', "sa{sv}") > 0) {
        const char *iface = NULL;
        if (sd_bus_message_read_basic(m, 's', &iface) >= 0 && iface &&
            strcmp(iface, "org.bluez.Device1") == 0) {
            int found = 0;
            int conn = 0;
            extract_connected_from_dict(m, &found, &conn);
            if (found) {
                int prev = -1;
                int idx = find_or_add_tracked_bt(ctx, obj_path, &prev);
                if (idx >= 0) {
                    ctx->items[idx].connected = conn;
                }
                if (conn == 1 && prev != 1) {
                    emit_bt_device_event(ctx->bus, obj_path, 1);
                }
            }
        } else {
            sd_bus_message_skip(m, "a{sv}");
        }
        sd_bus_message_exit_container(m);
    }
    sd_bus_message_exit_container(m);
    return 0;
}

static int cmd_watch_events(void) {
    setvbuf(stdout, NULL, _IOLBF, 0);

    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = handle_watch_signal;
    sigaction(SIGINT, &sa, NULL);
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGPIPE, &sa, NULL);

    BtWatchCtx ctx;
    memset(&ctx, 0, sizeof(ctx));

    sd_bus_slot *slot_props = NULL;
    sd_bus_slot *slot_added = NULL;
    int rc = 1;

    if (sd_bus_open_system(&ctx.bus) < 0 || !ctx.bus) {
        goto cleanup;
    }

    if (sd_bus_add_match(ctx.bus,
                         &slot_props,
                         "type='signal',sender='org.bluez',interface='org.freedesktop.DBus.Properties',member='PropertiesChanged'",
                         on_bt_properties_changed,
                         &ctx) < 0) {
        goto cleanup;
    }

    if (sd_bus_add_match(ctx.bus,
                         &slot_added,
                         "type='signal',sender='org.bluez',interface='org.freedesktop.DBus.ObjectManager',member='InterfacesAdded'",
                         on_bt_interfaces_added,
                         &ctx) < 0) {
        goto cleanup;
    }

    seed_initial_bt_devices(&ctx);
    rc = 0;

    while (!g_watch_stop) {
        int r = sd_bus_process(ctx.bus, NULL);
        if (r < 0) {
            if (r == -EINTR) continue;
            break;
        }
        if (r > 0) continue;

        r = sd_bus_wait(ctx.bus, 1000000ULL);
        if (r < 0 && r != -EINTR) {
            break;
        }
    }

cleanup:
    if (slot_added) sd_bus_slot_unref(slot_added);
    if (slot_props) sd_bus_slot_unref(slot_props);
    if (ctx.bus) {
        sd_bus_flush_close_unref(ctx.bus);
        ctx.bus = NULL;
    }
    return rc;
}

int main(int argc, char *argv[]) {
    if (argc < 2 || strcmp(argv[1], "status") == 0) {
        print_status_json();
        return 0;
    }

    const char *cmd = argv[1];

    if (strcmp(cmd, "watch-events") == 0 || strcmp(cmd, "watch") == 0) {
        return cmd_watch_events();
    }

    if (strcmp(cmd, "battery") == 0 || strcmp(cmd, "battery-status") == 0) {
        print_battery_status_json();
        return 0;
    }

    if (strcmp(cmd, "toggle") == 0) {
        int powered = is_bluetooth_powered();
        if (powered) {
            int r = system("bluetoothctl power off >/dev/null 2>&1");
            (void)r;
        } else {
            int r = system("rfkill unblock bluetooth >/dev/null 2>&1; bluetoothctl power on >/dev/null 2>&1; bluetoothctl pairable on >/dev/null 2>&1");
            (void)r;
            trigger_auto_connect_background();
        }
        return 0;
    }

    if (strcmp(cmd, "on") == 0) {
        int r = system("rfkill unblock bluetooth >/dev/null 2>&1; bluetoothctl power on >/dev/null 2>&1; bluetoothctl pairable on >/dev/null 2>&1");
        (void)r;
        trigger_auto_connect_background();
        return 0;
    }

    if (strcmp(cmd, "off") == 0) {
        int r = system("bluetoothctl power off >/dev/null 2>&1");
        (void)r;
        return 0;
    }

    if (strcmp(cmd, "auto-connect") == 0) {
        auto_connect_paired();
        return 0;
    }

    if (strcmp(cmd, "scan") == 0) {
        int r = system("bluetoothctl --timeout 25 scan on >/dev/null 2>&1 &");
        (void)r;
        printf("{\"scanning\":true}\n");
        return 0;
    }

    if (strcmp(cmd, "connect") == 0) {
        if (argc < 3) {
            printf("{\"success\":false,\"error\":\"missing mac\"}\n");
            return 1;
        }
        const char *mac = argv[2];
        int r = do_connect_device(mac);
        printf("{\"success\":%s,\"mac\":\"%s\"}\n", r == 0 ? "true" : "false", mac);
        return r;
    }

    if (strcmp(cmd, "disconnect") == 0) {
        if (argc >= 3) {
            char buf[256];
            snprintf(buf, sizeof(buf), "bluetoothctl disconnect %s >/dev/null 2>&1", argv[2]);
            int r = system(buf);
            printf("{\"success\":%s}\n", r == 0 ? "true" : "false");
            return r == 0 ? 0 : 1;
        } else {
            int r = system("bluetoothctl disconnect >/dev/null 2>&1");
            printf("{\"success\":%s}\n", r == 0 ? "true" : "false");
            return r == 0 ? 0 : 1;
        }
    }

    if (strcmp(cmd, "pair") == 0) {
        if (argc < 3) {
            printf("{\"success\":false,\"error\":\"missing mac\"}\n");
            return 1;
        }
        const char *mac = argv[2];
        int r = do_pair_device(mac);
        printf("{\"success\":%s,\"mac\":\"%s\"}\n", r == 0 ? "true" : "false", mac);
        return r;
    }

    if (strcmp(cmd, "remove") == 0 || strcmp(cmd, "forget") == 0) {
        if (argc < 3) {
            printf("{\"success\":false,\"error\":\"missing mac\"}\n");
            return 1;
        }
        const char *mac = argv[2];
        remove_from_cache(mac);
        char buf[256];
        snprintf(buf, sizeof(buf), "bluetoothctl disconnect %s >/dev/null 2>&1; bluetoothctl untrust %s >/dev/null 2>&1; bluetoothctl remove %s >/dev/null 2>&1", mac, mac, mac);
        int r = system(buf);
        printf("{\"success\":%s}\n", r == 0 ? "true" : "false");
        return r == 0 ? 0 : 1;
    }

    print_status_json();
    return 0;
}
