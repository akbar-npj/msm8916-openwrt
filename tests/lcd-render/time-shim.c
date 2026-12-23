/* Test-only time shim: lets the offline harness pin the renderer's clock.
 * LCD_PREVIEW_TIME holds an epoch value; LCD_PREVIEW_TIME_FILE names a file
 * that is re-read on every call so a replay clock can advance between frames.
 * Not built into the target package. */
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

time_t __real_time(time_t *out);

time_t __wrap_time(time_t *out)
{
	const char *path = getenv("LCD_PREVIEW_TIME_FILE");
	const char *value = getenv("LCD_PREVIEW_TIME");
	time_t result;

	if (path && *path) {
		FILE *f = fopen(path, "r");
		long long n = 0;

		if (f) {
			if (fscanf(f, "%lld", &n) != 1)
				n = 0;
			fclose(f);
			result = (time_t)n;
			if (out)
				*out = result;
			return result;
		}
	}
	if (value && *value) {
		result = (time_t)strtoll(value, NULL, 10);
		if (out)
			*out = result;
		return result;
	}
	result = __real_time(NULL);
	if (out)
		*out = result;
	return result;
}
