#include <errno.h>
#include <limits.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/event.h>
#include <unistd.h>

#include <dino/core/event.h>
#include <dino/core/time.h>

#include "error_internal.h"
#include "event_internal.h"
#include "pipe_internal.h"
#include "process_internal.h"

#define BATCH      64
#define WAKE_IDENT 1
#define REGISTERED 0x80u

struct dino_event_loop
{
    struct dino__event_timers timers; // first: see event_internal.h
    int                       kq;
    atomic_int                user_wake; // the wake was signalled by dino_event_wake, not a timer
    // Pipe read ends and process exits sit in kqueues of their own, nested in
    // kq, as in event_epoll.c: an event says which kind of item it is by the
    // queue it comes from. proc_lock covers procs and every read of proc_kq,
    // so a deleted item is never reported.
    int               pipe_kq;
    int               proc_kq;
    dino__mutex_t     proc_lock;
    struct proc_item *procs;
    // What each descriptor was added with (REGISTERED | events), by fd: kqueue
    // can't say whether a descriptor is in a queue without changing it, and an
    // add must fail for one that is.
    dino__mutex_t ctl_lock;
    uint8_t      *interest;
    int           interest_len;
};

struct proc_item
{
    dino_process_t    process;
    void             *userdata;
    struct proc_item *next;
};

static int change(int kq, uintptr_t ident, int16_t filter, uint16_t flags, uint32_t fflags,
    intptr_t data, void *udata)
{
    struct kevent ev;
    EV_SET(&ev, ident, filter, flags | EV_RECEIPT, fflags, data, udata);
    if (kevent(kq, &ev, 1, &ev, 1, NULL) < 0)
        return -1;
    if ((ev.flags & EV_ERROR) && ev.data != 0)
    {
        errno = (int)ev.data;
        return -1;
    }
    return 0;
}

static int nest(int kq, int inner, void *tag)
{
    return change(kq, (uintptr_t)inner, EVFILT_READ, EV_ADD, 0, 0, tag);
}

dino_event_loop_t dino_event_loop_create(void)
{
    struct dino_event_loop *loop = calloc(1, sizeof(*loop));
    if (!loop)
    {
        dino__error_set(DINO_ENOMEM);
        return DINO_INVALID_EVENT_LOOP;
    }
    if (dino__event_timers_init(&loop->timers) != 0)
    {
        free(loop);
        return DINO_INVALID_EVENT_LOOP;
    }
    atomic_init(&loop->user_wake, 0);
    loop->proc_lock = dino__mutex_create();
    loop->ctl_lock  = dino__mutex_create();
    // kqueues aren't inherited across fork, so they need no FD_CLOEXEC.
    loop->kq      = kqueue();
    loop->pipe_kq = kqueue();
    loop->proc_kq = kqueue();
    if (loop->kq < 0 || loop->pipe_kq < 0 || loop->proc_kq < 0
        || loop->proc_lock == DINO__INVALID_MUTEX || loop->ctl_lock == DINO__INVALID_MUTEX
        || change(loop->kq, WAKE_IDENT, EVFILT_USER, EV_ADD | EV_CLEAR, 0, 0, NULL) != 0
        || nest(loop->kq, loop->pipe_kq, &loop->pipe_kq) != 0
        || nest(loop->kq, loop->proc_kq, &loop->proc_kq) != 0)
    {
        // Before the cleanup: errno is still the failed call's. A mutex that
        // couldn't be made has recorded its own reason.
        if (loop->proc_lock != DINO__INVALID_MUTEX && loop->ctl_lock != DINO__INVALID_MUTEX)
            dino__error_set_os();
        if (loop->kq >= 0)
            close(loop->kq);
        if (loop->pipe_kq >= 0)
            close(loop->pipe_kq);
        if (loop->proc_kq >= 0)
            close(loop->proc_kq);
        dino__mutex_destroy(loop->proc_lock);
        dino__mutex_destroy(loop->ctl_lock);
        dino__event_timers_destroy(&loop->timers);
        free(loop);
        return DINO_INVALID_EVENT_LOOP;
    }
    return (dino_event_loop_t)loop;
}

void dino_event_loop_destroy(dino_event_loop_t handle)
{
    struct dino_event_loop *loop = (struct dino_event_loop *)handle;
    if (!loop)
        return;
    for (struct proc_item *it = loop->procs, *next; it; it = next)
    {
        next = it->next;
        free(it);
    }
    close(loop->kq);
    close(loop->pipe_kq);
    close(loop->proc_kq);
    dino__mutex_destroy(loop->proc_lock);
    dino__mutex_destroy(loop->ctl_lock);
    dino__event_timers_destroy(&loop->timers);
    free(loop->interest);
    free(loop);
}

// Every descriptor has both filters, so a mod or del finds them. Watched only
// for WRITE, the read filter is off: the write filter's EV_EOF already reports
// what EPOLLHUP and EPOLLERR do, and both firing would report a reset twice.
// Watched for neither, the read filter stays on with a low-water mark no data
// reaches, so it fires for the end of the stream alone, once per change
// (EV_CLEAR), and only resets are reported (socket_events). With ONESHOT each
// enabled filter fires once until the next mod.
static int arm(int kq, int fd, uint32_t events, void *userdata)
{
    uint16_t once = (events & DINO_EVENT_ONESHOT) ? EV_DISPATCH : 0;
    uint16_t rd = EV_ADD | EV_ENABLE | once, wr = EV_ADD | EV_DISABLE;
    uint32_t rd_fflags = 0;
    intptr_t rd_lowat  = 0;
    if (!(events & DINO_EVENT_READ))
    {
        rd_fflags = NOTE_LOWAT;
        rd_lowat  = INT_MAX;
        rd = (events & DINO_EVENT_WRITE) ? EV_ADD | EV_DISABLE : EV_ADD | EV_ENABLE | EV_CLEAR;
    }
    if (events & DINO_EVENT_WRITE)
        wr = EV_ADD | EV_ENABLE | once;
    struct kevent ev[2];
    EV_SET(&ev[0], fd, EVFILT_READ, rd | EV_RECEIPT, rd_fflags, rd_lowat, userdata);
    EV_SET(&ev[1], fd, EVFILT_WRITE, wr | EV_RECEIPT, 0, 0, userdata);
    if (kevent(kq, ev, 2, ev, 2, NULL) < 0)
        return -1;
    for (int i = 0; i < 2; i++)
        if ((ev[i].flags & EV_ERROR) && ev[i].data != 0)
        {
            errno = (int)ev[i].data;
            return -1;
        }
    return 0;
}

static int interest_set(struct dino_event_loop *loop, int fd, uint8_t value)
{
    if (fd >= loop->interest_len)
    {
        int      len  = fd < 64 ? 64 : fd * 2;
        uint8_t *grow = realloc(loop->interest, (size_t)len);
        if (!grow)
            return -1;
        memset(grow + loop->interest_len, 0, (size_t)(len - loop->interest_len));
        loop->interest     = grow;
        loop->interest_len = len;
    }
    loop->interest[fd] = value;
    return 0;
}

static uint8_t interest_get(struct dino_event_loop *loop, int fd)
{
    return fd < loop->interest_len ? loop->interest[fd] : 0;
}

// Whether fd is in kq. Disabling its read filter is the only way to ask; one
// that was there is put back as it was added. A descriptor closed while in a
// loop is gone from kq but still in the table, and is forgotten here.
static int present(struct dino_event_loop *loop, int kq, int fd, void **userdata)
{
    uint8_t was = interest_get(loop, fd);
    if (!was)
        return 0;
    if (change(kq, (uintptr_t)fd, EVFILT_READ, EV_DISABLE, 0, 0, NULL) != 0)
    {
        loop->interest[fd] = 0;
        return 0;
    }
    if (userdata)
        (void)arm(kq, fd, was & ~REGISTERED, *userdata);
    return 1;
}

enum op
{
    ADD,
    MOD,
};

// The last argument of an add is only used to restore a registration that
// turned out to be there: kqueue keeps its userdata, which arm() can't read
// back, so the restore passes the new one and a failed add can change it.
// shortcut: an add of something already added may replace its userdata; worth
// fixing only if a program depends on the old one surviving the error.
static int ctl(
    struct dino_event_loop *loop, int kq, enum op op, int fd, uint32_t events, void *userdata)
{
    dino__mutex_lock(loop->ctl_lock);
    int rc;
    if (op == ADD && present(loop, kq, fd, &userdata))
        rc = dino__fail(DINO_EEXIST);
    else if (op == MOD && !present(loop, kq, fd, NULL))
        rc = dino__fail(DINO_ENOENT);
    else if (interest_set(loop, fd, (uint8_t)(REGISTERED | events)) != 0)
        rc = dino__fail(DINO_ENOMEM);
    else if (arm(kq, fd, events, userdata) != 0)
    {
        rc = dino__fail_os();
        if (op == ADD)
        {
            (void)change(kq, (uintptr_t)fd, EVFILT_READ, EV_DELETE, 0, 0, NULL);
            (void)change(kq, (uintptr_t)fd, EVFILT_WRITE, EV_DELETE, 0, 0, NULL);
            loop->interest[fd] = 0;
        }
    }
    else
        rc = 0;
    dino__mutex_unlock(loop->ctl_lock);
    return rc;
}

static int ctl_del(struct dino_event_loop *loop, int kq, int fd)
{
    dino__mutex_lock(loop->ctl_lock);
    int rd = change(kq, (uintptr_t)fd, EVFILT_READ, EV_DELETE, 0, 0, NULL);
    int er = errno;
    (void)change(kq, (uintptr_t)fd, EVFILT_WRITE, EV_DELETE, 0, 0, NULL);
    if (fd < loop->interest_len)
        loop->interest[fd] = 0;
    dino__mutex_unlock(loop->ctl_lock);
    errno = er;
    return rd == 0 ? 0 : dino__fail_os();
}

static int socket_ctl(
    dino_event_loop_t handle, enum op op, dino_socket_t sock, uint32_t events, void *userdata)
{
    if (!dino__event_ctl_args_valid(handle, sock, events))
        return dino__fail(DINO_EINVAL);
    struct dino_event_loop *loop = (struct dino_event_loop *)handle;
    return ctl(loop, loop->kq, op, (int)sock, events, userdata);
}

int dino_event_add_socket(
    dino_event_loop_t loop, dino_socket_t sock, uint32_t events, void *userdata)
{
    return socket_ctl(loop, ADD, sock, events, userdata);
}

int dino_event_mod_socket(
    dino_event_loop_t loop, dino_socket_t sock, uint32_t events, void *userdata)
{
    return socket_ctl(loop, MOD, sock, events, userdata);
}

int dino_event_del_socket(dino_event_loop_t handle, dino_socket_t sock)
{
    if (!dino__event_ctl_args_valid(handle, sock, 0))
        return dino__fail(DINO_EINVAL);
    struct dino_event_loop *loop = (struct dino_event_loop *)handle;
    return ctl_del(loop, loop->kq, (int)sock);
}

static int pipe_ctl(
    dino_event_loop_t handle, enum op op, dino_pipe_t pipe, uint32_t events, void *userdata)
{
    if (!dino__event_pipe_args_valid(handle, events) || dino__pipe_is_read_end(pipe) != 1
        || dino__pipe_for_child(pipe))
        return dino__fail(DINO_EINVAL);
    struct dino_event_loop *loop = (struct dino_event_loop *)handle;
    return ctl(loop, loop->pipe_kq, op, (int)dino__pipe_to_os(pipe), events, userdata);
}

int dino_event_add_pipe(dino_event_loop_t loop, dino_pipe_t pipe, uint32_t events, void *userdata)
{
    return pipe_ctl(loop, ADD, pipe, events, userdata);
}

int dino_event_mod_pipe(dino_event_loop_t loop, dino_pipe_t pipe, uint32_t events, void *userdata)
{
    return pipe_ctl(loop, MOD, pipe, events, userdata);
}

int dino_event_del_pipe(dino_event_loop_t handle, dino_pipe_t pipe)
{
    if (handle == DINO_INVALID_EVENT_LOOP || pipe == DINO_INVALID_PIPE)
        return dino__fail(DINO_EINVAL);
    struct dino_event_loop *loop = (struct dino_event_loop *)handle;
    return ctl_del(loop, loop->pipe_kq, (int)dino__pipe_to_os(pipe));
}

static uint32_t pipe_events(const struct kevent *ev)
{
    // As on Linux and Windows: HANGUP once the writers are gone and the pipe
    // is drained, so it always means a read returns 0.
    return DINO_EVENT_READ | ((ev->flags & EV_EOF) && ev->data == 0 ? DINO_EVENT_HANGUP : 0);
}

// 0 when the event is one the caller didn't ask for: the end of the stream of
// a socket watched for neither READ nor WRITE.
static uint32_t socket_events(struct dino_event_loop *loop, const struct kevent *ev)
{
    int eof = (ev->flags & EV_EOF) != 0;
    // On EV_EOF, fflags holds the socket's pending error, if any.
    int      error  = eof && ev->fflags != 0;
    uint32_t events = (eof ? DINO_EVENT_HANGUP : 0) | (error ? DINO_EVENT_ERROR : 0);
    if (ev->filter == EVFILT_WRITE)
        return events | DINO_EVENT_WRITE;
    if (!eof)
        return DINO_EVENT_READ;
    // The read filter also fires at the end of the stream when nothing was
    // asked for (see arm), so only the table can say whether to report READ.
    dino__mutex_lock(loop->ctl_lock);
    uint8_t asked = interest_get(loop, (int)ev->ident);
    dino__mutex_unlock(loop->ctl_lock);
    if (asked & DINO_EVENT_READ)
        events |= DINO_EVENT_READ;
    else if (!error)
        events = 0;
    return events;
}

static int collect_pipes(struct dino_event_loop *loop, dino_event_t *out, int max)
{
    struct kevent         evs[BATCH];
    const struct timespec now = { 0, 0 };
    int got = kevent(loop->pipe_kq, NULL, 0, evs, max < BATCH ? max : BATCH, &now);
    for (int i = 0; i < got; i++)
    {
        out[i].events   = pipe_events(&evs[i]);
        out[i].userdata = evs[i].udata;
    }
    return got < 0 ? 0 : got;
}

// Each exit is EV_ONESHOT: reported once, and the item stays until
// dino_event_del_process. Exits that don't fit in out stay ready.
static int collect_exits(struct dino_event_loop *loop, dino_event_t *out, int max)
{
    struct kevent         evs[BATCH];
    const struct timespec now = { 0, 0 };
    dino__mutex_lock(loop->proc_lock);
    int got = kevent(loop->proc_kq, NULL, 0, evs, max < BATCH ? max : BATCH, &now);
    for (int i = 0; i < got; i++)
    {
        out[i].events   = DINO_EVENT_EXIT;
        out[i].userdata = ((struct proc_item *)evs[i].udata)->userdata;
    }
    dino__mutex_unlock(loop->proc_lock);
    return got < 0 ? 0 : got;
}

int dino_event_add_process(dino_event_loop_t handle, dino_process_t process, void *userdata)
{
    if (handle == DINO_INVALID_EVENT_LOOP || process == DINO_INVALID_PROCESS)
        return dino__fail(DINO_EINVAL);
    struct dino_event_loop *loop = (struct dino_event_loop *)handle;
    struct proc_item       *item = malloc(sizeof(*item));
    if (!item)
        return dino__fail(DINO_ENOMEM);
    item->process  = process;
    item->userdata = userdata;

    int rc = -1, reason = DINO_EEXIST;
    dino__mutex_lock(loop->proc_lock);
    struct proc_item *it = loop->procs;
    while (it && it->process != process)
        it = it->next;
    if (!it)
    {
        pid_t pid = (pid_t)dino__process_to_os(process);
        rc        = change(
            loop->proc_kq, (uintptr_t)pid, EVFILT_PROC, EV_ADD | EV_ONESHOT, NOTE_EXIT, 0, item);
        // A child that already exited is a zombie, which EVFILT_PROC refuses:
        // report its exit through a user event instead.
        if (rc != 0 && errno == ESRCH)
            rc = change(loop->proc_kq, (uintptr_t)item, EVFILT_USER, EV_ADD | EV_ONESHOT,
                NOTE_TRIGGER, 0, item);
        if (rc != 0)
            reason = dino__error_from_os();
    }
    if (rc == 0)
    {
        item->next  = loop->procs;
        loop->procs = item;
    }
    dino__mutex_unlock(loop->proc_lock);
    if (rc != 0)
    {
        free(item);
        return dino__fail(reason);
    }
    return 0;
}

int dino_event_del_process(dino_event_loop_t handle, dino_process_t process)
{
    if (handle == DINO_INVALID_EVENT_LOOP || process == DINO_INVALID_PROCESS)
        return dino__fail(DINO_EINVAL);
    struct dino_event_loop *loop = (struct dino_event_loop *)handle;
    dino__mutex_lock(loop->proc_lock);
    struct proc_item **p = &loop->procs;
    while (*p && (*p)->process != process)
        p = &(*p)->next;
    struct proc_item *item = *p;
    if (item)
    {
        *p = item->next;
        // Either may be gone already: a one-shot that fired deletes itself.
        (void)change(loop->proc_kq, (uintptr_t)dino__process_to_os(process), EVFILT_PROC, EV_DELETE,
            0, 0, NULL);
        (void)change(loop->proc_kq, (uintptr_t)item, EVFILT_USER, EV_DELETE, 0, 0, NULL);
        free(item);
    }
    dino__mutex_unlock(loop->proc_lock);
    return item ? 0 : dino__fail(DINO_ENOENT);
}

int dino_event_wait(dino_event_loop_t handle, dino_event_t *out, int max, int timeout_ms)
{
    if (!dino__event_wait_args_valid(handle, out, max))
        return dino__fail(DINO_EINVAL);
    struct dino_event_loop *loop = (struct dino_event_loop *)handle;

    struct kevent evs[BATCH];
    int           timers_first = dino__event_timers_turn(&loop->timers);
    uint64_t      deadline
        = dino_time_monotonic_ns() + (uint64_t)(timeout_ms > 0 ? timeout_ms : 0) * 1000000;
    for (;;)
    {
        int left, wait;
        int n = dino__event_timers_step(
            &loop->timers, out, timers_first ? max : 0, timeout_ms, deadline, &left, &wait);
        int cap = max - n < BATCH ? max - n : BATCH;
        int got = 0;
        if (cap > 0)
        {
            int             ms = n > 0 ? 0 : wait;
            struct timespec ts = { ms / 1000, (long)(ms % 1000) * 1000000 };
            got                = kevent(loop->kq, NULL, 0, evs, cap, ms < 0 ? NULL : &ts);
            if (n == 0)
                dino__event_timers_waited(&loop->timers);
            // Timers already collected are out of the heap: report them
            // rather than lose them with the error.
            if (got < 0 && errno != EINTR)
                return n > 0 ? n : dino__fail_os();
        }

        int procs_ready = 0, pipes_ready = 0;
        for (int i = 0; i < got; i++)
        {
            if (evs[i].udata == &loop->proc_kq)
            {
                procs_ready = 1;
                continue;
            }
            if (evs[i].udata == &loop->pipe_kq)
            {
                pipes_ready = 1;
                continue;
            }
            if (evs[i].filter == EVFILT_USER)
            {
                // EV_CLEAR: every wake so far becomes this one.
                if (atomic_exchange(&loop->user_wake, 0))
                {
                    out[n].events   = DINO_EVENT_WAKE;
                    out[n].userdata = NULL;
                    n++;
                }
                continue;
            }
            out[n].events   = socket_events(loop, &evs[i]);
            out[n].userdata = evs[i].udata;
            n += out[n].events != 0;
        }
        if (procs_ready && n < max)
            n += collect_exits(loop, out + n, max - n);
        if (pipes_ready && n < max)
            n += collect_pipes(loop, out + n, max - n);
        n += dino__event_timers_step(
            &loop->timers, out + n, max - n, timeout_ms, deadline, &left, NULL);
        // Nothing to report after a timer interrupt, EINTR or a wake meant for
        // someone else: wait again for what is left of the timeout.
        if (n > 0 || left == 0)
            return n;
    }
}

static int trigger(struct dino_event_loop *loop)
{
    struct kevent ev;
    EV_SET(&ev, WAKE_IDENT, EVFILT_USER, 0, NOTE_TRIGGER, 0, NULL);
    return kevent(loop->kq, &ev, 1, NULL, 0, NULL) == 0 ? 0 : dino__fail_os();
}

int dino_event_wake(dino_event_loop_t handle)
{
    if (handle == DINO_INVALID_EVENT_LOOP)
        return dino__fail(DINO_EINVAL);
    struct dino_event_loop *loop = (struct dino_event_loop *)handle;
    atomic_store(&loop->user_wake, 1);
    return trigger(loop);
}

void dino__event_interrupt(dino_event_loop_t handle)
{
    (void)trigger((struct dino_event_loop *)handle);
}
