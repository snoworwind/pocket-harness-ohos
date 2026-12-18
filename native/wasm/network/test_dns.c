/* Unit test the actual address filter and pinning with a local resolver stub.
 * No changes to the environment, host resolver configuration or hosts file. */
#include <assert.h>
#define getaddrinfo fake_getaddrinfo
#define freeaddrinfo fake_freeaddrinfo
#include "wasm_net.c"

static const char *answer;
static unsigned lookups;

int fake_getaddrinfo(const char *host, const char *port, const struct addrinfo *hints,
                     struct addrinfo **results)
{
    static struct sockaddr_in addr[2];
    static struct addrinfo records[2];
    assert(!strcmp(host, "example.org.") && !port && hints->ai_family == AF_INET);
    lookups++;
    if (!answer) return EAI_NONAME;
    for (unsigned i = 0; i < 2; i++) {
        assert(inet_pton(AF_INET, i ? answer : "1.1.1.1", &addr[i].sin_addr) == 1);
        records[i].ai_family = AF_INET;
        records[i].ai_addr = (struct sockaddr *)&addr[i];
        records[i].ai_addrlen = sizeof(addr[i]);
    }
    records[0].ai_next = &records[1];
    *results = records;
    return 0;
}

void fake_freeaddrinfo(struct addrinfo *list) { assert(list); }

int main(void)
{
    WasmNet net = {0};
    assert(wasm_net_grant(&net, "127.0.0.1:443"));
    assert(wasm_net_grant(&net, "example.org:443"));
    assert(resolve(&net.grants[0]) == 0 && !lookups);
    WasmNetGrant *g = &net.grants[1];
    assert(resolve(g) == IO_ERROR);
    const char *blocked[] = {"0.0.0.0", "127.0.0.1", "127.3.2.1", "10.0.0.1", "100.64.1.2",
                             "172.31.1.1", "192.168.0.1", "169.254.169.254", "198.19.1.1",
                             "224.0.0.1", "255.255.255.255"};
    for (unsigned i = 0; i < COUNT(blocked); i++) {
        answer = blocked[i];
        assert(resolve(g) == DENIED && !g->address);
    }
    answer = "8.8.8.8";
    assert(resolve(g) == 0 && g->address == htonl(0x01010101));
    unsigned before = lookups;
    answer = "127.0.0.1";
    assert(resolve(g) == 0 && g->address == htonl(0x01010101) && lookups == before);
    return 0;
}
