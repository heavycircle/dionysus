#pragma GCC system_header
// POSIX's <sys/un.h> on Windows, where MinGW ships none: Windows 10 1803 and
// later have AF_UNIX stream sockets, declared in <afunix.h>.
#ifndef DINO_WIN32_SYS_UN_H
#define DINO_WIN32_SYS_UN_H

// clang-format off: <afunix.h> needs Winsock first.
#include <sys/socket.h>
#include <afunix.h>
// clang-format on

#endif
