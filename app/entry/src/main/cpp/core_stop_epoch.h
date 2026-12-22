#ifndef CLASHIC_CORE_STOP_EPOCH_H
#define CLASHIC_CORE_STOP_EPOCH_H
#include <stdint.h>
#include <stddef.h>
int clashic_parse_stop_epoch(const char *text, size_t size, uint64_t *out);
size_t clashic_format_epoch(uint64_t value, char out[21]);
#endif
