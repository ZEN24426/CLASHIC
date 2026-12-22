#include "core_stop_epoch.h"

int clashic_parse_stop_epoch(const char *text, size_t size, uint64_t *out)
{
    if (text == NULL || out == NULL || size == 0 || size > 20) return 0;
    if (size > 1 && text[0] == '0') return 0;
    uint64_t result = 0;
    for (size_t i = 0; i < size; ++i) {
        unsigned char c = (unsigned char)text[i];
        if (c < '0' || c > '9') return 0;
        uint64_t digit = (uint64_t)(c - '0');
        if (result > (UINT64_MAX - digit) / 10) return 0;
        result = result * 10 + digit;
    }
    *out = result;
    return 1;
}

size_t clashic_format_epoch(uint64_t value, char out[21])
{
    char reversed[20];
    size_t count = 0;
    do {
        reversed[count++] = (char)('0' + value % 10);
        value /= 10;
    } while (value != 0);
    for (size_t i = 0; i < count; ++i) out[i] = reversed[count - i - 1];
    out[count] = '\0';
    return count;
}
