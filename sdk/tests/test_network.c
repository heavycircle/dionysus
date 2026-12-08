// Before utest.h, which declares QueryPerformanceCounter itself on Windows.
#ifdef _WIN32
#include <winsock2.h>

#include <windows.h>
#else
#include <fcntl.h>
#endif

#include <netdb.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/un.h>
#include <utest.h>

#include <dino/core/error.h>
#include <dino/core/event.h>
#include <dino/core/network.h>
#include <dino/core/time.h>
#include <dino/util/network.h>

#include "../src/core/thread_internal.h"
#include "net_helpers.h"

struct pair
{
    dino_socket_t server, client, peer;
};

// Listener, connected client and the accepted peer, all in one thread:
// connect() completes against the listen backlog before accept().
static int open_pair(struct pair *p, int domain, const char *ip)
{
    p->server = bound_socket(domain, SOCK_STREAM, ip, 1);
    p->client = dino_socket_create(domain, SOCK_STREAM, 0);
    p->peer   = DINO_INVALID_SOCKET;
    if (p->server == DINO_INVALID_SOCKET || p->client == DINO_INVALID_SOCKET)
        return -1;
    if (connect_to(p->client, ip, local_port(p->server)) != 0)
        return -1;
    p->peer = dino_socket_accept(p->server, NULL, NULL);
    return p->peer == DINO_INVALID_SOCKET ? -1 : 0;
}

static void close_pair(struct pair *p)
{
    if (p->peer != DINO_INVALID_SOCKET)
        dino_socket_close(p->peer);
    if (p->client != DINO_INVALID_SOCKET)
        dino_socket_close(p->client);
    if (p->server != DINO_INVALID_SOCKET)
        dino_socket_close(p->server);
}

static void echo(int *utest_result, int domain, const char *ip)
{
    struct pair p;
    ASSERT_EQ(0, open_pair(&p, domain, ip));

    char buf[8] = { 0 };
    EXPECT_EQ(4, dino_socket_send(p.client, "ping", 4, 0));
    EXPECT_EQ(4, recv_some(p.peer, buf, 4));
    EXPECT_STREQ("ping", buf);
    EXPECT_EQ(4, dino_socket_send(p.peer, "pong", 4, 0));
    memset(buf, 0, sizeof(buf));
    EXPECT_EQ(4, dino_socket_recvfrom(p.client, buf, 4, 0, NULL, NULL));
    EXPECT_STREQ("pong", buf);

    close_pair(&p);
}

UTEST(network, create_and_close)
{
    dino_socket_t s = dino_socket_create(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    ASSERT_NE(DINO_INVALID_SOCKET, s);
    EXPECT_EQ(0, dino_socket_close(s));
}

// Protocol 0 picks the type's usual protocol, as socket(2) does.
UTEST(network, create_takes_the_platform_constants)
{
    dino_socket_t s = dino_socket_create(AF_INET6, SOCK_DGRAM, 0);
    ASSERT_NE(DINO_INVALID_SOCKET, s);
    EXPECT_EQ(0, dino_socket_close(s));
    EXPECT_EQ(DINO_INVALID_SOCKET, dino_socket_create(-1, SOCK_STREAM, 0));
    EXPECT_NE(0, dino_error()); // which code depends on the platform
}

UTEST(network, close_invalid_socket_fails)
{
    EXPECT_EQ(-1, dino_socket_close(DINO_INVALID_SOCKET));
}

UTEST(network, echo_ipv4)
{
    echo(utest_result, AF_INET, "127.0.0.1");
}

UTEST(network, echo_ipv6)
{
    SKIP_WITHOUT_IPV6();
    echo(utest_result, AF_INET6, "::1");
}

// Linux defaults to dual-stack, Windows to v6-only: the SDK picks v6-only.
// The IPv4 side of a port is taken first, by a socket that doesn't listen: a
// v6-only socket can still bind the same port, where a dual-stack one would
// fail, and it doesn't take IPv4 connections. (Taking the IPv6 side first and
// then binding IPv4 to its port would race other programs: a port free for
// IPv6 can be in use for IPv4.)
UTEST(network, ipv6_sockets_are_v6_only_by_default)
{
    SKIP_WITHOUT_IPV6();
    dino_socket_t v4 = bound_socket(AF_INET, SOCK_STREAM, "0.0.0.0", 0);
    dino_socket_t v6 = dino_socket_create(AF_INET6, SOCK_STREAM, 0);
    dino_socket_t c  = dino_socket_create(AF_INET, SOCK_STREAM, 0);
    ASSERT_NE(DINO_INVALID_SOCKET, v4);
    int port = local_port(v4);
    EXPECT_EQ(0, bind_to(v6, "::", port));
    EXPECT_EQ(0, listen(v6, 1));
    EXPECT_EQ(-1, connect_to(c, "127.0.0.1", port));
    dino_socket_close(c);
    dino_socket_close(v6);
    dino_socket_close(v4);
}

// IPV6_V6ONLY through plain setsockopt makes a dual-stack listener.
UTEST(network, clearing_v6only_accepts_ipv4_peers)
{
    SKIP_WITHOUT_IPV6();
    dino_socket_t v6 = dino_socket_create(AF_INET6, SOCK_STREAM, 0);
    dino_socket_t c  = dino_socket_create(AF_INET, SOCK_STREAM, 0);
    ASSERT_EQ(0, set_int_option(v6, IPPROTO_IPV6, IPV6_V6ONLY, 0));
    ASSERT_EQ(0, bind_to(v6, "::", 0));
    ASSERT_EQ(0, listen(v6, 1));
    ASSERT_EQ(0, connect_to(c, "127.0.0.1", local_port(v6)));
    dino_socket_t peer = dino_socket_accept(v6, NULL, NULL);
    EXPECT_NE(DINO_INVALID_SOCKET, peer);
    EXPECT_EQ(2, dino_socket_send(c, "hi", 2, 0));
    char buf[2];
    EXPECT_EQ(2, recv_some(peer, buf, 2));
    dino_socket_close(peer);
    dino_socket_close(c);
    dino_socket_close(v6);
}

// Rebinding after a restart is the point; taking a port someone is listening
// on is not, though Windows' SO_REUSEADDR would allow it (wine doesn't).
UTEST(network, reuseaddr_never_shares_a_listening_port)
{
    dino_socket_t a = dino_socket_create(AF_INET, SOCK_STREAM, 0);
    dino_socket_t b = dino_socket_create(AF_INET, SOCK_STREAM, 0);
    EXPECT_EQ(0, dino_socket_set_reuseaddr(a, 1));
    EXPECT_EQ(0, dino_socket_set_reuseaddr(b, 1));
    ASSERT_EQ(0, bind_to(a, "127.0.0.1", 0));
    ASSERT_EQ(0, listen(a, 1));
    EXPECT_EQ(-1, bind_to(b, "127.0.0.1", local_port(a)));
    EXPECT_EQ(DINO_EADDRINUSE, dino_socket_last_error());
    EXPECT_EQ(0, dino_socket_set_reuseaddr(a, 0));
    EXPECT_EQ(-1, dino_socket_set_reuseaddr(DINO_INVALID_SOCKET, 1));
    dino_socket_close(b);
    dino_socket_close(a);
}

// Linux's SO_REUSEADDR lets a second datagram socket bind the same port and
// take the first one's datagrams; Windows never allows it through this call.
// On a datagram socket it does nothing, on both.
UTEST(network, reuseaddr_never_shares_a_udp_port)
{
    dino_socket_t a = dino_socket_create(AF_INET, SOCK_DGRAM, 0);
    dino_socket_t b = dino_socket_create(AF_INET, SOCK_DGRAM, 0);
    ASSERT_NE(DINO_INVALID_SOCKET, a);
    ASSERT_NE(DINO_INVALID_SOCKET, b);
    EXPECT_EQ(0, dino_socket_set_reuseaddr(a, 1));
    EXPECT_EQ(0, dino_socket_set_reuseaddr(b, 1));
    ASSERT_EQ(0, bind_to(a, "127.0.0.1", 0));
    EXPECT_EQ(-1, bind_to(b, "127.0.0.1", local_port(a)));
    dino_socket_close(b);
    dino_socket_close(a);
}

// A UDP server answers whoever sent the datagram, from recvfrom's address.
static void udp_answer(int *utest_result, int domain, const char *ip)
{
    dino_socket_t server = dino_socket_create(domain, SOCK_DGRAM, 0);
    dino_socket_t client = dino_socket_create(domain, SOCK_DGRAM, 0);
    ASSERT_NE(DINO_INVALID_SOCKET, server);
    ASSERT_NE(DINO_INVALID_SOCKET, client);
    ASSERT_EQ(0, bind_to(server, ip, 0));
    ASSERT_EQ(0, bind_to(client, ip, 0));

    ASSERT_EQ(4, sendto_ip(client, "ping", 4, ip, local_port(server)));
    char                    buf[16] = { 0 };
    struct sockaddr_storage from;
    socklen_t               fromlen = sizeof(from);
    ASSERT_EQ(
        4, dino_socket_recvfrom(server, buf, sizeof(buf), 0, (struct sockaddr *)&from, &fromlen));
    EXPECT_STREQ("ping", buf);
    EXPECT_EQ(domain, from.ss_family);

    // Answer to the address recvfrom reported.
    EXPECT_EQ(4, (int)sendto(server, "pong", 4, 0, (struct sockaddr *)&from, fromlen));
    memset(buf, 0, sizeof(buf));
    ASSERT_EQ(4, dino_socket_recvfrom(client, buf, sizeof(buf), 0, NULL, NULL));
    EXPECT_STREQ("pong", buf);
    dino_socket_close(client);
    dino_socket_close(server);
}

UTEST(network, udp_server_answers_the_sender_ipv4)
{
    udp_answer(utest_result, AF_INET, "127.0.0.1");
}

UTEST(network, udp_server_answers_the_sender_ipv6)
{
    SKIP_WITHOUT_IPV6();
    udp_answer(utest_result, AF_INET6, "::1");
}

// Windows would fail the call; both platforms return the datagram cut to fit.
UTEST(network, a_datagram_larger_than_the_buffer_is_cut_to_fit)
{
    dino_socket_t a = dino_socket_create(AF_INET, SOCK_DGRAM, 0);
    dino_socket_t b = dino_socket_create(AF_INET, SOCK_DGRAM, 0);
    ASSERT_EQ(0, bind_to(a, "127.0.0.1", 0));
    int port = local_port(a);
    ASSERT_EQ(10, sendto_ip(b, "0123456789", 10, "127.0.0.1", port));
    char buf[4] = { 0 };
    EXPECT_EQ(4, dino_socket_recvfrom(a, buf, sizeof(buf), 0, NULL, NULL));
    EXPECT_EQ(0, memcmp(buf, "0123", 4));
    dino_socket_close(b);
    dino_socket_close(a);
}

// A datagram to a port nobody listens on doesn't make the next receive fail
// (Windows reports the ICMP error there unless told not to).
UTEST(network, a_datagram_to_a_closed_port_doesnt_fail_the_next_receive)
{
    dino_socket_t gone   = dino_socket_create(AF_INET, SOCK_DGRAM, 0);
    dino_socket_t server = dino_socket_create(AF_INET, SOCK_DGRAM, 0);
    dino_socket_t client = dino_socket_create(AF_INET, SOCK_DGRAM, 0);
    ASSERT_EQ(0, bind_to(gone, "127.0.0.1", 0));
    ASSERT_EQ(0, bind_to(server, "127.0.0.1", 0));
    int gone_port = local_port(gone), server_port = local_port(server);
    dino_socket_close(gone);

    ASSERT_EQ(1, sendto_ip(server, "x", 1, "127.0.0.1", gone_port));
    dino_sleep_ms(50);
    ASSERT_EQ(1, sendto_ip(client, "y", 1, "127.0.0.1", server_port));
    char buf[4] = { 0 };
    EXPECT_EQ(1, dino_socket_recvfrom(server, buf, sizeof(buf), 0, NULL, NULL));
    EXPECT_EQ('y', buf[0]);
    dino_socket_close(client);
    dino_socket_close(server);
}

// accept reports the peer, which is the client's own local address.
UTEST(network, accept_reports_the_peer_address)
{
    dino_socket_t server = bound_socket(AF_INET, SOCK_STREAM, "127.0.0.1", 1);
    dino_socket_t client = dino_socket_create(AF_INET, SOCK_STREAM, 0);
    ASSERT_NE(DINO_INVALID_SOCKET, server);
    ASSERT_EQ(0, connect_to(client, "127.0.0.1", local_port(server)));
    struct sockaddr_in peer;
    socklen_t          len  = sizeof(peer);
    dino_socket_t      conn = dino_socket_accept(server, (struct sockaddr *)&peer, &len);
    ASSERT_NE(DINO_INVALID_SOCKET, conn);
    EXPECT_EQ(AF_INET, peer.sin_family);
    EXPECT_EQ(local_port(client), ntohs(peer.sin_port));
    EXPECT_EQ(DINO_INVALID_SOCKET, dino_socket_accept(server, (struct sockaddr *)&peer, NULL));
    EXPECT_EQ(DINO_EINVAL, dino_error());
    dino_socket_close(conn);
    dino_socket_close(client);
    dino_socket_close(server);
}

// The POSIX calls take a dino_socket_t on every target, with the same
// constants: setsockopt, getsockname, shutdown, getaddrinfo.
UTEST(network, posix_calls_work_on_a_dino_socket)
{
    struct pair p;
    ASSERT_EQ(0, open_pair(&p, AF_INET, "127.0.0.1"));
    EXPECT_EQ(0, set_int_option(p.client, IPPROTO_TCP, TCP_NODELAY, 1));
    // getsockname on the listener, getpeername on the client: the same port.
    struct sockaddr_in to;
    socklen_t          to_len = sizeof(to);
    ASSERT_EQ(0, getpeername(p.client, (struct sockaddr *)&to, &to_len));
    EXPECT_EQ(local_port(p.server), ntohs(to.sin_port));
    EXPECT_EQ(0, shutdown(p.client, SHUT_WR));
    char buf[4];
    EXPECT_EQ(0, recv_some(p.peer, buf, sizeof(buf)));
    close_pair(&p);

    struct addrinfo hints, *res = NULL;
    memset(&hints, 0, sizeof(hints));
    hints.ai_family   = AF_INET;
    hints.ai_socktype = SOCK_STREAM;
    hints.ai_flags    = AI_NUMERICHOST;
    ASSERT_EQ(0, getaddrinfo("127.0.0.1", "80", &hints, &res));
    EXPECT_EQ(AF_INET, res->ai_family);
    freeaddrinfo(res);
}

// Raw calls report why they failed through dino_socket_last_error, from errno
// on Linux and WSAGetLastError on Windows.
UTEST(network, last_error_reads_a_failed_posix_call)
{
    dino_socket_t s = dino_socket_create(AF_INET, SOCK_STREAM, 0);
    ASSERT_NE(DINO_INVALID_SOCKET, s);
    char buf[1];
    EXPECT_GT(0, recv_some(s, buf, 1));
    EXPECT_EQ(DINO_ENOTCONN, dino_socket_last_error());
    dino_socket_close(s);
}

/* ---- dino_socket_send_all and dino_socket_recv_exact (dino/util) ---- */

#define BIG (4 << 20) // well past both sides' socket buffers

struct big_send
{
    dino_socket_t sock;
    const char   *data;
    int           result;
};

static void *send_big(void *arg)
{
    struct big_send *s = arg;
    s->result          = dino_socket_send_all(s->sock, s->data, BIG);
    return NULL;
}

UTEST(network, send_all_and_recv_exact_move_every_byte)
{
    struct pair p;
    ASSERT_EQ(0, open_pair(&p, AF_INET, "127.0.0.1"));
    char *out = malloc(BIG), *in = malloc(BIG);
    ASSERT_TRUE(out && in);
    for (int i = 0; i < BIG; i++)
        out[i] = (char)(i * 7 + i / 251);

    struct big_send s = { p.client, out, -2 };
    pthread_t       t;
    ASSERT_EQ(0, pthread_create(&t, NULL, send_big, &s));
    EXPECT_EQ(BIG, dino_socket_recv_exact(p.peer, in, BIG));
    pthread_join(t, NULL);
    EXPECT_EQ(0, s.result);
    EXPECT_EQ(0, memcmp(out, in, BIG));
    free(out);
    free(in);
    close_pair(&p);
}

UTEST(network, recv_exact_stops_short_when_the_peer_closes)
{
    struct pair p;
    ASSERT_EQ(0, open_pair(&p, AF_INET, "127.0.0.1"));
    ASSERT_EQ(0, dino_socket_send_all(p.client, "abc", 3));
    dino_socket_close(p.client);
    p.client = DINO_INVALID_SOCKET;
    char buf[10];
    EXPECT_EQ(3, dino_socket_recv_exact(p.peer, buf, sizeof(buf)));
    EXPECT_EQ(0, memcmp(buf, "abc", 3));
    EXPECT_EQ(0, dino_socket_recv_exact(p.peer, buf, sizeof(buf)));
    close_pair(&p);
}

// The docs' multicast join: the same source on every target, though Winsock's
// IP_ADD_MEMBERSHIP has another value. A host without a multicast route
// (some containers) can't join, which skips the test.
UTEST(network, multicast_join_and_receive_over_loopback)
{
    dino_socket_t rx = bound_socket(AF_INET, SOCK_DGRAM, "0.0.0.0", 0);
    ASSERT_NE(DINO_INVALID_SOCKET, rx);
    struct ip_mreq join;
    memset(&join, 0, sizeof(join));
    inet_pton(AF_INET, "239.255.77.77", &join.imr_multiaddr);
    join.imr_interface.s_addr = htonl(INADDR_LOOPBACK);
    if (setsockopt(rx, IPPROTO_IP, IP_ADD_MEMBERSHIP, (const char *)&join, sizeof(join)) != 0)
    {
        dino_socket_close(rx);
        UTEST_SKIP("this host can't join a multicast group on loopback");
    }
    ASSERT_EQ(0, dino_socket_set_timeouts(rx, 5000, -1)); // fail rather than hang
    dino_socket_t tx = dino_socket_create(AF_INET, SOCK_DGRAM, 0);
    ASSERT_NE(DINO_INVALID_SOCKET, tx);
    struct in_addr via;
    via.s_addr = htonl(INADDR_LOOPBACK);
    EXPECT_EQ(0, setsockopt(tx, IPPROTO_IP, IP_MULTICAST_IF, (const char *)&via, sizeof(via)));
    EXPECT_EQ(5, sendto_ip(tx, "hello", 5, "239.255.77.77", local_port(rx)));
    char buf[8] = { 0 };
    EXPECT_EQ(5, recv_some(rx, buf, sizeof(buf)));
    EXPECT_STREQ("hello", buf);
    dino_socket_close(tx);
    dino_socket_close(rx);
}

// Windows 10 1803 and later have AF_UNIX stream sockets; the SDK provides
// <sys/un.h> there. The socket's path is a file, removed like one.
UTEST(network, unix_socket_echoes_through_an_event_loop)
{
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    snprintf(addr.sun_path, sizeof(addr.sun_path), "test_network.sock");
    remove(addr.sun_path);

    dino_socket_t listener = dino_socket_create(AF_UNIX, SOCK_STREAM, 0);
#ifdef _WIN32
    // wine 10 has no AF_UNIX; Windows has had it since 10 1803.
    int wine = GetProcAddress(GetModuleHandleA("ntdll.dll"), "wine_get_version") != NULL;
    if (listener == DINO_INVALID_SOCKET && wine)
        UTEST_SKIP("this wine has no AF_UNIX sockets");
#endif
    ASSERT_NE(DINO_INVALID_SOCKET, listener);
    ASSERT_EQ(0, bind(listener, (struct sockaddr *)&addr, sizeof(addr)));
    ASSERT_EQ(0, listen(listener, 1));
    dino_socket_t client = dino_socket_create(AF_UNIX, SOCK_STREAM, 0);
    ASSERT_NE(DINO_INVALID_SOCKET, client);
    ASSERT_EQ(0, dino_socket_connect(client, (struct sockaddr *)&addr, sizeof(addr)));
    dino_socket_t server = dino_socket_accept(listener, NULL, NULL);
    ASSERT_NE(DINO_INVALID_SOCKET, server);

    dino_event_loop_t loop = dino_event_loop_create();
    ASSERT_TRUE(loop != DINO_INVALID_EVENT_LOOP);
    ASSERT_EQ(0, dino_event_add_socket(loop, server, DINO_EVENT_READ, NULL));
    EXPECT_EQ(5, (int)dino_socket_send(client, "hello", 5, 0));
    dino_event_t ev;
    ASSERT_EQ(1, dino_event_wait(loop, &ev, 1, 5000));
    EXPECT_TRUE(ev.events & DINO_EVENT_READ);
    char buf[8] = { 0 };
    EXPECT_EQ(5, (int)recv(server, buf, sizeof(buf), 0));
    EXPECT_STREQ("hello", buf);

    EXPECT_EQ(0, dino_event_del_socket(loop, server));
    dino_event_loop_destroy(loop);
    dino_socket_close(server);
    dino_socket_close(client);
    dino_socket_close(listener);
    EXPECT_EQ(0, remove(addr.sun_path));
}

UTEST(network, accept_on_unlistened_socket_fails)
{
    dino_socket_t s = dino_socket_create(AF_INET, SOCK_STREAM, 0);
    ASSERT_NE(DINO_INVALID_SOCKET, s);
    EXPECT_EQ(DINO_INVALID_SOCKET, dino_socket_accept(s, NULL, NULL));
    dino_socket_close(s);
}

UTEST(network, nonblocking_accept_returns_immediately)
{
    dino_socket_t s = bound_socket(AF_INET, SOCK_STREAM, "127.0.0.1", 1);
    ASSERT_NE(DINO_INVALID_SOCKET, s);
    EXPECT_EQ(0, dino_socket_set_nonblocking(s, 1));
    // Nobody is connecting: a blocking accept would hang here.
    EXPECT_EQ(DINO_INVALID_SOCKET, dino_socket_accept(s, NULL, NULL));
    EXPECT_EQ(DINO_EAGAIN, dino_error());
    dino_socket_close(s);
}

static int send_later(void *arg)
{
    dino_sleep_ms(200);
    return dino_socket_send(*(dino_socket_t *)arg, "x", 1, 0) == 1 ? 0 : -1;
}

// Windows' accept copies the listener's non-blocking mode; Linux's doesn't.
UTEST(network, accepted_sockets_are_blocking)
{
    struct pair p;
    ASSERT_EQ(0, open_pair(&p, AF_INET, "127.0.0.1"));
    dino_socket_close(p.peer);
    dino_socket_close(p.client);
    ASSERT_EQ(0, dino_socket_set_nonblocking(p.server, 1));
    p.client = dino_socket_create(AF_INET, SOCK_STREAM, 0);
    ASSERT_EQ(0, connect_to(p.client, "127.0.0.1", local_port(p.server)));
    // macOS's connect can return before the server side is ready to accept.
    struct pollfd pending = { p.server, POLLIN, 0 };
    ASSERT_EQ(1, poll(&pending, 1, 5000));
    p.peer = dino_socket_accept(p.server, NULL, NULL);
    ASSERT_NE(DINO_INVALID_SOCKET, p.peer);

    // Non-blocking, the recv would fail at once instead of waiting for the byte.
    dino__thread_t sender;
    ASSERT_EQ(0, dino__thread_create(&sender, send_later, &p.client));
    char buf[1];
    EXPECT_EQ(1, dino_socket_recvfrom(p.peer, buf, 1, 0, NULL, NULL));
    int result = -1;
    dino__thread_join(sender, &result);
    EXPECT_EQ(0, result);
    close_pair(&p);
}

// Non-blocking, a recv with nothing to read fails at once; switched back, it
// waits again.
UTEST(network, nonblocking_recv_and_back_to_blocking)
{
    struct pair p;
    ASSERT_EQ(0, open_pair(&p, AF_INET, "127.0.0.1"));
    char buf[1];
    ASSERT_EQ(0, dino_socket_set_nonblocking(p.peer, 1));
    EXPECT_EQ(-1, dino_socket_recvfrom(p.peer, buf, 1, 0, NULL, NULL));
    EXPECT_EQ(DINO_EAGAIN, dino_error());

    ASSERT_EQ(0, dino_socket_set_nonblocking(p.peer, 0));
    dino__thread_t sender;
    ASSERT_EQ(0, dino__thread_create(&sender, send_later, &p.client));
    EXPECT_EQ(1, dino_socket_recvfrom(p.peer, buf, 1, 0, NULL, NULL));
    int result = -1;
    dino__thread_join(sender, &result);
    EXPECT_EQ(0, result);
    close_pair(&p);
}

/* ---- timeouts ---- */

static uint64_t ms_since(uint64_t start)
{
    return (dino_time_monotonic_ns() - start) / 1000000;
}

UTEST(network, connect_timeout_connects_and_leaves_the_socket_blocking)
{
    dino_socket_t server = bound_socket(AF_INET, SOCK_STREAM, "127.0.0.1", 1);
    dino_socket_t client = dino_socket_create(AF_INET, SOCK_STREAM, 0);
    ASSERT_NE(DINO_INVALID_SOCKET, server);
    struct sockaddr_storage ss;
    socklen_t               len = addr_of(&ss, "127.0.0.1", local_port(server));
    ASSERT_EQ(0, dino_socket_connect_timeout(client, (struct sockaddr *)&ss, len, 5000));
    dino_socket_t peer = dino_socket_accept(server, NULL, NULL);
    ASSERT_NE(DINO_INVALID_SOCKET, peer);

    // Blocking: a receive waits for the byte instead of failing at once.
    dino__thread_t sender;
    ASSERT_EQ(0, dino__thread_create(&sender, send_later, &peer));
    char buf[1];
    EXPECT_EQ(1, dino_socket_recvfrom(client, buf, 1, 0, NULL, NULL));
    int result = -1;
    dino__thread_join(sender, &result);
    EXPECT_EQ(0, result);
    dino_socket_close(peer);
    dino_socket_close(client);
    dino_socket_close(server);
}

UTEST(network, connect_timeout_reports_a_refused_connection)
{
    dino_socket_t holder;
    int           port   = refusing_port(&holder);
    dino_socket_t client = dino_socket_create(AF_INET, SOCK_STREAM, 0);
    ASSERT_GT(port, 0);
    struct sockaddr_storage ss;
    socklen_t               len = addr_of(&ss, "127.0.0.1", port);
    // Windows retries a refused connect for about a second before giving up.
    EXPECT_EQ(-1, dino_socket_connect_timeout(client, (struct sockaddr *)&ss, len, 10000));
    EXPECT_EQ(DINO_ECONNREFUSED, dino_error());
    dino_socket_close(client);
    dino_socket_close(holder);
}

// 192.0.2.1 is TEST-NET-1, reserved for documentation: routed nowhere, so a
// connect to it hangs until the time runs out. On a host with no route at all
// it fails at once instead, which says nothing about the timeout.
UTEST(network, connect_timeout_gives_up_in_time)
{
    dino_socket_t           client = dino_socket_create(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_storage ss;
    socklen_t               len   = addr_of(&ss, "192.0.2.1", 9);
    uint64_t                start = dino_time_monotonic_ns();
    int rc = dino_socket_connect_timeout(client, (struct sockaddr *)&ss, len, 300);
    dino_socket_close(client);
    if (rc == -1 && dino_error() == DINO_EUNREACH)
        UTEST_SKIP("no route to 192.0.2.1 from this host");
    EXPECT_EQ(DINO_TIMEOUT, rc);
    EXPECT_GE(ms_since(start), 300u);
    EXPECT_LT(ms_since(start), 5000u);
}

UTEST(network, a_receive_that_runs_out_of_time_is_etimedout)
{
    struct pair p;
    ASSERT_EQ(0, open_pair(&p, AF_INET, "127.0.0.1"));
    ASSERT_EQ(0, dino_socket_set_timeouts(p.peer, 100, -1));
    char     buf[1];
    uint64_t start = dino_time_monotonic_ns();
    EXPECT_EQ(-1, dino_socket_recvfrom(p.peer, buf, 1, 0, NULL, NULL));
    EXPECT_EQ(DINO_ETIMEDOUT, dino_error());
    EXPECT_GE(ms_since(start), 90u); // Windows rounds to its timer tick
    close_pair(&p);

    // A non-blocking socket with nothing to read is still DINO_EAGAIN.
    ASSERT_EQ(0, open_pair(&p, AF_INET, "127.0.0.1"));
    ASSERT_EQ(0, dino_socket_set_timeouts(p.peer, 100, 100));
    ASSERT_EQ(0, dino_socket_set_nonblocking(p.peer, 1));
    EXPECT_EQ(-1, dino_socket_recvfrom(p.peer, buf, 1, 0, NULL, NULL));
    EXPECT_EQ(DINO_EAGAIN, dino_error());
    close_pair(&p);
}

// -1 takes a limit away again: the receive waits for the byte.
UTEST(network, minus_one_removes_a_timeout)
{
    struct pair p;
    ASSERT_EQ(0, open_pair(&p, AF_INET, "127.0.0.1"));
    ASSERT_EQ(0, dino_socket_set_timeouts(p.peer, 50, 50));
    ASSERT_EQ(0, dino_socket_set_timeouts(p.peer, -1, -1));
    dino__thread_t sender;
    ASSERT_EQ(0, dino__thread_create(&sender, send_later, &p.client));
    char buf[1];
    EXPECT_EQ(1, dino_socket_recvfrom(p.peer, buf, 1, 0, NULL, NULL));
    int result = -1;
    dino__thread_join(sender, &result);
    EXPECT_EQ(0, result);
    close_pair(&p);
}

// Nobody reads, so the buffers fill and a send waits, until its limit.
UTEST(network, a_send_that_runs_out_of_time_is_etimedout)
{
    struct pair p;
    ASSERT_EQ(0, open_pair(&p, AF_INET, "127.0.0.1"));
    ASSERT_EQ(0, dino_socket_set_timeouts(p.client, -1, 100));
    static char chunk[65536];
    int         rc = 0;
    for (int i = 0; i < 2000 && rc >= 0; i++)
        rc = dino_socket_send(p.client, chunk, sizeof(chunk), 0);
    EXPECT_EQ(-1, rc);
    EXPECT_EQ(DINO_ETIMEDOUT, dino_error());
    close_pair(&p);
}

UTEST(network, timeouts_reject_invalid_arguments)
{
    dino_socket_t s = dino_socket_create(AF_INET, SOCK_STREAM, 0);
    ASSERT_NE(DINO_INVALID_SOCKET, s);
    EXPECT_EQ(0, dino_socket_set_timeouts(s, -1, -1));
    // 0 isn't "check once" here: it's refused, as is anything below -1.
    EXPECT_EQ(-1, dino_socket_set_timeouts(s, 0, -1));
    EXPECT_EQ(DINO_EINVAL, dino_error());
    EXPECT_EQ(-1, dino_socket_set_timeouts(s, -1, 0));
    EXPECT_EQ(-1, dino_socket_set_timeouts(s, -2, 100));
    EXPECT_EQ(DINO_EINVAL, dino_error());
    EXPECT_EQ(-1, dino_socket_set_timeouts(DINO_INVALID_SOCKET, 10, 10));
    EXPECT_EQ(-1, dino_socket_connect_timeout(s, NULL, 0, 100));
    EXPECT_EQ(DINO_EINVAL, dino_error());
    dino_socket_close(s);
}

// A length with no buffer behind it is refused before the system sees it.
UTEST(network, null_buffers_are_rejected)
{
    struct pair p;
    ASSERT_EQ(0, open_pair(&p, AF_INET, "127.0.0.1"));
    ASSERT_EQ(8, dino_socket_send(p.client, "abcdefgh", 8, 0));
    EXPECT_EQ(-1, dino_socket_recvfrom(p.peer, NULL, 4, 0, NULL, NULL));
    EXPECT_EQ(-1, dino_socket_send(p.client, NULL, 4, 0));
    struct sockaddr_storage from;
    char                    buf[4];
    EXPECT_EQ(-1, dino_socket_recvfrom(p.peer, buf, 4, 0, (struct sockaddr *)&from, NULL));
    EXPECT_EQ(4, dino_socket_recvfrom(p.peer, buf, sizeof(buf), 0, NULL, NULL));
    close_pair(&p);
}

// The peer is gone: sends must fail instead of raising SIGPIPE, which would
// end this test process on Linux (#82). The first sends can still succeed
// into the socket buffer until the peer's reset arrives.
UTEST(network, send_to_a_closed_peer_fails_without_killing_the_process)
{
    struct pair p;
    ASSERT_EQ(0, open_pair(&p, AF_INET, "127.0.0.1"));
    dino_socket_close(p.peer);
    p.peer = DINO_INVALID_SOCKET;

    int rc = 0;
    for (int i = 0; i < 100 && rc >= 0; i++)
    {
        rc = dino_socket_send(p.client, "data", 4, 0);
        if (rc >= 0)
            dino_sleep_ms(10);
    }
    EXPECT_EQ(-1, rc);
    close_pair(&p);
}

#ifndef _WIN32
// A socket the SDK didn't make: on macOS only the SDK's own sockets had
// SO_NOSIGPIPE, so this send raised SIGPIPE and ended the process (#346).
UTEST(network, send_on_a_foreign_socket_to_a_closed_peer)
{
    int sv[2];
    ASSERT_EQ(0, socketpair(AF_UNIX, SOCK_STREAM, 0, sv));
    close(sv[1]);
    EXPECT_EQ(-1, dino_socket_send((dino_socket_t)sv[0], "data", 4, 0));
    EXPECT_EQ(DINO_EPIPE, dino_error());
    close(sv[0]);
}
#endif

static int inheritable(dino_socket_t s)
{
#ifdef _WIN32
    DWORD flags = 0;
    if (!GetHandleInformation((HANDLE)s, &flags))
        return -1;
    return (flags & HANDLE_FLAG_INHERIT) != 0;
#else
    int flags = fcntl((int)s, F_GETFD);
    if (flags < 0)
        return -1;
    return (flags & FD_CLOEXEC) == 0;
#endif
}

// A child process holding a copy would keep the port bound or the connection
// open after the parent closes it (#77).
UTEST(network, sockets_are_not_inherited_by_children)
{
    struct pair p;
    ASSERT_EQ(0, open_pair(&p, AF_INET, "127.0.0.1"));
    EXPECT_EQ(0, inheritable(p.server));
    EXPECT_EQ(0, inheritable(p.client));
    EXPECT_EQ(0, inheritable(p.peer));
    close_pair(&p);

    dino_socket_t udp = dino_socket_create(AF_INET6, SOCK_DGRAM, 0);
    ASSERT_NE(DINO_INVALID_SOCKET, udp);
    EXPECT_EQ(0, inheritable(udp));
    dino_socket_close(udp);
}

UTEST(network, init_can_repeat)
{
    for (int i = 0; i < 3; i++)
        EXPECT_EQ(0, dino_net_init());
}

UTEST_MAIN()
