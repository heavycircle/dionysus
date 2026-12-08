#pragma GCC system_header
// POSIX's <sys/select.h> on Windows, where MinGW ships none: select(), fd_set
// and the FD_* macros come from Winsock, which <sys/socket.h> brings in.
#ifndef DINO_WIN32_SYS_SELECT_H
#define DINO_WIN32_SYS_SELECT_H

#include <sys/socket.h>

#endif
