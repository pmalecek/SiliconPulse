#ifndef CSMC_H
#define CSMC_H
#include <stdint.h>

/// Otevře spojení s AppleSMC. Vrací 0 při úspěchu.
int smc_open(void);
void smc_close(void);
/// Přečte klíč typu `flt ` (4 bajty). Vrací 0 při úspěchu.
int smc_read_float(const char key[4], float *out);
/// Počet klíčů a jméno klíče na indexu (pro hledání senzorů).
uint32_t smc_key_count(void);
int smc_key_at(uint32_t index, char out[5]);
#endif
