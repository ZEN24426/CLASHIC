#include "../../entry/src/main/cpp/core_stop_epoch.h"
#define CHECK(condition) do { if (!(condition)) return __LINE__; } while (0)
int run_tests(void)
{
    char text[21];
    uint64_t out = 71;
    CHECK(clashic_parse_stop_epoch("0", 1, &out) && out == 0);
    CHECK(clashic_parse_stop_epoch("9007199254740993", 16, &out) && out == UINT64_C(9007199254740993));
    CHECK(clashic_parse_stop_epoch("18446744073709551615", 20, &out) && out == UINT64_MAX);
    out = 71;
    CHECK(!clashic_parse_stop_epoch("18446744073709551616", 20, &out) && out == 71);
    CHECK(!clashic_parse_stop_epoch("00", 2, &out));
    CHECK(!clashic_parse_stop_epoch("-1", 2, &out));
    CHECK(!clashic_parse_stop_epoch("1\0", 2, &out));
    CHECK(!clashic_parse_stop_epoch("1e1", 3, &out));
    CHECK(!clashic_parse_stop_epoch("", 0, &out));
    CHECK(!clashic_parse_stop_epoch(NULL, 1, &out));
    CHECK(!clashic_parse_stop_epoch("1", 1, NULL));
    CHECK(clashic_format_epoch(0, text) == 1 && text[0] == '0' && text[1] == 0);
    CHECK(clashic_format_epoch(UINT64_MAX, text) == 20 && clashic_parse_stop_epoch(text, 20, &out) && out == UINT64_MAX);
    CHECK(clashic_format_epoch(UINT64_C(9007199254740993), text) == 16 &&
          clashic_parse_stop_epoch(text, 16, &out) && out == UINT64_C(9007199254740993));
    return 0;
}
