#include <ctype.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include <dino/core/event.h>
#include <dino/core/pipe.h>
#include <dino/core/process.h>

// The two things an event loop can't watch, each done with a thread:
//   - the parent feeds a child's stdin from a thread while its loop reads the
//     child's stdout (Windows has no "room to write" signal for a pipe);
//   - the child reads its own stdin in a thread and hands each chunk to its
//     loop with dino_event_wake (stdin can be a console, a pipe or a file).
// The child sends every line back in upper case. 4000 lines are far more than
// a pipe holds, so one thread that wrote all, then read all, would hang.
#define LINES 4000

// On Linux and macOS the child is tr, since qemu-user can't exec another
// emulated program; run this one with --child to try the stdin thread there.
#ifdef _WIN32
#define CHILD(self) { self, "--child", NULL }
#else
#define CHILD(self) { "/bin/sh", "-c", "exec tr a-z A-Z", NULL }
#endif

// ---- The child: a stdin thread hands chunks to the loop ----

static pthread_mutex_t   lock = PTHREAD_MUTEX_INITIALIZER;
static char             *queued; // read from stdin, not yet handled by the loop
static size_t            queued_len;
static int               stdin_done;
static dino_event_loop_t loop;

static void *read_stdin(void *arg)
{
    (void)arg;
    char    buf[4096];
    ssize_t n;
    while ((n = read(STDIN_FILENO, buf, sizeof(buf))) > 0)
    {
        pthread_mutex_lock(&lock);
        char *grown = realloc(queued, queued_len + (size_t)n);
        if (grown)
        {
            memcpy(grown + queued_len, buf, (size_t)n);
            queued = grown;
            queued_len += (size_t)n;
        }
        pthread_mutex_unlock(&lock);
        if (!grown)
            break;
        dino_event_wake(loop);
    }
    pthread_mutex_lock(&lock);
    stdin_done = 1;
    pthread_mutex_unlock(&lock);
    dino_event_wake(loop);
    return NULL;
}

static int child(void)
{
    loop = dino_event_loop_create();
    pthread_t reader;
    if (loop == DINO_INVALID_EVENT_LOOP || pthread_create(&reader, NULL, read_stdin, NULL) != 0)
        return 1;

    int done = 0;
    while (!done)
    {
        dino_event_t ev;
        if (dino_event_wait(loop, &ev, 1, -1) < 0)
            break;
        // Take everything queued at once: wakes not yet reported merge into one.
        pthread_mutex_lock(&lock);
        char  *data = queued;
        size_t len  = queued_len;
        queued      = NULL;
        queued_len  = 0;
        done        = stdin_done;
        pthread_mutex_unlock(&lock);
        for (size_t i = 0; i < len; i++)
            data[i] = (char)toupper((unsigned char)data[i]);
        fwrite(data, 1, len, stdout);
        free(data);
    }
    fflush(stdout);
    pthread_join(reader, NULL);
    dino_event_loop_destroy(loop);
    return 0;
}

// ---- The parent: a thread feeds the child's stdin, the loop reads its stdout ----

// Returns 0 or -1, carried in the thread's void * result.
static void *feed_stdin(void *arg)
{
    dino_pipe_t in = *(dino_pipe_t *)arg;
    int         ok = 1;
    for (int i = 1; ok && i <= LINES; i++)
    {
        char line[32];
        int  len = snprintf(line, sizeof(line), "line %d\n", i);
        for (int sent = 0, n; ok && sent < len; sent += n)
            ok = (n = dino_pipe_write(in, line + sent, (size_t)(len - sent))) > 0;
    }
    // Closing is how the child sees the end of its input.
    return (void *)(intptr_t)(dino_pipe_close(in) == 0 && ok ? 0 : -1);
}

enum
{
    OUTPUT = 1,
    EXITED,
    DEADLINE
};

static int parent(const char *self)
{
    (void)self;
    const char *const         argv[] = CHILD(self);
    dino_process_spawn_opts_t opts   = { 0 };
    opts.stdin_mode                  = DINO_STDIO_PIPE;
    opts.stdout_mode                 = DINO_STDIO_PIPE;
    dino_process_t       proc;
    dino_process_pipes_t pipes;
    if (dino_process_spawn(&proc, argv, &opts, &pipes) != 0)
        return 1;

    pthread_t feeder;
    if (pthread_create(&feeder, NULL, feed_stdin, &pipes.in) != 0)
        return 1;

    dino_event_loop_t l = dino_event_loop_create();
    dino_event_add_pipe(l, pipes.out, DINO_EVENT_READ, (void *)(intptr_t)OUTPUT);
    dino_event_add_process(l, proc, (void *)(intptr_t)EXITED);
    // Fail rather than hang if something goes wrong.
    dino_event_timer_t deadline = dino_event_add_timer(l, 30000, 0, (void *)(intptr_t)DEADLINE);

    int lines = 0, upper = 1, output_open = 1, running = 1, timed_out = 0;
    while ((output_open || running) && !timed_out)
    {
        dino_event_t events[4];
        int          n = dino_event_wait(l, events, 4, -1);
        if (n < 0)
            break;
        for (int i = 0; i < n; i++)
        {
            switch ((int)(intptr_t)events[i].userdata)
            {
            case OUTPUT:
            {
                char buf[4096];
                int  len = dino_pipe_read(pipes.out, buf, sizeof(buf));
                for (int j = 0; j < len; j++)
                {
                    lines += buf[j] == '\n';
                    upper &= !islower((unsigned char)buf[j]);
                }
                if (len <= 0) // end of the child's output
                {
                    dino_event_del_pipe(l, pipes.out);
                    output_open = 0;
                }
                break;
            }
            case EXITED:
                dino_event_del_process(l, proc);
                running = 0;
                break;
            case DEADLINE:
                timed_out = 1;
                break;
            }
        }
    }

    void *fed = (void *)(intptr_t)-1;
    pthread_join(feeder, &fed);
    dino_event_del_timer(l, deadline);
    dino_event_loop_destroy(l);
    dino_pipe_close(pipes.out);
    dino_process_status_t status = { -1, 0 };
    if (timed_out)
        dino_process_kill(proc);
    dino_process_wait(proc, &status);

    printf("child sent back %d lines%s\n", lines, upper ? " in upper case" : "");
    return fed == NULL && status.code == 0 && lines == LINES && upper ? 0 : 1;
}

int main(int argc, char **argv)
{
    if (argc > 1 && strcmp(argv[1], "--child") == 0)
        return child();
    return parent(argv[0]);
}
