/* Test-only ioctl shim: satisfies the renderer's framebuffer queries so the
 * real drawing code can run against a regular file under a private mount
 * namespace.  Not built into the target package. */
#include <errno.h>
#include <stdarg.h>
#include <linux/fb.h>

int __wrap_ioctl(int fd, unsigned long request, ...)
{
	va_list ap;
	int result = 0;

	(void)fd;
	va_start(ap, request);
	switch (request) {
	case FBIOGET_VSCREENINFO:
		*va_arg(ap, struct fb_var_screeninfo *) =
			(struct fb_var_screeninfo){
				.xres = 128, .yres = 128, .bits_per_pixel = 32
			};
		break;
	case FBIOGET_FSCREENINFO:
		*va_arg(ap, struct fb_fix_screeninfo *) =
			(struct fb_fix_screeninfo){
				.line_length = 512, .smem_len = 65536
			};
		break;
	case FBIOPAN_DISPLAY:
		break;
	default:
		errno = ENOTTY;
		result = -1;
	}
	va_end(ap);
	return result;
}
