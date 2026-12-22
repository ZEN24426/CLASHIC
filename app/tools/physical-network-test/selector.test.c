#include <stdint.h>
#ifdef CLASHIC_FREESTANDING
#include <stddef.h>

/* Clang may lower aggregate copies and initialization to these routines. */
void *memcpy(void *dest, const void *src, size_t count) {
    volatile unsigned char *output = dest;
    const unsigned char *input = src;
    for (size_t i = 0; i < count; i++) output[i] = input[i];
    return dest;
}

void *memset(void *dest, int value, size_t count) {
    volatile unsigned char *output = dest;
    for (size_t i = 0; i < count; i++) output[i] = (unsigned char)value;
    return dest;
}
#else
#include <stdio.h>
#include <string.h>
#endif

/* Minimal injectible model of the SDK structs used by the selector. */
#define NETCONN_MAX_NET_SIZE 32
#define NETCONN_MAX_CAP_SIZE 32
#define NETCONN_MAX_BEARER_TYPE_SIZE 32
enum { NETCONN_NET_CAPABILITY_INTERNET = 12, NETCONN_NET_CAPABILITY_NOT_VPN = 15,
       NETCONN_NET_CAPABILITY_VALIDATED = 16 };
enum { NETCONN_BEARER_CELLULAR = 0, NETCONN_BEARER_WIFI = 1,
       NETCONN_BEARER_BLUETOOTH = 2, NETCONN_BEARER_ETHERNET = 3, NETCONN_BEARER_VPN = 4 };
typedef struct { int32_t netId; } NetConn_NetHandle;
typedef struct { int32_t netHandleListSize; NetConn_NetHandle netHandles[NETCONN_MAX_NET_SIZE]; } NetConn_NetHandleList;
typedef struct { int32_t netCapsSize, bearerTypesSize; int32_t netCaps[NETCONN_MAX_CAP_SIZE];
                 int32_t bearerTypes[NETCONN_MAX_BEARER_TYPE_SIZE]; } NetConn_NetCapabilities;
static NetConn_NetHandleList fixtureList;
static NetConn_NetCapabilities fixtureCaps[NETCONN_MAX_NET_SIZE];
static int32_t allResult;
static int32_t capResult[NETCONN_MAX_NET_SIZE];
static int32_t OH_NetConn_GetAllNets(NetConn_NetHandleList *list) { *list = fixtureList; return allResult; }
static int32_t OH_NetConn_GetNetCapabilities(NetConn_NetHandle *handle, NetConn_NetCapabilities *caps) {
    int32_t index = handle->netId - 1;
    if (index < 0 || index >= NETCONN_MAX_NET_SIZE) return 401;
    *caps = fixtureCaps[index]; return capResult[index];
}

/* SELECTOR_INSERTION */

static void reset(void) {
    memset(&fixtureList, 0, sizeof fixtureList);
    memset(fixtureCaps, 0, sizeof fixtureCaps);
    memset(capResult, 0, sizeof capResult);
    allResult = 0;
}
static void add(int32_t id, int32_t bearer, int isValidated) {
    int32_t index = fixtureList.netHandleListSize++;
    fixtureList.netHandles[index].netId = id;
    NetConn_NetCapabilities *caps = &fixtureCaps[id - 1];
    caps->netCaps[caps->netCapsSize++] = NETCONN_NET_CAPABILITY_INTERNET;
    caps->netCaps[caps->netCapsSize++] = NETCONN_NET_CAPABILITY_NOT_VPN;
    if (isValidated) caps->netCaps[caps->netCapsSize++] = NETCONN_NET_CAPABILITY_VALIDATED;
    caps->bearerTypes[caps->bearerTypesSize++] = bearer;
}
static int expect(const char *label, int wantedStage, int wantedId) {
    int32_t id = -1, code = -1;
    int stage = clashic_find_physical_net(&id, &code);
    if (stage != wantedStage || (stage == 0 && id != wantedId)) {
#ifdef CLASHIC_FREESTANDING
        (void)label;
#else
        fprintf(stderr, "%s: stage=%d id=%d code=%d\n", label, stage, id, code);
#endif
        return 1;
    }
    return 0;
}
int main(void) {
    reset(); add(1, NETCONN_BEARER_WIFI, 1);
    if (expect("ordinary wifi", 0, 1)) return 1;
    reset(); add(1, NETCONN_BEARER_WIFI, 1);
    fixtureCaps[0].bearerTypes[fixtureCaps[0].bearerTypesSize++] = NETCONN_BEARER_VPN;
    if (expect("contradictory wifi and vpn", 3, 0)) return 2;
    reset(); add(1, NETCONN_BEARER_ETHERNET, 1);
    fixtureCaps[0].bearerTypes[fixtureCaps[0].bearerTypesSize++] = NETCONN_BEARER_VPN;
    add(2, NETCONN_BEARER_CELLULAR, 1);
    if (expect("skip contradictory best candidate", 0, 2)) return 3;
    reset(); allResult = 201;
    if (expect("permission failure", 1, 0)) return 4;
    reset(); fixtureList.netHandleListSize = NETCONN_MAX_NET_SIZE + 1;
    if (expect("invalid list length", 2, 0)) return 5;
    return 0;
}
