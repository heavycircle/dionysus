#include <sys/ioctl.h>

#include <io.h>
#include <stdarg.h>

#include "libc_win32_internal.h"

static int screen_size(HANDLE h, struct winsize *ws)
{
    CONSOLE_SCREEN_BUFFER_INFO info;
    if (!GetConsoleScreenBufferInfo(h, &info))
        return 0;
    ws->ws_col    = (unsigned short)(info.srWindow.Right - info.srWindow.Left + 1);
    ws->ws_row    = (unsigned short)(info.srWindow.Bottom - info.srWindow.Top + 1);
    ws->ws_xpixel = 0;
    ws->ws_ypixel = 0;
    return 1;
}

// MinGW has no ioctl. This answers TIOCGWINSZ only: the size of the console's
// window, not of its scroll-back buffer, as a Linux terminal reports it.
int ioctl(int fd, unsigned long request, ...)
{
    va_list ap;
    va_start(ap, request);
    struct winsize *ws = va_arg(ap, struct winsize *);
    va_end(ap);
    if (request != TIOCGWINSZ)
    {
        errno = ENOTTY;
        return -1;
    }
    HANDLE h = (HANDLE)_get_osfhandle(fd);
    DWORD  mode;
    if (h == INVALID_HANDLE_VALUE)
    {
        errno = EBADF;
        return -1;
    }
    if (!ws)
    {
        errno = EFAULT;
        return -1;
    }
    if (screen_size(h, ws))
        return 0;
    // stdin on a console is its input side, which has no size: ask the
    // console's output, as Linux answers for any descriptor of the terminal.
    if (GetConsoleMode(h, &mode))
    {
        HANDLE out = CreateFileW(L"CONOUT$", GENERIC_READ | GENERIC_WRITE,
            FILE_SHARE_READ | FILE_SHARE_WRITE, NULL, OPEN_EXISTING, 0, NULL);
        int    ok  = out != INVALID_HANDLE_VALUE && screen_size(out, ws);
        if (out != INVALID_HANDLE_VALUE)
            CloseHandle(out);
        if (ok)
            return 0;
    }
    errno = ENOTTY;
    return -1;
}
