#ifndef DINO_UTIL_NETWORK_H
#define DINO_UTIL_NETWORK_H

#include <stddef.h>

#include <dino/core/network.h>

#ifdef __cplusplus
extern "C"
{
#endif

/**
 * Send all of buf on a stream socket, calling dino_socket_send until every
 * byte is out: one send may take only part of it. Since 1.2.
 *
 * For a blocking socket. On a failure part of buf may already be sent, so
 * close the connection rather than retry; a non-blocking socket that fills up
 * fails with DINO_EAGAIN, and one with a send timeout with DINO_ETIMEDOUT.
 *
 * @param  sock  Connected stream socket.
 * @param  buf   Data to send.
 * @param  len   Its length.
 * @return 0 when all of it was sent, -1 on failure (dino_error(), as for
 *         dino_socket_send: DINO_EPIPE when the peer has closed).
 */
int dino_socket_send_all(dino_socket_t sock, const void *buf, size_t len);

/**
 * Receive exactly len bytes from a stream socket, calling
 * dino_socket_recvfrom until they've all arrived: one receive may return only
 * part of them. For fixed-size records and length-prefixed messages. Since 1.2.
 *
 * For a blocking socket, as dino_socket_send_all is.
 *
 * @param  sock  Connected stream socket.
 * @param  buf   Destination, at least len bytes.
 * @param  len   How many bytes to receive, at most INT_MAX.
 * @return len when they all arrived; fewer when the peer closed first (0 when
 *         it closed before sending any); -1 on failure.
 */
int dino_socket_recv_exact(dino_socket_t sock, void *buf, size_t len);

#ifdef __cplusplus
}
#endif

#endif // DINO_UTIL_NETWORK_H
