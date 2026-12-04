#include "smc.h"
#include <IOKit/IOKitLib.h>
#include <string.h>
#include <notify.h>

uint32_t tidemark_notify_post(const char *name) { return notify_post(name); }

int tidemark_notify_state(const char *name, uint64_t *state) {
  int token;
  if (notify_register_check(name, &token) != NOTIFY_STATUS_OK) return -1;
  uint32_t r = notify_get_state(token, state);
  notify_cancel(token);
  return r == NOTIFY_STATUS_OK ? 0 : -2;
}

#define KERNEL_INDEX_SMC 2
#define SMC_CMD_READ_BYTES 5
#define SMC_CMD_WRITE_BYTES 6
#define SMC_CMD_READ_INDEX 8
#define SMC_CMD_READ_KEYINFO 9

typedef struct { char major, minor, build, reserved; uint16_t release; } smc_vers_t;
typedef struct { uint16_t version, length; uint32_t cpuPLimit, gpuPLimit, memPLimit; } smc_plimit_t;
typedef struct { uint32_t dataSize, dataType; char dataAttributes; } smc_keyinfo_t;
typedef struct {
  uint32_t key;
  smc_vers_t vers;
  smc_plimit_t pLimitData;
  smc_keyinfo_t keyInfo;
  char result, status, data8;
  uint32_t data32;
  uint8_t bytes[32];
} smc_data_t;

static io_connect_t conn = 0;

static uint32_t fourcc(const char *s) {
  return ((uint32_t)(uint8_t)s[0] << 24) | ((uint32_t)(uint8_t)s[1] << 16) |
         ((uint32_t)(uint8_t)s[2] << 8) | (uint32_t)(uint8_t)s[3];
}
static void unfourcc(uint32_t v, char out[5]) {
  out[0] = (char)(v >> 24); out[1] = (char)(v >> 16); out[2] = (char)(v >> 8); out[3] = (char)v; out[4] = 0;
}

int smc_open(void) {
  if (conn) return 0;
  io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
  if (!svc) return -1;
  kern_return_t kr = IOServiceOpen(svc, mach_task_self(), 0, &conn);
  IOObjectRelease(svc);
  return kr == KERN_SUCCESS ? 0 : -2;
}

void smc_close(void) { if (conn) { IOServiceClose(conn); conn = 0; } }

static int call(smc_data_t *in, smc_data_t *out) {
  size_t outSize = sizeof(smc_data_t);
  kern_return_t kr = IOConnectCallStructMethod(conn, KERNEL_INDEX_SMC, in, sizeof(smc_data_t), out, &outSize);
  if (kr != KERN_SUCCESS) return -3;
  if (out->result != 0) return -4;
  return 0;
}

static int keyinfo(uint32_t key, smc_keyinfo_t *info) {
  smc_data_t in, out;
  memset(&in, 0, sizeof in); memset(&out, 0, sizeof out);
  in.key = key; in.data8 = SMC_CMD_READ_KEYINFO;
  int r = call(&in, &out);
  if (r == 0) *info = out.keyInfo;
  return r;
}

int smc_read(const char *key, uint8_t *buf, uint32_t *size, char type_out[5]) {
  if (smc_open() != 0) return -1;
  smc_keyinfo_t info;
  int r = keyinfo(fourcc(key), &info);
  if (r) return r;
  smc_data_t in, out;
  memset(&in, 0, sizeof in); memset(&out, 0, sizeof out);
  in.key = fourcc(key); in.keyInfo.dataSize = info.dataSize; in.data8 = SMC_CMD_READ_BYTES;
  r = call(&in, &out);
  if (r) return r;
  uint32_t n = info.dataSize < *size ? info.dataSize : *size;
  if (n > 32) n = 32;
  memcpy(buf, out.bytes, n);
  *size = n;
  if (type_out) unfourcc(info.dataType, type_out);
  return 0;
}

int smc_write(const char *key, const uint8_t *buf, uint32_t size) {
  if (smc_open() != 0) return -1;
  smc_keyinfo_t info;
  int r = keyinfo(fourcc(key), &info);
  if (r) return r;
  if (info.dataSize != size || size > 32) return -5;
  smc_data_t in, out;
  memset(&in, 0, sizeof in); memset(&out, 0, sizeof out);
  in.key = fourcc(key); in.data8 = SMC_CMD_WRITE_BYTES; in.keyInfo.dataSize = size;
  memcpy(in.bytes, buf, size);
  return call(&in, &out);
}

uint32_t smc_key_count(void) {
  uint8_t b[4]; uint32_t n = 4;
  if (smc_read("#KEY", b, &n, NULL) != 0 || n != 4) return 0;
  return ((uint32_t)b[0] << 24) | ((uint32_t)b[1] << 16) | ((uint32_t)b[2] << 8) | b[3];
}

int smc_key_at(uint32_t index, char key_out[5]) {
  if (smc_open() != 0) return -1;
  smc_data_t in, out;
  memset(&in, 0, sizeof in); memset(&out, 0, sizeof out);
  in.data8 = SMC_CMD_READ_INDEX; in.data32 = index;
  int r = call(&in, &out);
  if (r == 0) unfourcc(out.key, key_out);
  return r;
}
