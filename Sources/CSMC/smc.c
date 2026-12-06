#include "smc.h"
#include <IOKit/IOKitLib.h>
#include <string.h>

typedef struct { char major, minor, build, reserved; uint16_t release; } SMCVersion;
typedef struct { uint16_t version, length; uint32_t cpu, gpu, mem; } SMCPLimit;
typedef struct { uint32_t dataSize, dataType; uint8_t attributes; } SMCKeyInfo;
typedef struct {
    uint32_t key; SMCVersion vers; SMCPLimit plimit; SMCKeyInfo info;
    uint8_t result, status, data8; uint32_t data32; uint8_t bytes[32];
} SMCParam;

enum { kSMCUserClient = 2, kCmdReadBytes = 5, kCmdReadIndex = 8, kCmdReadKeyInfo = 9 };

static io_connect_t conn = 0;

static uint32_t fourcc(const char k[4]) {
    return ((uint32_t)(uint8_t)k[0] << 24) | ((uint32_t)(uint8_t)k[1] << 16) | ((uint32_t)(uint8_t)k[2] << 8) | (uint8_t)k[3];
}

static int call(SMCParam *in, SMCParam *out) {
    size_t size = sizeof(SMCParam);
    return IOConnectCallStructMethod(conn, kSMCUserClient, in, sizeof(SMCParam), out, &size);
}

int smc_open(void) {
    if (conn) return 0;
    io_service_t s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!s) return -1;
    kern_return_t r = IOServiceOpen(s, mach_task_self(), 0, &conn);
    IOObjectRelease(s);
    return r == KERN_SUCCESS ? 0 : -1;
}

void smc_close(void) {
    if (conn) { IOServiceClose(conn); conn = 0; }
}

static int read_info(uint32_t key, SMCKeyInfo *info) {
    SMCParam in = {0}, out = {0};
    in.key = key; in.data8 = kCmdReadKeyInfo;
    if (call(&in, &out) != KERN_SUCCESS || out.result) return -1;
    *info = out.info;
    return 0;
}

int smc_read_float(const char key[4], float *value) {
    if (!conn) return -1;
    uint32_t k = fourcc(key);
    SMCKeyInfo info;
    if (read_info(k, &info) || info.dataSize != 4 || info.dataType != fourcc("flt ")) return -1;
    SMCParam in = {0}, out = {0};
    in.key = k; in.info = info; in.data8 = kCmdReadBytes;
    if (call(&in, &out) != KERN_SUCCESS || out.result) return -1;
    memcpy(value, out.bytes, 4);
    return 0;
}

uint32_t smc_key_count(void) {
    if (!conn) return 0;
    SMCKeyInfo info;
    uint32_t k = fourcc("#KEY");
    if (read_info(k, &info)) return 0;
    SMCParam in = {0}, out = {0};
    in.key = k; in.info = info; in.data8 = kCmdReadBytes;
    if (call(&in, &out) != KERN_SUCCESS) return 0;
    return ((uint32_t)out.bytes[0] << 24) | ((uint32_t)out.bytes[1] << 16) | ((uint32_t)out.bytes[2] << 8) | out.bytes[3];
}

int smc_key_at(uint32_t index, char name[5]) {
    if (!conn) return -1;
    SMCParam in = {0}, out = {0};
    in.data8 = kCmdReadIndex; in.data32 = index;
    if (call(&in, &out) != KERN_SUCCESS || out.result) return -1;
    name[0] = out.key >> 24; name[1] = out.key >> 16; name[2] = out.key >> 8; name[3] = out.key; name[4] = 0;
    return 0;
}
