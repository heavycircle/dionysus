#pragma GCC system_header
// POSIX's <sys/ioctl.h> on Windows, where MinGW ships none, for one request:
// ioctl(fd, TIOCGWINSZ, &ws), the console's size. The SDK defines ioctl
// (sdk/src/libc/ioctl_win32.c); any other request fails with ENOTTY.
#ifndef DINO_WIN32_SYS_IOCTL_H
#define DINO_WIN32_SYS_IOCTL_H

struct winsize
{
    unsigned short ws_row;
    unsigned short ws_col;
    unsigned short ws_xpixel;
    unsigned short ws_ypixel;
};

#define TIOCGWINSZ 0x5413 // Linux's value

#ifndef DINO_NO_LIBC_SHIMS
#ifdef __cplusplus
extern "C"
{
#endif
int ioctl(int fd, unsigned long request, ...);
#ifdef __cplusplus
}
#endif
#endif

#endif
