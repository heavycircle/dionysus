#pragma GCC system_header
// clang-format off: one redeclaration per call, laid out to be read.
#include_next <sys/event.h>

#include "dino_portability.h"

#if defined(DINO__WARNINGS) && !defined(DINO__SYS_EVENT_H) && defined(_SYS_EVENT_H_)
#define DINO__SYS_EVENT_H

__typeof__(kqueue) kqueue __attribute__((deprecated(
    "kqueue() is BSD and macOS only; use dino_event_loop_create() from <dino/core/event.h>")));
__typeof__(kevent) kevent __attribute__((deprecated(
    "kevent() is BSD and macOS only; use dino_event_add_socket() and dino_event_wait() from <dino/core/event.h>")));
__typeof__(kevent64) kevent64 __attribute__((deprecated(
    "kevent64() is macOS-only; use dino_event_add_socket() and dino_event_wait() from <dino/core/event.h>")));

#endif
