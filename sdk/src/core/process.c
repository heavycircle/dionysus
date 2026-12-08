#include <dino/core/process.h>

#include <stdlib.h>
#include <string.h>

#include <dino/core/time.h>

#include "error_internal.h"
#include "pipe_internal.h"
#include "process_internal.h"
#include "thread_internal.h"

/* ---- Environment changes ---- */

// The name's length: up to the first '=' after the first character, since a
// Windows name may start with '=' ("=C:=C:\\dir").
static size_t name_len(const char *entry)
{
    // An empty entry can only come from the inherited environment, which
    // isn't checked as opts->env is.
    if (!*entry)
        return 0;
    const char *eq = strchr(entry + 1, '=');
    return eq ? (size_t)(eq - entry) : strlen(entry);
}

// shortcut: ASCII case folding only, as Windows matches names; a non-ASCII
// name differing only in case is a rare enough miss.
static int same_name(const char *a, const char *b, int fold_case)
{
    size_t n = name_len(a);
    if (n != name_len(b))
        return 0;
    for (size_t i = 0; i < n; i++)
    {
        unsigned char x = (unsigned char)a[i], y = (unsigned char)b[i];
        if (fold_case && x >= 'A' && x <= 'Z')
            x = (unsigned char)(x - 'A' + 'a');
        if (fold_case && y >= 'A' && y <= 'Z')
            y = (unsigned char)(y - 'A' + 'a');
        if (x != y)
            return 0;
    }
    return 1;
}

static int named_in(const char *entry, const char *const *list, int fold_case)
{
    for (int i = 0; list[i]; i++)
        if (same_name(entry, list[i], fold_case))
            return 1;
    return 0;
}

const char **dino__process_merge_env(const char *const *base, const char *const *add, int fold_case)
{
    size_t n = 1;
    for (int i = 0; base[i]; i++)
        n++;
    for (int i = 0; add[i]; i++)
        n++;
    const char **out = (const char **)malloc(n * sizeof(*out));
    if (!out)
        return NULL;
    size_t len = 0;
    // The parent's order, with each changed name dropped here and set below.
    for (int i = 0; base[i]; i++)
        if (!named_in(base[i], add, fold_case))
            out[len++] = base[i];
    for (int i = 0; add[i]; i++)
        if (strchr(add[i] + 1, '=') && !named_in(add[i], add + i + 1, fold_case))
            out[len++] = add[i];
    out[len] = NULL;
    return out;
}

/* ---- Run to completion ---- */

// One thread per output pipe and one for the input: the event loop can't wait
// on a pipe's write end, and reading everything at once is what keeps a child that fills one pipe
// while the parent waits on another from deadlocking.
//
// Every thread stops at the run's deadline (0: none), not only the child: a
// process the child started can hold the pipes open long after it exits.

// Milliseconds until deadline_ns, 0 once past, -1 without a deadline.
static int left_ms(uint64_t deadline_ns)
{
    if (!deadline_ns)
        return -1;
    uint64_t now = dino_time_monotonic_ns();
    return now >= deadline_ns ? 0 : (int)((deadline_ns - now + 999999) / 1000000);
}

struct collector
{
    dino_pipe_t pipe;
    uint64_t    deadline;
    size_t      max; // 0: no limit
    char       *data;
    size_t      len, cap;
    int         error; // why it failed, from this thread's dino_error()
    int         timed_out;
    int         truncated;
};

// At the deadline, take what is already waiting, up to one pipe's worth.
#define FINAL_DRAIN 65536

static int collect(void *arg)
{
    struct collector *c = arg;
    char              chunk[4096];
    size_t            drained = 0;
    for (;;)
    {
        if (c->deadline)
        {
            int rc = dino_pipe_wait(c->pipe, c->timed_out ? 0 : left_ms(c->deadline));
            if (rc == DINO_TIMEOUT && !c->timed_out)
            {
                c->timed_out = 1;
                rc           = dino_pipe_wait(c->pipe, 0);
            }
            if (rc == -1)
                goto broken;
            if (rc != 0 || (c->timed_out && drained >= FINAL_DRAIN))
                break;
        }
        int n = dino_pipe_read(c->pipe, chunk, sizeof(chunk));
        if (n < 0)
            goto broken;
        if (n == 0)
            break;
        if (c->timed_out)
            drained += (size_t)n;
        // Past the limit, or out of memory, it keeps draining, so the child
        // isn't blocked on a full pipe.
        if (c->error)
            continue;
        if (c->max && c->len + (size_t)n > c->max)
        {
            n            = (int)(c->max - c->len);
            c->truncated = 1;
        }
        if (n == 0)
            continue;
        if (c->len + (size_t)n + 1 > c->cap)
        {
            size_t cap = (c->len + (size_t)n + 1) * 2;
            // Not max + 1, which wraps for a max_output of SIZE_MAX.
            if (c->max && cap - 1 > c->max)
                cap = c->max + 1;
            char *data = realloc(c->data, cap);
            if (!data)
            {
                c->error = DINO_ENOMEM;
                continue;
            }
            c->data = data;
            c->cap  = cap;
        }
        memcpy(c->data + c->len, chunk, (size_t)n);
        c->len += (size_t)n;
        c->data[c->len] = '\0';
    }
    return 0;

broken:
    // Nothing reads this pipe any more: closing it makes the child's writes
    // fail instead of blocking it forever on a full pipe.
    c->error = dino_error();
    dino_pipe_close(c->pipe);
    c->pipe = DINO_INVALID_PIPE;
    return 0;
}

struct feeder
{
    dino_pipe_t pipe;
    uint64_t    deadline;
    const char *data;
    size_t      len;
    int         timed_out;
};

static int feed(void *arg)
{
    struct feeder *f = arg;
    // Writes fail instead of raising SIGPIPE when the child has stopped reading.
    for (size_t sent = 0; sent < f->len;)
    {
        size_t chunk = f->len - sent < 65536 ? f->len - sent : 65536;
        int    n     = 0;
        int rc = dino__pipe_write_timeout(f->pipe, f->data + sent, chunk, left_ms(f->deadline), &n);
        if (rc == DINO_TIMEOUT)
            f->timed_out = 1;
        if (rc != 0 || n <= 0)
            break;
        sent += (size_t)n;
    }
    dino_pipe_close(f->pipe);
    return 0;
}

static char *take(struct collector *c, size_t *len)
{
    char *data = c->data ? c->data : calloc(1, 1);
    *len       = c->data ? c->len : 0;
    c->data    = NULL;
    return data;
}

// Either argv, or a shell command line.
static int run(const char *const argv[], const char *command, const dino_process_run_opts_t *opts,
    dino_process_result_t *result)
{
    if (!result)
        return dino__fail(DINO_EINVAL);
    memset(result, 0, sizeof(*result));
    result->status.code = -1;

    dino_process_spawn_opts_t spawn = { 0 };
    spawn.cwd                       = opts ? opts->cwd : NULL;
    spawn.env                       = opts ? opts->env : NULL;
    spawn.env_add                   = opts ? opts->env_add : NULL;
    spawn.stdin_mode                = opts && opts->input ? DINO_STDIO_PIPE : DINO_STDIO_NULL;
    spawn.stdout_mode               = DINO_STDIO_PIPE;
    spawn.stderr_mode               = DINO_STDIO_PIPE;

    dino_process_t       process;
    dino_process_pipes_t pipes;
    int spawned = command ? dino__process_spawn_shell(&process, command, &spawn, &pipes)
                          : dino_process_spawn(&process, argv, &spawn, &pipes);
    if (spawned != 0)
        return -1;

    int      timeout     = opts && opts->timeout_ms > 0 ? opts->timeout_ms : -1;
    uint64_t deadline    = timeout > 0 ? dino_time_monotonic_ns() + (uint64_t)timeout * 1000000 : 0;
    size_t   max         = opts ? opts->max_output : 0;
    struct collector out = { pipes.out, deadline, max, NULL, 0, 0, 0, 0, 0 };
    struct collector err = { pipes.err, deadline, max, NULL, 0, 0, 0, 0, 0 };
    struct feeder    in
        = { pipes.in, deadline, opts ? opts->input : NULL, opts ? opts->input_len : 0, 0 };
    dino__thread_t threads[3]
        = { DINO__INVALID_THREAD, DINO__INVALID_THREAD, DINO__INVALID_THREAD };
    int started = dino__thread_create(&threads[0], collect, &out) == 0
        && dino__thread_create(&threads[1], collect, &err) == 0
        && (in.pipe == DINO_INVALID_PIPE || dino__thread_create(&threads[2], feed, &in) == 0);

    // Why the run failed, kept from the call that failed: the calls that
    // follow it here succeed or fail for reasons of their own, and the reader
    // threads' failures happen in those threads.
    int status = 0, reason = 0;
    if (!started)
    {
        reason = dino_error();
        dino_process_kill(process);
        status = -1;
    }
    int rc = dino_process_wait_timeout(process, timeout, &result->status);
    if (rc == DINO_TIMEOUT)
    {
        dino_process_kill(process);
        rc     = dino_process_wait(process, &result->status);
        status = status ? status : DINO_TIMEOUT;
    }
    if (rc != 0)
    {
        reason = reason ? reason : dino_error();
        status = -1;
    }

    // The child is gone, so the readers reach end of file and the writer's next
    // write fails, unless something the child started still holds the pipes:
    // then they stop at the deadline.
    for (int i = 0; i < 3; i++)
        if (threads[i] != DINO__INVALID_THREAD)
            dino__thread_join(threads[i], NULL);
    if (status == 0 && (out.timed_out || err.timed_out || in.timed_out))
        status = DINO_TIMEOUT;
    if (in.pipe != DINO_INVALID_PIPE && threads[2] == DINO__INVALID_THREAD)
        dino_pipe_close(in.pipe);
    if (out.pipe != DINO_INVALID_PIPE)
        dino_pipe_close(out.pipe);
    if (err.pipe != DINO_INVALID_PIPE)
        dino_pipe_close(err.pipe);

    result->out       = take(&out, &result->out_len);
    result->err       = take(&err, &result->err_len);
    result->truncated = out.truncated || err.truncated;
    int lost          = out.error ? out.error : err.error;
    if (lost || !result->out || !result->err)
    {
        reason = reason ? reason : lost ? lost : DINO_ENOMEM;
        status = -1;
    }
    return status == -1 ? dino__fail(reason) : status;
}

int dino_process_run(
    const char *const argv[], const dino_process_run_opts_t *opts, dino_process_result_t *result)
{
    return run(argv, NULL, opts, result);
}

int dino_process_run_shell(
    const char *command, const dino_process_run_opts_t *opts, dino_process_result_t *result)
{
    if (result)
        memset(result, 0, sizeof(*result));
    // cmd.exe ends a command at a line break, where sh runs the next line: one
    // line on both, so the same command means the same thing.
    if (!command || strpbrk(command, "\r\n"))
    {
        if (result)
            result->status.code = -1;
        return dino__fail(DINO_EINVAL);
    }
    return run(NULL, command, opts, result);
}

void dino_process_result_free(dino_process_result_t *result)
{
    if (!result)
        return;
    free(result->out);
    free(result->err);
    memset(result, 0, sizeof(*result));
}
