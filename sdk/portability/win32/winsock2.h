#pragma GCC system_header
// clang-format off: one redeclaration per call, laid out to be read.
#include_next <winsock2.h>

#include "dino_portability.h"

// WINSOCK_API_LINKAGE keeps the redeclarations dllimport, like the originals.
// INCL_WINSOCK_API_PROTOTYPES 0 leaves the functions undeclared; unset means declared.
#if defined(DINO__WARNINGS) && !defined(DINO__WINSOCK2_H) && (defined(_WINSOCK2API_)) && (!defined(INCL_WINSOCK_API_PROTOTYPES) || INCL_WINSOCK_API_PROTOTYPES)
#define DINO__WINSOCK2_H

WINSOCK_API_LINKAGE __typeof__(WSAStartup) WSAStartup __attribute__((deprecated(
    "WSAStartup() is Windows-only, and the SDK starts Winsock itself; to check it started, use dino_net_init() from <dino/core/network.h>")));
WINSOCK_API_LINKAGE __typeof__(WSACleanup) WSACleanup __attribute__((deprecated(
    "WSACleanup() is Windows-only, and it breaks every open socket; nothing needs calling, as Windows releases Winsock at exit")));
WINSOCK_API_LINKAGE __typeof__(socket) socket __attribute__((deprecated(
    "socket() returns a SOCKET, not an int, on Windows; use dino_socket_create() from <dino/core/network.h>", "dino_socket_create")));
WINSOCK_API_LINKAGE __typeof__(accept) accept __attribute__((deprecated(
    "accept() returns a SOCKET on Windows; use dino_socket_accept() from <dino/core/network.h>", "dino_socket_accept")));
WINSOCK_API_LINKAGE __typeof__(connect) connect __attribute__((deprecated(
    "connect() reports errors through WSAGetLastError on Windows; use dino_socket_connect() from <dino/core/network.h>", "dino_socket_connect")));
WINSOCK_API_LINKAGE __typeof__(send) send __attribute__((deprecated(
    "send() takes a char buffer and a SOCKET on Windows; use dino_socket_send() from <dino/core/network.h>", "dino_socket_send")));
WINSOCK_API_LINKAGE __typeof__(closesocket) closesocket __attribute__((deprecated(
    "closesocket() is Windows-only; use dino_socket_close() from <dino/core/network.h>", "dino_socket_close")));
WINSOCK_API_LINKAGE __typeof__(ioctlsocket) ioctlsocket __attribute__((deprecated(
    "ioctlsocket() is Windows-only; use dino_socket_set_nonblocking() from <dino/core/network.h>")));
WINSOCK_API_LINKAGE __typeof__(recvfrom) recvfrom __attribute__((deprecated(
    "recvfrom() fails on a datagram larger than the buffer on Windows; use dino_socket_recvfrom() from <dino/core/network.h>", "dino_socket_recvfrom")));
WINSOCK_API_LINKAGE __typeof__(WSAGetLastError) WSAGetLastError __attribute__((deprecated(
    "WSAGetLastError() is Windows-only; the dino_socket_* calls report errors through dino_error() from <dino/core/error.h>")));
WINSOCK_API_LINKAGE __typeof__(WSASocketA) WSASocketA __attribute__((deprecated(
    "WSASocketA() is Windows-only; use dino_socket_create() from <dino/core/network.h>")));
WINSOCK_API_LINKAGE __typeof__(WSASocketW) WSASocketW __attribute__((deprecated(
    "WSASocketW() is Windows-only; use dino_socket_create() from <dino/core/network.h>")));
#if _WIN32_WINNT >= 0x0600
WINSOCK_API_LINKAGE __typeof__(WSAPoll) WSAPoll __attribute__((deprecated(
    "WSAPoll() is Windows-only; use poll() from <poll.h>, which works on every target", "poll")));
#endif

#endif
