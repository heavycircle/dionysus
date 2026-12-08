# Network

`#include <dino/core/network.h>` · `dino_core`

Sockets are the **POSIX calls on every target**. `<sys/socket.h>`, `<netinet/in.h>`, `<arpa/inet.h>`, `<netdb.h>` and `<poll.h>` work on Windows too: MinGW ships none of them, so the SDK provides them over Winsock. `bind`, `listen`, `recv`, `sendto`, `setsockopt`, `getsockname`, `shutdown`, `getaddrinfo`, `inet_pton` and `poll` take the same arguments and constants everywhere.

The SDK adds `dino_*` calls only where the platforms differ in a way the standard name can't hide:

- **A Windows socket is a `SOCKET`, not a file descriptor.** `close()` can't close one, so sockets are created and closed with `dino_socket_create` and `dino_socket_close`, and held in a `dino_socket_t`: an `int` on Linux and macOS, a `SOCKET` on Windows, so it goes to the POSIX calls without a cast.
- **`send()` raises `SIGPIPE` on Linux and macOS** when the peer has gone, which kills the process by default. `dino_socket_send` fails with `DINO_EPIPE` instead (or `DINO_ECONNRESET`, which Windows reports for a closed peer), on every platform.
- **Inheritance, would-block errors and datagrams differ.** `dino_socket_accept` makes sockets no child process inherits and keeps them blocking, `dino_socket_connect` reports a connect in progress as `DINO_EINPROGRESS` everywhere, and `dino_socket_recvfrom` cuts an oversized datagram to fit, as Linux does, where Windows fails the call.

Winsock needs `WSAStartup()` first. The SDK starts it before `main()` in any program that includes a socket header, so `getaddrinfo` works before the first socket.

## Example: an echo over loopback

A server and a client in one program. `connect()` completes against the listen backlog before `accept()`, so this needs no threads:

```c
#include <netdb.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>

#include <dino/core/network.h>

int main(void)
{
    struct addrinfo hints, *addr;
    memset(&hints, 0, sizeof(hints));
    hints.ai_family   = AF_INET;
    hints.ai_socktype = SOCK_STREAM;
    if (getaddrinfo("127.0.0.1", "19101", &hints, &addr) != 0)
        return 1;

    dino_socket_t server = dino_socket_create(addr->ai_family, addr->ai_socktype, 0);
    if (server == DINO_INVALID_SOCKET)
        return 1;
    dino_socket_set_reuseaddr(server, 1);
    if (bind(server, addr->ai_addr, addr->ai_addrlen) != 0 || listen(server, 4) != 0)
        return 1;

    dino_socket_t client = dino_socket_create(addr->ai_family, addr->ai_socktype, 0);
    if (client == DINO_INVALID_SOCKET
        || dino_socket_connect(client, addr->ai_addr, addr->ai_addrlen) != 0)
        return 1;
    dino_socket_t conn = dino_socket_accept(server, NULL, NULL);
    if (conn == DINO_INVALID_SOCKET)
        return 1;
    freeaddrinfo(addr);

    const char *msg     = "ping";
    char        buf[16] = { 0 };
    dino_socket_send(client, msg, strlen(msg), 0);
    int n = (int)recv(conn, buf, sizeof(buf) - 1, 0); // one small message arrives whole on loopback
    dino_socket_send(conn, buf, (size_t)n, 0);
    memset(buf, 0, sizeof(buf));
    n = (int)recv(client, buf, sizeof(buf) - 1, 0);
    printf("echoed %d bytes: %s\n", n, buf);

    dino_socket_close(conn);
    dino_socket_close(client);
    dino_socket_close(server);
    return strcmp(buf, msg) == 0 ? 0 : 1;
}
```

## Functions

| Function                                                     | Does                                                                                                                                                                                                                                                  | Returns                                                        |
| ------------------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------- |
| `dino_socket_create(domain, type, protocol)`                 | `socket(2)`: `AF_INET`, `AF_INET6` or `AF_UNIX`, `SOCK_STREAM` or `SOCK_DGRAM`, protocol `0` or `IPPROTO_*`. Never inherited by child processes; an `AF_INET6` socket starts v6-only on every platform.                                               | the socket, or `DINO_INVALID_SOCKET`                           |
| `dino_socket_close(sock)`                                    | `close(2)` on Linux and macOS, `closesocket` on Windows.                                                                                                                                                                                              | `0`, `-1`                                                      |
| `dino_socket_accept(sock, addr, len)`                        | `accept(2)`, with the peer's address in `addr` (may be `NULL`). The new socket is blocking and not inherited, and a signal doesn't interrupt the wait.                                                                                                | the new socket, or `DINO_INVALID_SOCKET`                       |
| `dino_socket_connect(sock, addr, len)`                       | `connect(2)`. In progress (non-blocking, or interrupted) is `-1` with `DINO_EINPROGRESS` on every platform.                                                                                                                                           | `0`, `-1`                                                      |
| `dino_socket_connect_timeout(sock, addr, len, timeout_ms)`   | Connect, giving up after `timeout_ms` (`-1`: as long as the system allows, about 21 s on Windows, 75 s on macOS and two minutes or more on Linux). `DINO_TIMEOUT` when either runs out. The socket is blocking afterwards. Since 1.0.                 | `0`, `DINO_TIMEOUT`, `-1`                                      |
| `dino_socket_set_timeouts(sock, recv_ms, send_ms)`           | Limit how long a blocking receive or send waits (`SO_RCVTIMEO`/`SO_SNDTIMEO`, a `timeval` on POSIX and a `DWORD` on Windows); `-1` is no limit (the default), `0` is refused. A receive or send that runs out fails with `DINO_ETIMEDOUT`. Since 1.0. | `0`, `-1`                                                      |
| `dino_socket_send(sock, buf, len, flags)`                    | `send(2)`, never raising `SIGPIPE`.                                                                                                                                                                                                                   | bytes sent, `-1` on error                                      |
| `dino_socket_recvfrom(sock, buf, len, flags, from, fromlen)` | `recvfrom(2)` as on Linux: an oversized datagram is cut to fit; `from` may be `NULL`.                                                                                                                                                                 | bytes received, `0` when a stream's peer closed, `-1` on error |
| `dino_socket_set_reuseaddr(sock, enable)`                    | So a server can rebind its port right after restarting (`SO_REUSEADDR` on Linux and macOS; Windows allows it already, and its `SO_REUSEADDR` would let another socket take the port, so it isn't set).                                                | `0`, `-1`                                                      |
| `dino_socket_set_nonblocking(sock, enable)`                  | `fcntl(O_NONBLOCK)` on Linux and macOS, `ioctlsocket(FIONBIO)` on Windows, which has no `fcntl`.                                                                                                                                                      | `0`, `-1`                                                      |
| `dino_socket_error(sock)`                                    | The error waiting on the socket (`SO_ERROR`) as a `DINO_E*` code: how a non-blocking connect ended.                                                                                                                                                   | `0`, or a `DINO_E*` code                                       |
| `dino_socket_last_error()`                                   | Why the last POSIX socket call on this thread failed, as a `DINO_E*` code: `errno` on Linux and macOS, `WSAGetLastError()` on Windows.                                                                                                                | a `DINO_E*` code                                               |
| `dino_net_init()`                                            | Start the socket subsystem now, to fail early with a clear message. Optional.                                                                                                                                                                         | `0`, `-1`                                                      |

The `dino_socket_*` calls report why they failed through [`dino_error()`](error.md). The POSIX calls report through `errno` on Linux and macOS and `WSAGetLastError()` on Windows; `dino_socket_last_error()` reads whichever applies.

## Sending and receiving whole messages

`#include <dino/util/network.h>` · `dino_util` · since 1.2

The loop every protocol needs around a short `send` or `recv`, for blocking stream sockets:

| Function                                 | Does                                                                                                                     |
| ---------------------------------------- | ------------------------------------------------------------------------------------------------------------------------ |
| `dino_socket_send_all(sock, buf, len)`   | Send every byte, calling `dino_socket_send` as often as it takes. `0`, or `-1` (part may be sent: close the connection). |
| `dino_socket_recv_exact(sock, buf, len)` | Receive exactly `len` bytes. Returns `len`; fewer if the peer closed first (`0` if before any); `-1` on failure.         |

```c
// A message with a 4-byte length in front, big-endian.
uint8_t  head[4];
if (dino_socket_recv_exact(sock, head, 4) != 4)
    return -1; // closed or failed
uint32_t len = (uint32_t)head[0] << 24 | head[1] << 16 | head[2] << 8 | head[3];
```

## Writing portable socket code

- **Buffers and option values** are `char *` on Windows. Cast option values: `setsockopt(s, SOL_SOCKET, SO_KEEPALIVE, (const char *)&on, sizeof(on))` builds on every target; a `void *` buffer converts on its own.
- **Return types:** `recv`, `send` and `sendto` return `ssize_t` on Linux and macOS and `int` on Windows. Store the result in an `int`.
- **Include order:** the socket headers include Winsock 2. On Windows, include them before `<windows.h>`, or define `WIN32_LEAN_AND_MEAN` first: `<windows.h>` alone brings in Winsock 1, which conflicts.
- **IPv4 and IPv6 are separate.** An IPv6 socket is v6-only on every platform (the systems default differently). For one dual-stack listener on `"::"`, clear `IPV6_V6ONLY` with `setsockopt` before `bind`.
- **Datagrams:** receive them with `dino_socket_recvfrom`. A plain `recv` of a datagram larger than the buffer fails on Windows. A client that went away doesn't break a UDP server: Windows would report the ICMP "port unreachable" from the next receive, and `dino_socket_create` turns that off.
- **Local sockets:** `AF_UNIX` stream sockets work on Windows 10 1803 and later too; see [local sockets](#local-af_unix-sockets).
- **`poll` and `select`** work on sockets everywhere; on Windows they don't take pipes or files (see [poll and select](io.md)).

## Linger, buffer sizes and multicast

These are plain `setsockopt` calls with the same names on every target; where they behave differently, it's in the details below.

- **Linger (`SO_LINGER`)** takes a `struct linger` everywhere. `l_onoff = 1, l_linger = 0` makes close send a reset instead of finishing the connection, on every platform: the peer sees `DINO_ECONNRESET`, and unsent data is thrown away. A timeout above 0 makes close wait for the data to go out on Linux and macOS. `l_linger` counts seconds on Linux but hundredths of a second on macOS, where `SO_LINGER_SEC` takes seconds; on Windows it does too, but a non-blocking socket fails the close with `WSAEWOULDBLOCK` instead, so leave linger off for non-blocking sockets.
- **Buffer sizes (`SO_SNDBUF`, `SO_RCVBUF`):** Linux doubles the value you set, for its own bookkeeping, and `getsockopt` reports the doubled size; macOS and Windows keep it as given. Set the size you want and don't compare what you read back. Linux also caps it at `/proc/sys/net/core/rmem_max` and `wmem_max` without an error; macOS fails with `ENOBUFS` above `kern.ipc.maxsockbuf`.
- **Multicast:** `struct ip_mreq` and `IP_ADD_MEMBERSHIP`, `IP_MULTICAST_IF`, `IP_MULTICAST_TTL` and `IP_MULTICAST_LOOP` exist on every target (Winsock's constants have other values, which the same source picks up). Bind the receiving socket to `INADDR_ANY` and the group's port, then join:

```c
struct ip_mreq join;
memset(&join, 0, sizeof(join));
inet_pton(AF_INET, "239.255.0.1", &join.imr_multiaddr);
join.imr_interface.s_addr = htonl(INADDR_ANY); // or one interface's address
if (setsockopt(sock, IPPROTO_IP, IP_ADD_MEMBERSHIP, (const char *)&join, sizeof(join)) != 0)
    perror("join failed"); // no multicast route: some containers and VPNs
```

- **IPv6 groups** use `struct ipv6_mreq` with an interface index (`0` for the default; `if_nametoindex` from `<net/if.h>` on Linux and macOS, from `<netioapi.h>` and `iphlpapi` on Windows, where the SDK's socket headers don't declare it), and `IPV6_JOIN_GROUP`, which Linux also calls `IPV6_ADD_MEMBERSHIP`. Use `IPV6_JOIN_GROUP`, the name all three have.

## Local (`AF_UNIX`) sockets

A socket with a file path for an address, for a control socket that opens no TCP port. Windows 10 version 1803 and later have them too, and the SDK provides `<sys/un.h>` there from 1.2:

```c
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>

struct sockaddr_un addr;
memset(&addr, 0, sizeof(addr));
addr.sun_family = AF_UNIX;
snprintf(addr.sun_path, sizeof(addr.sun_path), "app.sock");
remove(addr.sun_path); // left over from a run that didn't clean up
dino_socket_t s = dino_socket_create(AF_UNIX, SOCK_STREAM, 0);
if (s == DINO_INVALID_SOCKET || bind(s, (struct sockaddr *)&addr, sizeof(addr)) != 0 || listen(s, 8) != 0)
    perror("listen failed");
```

- **What works everywhere:** stream sockets (`SOCK_STREAM`) with a path, through `dino_socket_*`, `poll` and the [event loop](event.md). Remove the path with `remove` once done: `bind` fails while it exists.
- **Not on Windows:** datagram sockets, passing descriptors (`SCM_RIGHTS`) and `socketpair`, which Linux and macOS have; the abstract namespace (a `sun_path` that starts with `\0`) is Linux only.
- **Paths** are at most 107 bytes (103 on macOS), and are files: who may connect follows the permissions of the file on Linux and macOS, and of its directory on Windows.

## Pitfalls

- **Closing a socket doesn't stop a thread blocked on it.** A thread in an accept or receive wakes when another thread closes the socket on Windows, not on Linux (where `shutdown` wakes it, and the descriptor may meanwhile be reused). To be able to stop such a thread, wait with `poll`, a receive timeout or the [event loop](event.md) instead of blocking.
- **Short transfers.** `send` may send fewer bytes than asked, and `recv` returns whatever has arrived: a message can come in pieces, or several can come together. Loop until you have what your protocol says you should, or, on a blocking stream socket, use [`dino_socket_send_all` and `dino_socket_recv_exact`](#sending-and-receiving-whole-messages).
- **Non-blocking sockets** fail when they would have waited: the `dino_socket_*` calls with `DINO_EAGAIN` in `dino_error()`, the POSIX ones with `DINO_EAGAIN` from `dino_socket_last_error()`. Use `poll` or the [event loop](event.md) to learn when to call again.
- **Socket timeouts cover receives and sends only.** Linux also applies the receive limit to `accept` and the send limit to a blocking `connect`; Windows applies neither. To give up on those, use `poll`, the event loop, or `dino_socket_connect_timeout`.
- **After a timeout, close the socket.** A `dino_socket_connect_timeout` that ran out may still be connecting in the background, and Windows leaves a socket whose receive or send timed out in an undefined state, with data possibly lost or partly sent. Only `dino_socket_recvfrom` and `dino_socket_send` report a timeout as `DINO_ETIMEDOUT` everywhere: a raw `recv` says `EAGAIN` on Linux and macOS and `WSAETIMEDOUT` on Windows.
- **`dino_socket_connect_timeout` leaves the socket blocking,** whatever it was: Windows can't say which mode a socket is in, so it can't be put back. For a non-blocking client, use `dino_socket_connect` and wait as below.
- **A non-blocking `connect`** returns `-1` with `DINO_EINPROGRESS` once it has started. Wait for the socket to become writable, then call `dino_socket_error(sock)`: `0` means connected, anything else is why not. [Errors](error.md) has the whole sequence as a program.
- **Closing.** Close every socket exactly once, with `dino_socket_close`. A socket registered with an event loop must be removed from it (`dino_event_del_socket`) before it's closed.

See also: [`examples/network_example`](../../examples/network_example/main.c), [`examples/ipv6_example`](../../examples/ipv6_example/main.c), and the header for every parameter.
