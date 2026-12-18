/* Outgoing TCP only. No WAMR socket extension, guest DNS API or guest fds. */
#include <arpa/inet.h>
#include <errno.h>
#include <netdb.h>
#include <poll.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

#include "wasm_net.h"

#define NET_MODULE "pocket_net_v1"
#define COUNT(a) (sizeof(a) / sizeof((a)[0]))
enum { DENIED = -1, BAD_HANDLE = -2, IO_ERROR = -3, LIMIT = -4 };

/* Require lower-case ASCII hostnames, at least two labels, and a letter
 * at the start of the final label. No search names, wildcards, IPv4 aliases
 * (including legacy integral/octal/hex notation), or .localhost. */
static bool dns_name(const char *host)
{
    const char *label = host;
    for (const char *p = host; ; p++) {
        if (*p == '.' || !*p) {
            if (p == label || p - label > 63 || *label == '-' || p[-1] == '-') return false;
            if (!*p)
                return label != host && *label >= 'a' && *label <= 'z' && strcmp(label, "localhost");
            label = p + 1;
        } else if (!(*p >= 'a' && *p <= 'z') && !(*p >= '0' && *p <= '9') && *p != '-') {
            return false;
        }
    }
}

bool wasm_net_grant(WasmNet *net, const char *endpoint)
{
    WasmNetGrant grant = {0};
    const char *sep = strchr(endpoint, ':');
    if (!sep || sep == endpoint || (size_t)(sep - endpoint) >= sizeof(grant.host)
        || sep[1] < '1' || sep[1] > '9' || net->count >= COUNT(net->grants)) return false;
    unsigned port = 0;
    for (const char *p = sep + 1; *p; p++) {
        if (*p < '0' || *p > '9') return false;
        port = port * 10 + (*p - '0');
        if (port > 65535) return false;
    }
    grant.port = (uint16_t)port;
    memcpy(grant.host, endpoint, sep - endpoint);
    struct in_addr addr;
    if (inet_pton(AF_INET, grant.host, &addr) == 1) {
        char canonical[INET_ADDRSTRLEN];
        unsigned first = ntohl(addr.s_addr) >> 24;
        if (!first || first >= 224 || !inet_ntop(AF_INET, &addr, canonical, sizeof(canonical))
            || strcmp(canonical, grant.host)) return false;
        grant.address = addr.s_addr;
    } else if (!dns_name(grant.host)) {
        return false;
    }
    net->grants[net->count++] = grant;
    return true;
}

/* Conservative exclusions for DNS grants. Loopback/private LAN access
 * requires a separate, literal address grant and an exact guest match. */
static bool public_ipv4(uint32_t address)
{
    uint32_t a = ntohl(address);
    unsigned first = a >> 24, second = (a >> 16) & 255;
    return first && first != 10 && first != 127 && first < 224
        && !(first == 100 && second >= 64 && second <= 127)
        && !(first == 169 && second == 254)
        && !(first == 172 && second >= 16 && second <= 31)
        && !(first == 192 && (second == 0 || second == 168 || (a >> 8) == 0xc05863))
        && !(first == 198 && (second == 18 || second == 19 || (a >> 8) == 0xc63364))
        && (a >> 8) != 0xcb0071;
}

/* Resolve only the operator's literal name after matching it, and pin a
 * checked address for the invocation. Never resolve the guest buffer. */
static int resolve(WasmNetGrant *grant)
{
    if (grant->address) return 0;
    char fqdn[sizeof(grant->host) + 1];
    size_t len = strlen(grant->host);
    memcpy(fqdn, grant->host, len);
    memcpy(fqdn + len, ".", 2);
    struct addrinfo hints = { .ai_family = AF_INET, .ai_socktype = SOCK_STREAM };
    struct addrinfo *list = NULL;
    if (getaddrinfo(fqdn, NULL, &hints, &list) != 0 || !list) return IO_ERROR;
    uint32_t selected = 0;
    for (struct addrinfo *it = list; it; it = it->ai_next) {
        if (it->ai_family != AF_INET || !it->ai_addr || it->ai_addrlen < sizeof(struct sockaddr_in)) {
            selected = 0;
            break;
        }
        uint32_t address = ((struct sockaddr_in *)it->ai_addr)->sin_addr.s_addr;
        if (!public_ipv4(address)) {
            selected = 0;
            break;
        }
        if (!selected) selected = address;
    }
    freeaddrinfo(list);
    grant->address = selected;
    return selected ? 0 : DENIED;
}

static bool ready(int fd, short events)
{
    struct pollfd pfd = { .fd = fd, .events = events };
    return poll(&pfd, 1, 5000) > 0 && (pfd.revents & (events | POLLHUP));
}

static int32_t net_connect(wasm_exec_env_t env, const char *host, uint32_t len, uint32_t port)
{
    WasmNet *net = wasm_runtime_get_function_attachment(env);
    WasmNetGrant *grant = NULL;
    for (unsigned i = 0; i < net->count; i++) {
        WasmNetGrant *g = &net->grants[i];
        if (port == g->port && len == strlen(g->host) && !memcmp(g->host, host, len)) {
            grant = g;
            break;
        }
    }
    if (!grant) return DENIED;
    unsigned slot = 0;
    while (slot < COUNT(net->slots) && net->slots[slot].handle) slot++;
    if (slot == COUNT(net->slots) || net->attempts >= 128) return LIMIT;
    net->attempts++;
    int status = resolve(grant);
    if (status) return status;
    struct sockaddr_in peer = { .sin_family = AF_INET, .sin_addr.s_addr = grant->address,
                                .sin_port = htons(grant->port) };
    int fd = socket(AF_INET, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, IPPROTO_TCP);
    if (fd < 0) return IO_ERROR;
    if (connect(fd, (struct sockaddr *)&peer, sizeof(peer)) < 0) {
        int error = 0;
        socklen_t size = sizeof(error);
        if (errno != EINPROGRESS || !ready(fd, POLLOUT)
            || getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &size) || error) {
            close(fd);
            return IO_ERROR;
        }
    }
    net->slots[slot].fd = fd;
    net->slots[slot].handle = net->attempts;
    return (int32_t)net->slots[slot].handle;
}

static int32_t transfer(wasm_exec_env_t env, uint32_t handle, void *buf, uint32_t len, bool write_op)
{
    WasmNet *net = wasm_runtime_get_function_attachment(env);
    for (unsigned i = 0; handle && i < COUNT(net->slots); i++) {
        if (net->slots[i].handle != handle) continue;
        if (!len) return 0;
        if (len > 65536) return LIMIT;
        int fd = net->slots[i].fd;
        if (!ready(fd, write_op ? POLLOUT : POLLIN)) return IO_ERROR;
        ssize_t n = write_op ? send(fd, buf, len, MSG_NOSIGNAL) : recv(fd, buf, len, 0);
        return n < 0 ? IO_ERROR : (int32_t)n;
    }
    return BAD_HANDLE;
}

static int32_t net_read(wasm_exec_env_t env, uint32_t h, void *p, uint32_t n)
{
    return transfer(env, h, p, n, false);
}

static int32_t net_write(wasm_exec_env_t env, uint32_t h, void *p, uint32_t n)
{
    return transfer(env, h, p, n, true);
}

static int32_t net_close(wasm_exec_env_t env, uint32_t handle)
{
    WasmNet *net = wasm_runtime_get_function_attachment(env);
    for (unsigned i = 0; handle && i < COUNT(net->slots); i++) {
        if (net->slots[i].handle != handle) continue;
        net->slots[i].handle = 0;
        return close(net->slots[i].fd) ? IO_ERROR : 0;
    }
    return BAD_HANDLE;
}

/* WAMR's *~ checks the buffer and its adjacent i32 length before entry. */
bool wasm_net_register(WasmNet *net)
{
    if (!net->count) return true;
    net->symbols[0] = (NativeSymbol){ "connect", net_connect, "(*~i)i", net };
    net->symbols[1] = (NativeSymbol){ "read", net_read, "(i*~)i", net };
    net->symbols[2] = (NativeSymbol){ "write", net_write, "(i*~)i", net };
    net->symbols[3] = (NativeSymbol){ "close", net_close, "(i)i", net };
    return wasm_runtime_register_natives(NET_MODULE, net->symbols, COUNT(net->symbols));
}

bool wasm_net_import(const char *module, const char *name)
{
    return !strcmp(module, NET_MODULE) && (!strcmp(name, "connect") || !strcmp(name, "read")
                                         || !strcmp(name, "write") || !strcmp(name, "close"));
}

void wasm_net_destroy(WasmNet *net)
{
    for (unsigned i = 0; i < COUNT(net->slots); i++)
        if (net->slots[i].handle) close(net->slots[i].fd);
    memset(net, 0, sizeof(*net));
}
