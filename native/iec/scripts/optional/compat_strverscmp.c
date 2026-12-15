/* compat_strverscmp.c — natural version comparison for tree's --sort=version.
 *
 * OHOS libc does not expose GNU strverscmp.  This is a small ASCII natural
 * comparison: digit runs are compared numerically, everything else bytewise.
 */
#include <ctype.h>
#include <stddef.h>

int strverscmp(const char *a, const char *b)
{
	const unsigned char *x = (const unsigned char *)a;
	const unsigned char *y = (const unsigned char *)b;

	while (*x && *y) {
		if (isdigit(*x) && isdigit(*y)) {
			while (*x == '0') x++;
			while (*y == '0') y++;
			const unsigned char *sx = x;
			const unsigned char *sy = y;
			while (isdigit(*x)) x++;
			while (isdigit(*y)) y++;
			size_t lx = (size_t)(x - sx);
			size_t ly = (size_t)(y - sy);
			if (lx != ly) return lx < ly ? -1 : 1;
			while (sx < x) {
				if (*sx != *sy) return *sx < *sy ? -1 : 1;
				sx++;
				sy++;
			}
			continue;
		}
		if (*x != *y) return *x < *y ? -1 : 1;
		x++;
		y++;
	}
	if (*x == *y) return 0;
	return *x ? 1 : -1;
}
