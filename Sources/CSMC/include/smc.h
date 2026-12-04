#ifndef PLATEAU_SMC_H
#define PLATEAU_SMC_H
#include <stdint.h>

// Minimal AppleSMC access. Reading works for any user; writing needs root.
int smc_open(void);
void smc_close(void);
// Returns 0 on success. *size is in/out (buffer capacity / bytes read).
int smc_read(const char *key, uint8_t *buf, uint32_t *size, char type_out[5]);
int smc_write(const char *key, const uint8_t *buf, uint32_t size);
uint32_t smc_key_count(void);
int smc_key_at(uint32_t index, char key_out[5]);
// Posts a Darwin notification (notify(3)).
uint32_t tidemark_notify_post(const char *name);
// Reads the state of a Darwin notification. Returns 0 on success.
int tidemark_notify_state(const char *name, uint64_t *state);

#endif
