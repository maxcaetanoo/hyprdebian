#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <dirent.h>
#include <sys/types.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <ifaddrs.h>
#include <ctype.h>
#include <linux/rfkill.h>

#define MAX_NETWORKS 128

typedef struct {
    char ssid[64];
    char bssid[32];
    int signal_dbm;
    int signal_pct;
    int freq;
    char band[16];
    char security[32];
    int connected;
    int saved;
} WifiNetwork;

typedef struct {
    int id;
    char ssid[64];
    int current;
} ConfiguredNetwork;

static void trim(char *s) {
    char *p = s;
    while (*p && isspace((unsigned char)*p)) p++;
    if (p != s) memmove(s, p, strlen(p) + 1);
    size_t len = strlen(s);
    while (len > 0 && isspace((unsigned char)s[len - 1])) {
        s[len - 1] = '\0';
        len--;
    }
}

static void safe_copy(char *dest, size_t dest_size, const char *src) {
    if (!dest || dest_size == 0) return;
    dest[0] = '\0';
    if (!src) return;
    size_t len = strlen(src);
    if (len >= dest_size) len = dest_size - 1;
    memcpy(dest, src, len);
    dest[len] = '\0';
}

static void escape_json_string(const char *in, char *out, size_t max_len) {
    size_t j = 0;
    for (size_t i = 0; in[i] && j + 2 < max_len; i++) {
        if (in[i] == '"' || in[i] == '\\') {
            out[j++] = '\\';
            out[j++] = in[i];
        } else if (in[i] == '\n') {
            out[j++] = '\\';
            out[j++] = 'n';
        } else if (in[i] == '\r') {
            out[j++] = '\\';
            out[j++] = 'r';
        } else if (in[i] == '\t') {
            out[j++] = '\\';
            out[j++] = 't';
        } else if ((unsigned char)in[i] < 32) {
            // skip control characters
        } else {
            out[j++] = in[i];
        }
    }
    out[j] = '\0';
}

static int get_rfkill_wifi_state(void) {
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
            char type_buf[32] = {0};
            if (fgets(type_buf, sizeof(type_buf), tf)) {
                if (strncmp(type_buf, "wlan", 4) == 0) {
                    FILE *sf = fopen(state_path, "r");
                    if (sf) {
                        int st = 1;
                        if (fscanf(sf, "%d", &st) == 1 && st == 0) state = 0;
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

static int set_rfkill_wifi(int block) {
    int fd = open("/dev/rfkill", O_RDWR);
    if (fd < 0) return -1;
    struct rfkill_event event;
    memset(&event, 0, sizeof(event));
    event.op = RFKILL_OP_CHANGE_ALL;
    event.type = RFKILL_TYPE_WLAN;
    event.soft = block ? 1 : 0;
    ssize_t len = write(fd, &event, sizeof(event));
    close(fd);
    return (len == (ssize_t)sizeof(event)) ? 0 : -1;
}

static void get_ipv4_for_iface(const char *ifname, char *out_ip, size_t max_len) {
    out_ip[0] = '\0';
    struct ifaddrs *ifaddr, *ifa;
    if (getifaddrs(&ifaddr) == -1) return;
    for (ifa = ifaddr; ifa != NULL; ifa = ifa->ifa_next) {
        if (!ifa->ifa_addr) continue;
        if (ifa->ifa_addr->sa_family == AF_INET && strcmp(ifa->ifa_name, ifname) == 0) {
            struct sockaddr_in *p = (struct sockaddr_in *)ifa->ifa_addr;
            inet_ntop(AF_INET, &p->sin_addr, out_ip, max_len);
            break;
        }
    }
    freeifaddrs(ifaddr);
}

static void get_ethernet_info(int *out_connected, char *out_iface, size_t iface_len, char *out_ip, size_t ip_len, int *out_speed) {
    *out_connected = 0;
    out_iface[0] = '\0';
    out_ip[0] = '\0';
    *out_speed = 0;

    DIR *d = opendir("/sys/class/net");
    if (!d) return;
    struct dirent *ent;
    while ((ent = readdir(d)) != NULL) {
        if (ent->d_name[0] == '.') continue;
        if (ent->d_name[0] == 'e') { // enp*, eth*
            char carrier_path[512];
            snprintf(carrier_path, sizeof(carrier_path), "/sys/class/net/%s/carrier", ent->d_name);
            FILE *cf = fopen(carrier_path, "r");
            if (cf) {
                int carrier = 0;
                if (fscanf(cf, "%d", &carrier) == 1 && carrier == 1) {
                    *out_connected = 1;
                    safe_copy(out_iface, iface_len, ent->d_name);
                    get_ipv4_for_iface(ent->d_name, out_ip, ip_len);

                    char speed_path[512];
                    snprintf(speed_path, sizeof(speed_path), "/sys/class/net/%s/speed", ent->d_name);
                    FILE *sf = fopen(speed_path, "r");
                    if (sf) {
                        if (fscanf(sf, "%d", out_speed) != 1) *out_speed = 0;
                        fclose(sf);
                    }
                    fclose(cf);
                    break;
                }
                fclose(cf);
            }
        }
    }
    closedir(d);
}

static void get_wifi_interface(char *out_iface, size_t max_len) {
    safe_copy(out_iface, max_len, "wlp3s0");
    DIR *d = opendir("/sys/class/net");
    if (!d) return;
    struct dirent *ent;
    while ((ent = readdir(d)) != NULL) {
        if (ent->d_name[0] == '.') continue;
        char wireless_path[512];
        snprintf(wireless_path, sizeof(wireless_path), "/sys/class/net/%s/wireless", ent->d_name);
        if (access(wireless_path, F_OK) == 0) {
            safe_copy(out_iface, max_len, ent->d_name);
            break;
        }
        if (ent->d_name[0] == 'w' && ent->d_name[1] == 'l') {
            safe_copy(out_iface, max_len, ent->d_name);
        }
    }
    closedir(d);
}

static int exec_cmd_capture(const char *const search_paths[], char *const argv[], char *output, size_t out_len) {
    if (output && out_len > 0) output[0] = '\0';
    int pipefd[2];
    if (pipe(pipefd) == -1) return -1;

    pid_t pid = fork();
    if (pid < 0) {
        close(pipefd[0]);
        close(pipefd[1]);
        return -1;
    }

    if (pid == 0) {
        close(pipefd[0]);
        dup2(pipefd[1], STDOUT_FILENO);
        dup2(pipefd[1], STDERR_FILENO);
        close(pipefd[1]);
        if (search_paths) {
            for (size_t i = 0; search_paths[i] != NULL; i++) {
                execv(search_paths[i], argv);
            }
        }
        execvp(argv[0], argv);
        _exit(127);
    }

    close(pipefd[1]);
    if (output && out_len > 0) {
        size_t total = 0;
        ssize_t bytes;
        while (total + 1 < out_len && (bytes = read(pipefd[0], output + total, out_len - total - 1)) > 0) {
            total += (size_t)bytes;
        }
        output[total] = '\0';
    }
    close(pipefd[0]);

    int status = 0;
    waitpid(pid, &status, 0);
    return WIFEXITED(status) ? WEXITSTATUS(status) : -1;
}

static int exec_wpa_cli(char *const argv[], char *output, size_t out_len) {
    static const char *const wpa_paths[] = {"/sbin/wpa_cli", "/usr/sbin/wpa_cli", "/usr/bin/wpa_cli", NULL};
    return exec_cmd_capture(wpa_paths, argv, output, out_len);
}

static int exec_nmcli(char *const argv[], char *output, size_t out_len) {
    static const char *const nm_paths[] = {"/usr/bin/nmcli", "/bin/nmcli", NULL};
    return exec_cmd_capture(nm_paths, argv, output, out_len);
}

// Detecta se a interface Wi-Fi está sob gerenciamento do NetworkManager
static int is_nm_wifi_managed(const char *iface) {
    if (!iface || iface[0] == '\0') return 0;
    if (access("/usr/bin/nmcli", X_OK) != 0 && access("/bin/nmcli", X_OK) != 0) {
        return 0;
    }

    char out[2048] = {0};
    char *argv[] = {"nmcli", "-t", "-f", "DEVICE,STATE", "device", "status", NULL};
    if (exec_nmcli(argv, out, sizeof(out)) != 0 || out[0] == '\0') {
        return 0;
    }

    size_t iface_len = strlen(iface);
    char *saveptr = NULL;
    char *line = strtok_r(out, "\n", &saveptr);
    while (line) {
        if (strncmp(line, iface, iface_len) == 0 && line[iface_len] == ':') {
            const char *state = line + iface_len + 1;
            if (strncmp(state, "unmanaged", 9) != 0) {
                return 1;
            }
            return 0;
        }
        line = strtok_r(NULL, "\n", &saveptr);
    }
    return 0;
}

// Divide linha delimitada por ':' respeitando escapes '\:' do nmcli -t
static int split_nm_terse_fields(const char *line, char fields[][128], int max_fields) {
    int count = 0;
    size_t pos = 0;
    size_t fpos = 0;
    memset(fields, 0, (size_t)max_fields * 128);

    while (line[pos] != '\0' && line[pos] != '\n' && count < max_fields) {
        if (line[pos] == '\\' && line[pos + 1] != '\0') {
            if (fpos + 1 < 128) fields[count][fpos++] = line[pos + 1];
            pos += 2;
        } else if (line[pos] == ':') {
            fields[count][fpos] = '\0';
            count++;
            fpos = 0;
            pos++;
        } else {
            if (fpos + 1 < 128) fields[count][fpos++] = line[pos];
            pos++;
        }
    }
    if (count < max_fields) {
        fields[count][fpos] = '\0';
        count++;
    }
    return count;
}

static int nm_list_networks(const char *active_ssid, ConfiguredNetwork *nets, int max_nets) {
    char out[8192] = {0};
    char *argv[] = {"nmcli", "-t", "-f", "NAME,TYPE,ACTIVE", "connection", "show", NULL};
    if (exec_nmcli(argv, out, sizeof(out)) != 0 || out[0] == '\0') {
        return 0;
    }

    int count = 0;
    char *saveptr = NULL;
    char *line = strtok_r(out, "\n", &saveptr);
    while (line && count < max_nets) {
        char fields[4][128];
        int nf = split_nm_terse_fields(line, fields, 4);
        if (nf >= 3 && strcmp(fields[1], "802-11-wireless") == 0 && fields[0][0] != '\0') {
            nets[count].id = count;
            safe_copy(nets[count].ssid, sizeof(nets[count].ssid), fields[0]);
            nets[count].current = (strcmp(fields[2], "yes") == 0 ||
                (active_ssid && active_ssid[0] != '\0' && strcmp(fields[0], active_ssid) == 0)) ? 1 : 0;
            count++;
        }
        line = strtok_r(NULL, "\n", &saveptr);
    }
    return count;
}

static int nm_has_saved_ssid(const char *ssid) {
    ConfiguredNetwork nets[MAX_NETWORKS];
    int n = nm_list_networks(NULL, nets, MAX_NETWORKS);
    for (int i = 0; i < n; i++) {
        if (strcmp(nets[i].ssid, ssid) == 0) return 1;
    }
    return 0;
}

static int nm_connect_wifi(const char *iface, const char *ssid, const char *password) {
    if (!ssid || ssid[0] == '\0') return -1;

    set_rfkill_wifi(0);
    char *argv_radio[] = {"nmcli", "radio", "wifi", "on", NULL};
    exec_nmcli(argv_radio, NULL, 0);

    char out[2048] = {0};
    if ((!password || password[0] == '\0') && nm_has_saved_ssid(ssid)) {
        char *argv_up[] = {"nmcli", "-w", "15", "connection", "up", "id", (char *)ssid, "ifname", (char *)iface, NULL};
        if (exec_nmcli(argv_up, out, sizeof(out)) == 0) {
            return 0;
        }
    }

    if (password && password[0] != '\0' && nm_has_saved_ssid(ssid)) {
        char *argv_del[] = {"nmcli", "connection", "delete", "id", (char *)ssid, NULL};
        exec_nmcli(argv_del, NULL, 0);
    }

    int rc = -1;
    if (password && password[0] != '\0') {
        char *argv_conn[] = {"nmcli", "-w", "15", "device", "wifi", "connect", (char *)ssid,
                             "password", (char *)password, "ifname", (char *)iface, NULL};
        rc = exec_nmcli(argv_conn, out, sizeof(out));
        if (rc != 0 && strstr(out, "No network with SSID") != NULL) {
            char *argv_scan[] = {"nmcli", "device", "wifi", "rescan", "ifname", (char *)iface, NULL};
            exec_nmcli(argv_scan, NULL, 0);
            sleep(2);
            rc = exec_nmcli(argv_conn, out, sizeof(out));
        }
    } else {
        char *argv_conn[] = {"nmcli", "-w", "15", "device", "wifi", "connect", (char *)ssid,
                             "ifname", (char *)iface, NULL};
        rc = exec_nmcli(argv_conn, out, sizeof(out));
        if (rc != 0 && strstr(out, "No network with SSID") != NULL) {
            char *argv_scan[] = {"nmcli", "device", "wifi", "rescan", "ifname", (char *)iface, NULL};
            exec_nmcli(argv_scan, NULL, 0);
            sleep(2);
            rc = exec_nmcli(argv_conn, out, sizeof(out));
        }
    }

    return (rc == 0) ? 0 : -1;
}

static int nm_disconnect_wifi(const char *iface) {
    char *argv_disc[] = {"nmcli", "device", "disconnect", (char *)iface, NULL};
    return (exec_nmcli(argv_disc, NULL, 0) == 0) ? 0 : -1;
}

static int nm_forget_wifi(const char *ssid) {
    char *argv_del[] = {"nmcli", "connection", "delete", "id", (char *)ssid, NULL};
    return (exec_nmcli(argv_del, NULL, 0) == 0) ? 0 : -1;
}

static int wpa_list_networks(const char *iface, ConfiguredNetwork *nets, int max_nets) {
    char *argv[] = {"wpa_cli", "-i", (char *)iface, "list_networks", NULL};
    char output[4096] = {0};
    if (exec_wpa_cli(argv, output, sizeof(output)) != 0) {
        return 0;
    }

    int count = 0;
    char *saveptr_line = NULL;
    char *line = strtok_r(output, "\n", &saveptr_line);
    int is_header = 1;

    while (line) {
        if (is_header) {
            if (strstr(line, "network id") || strstr(line, "ssid")) {
                is_header = 0;
            }
            line = strtok_r(NULL, "\n", &saveptr_line);
            continue;
        }

        // Formato tab-separated: <id>\t<ssid>\t<bssid>\t<flags>
        char line_copy[512];
        safe_copy(line_copy, sizeof(line_copy), line);

        char *saveptr_tok = NULL;
        char *tok = strtok_r(line_copy, "\t", &saveptr_tok);
        if (tok) {
            int id = atoi(tok);
            tok = strtok_r(NULL, "\t", &saveptr_tok);
            if (tok && count < max_nets) {
                nets[count].id = id;
                safe_copy(nets[count].ssid, sizeof(nets[count].ssid), tok);
                trim(nets[count].ssid);

                tok = strtok_r(NULL, "\t", &saveptr_tok); // bssid
                tok = strtok_r(NULL, "\t", &saveptr_tok); // flags
                nets[count].current = (tok && strstr(tok, "[CURRENT]")) ? 1 : 0;
                count++;
            }
        }

        line = strtok_r(NULL, "\n", &saveptr_line);
    }

    return count;
}

static int connect_wifi(const char *iface, const char *ssid, const char *password) {
    if (!ssid || strlen(ssid) == 0) return -1;

    set_rfkill_wifi(0);

    ConfiguredNetwork conf[MAX_NETWORKS];
    int conf_count = wpa_list_networks(iface, conf, MAX_NETWORKS);
    int target_id = -1;
    for (int i = 0; i < conf_count; i++) {
        if (strcmp(conf[i].ssid, ssid) == 0) {
            target_id = conf[i].id;
            break;
        }
    }

    char id_str[16];
    if (target_id < 0) {
        char add_out[64] = {0};
        char *argv_add[] = {"wpa_cli", "-i", (char *)iface, "add_network", NULL};
        exec_wpa_cli(argv_add, add_out, sizeof(add_out));
        trim(add_out);
        target_id = atoi(add_out);
        if (target_id < 0 || strcmp(add_out, "FAIL") == 0) {
            return -1;
        }

        snprintf(id_str, sizeof(id_str), "%d", target_id);

        char quoted_ssid[128];
        snprintf(quoted_ssid, sizeof(quoted_ssid), "\"%s\"", ssid);
        char *argv_ssid[] = {"wpa_cli", "-i", (char *)iface, "set_network", id_str, "ssid", quoted_ssid, NULL};
        exec_wpa_cli(argv_ssid, NULL, 0);

        if (password && strlen(password) > 0) {
            char quoted_psk[128];
            snprintf(quoted_psk, sizeof(quoted_psk), "\"%s\"", password);
            char *argv_psk[] = {"wpa_cli", "-i", (char *)iface, "set_network", id_str, "psk", quoted_psk, NULL};
            exec_wpa_cli(argv_psk, NULL, 0);
        } else {
            char *argv_none[] = {"wpa_cli", "-i", (char *)iface, "set_network", id_str, "key_mgmt", "NONE", NULL};
            exec_wpa_cli(argv_none, NULL, 0);
        }
    } else {
        snprintf(id_str, sizeof(id_str), "%d", target_id);
        if (password && strlen(password) > 0) {
            char quoted_psk[128];
            snprintf(quoted_psk, sizeof(quoted_psk), "\"%s\"", password);
            char *argv_psk[] = {"wpa_cli", "-i", (char *)iface, "set_network", id_str, "psk", quoted_psk, NULL};
            exec_wpa_cli(argv_psk, NULL, 0);
        }
    }

    char *argv_enable[] = {"wpa_cli", "-i", (char *)iface, "enable_network", id_str, NULL};
    exec_wpa_cli(argv_enable, NULL, 0);

    char *argv_select[] = {"wpa_cli", "-i", (char *)iface, "select_network", id_str, NULL};
    exec_wpa_cli(argv_select, NULL, 0);

    char *argv_reassoc[] = {"wpa_cli", "-i", (char *)iface, "reassociate", NULL};
    exec_wpa_cli(argv_reassoc, NULL, 0);

    char *argv_save[] = {"wpa_cli", "-i", (char *)iface, "save_config", NULL};
    exec_wpa_cli(argv_save, NULL, 0);

    return 0;
}

static int disconnect_wifi(const char *iface) {
    char *argv_disc[] = {"wpa_cli", "-i", (char *)iface, "disconnect", NULL};
    exec_wpa_cli(argv_disc, NULL, 0);
    return 0;
}

static int forget_wifi(const char *iface, const char *ssid) {
    ConfiguredNetwork conf[MAX_NETWORKS];
    int conf_count = wpa_list_networks(iface, conf, MAX_NETWORKS);
    for (int i = 0; i < conf_count; i++) {
        if (strcmp(conf[i].ssid, ssid) == 0) {
            char id_str[16];
            snprintf(id_str, sizeof(id_str), "%d", conf[i].id);
            char *argv_rm[] = {"wpa_cli", "-i", (char *)iface, "remove_network", id_str, NULL};
            exec_wpa_cli(argv_rm, NULL, 0);
            char *argv_save[] = {"wpa_cli", "-i", (char *)iface, "save_config", NULL};
            exec_wpa_cli(argv_save, NULL, 0);
            return 0;
        }
    }
    return -1;
}

static int parse_iw_link(const char *iface, char *out_ssid, char *out_bssid, int *out_dbm, int *out_freq, char *out_rate) {
    out_ssid[0] = '\0';
    out_bssid[0] = '\0';
    *out_dbm = -100;
    *out_freq = 0;
    out_rate[0] = '\0';

    char cmd[128];
    snprintf(cmd, sizeof(cmd), "/sbin/iw dev %s link 2>/dev/null", iface);
    FILE *f = popen(cmd, "r");
    if (!f) return 0;

    char line[512];
    int connected = 0;
    while (fgets(line, sizeof(line), f)) {
        if (strncmp(line, "Connected to ", 13) == 0) {
            connected = 1;
            char bssid[64] = {0};
            if (sscanf(line + 13, "%63s", bssid) == 1) {
                char *sp = strchr(bssid, ' ');
                if (sp) *sp = '\0';
                sp = strchr(bssid, '(');
                if (sp) *sp = '\0';
                safe_copy(out_bssid, 32, bssid);
            }
        } else if (strstr(line, "SSID:")) {
            char *p = strstr(line, "SSID:");
            p += 5;
            trim(p);
            safe_copy(out_ssid, 64, p);
        } else if (strstr(line, "freq:")) {
            char *p = strstr(line, "freq:");
            p += 5;
            *out_freq = atoi(p);
        } else if (strstr(line, "signal:")) {
            char *p = strstr(line, "signal:");
            p += 7;
            *out_dbm = atoi(p);
        } else if (strstr(line, "tx bitrate:")) {
            char *p = strstr(line, "tx bitrate:");
            p += 11;
            trim(p);
            safe_copy(out_rate, 32, p);
        }
    }
    pclose(f);
    return connected;
}

// 1. Parser do scan_results do wpa_cli (Se o socket tiver permissão de grupo netdev)
static int parse_wpa_cli_scan(const char *iface, const char *connected_bssid, WifiNetwork *nets, int max_nets) {
    char cmd[128];
    snprintf(cmd, sizeof(cmd), "/sbin/wpa_cli -i %s scan_results 2>/dev/null", iface);
    FILE *f = popen(cmd, "r");
    if (!f) return 0;

    char line[512];
    int count = 0;
    int is_header = 1;

    while (fgets(line, sizeof(line), f)) {
        if (is_header) {
            if (strstr(line, "bssid") || strstr(line, "SSID")) {
                is_header = 0;
            }
            continue;
        }

        // Formato: bssid / frequency / signal level / flags / ssid
        char bssid[64] = {0}, flags[128] = {0}, ssid[128] = {0};
        int freq = 0, signal_dbm = -100;

        char *tok = strtok(line, "\t\n");
        if (!tok) continue;
        safe_copy(bssid, sizeof(bssid), tok);

        tok = strtok(NULL, "\t\n");
        if (!tok) continue;
        freq = atoi(tok);

        tok = strtok(NULL, "\t\n");
        if (!tok) continue;
        signal_dbm = atoi(tok);

        tok = strtok(NULL, "\t\n");
        if (!tok) continue;
        safe_copy(flags, sizeof(flags), tok);

        tok = strtok(NULL, "\n");
        if (tok) {
            trim(tok);
            safe_copy(ssid, sizeof(ssid), tok);
        }

        if (ssid[0] == '\0' || count >= max_nets) continue;

        WifiNetwork cur;
        memset(&cur, 0, sizeof(cur));
        safe_copy(cur.ssid, sizeof(cur.ssid), ssid);
        safe_copy(cur.bssid, sizeof(cur.bssid), bssid);
        cur.signal_dbm = signal_dbm;
        int pct = 2 * (signal_dbm + 100);
        if (pct < 0) pct = 0;
        if (pct > 100) pct = 100;
        cur.signal_pct = pct;
        cur.freq = freq;
        if (freq >= 5000) safe_copy(cur.band, sizeof(cur.band), "5 GHz");
        else safe_copy(cur.band, sizeof(cur.band), "2.4 GHz");

        if (strstr(flags, "WPA3")) safe_copy(cur.security, sizeof(cur.security), "WPA3");
        else if (strstr(flags, "WPA2")) safe_copy(cur.security, sizeof(cur.security), "WPA2");
        else if (strstr(flags, "WPA")) safe_copy(cur.security, sizeof(cur.security), "WPA");
        else safe_copy(cur.security, sizeof(cur.security), "Open");

        if (connected_bssid[0] && strcasecmp(cur.bssid, connected_bssid) == 0) {
            cur.connected = 1;
        }

        nets[count++] = cur;
    }
    pclose(f);
    return count;
}

// 2. Parser do scan dump do kernel iw (Fallback robusto)
static int parse_scan_dump(const char *iface, const char *connected_bssid, WifiNetwork *nets, int max_nets) {
    char cmd[128];
    snprintf(cmd, sizeof(cmd), "/sbin/iw dev %s scan dump 2>/dev/null", iface);
    FILE *f = popen(cmd, "r");
    if (!f) return 0;

    char line[512];
    int count = 0;
    WifiNetwork cur;
    memset(&cur, 0, sizeof(cur));
    cur.signal_dbm = -100;
    safe_copy(cur.security, sizeof(cur.security), "Open");
    int in_bss = 0;

    while (fgets(line, sizeof(line), f)) {
        if (strncmp(line, "BSS ", 4) == 0) {
            if (in_bss && cur.ssid[0] != '\0' && count < max_nets) {
                int pct = 2 * (cur.signal_dbm + 100);
                if (pct < 0) pct = 0;
                if (pct > 100) pct = 100;
                cur.signal_pct = pct;
                if (cur.freq >= 5000) safe_copy(cur.band, sizeof(cur.band), "5 GHz");
                else safe_copy(cur.band, sizeof(cur.band), "2.4 GHz");
                if (connected_bssid[0] && strcasecmp(cur.bssid, connected_bssid) == 0) {
                    cur.connected = 1;
                }
                nets[count++] = cur;
            }
            memset(&cur, 0, sizeof(cur));
            cur.signal_dbm = -100;
            safe_copy(cur.security, sizeof(cur.security), "Open");
            in_bss = 1;

            char *p = line + 4;
            char *paren = strchr(p, '(');
            if (paren) *paren = '\0';
            trim(p);
            safe_copy(cur.bssid, sizeof(cur.bssid), p);
            if (strstr(line, "-- associated")) {
                cur.connected = 1;
            }
        } else if (in_bss) {
            if (strstr(line, "SSID:")) {
                char *p = strstr(line, "SSID:");
                p += 5;
                trim(p);
                safe_copy(cur.ssid, sizeof(cur.ssid), p);
            } else if (strstr(line, "freq:")) {
                char *p = strstr(line, "freq:");
                p += 5;
                cur.freq = atoi(p);
            } else if (strstr(line, "signal:")) {
                char *p = strstr(line, "signal:");
                p += 7;
                cur.signal_dbm = atoi(p);
            } else if (strstr(line, "RSN:") || strstr(line, "WPA2")) {
                if (!strstr(cur.security, "WPA3")) {
                    safe_copy(cur.security, sizeof(cur.security), "WPA2");
                }
            } else if (strstr(line, "SAE") || strstr(line, "WPA3")) {
                safe_copy(cur.security, sizeof(cur.security), "WPA3");
            } else if (strstr(line, "WPA:") && strcmp(cur.security, "Open") == 0) {
                safe_copy(cur.security, sizeof(cur.security), "WPA");
            }
        }
    }
    if (in_bss && cur.ssid[0] != '\0' && count < max_nets) {
        int pct = 2 * (cur.signal_dbm + 100);
        if (pct < 0) pct = 0;
        if (pct > 100) pct = 100;
        cur.signal_pct = pct;
        if (cur.freq >= 5000) safe_copy(cur.band, sizeof(cur.band), "5 GHz");
        else safe_copy(cur.band, sizeof(cur.band), "2.4 GHz");
        if (connected_bssid[0] && strcasecmp(cur.bssid, connected_bssid) == 0) {
            cur.connected = 1;
        }
        nets[count++] = cur;
    }
    pclose(f);
    return count;
}

// Fallback independente de 'iw' usando wpa_cli status + /proc/net/wireless
static int parse_proc_wireless_dbm(const char *iface) {
    FILE *f = fopen("/proc/net/wireless", "r");
    if (!f) return -100;

    char line[256] = {0};
    int dbm = -100;
    size_t iface_len = strlen(iface);
    while (fgets(line, sizeof(line), f)) {
        char *p = line;
        while (*p && isspace((unsigned char)*p)) p++;
        if (strncmp(p, iface, iface_len) == 0 && p[iface_len] == ':') {
            int status = 0;
            double link_q = 0.0, level_q = -100.0;
            if (sscanf(p + iface_len + 1, "%d %lf %lf", &status, &link_q, &level_q) >= 3) {
                if (level_q < 0.0) {
                    dbm = (int)level_q;
                } else if (level_q > 0.0 && level_q <= 100.0) {
                    dbm = (int)(level_q / 2.0 - 100.0);
                }
            }
            break;
        }
    }
    fclose(f);
    return dbm;
}

static int parse_wpa_cli_status(const char *iface, char *out_ssid, char *out_bssid, int *out_dbm, int *out_freq) {
    char *argv[] = {"wpa_cli", "-i", (char *)iface, "status", NULL};
    char output[4096] = {0};
    if (exec_wpa_cli(argv, output, sizeof(output)) != 0 || output[0] == '\0') {
        return 0;
    }

    int completed = 0;
    char *saveptr = NULL;
    char *line = strtok_r(output, "\n", &saveptr);
    while (line) {
        if (strncmp(line, "wpa_state=", 10) == 0) {
            if (strncmp(line + 10, "COMPLETED", 9) == 0) completed = 1;
        } else if (strncmp(line, "ssid=", 5) == 0) {
            safe_copy(out_ssid, 64, line + 5);
        } else if (strncmp(line, "bssid=", 6) == 0) {
            safe_copy(out_bssid, 32, line + 6);
        } else if (strncmp(line, "freq=", 5) == 0) {
            *out_freq = atoi(line + 5);
        }
        line = strtok_r(NULL, "\n", &saveptr);
    }

    if (!completed || out_ssid[0] == '\0') {
        out_ssid[0] = '\0';
        out_bssid[0] = '\0';
        *out_freq = 0;
        return 0;
    }

    *out_dbm = parse_proc_wireless_dbm(iface);
    return 1;
}

static int parse_nm_wifi_scan(const char *iface, const char *connected_bssid, WifiNetwork *nets, int max_nets) {
    char out[16384] = {0};
    char *argv[] = {"nmcli", "-t", "-f", "IN-USE,SSID,BSSID,SIGNAL,CHAN,SECURITY", "device", "wifi", "list", "ifname", (char *)iface, NULL};
    if (exec_nmcli(argv, out, sizeof(out)) != 0 || out[0] == '\0') {
        return 0;
    }

    int count = 0;
    char *saveptr = NULL;
    char *line = strtok_r(out, "\n", &saveptr);
    while (line && count < max_nets) {
        char fields[8][128];
        int nf = split_nm_terse_fields(line, fields, 8);
        if (nf >= 6 && fields[1][0] != '\0') {
            WifiNetwork cur;
            memset(&cur, 0, sizeof(cur));
            safe_copy(cur.ssid, sizeof(cur.ssid), fields[1]);
            safe_copy(cur.bssid, sizeof(cur.bssid), fields[2]);
            int pct = atoi(fields[3]);
            if (pct < 0) pct = 0;
            if (pct > 100) pct = 100;
            cur.signal_pct = pct;
            cur.signal_dbm = (pct / 2) - 100;
            int chan = atoi(fields[4]);
            if (chan > 14) {
                cur.freq = 5000 + chan * 5;
                safe_copy(cur.band, sizeof(cur.band), "5 GHz");
            } else {
                cur.freq = (chan == 14) ? 2484 : (2407 + chan * 5);
                safe_copy(cur.band, sizeof(cur.band), "2.4 GHz");
            }
            if (strstr(fields[5], "WPA3")) safe_copy(cur.security, sizeof(cur.security), "WPA3");
            else if (strstr(fields[5], "WPA2")) safe_copy(cur.security, sizeof(cur.security), "WPA2");
            else if (strstr(fields[5], "WPA")) safe_copy(cur.security, sizeof(cur.security), "WPA");
            else safe_copy(cur.security, sizeof(cur.security), "Open");

            if (fields[0][0] == '*' || (connected_bssid[0] && strcasecmp(cur.bssid, connected_bssid) == 0)) {
                cur.connected = 1;
            }
            nets[count++] = cur;
        }
        line = strtok_r(NULL, "\n", &saveptr);
    }
    return count;
}

static int compare_networks(const void *a, const void *b) {
    const WifiNetwork *na = (const WifiNetwork *)a;
    const WifiNetwork *nb = (const WifiNetwork *)b;

    if (na->connected != nb->connected) {
        return nb->connected - na->connected;
    }
    if (na->saved != nb->saved) {
        return nb->saved - na->saved;
    }
    return nb->signal_pct - na->signal_pct;
}

static void print_status_json(void) {
    int wifi_enabled = get_rfkill_wifi_state();

    // 1. Rede Cabeada (Ethernet)
    int eth_connected = 0;
    char eth_iface[32] = {0};
    char eth_ip[64] = {0};
    int eth_speed = 0;
    get_ethernet_info(&eth_connected, eth_iface, sizeof(eth_iface), eth_ip, sizeof(eth_ip), &eth_speed);

    // 2. Wi-Fi Conexão Atual
    char wifi_iface[32] = {0};
    get_wifi_interface(wifi_iface, sizeof(wifi_iface));
    char cur_ssid[64] = {0};
    char cur_bssid[32] = {0};
    int cur_dbm = -100;
    int cur_freq = 0;
    char cur_rate[32] = {0};
    char wifi_ip[64] = {0};
    int wifi_connected = 0;

    if (wifi_enabled) {
        wifi_connected = parse_iw_link(wifi_iface, cur_ssid, cur_bssid, &cur_dbm, &cur_freq, cur_rate);
        if (!wifi_connected) {
            wifi_connected = parse_wpa_cli_status(wifi_iface, cur_ssid, cur_bssid, &cur_dbm, &cur_freq);
        }
        if (wifi_connected) {
            get_ipv4_for_iface(wifi_iface, wifi_ip, sizeof(wifi_ip));
        }
    }

    int use_nm = is_nm_wifi_managed(wifi_iface);

    int cur_pct = 2 * (cur_dbm + 100);
    if (cur_pct < 0) cur_pct = 0;
    if (cur_pct > 100) cur_pct = 100;

    // 3. Scan Dump (Redes disponíveis)
    WifiNetwork raw_nets[MAX_NETWORKS];
    int raw_count = 0;
    if (wifi_enabled) {
        // Tenta primeiro wpa_cli scan_results (se o socket permitir acesso ao grupo netdev)
        raw_count = parse_wpa_cli_scan(wifi_iface, cur_bssid, raw_nets, MAX_NETWORKS);
        // Se wpa_cli retornou 0, usa iw scan dump ou nmcli
        if (raw_count <= 0) {
            raw_count = parse_scan_dump(wifi_iface, cur_bssid, raw_nets, MAX_NETWORKS);
        }
        if (raw_count <= 0 && use_nm) {
            raw_count = parse_nm_wifi_scan(wifi_iface, cur_bssid, raw_nets, MAX_NETWORKS);
        }
    }

    // Deduplicar redes por SSID mantendo a de melhor sinal
    WifiNetwork dedup_nets[MAX_NETWORKS];
    int dedup_count = 0;

    // Se estiver conectado, garantir que a rede conectada está no topo (índice 0)
    if (wifi_connected && cur_ssid[0] != '\0') {
        WifiNetwork conn_net;
        memset(&conn_net, 0, sizeof(conn_net));
        safe_copy(conn_net.ssid, sizeof(conn_net.ssid), cur_ssid);
        safe_copy(conn_net.bssid, sizeof(conn_net.bssid), cur_bssid);
        conn_net.signal_dbm = cur_dbm;
        conn_net.signal_pct = cur_pct;
        conn_net.freq = cur_freq;
        if (cur_freq >= 5000) safe_copy(conn_net.band, sizeof(conn_net.band), "5 GHz");
        else safe_copy(conn_net.band, sizeof(conn_net.band), "2.4 GHz");
        safe_copy(conn_net.security, sizeof(conn_net.security), "WPA2");
        conn_net.connected = 1;
        dedup_nets[dedup_count++] = conn_net;
    }

    for (int i = 0; i < raw_count; i++) {
        if (raw_nets[i].ssid[0] == '\0') continue;

        int found = 0;
        for (int j = 0; j < dedup_count; j++) {
            if (strcmp(dedup_nets[j].ssid, raw_nets[i].ssid) == 0) {
                found = 1;
                if (!dedup_nets[j].connected && raw_nets[i].signal_dbm > dedup_nets[j].signal_dbm) {
                    dedup_nets[j] = raw_nets[i];
                }
                break;
            }
        }
        if (!found && dedup_count < MAX_NETWORKS) {
            dedup_nets[dedup_count++] = raw_nets[i];
        }
    }

    // Marcar redes salvas e garantir que todas as redes já configuradas apareçam na lista
    ConfiguredNetwork conf_nets[MAX_NETWORKS];
    int conf_count = use_nm
        ? nm_list_networks(cur_ssid, conf_nets, MAX_NETWORKS)
        : wpa_list_networks(wifi_iface, conf_nets, MAX_NETWORKS);
    for (int i = 0; i < dedup_count; i++) {
        dedup_nets[i].saved = 0;
        for (int k = 0; k < conf_count; k++) {
            if (strcmp(dedup_nets[i].ssid, conf_nets[k].ssid) == 0) {
                dedup_nets[i].saved = 1;
                break;
            }
        }
    }

    // Adicionar redes salvas que não foram capturadas no scan atual
    for (int k = 0; k < conf_count; k++) {
        if (conf_nets[k].ssid[0] == '\0') continue;
        int found = 0;
        for (int i = 0; i < dedup_count; i++) {
            if (strcmp(dedup_nets[i].ssid, conf_nets[k].ssid) == 0) {
                found = 1;
                break;
            }
        }
        if (!found && dedup_count < MAX_NETWORKS) {
            WifiNetwork saved_net;
            memset(&saved_net, 0, sizeof(saved_net));
            safe_copy(saved_net.ssid, sizeof(saved_net.ssid), conf_nets[k].ssid);
            saved_net.signal_dbm = -70;
            saved_net.signal_pct = 60;
            saved_net.freq = 2412;
            safe_copy(saved_net.band, sizeof(saved_net.band), "2.4 GHz");
            safe_copy(saved_net.security, sizeof(saved_net.security), "WPA2");
            saved_net.connected = conf_nets[k].current;
            saved_net.saved = 1;
            dedup_nets[dedup_count++] = saved_net;
        }
    }

    // Ordenar: Conectada -> Salvas conhecidas -> Demais redes por intensidade de sinal
    qsort(dedup_nets, dedup_count, sizeof(WifiNetwork), compare_networks);

    // Gerar JSON de Linha Única Atômica
    char esc_ssid[128], esc_bssid[64], esc_rate[64], esc_ip[64];
    escape_json_string(cur_ssid, esc_ssid, sizeof(esc_ssid));
    escape_json_string(cur_bssid, esc_bssid, sizeof(esc_bssid));
    escape_json_string(cur_rate, esc_rate, sizeof(esc_rate));
    escape_json_string(wifi_ip, esc_ip, sizeof(esc_ip));

    printf("{\"wifi_enabled\":%d,"
           "\"ethernet\":{\"connected\":%d,\"interface\":\"%s\",\"ip\":\"%s\",\"speed\":%d},"
           "\"wifi\":{\"connected\":%d,\"interface\":\"%s\",\"ssid\":\"%s\",\"bssid\":\"%s\","
           "\"signal_dbm\":%d,\"signal_pct\":%d,\"freq\":%d,\"band\":\"%s\",\"bitrate\":\"%s\","
           "\"ip\":\"%s\",\"security\":\"WPA2\"},"
           "\"networks\":[",
           wifi_enabled,
           eth_connected, eth_iface, eth_ip, eth_speed,
           wifi_connected, wifi_iface, esc_ssid, esc_bssid,
           cur_dbm, cur_pct, cur_freq, cur_freq >= 5000 ? "5 GHz" : "2.4 GHz", esc_rate, esc_ip);

    for (int i = 0; i < dedup_count; i++) {
        char n_ssid[128], n_bssid[64];
        escape_json_string(dedup_nets[i].ssid, n_ssid, sizeof(n_ssid));
        escape_json_string(dedup_nets[i].bssid, n_bssid, sizeof(n_bssid));

        printf("%s{\"ssid\":\"%s\",\"bssid\":\"%s\",\"signal_dbm\":%d,\"signal_pct\":%d,"
               "\"freq\":%d,\"band\":\"%s\",\"security\":\"%s\",\"connected\":%s,\"saved\":%s}",
               (i > 0 ? "," : ""),
               n_ssid, n_bssid, dedup_nets[i].signal_dbm, dedup_nets[i].signal_pct,
               dedup_nets[i].freq, dedup_nets[i].band, dedup_nets[i].security,
               dedup_nets[i].connected ? "true" : "false",
               dedup_nets[i].saved ? "true" : "false");
    }
    printf("]}\n");
}

int main(int argc, char *argv[]) {
    char wifi_iface[32] = {0};
    get_wifi_interface(wifi_iface, sizeof(wifi_iface));

    if (argc < 2 || strcmp(argv[1], "status") == 0) {
        print_status_json();
        return 0;
    }

    if (strcmp(argv[1], "scan") == 0) {
        if (is_nm_wifi_managed(wifi_iface)) {
            char *argv_scan[] = {"nmcli", "device", "wifi", "rescan", "ifname", wifi_iface, NULL};
            if (exec_nmcli(argv_scan, NULL, 0) == 0) return 0;
        }
        char scan_cmd[128];
        snprintf(scan_cmd, sizeof(scan_cmd), "/sbin/wpa_cli -i %s scan >/dev/null 2>&1 &", wifi_iface);
        int r = system(scan_cmd);
        (void)r;
        return 0;
    }

    if (strcmp(argv[1], "toggle") == 0) {
        int st = get_rfkill_wifi_state();
        int block = st ? 1 : 0;
        set_rfkill_wifi(block);
        if (is_nm_wifi_managed(wifi_iface)) {
            char *argv_radio[] = {"nmcli", "radio", "wifi", block ? "off" : "on", NULL};
            exec_nmcli(argv_radio, NULL, 0);
        }
        return 0;
    }

    if (strcmp(argv[1], "on") == 0) {
        set_rfkill_wifi(0);
        if (is_nm_wifi_managed(wifi_iface)) {
            char *argv_radio[] = {"nmcli", "radio", "wifi", "on", NULL};
            exec_nmcli(argv_radio, NULL, 0);
        }
        return 0;
    }

    if (strcmp(argv[1], "off") == 0) {
        set_rfkill_wifi(1);
        if (is_nm_wifi_managed(wifi_iface)) {
            char *argv_radio[] = {"nmcli", "radio", "wifi", "off", NULL};
            exec_nmcli(argv_radio, NULL, 0);
        }
        return 0;
    }

    if (strcmp(argv[1], "connect") == 0) {
        if (argc < 3) {
            printf("{\"success\":false,\"error\":\"missing ssid\"}\n");
            return 1;
        }
        const char *ssid = argv[2];
        const char *password = (argc >= 4) ? argv[3] : NULL;
        int r = is_nm_wifi_managed(wifi_iface)
            ? nm_connect_wifi(wifi_iface, ssid, password)
            : connect_wifi(wifi_iface, ssid, password);
        printf("{\"success\":%s,\"ssid\":\"%s\"}\n", r == 0 ? "true" : "false", ssid);
        return r == 0 ? 0 : 1;
    }

    if (strcmp(argv[1], "disconnect") == 0) {
        if (is_nm_wifi_managed(wifi_iface)) {
            nm_disconnect_wifi(wifi_iface);
        } else {
            disconnect_wifi(wifi_iface);
        }
        printf("{\"success\":true}\n");
        return 0;
    }

    if (strcmp(argv[1], "forget") == 0) {
        if (argc < 3) {
            printf("{\"success\":false,\"error\":\"missing ssid\"}\n");
            return 1;
        }
        int r = is_nm_wifi_managed(wifi_iface)
            ? nm_forget_wifi(argv[2])
            : forget_wifi(wifi_iface, argv[2]);
        printf("{\"success\":%s}\n", r == 0 ? "true" : "false");
        return r == 0 ? 0 : 1;
    }

    print_status_json();
    return 0;
}
