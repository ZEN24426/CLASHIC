#include <assert.h>
#include <stddef.h>
#include <string.h>

/* The summary validator is the only part of the bridge compiled here: it owns
 * the numeric contract between the core's seventy-one integers and the JSON the
 * ArkTS page parses. */
#define CLASHIC_SUMMARY_TEST
#include "../../entry/src/main/cpp/config_inspection.c"

/* A consistent structural result: two proxies, one url-test group, two MATCH
 * rules and no providers. Every cross-field invariant in safe_result holds. */
static void base(int values[71])
{
	memset(values, 0, 71 * sizeof(int));
	values[0] = 2;
	values[1] = 1;
	values[2] = 2;
	values[3] = 1;
	values[28] = 1;
	values[40] = 2;
	values[70] = -1;
}

int main(void)
{
	int values[71];
	char out[MAX_SUMMARY];

	base(values);
	assert(safe_result(7, values, out));
	assert(strncmp(out, "{\"code\":7,\"counts\":[", 20) == 0);
	assert(strstr(out, "],\"health\":-1}") != NULL);

	base(values);
	values[70] = 0;
	assert(safe_result(7, values, out));
	assert(strstr(out, "],\"health\":0}") != NULL);

	/* An index without a health-check group is a false claim. */
	base(values);
	values[28] = 0;
	values[70] = 0;
	assert(!safe_result(7, values, out));

	/* Only a complete structural result may carry an index; any other code
	 * reports -1 even when the core filled in a valid one. */
	base(values);
	values[70] = 0;
	assert(safe_result(3, values, out));
	assert(strstr(out, "],\"health\":-1}") != NULL);

	base(values);
	values[70] = 256;
	assert(!safe_result(7, values, out));
	values[70] = -2;
	assert(!safe_result(7, values, out));
	values[70] = 255;
	assert(safe_result(7, values, out));

	assert(!safe_result(8, values, out));
	assert(!safe_result(-1, values, out));
	assert(!safe_result(7, NULL, out));

	/* The fixed summary buffer must hold the largest accepted magnitudes. */
	memset(values, 0, sizeof(values));
	values[0] = 10000;
	values[1] = 10000;
	values[2] = 10000;
	values[5] = 10000;
	values[7] = values[8] = values[9] = values[10] = 2500;
	values[11] = values[12] = values[13] = values[14] = 2500;
	values[15] = values[16] = values[17] = values[18] = 2500;
	values[19] = 10000;
	values[24] = 2500;
	values[27] = values[28] = values[29] = values[30] = values[31] = 2000;
	values[40] = 10000;
	values[70] = 0;
	assert(safe_result(7, values, out));
	assert(strlen(out) < MAX_SUMMARY);
	assert(strstr(out, "],\"health\":0}") != NULL);
	return 0;
}
