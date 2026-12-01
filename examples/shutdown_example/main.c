// Stop an event loop cleanly on Ctrl-C, SIGTERM or a closed terminal, and on
// Windows also on a closed console window, logoff or shutdown. The handler
// only wakes the loop; the loop thread does the cleanup.
//
//   shutdown_example        stops itself after a second, as if interrupted
//   shutdown_example wait   runs until you press Ctrl-C
#include <errno.h>
#include <stdio.h>
#include <string.h>

#include <dino/core/event.h>
#include <dino/core/time.h>

#ifdef _WIN32
#include <windows.h>
#else
#include <signal.h>
#endif

static dino_event_loop_t loop;

#ifdef _WIN32
// Runs on a thread of its own. Windows ends the process when the handler
// returns from a close, logoff or shutdown, so it waits there instead: the
// process ends when main returns, or after about 5 seconds regardless.
static BOOL WINAPI on_console_event(DWORD event)
{
    dino_event_wake(loop);
    if (event == CTRL_CLOSE_EVENT || event == CTRL_LOGOFF_EVENT || event == CTRL_SHUTDOWN_EVENT)
        for (;;)
            dino_sleep_ms(1000);
    return TRUE;
}

static int install_stop_handler(void)
{
    return SetConsoleCtrlHandler(on_console_event, TRUE) ? 0 : -1;
}

static void simulate_interrupt(void)
{
    on_console_event(CTRL_C_EVENT);
}
#else
static void on_signal(int sig)
{
    (void)sig;
    int saved = errno;
    dino_event_wake(loop);
    errno = saved;
}

static int install_stop_handler(void)
{
    struct sigaction sa;
    memset(&sa, 0, sizeof sa);
    sa.sa_handler = on_signal;
    sigemptyset(&sa.sa_mask);
    int signals[] = { SIGINT, SIGTERM, SIGHUP };
    for (size_t i = 0; i < sizeof signals / sizeof signals[0]; i++)
        if (sigaction(signals[i], &sa, NULL) != 0)
            return -1;
    return 0;
}

static void simulate_interrupt(void)
{
    raise(SIGTERM);
}
#endif

int main(int argc, char **argv)
{
    int interactive = argc > 1 && strcmp(argv[1], "wait") == 0;

    loop = dino_event_loop_create();
    if (loop == DINO_INVALID_EVENT_LOOP || install_stop_handler() != 0)
    {
        fprintf(stderr, "setup failed\n");
        return 1;
    }
    dino_event_timer_t tick = dino_event_add_timer(loop, 250, 250, NULL);
    if (tick == DINO_INVALID_EVENT_TIMER)
    {
        fprintf(stderr, "timer failed\n");
        return 1;
    }
    printf(interactive ? "working; press Ctrl-C to stop\n" : "working; stopping in a second\n");
    fflush(stdout);

    int ticks = 0;
    for (int running = 1; running;)
    {
        dino_event_t events[8];
        int          n = dino_event_wait(loop, events, 8, -1);
        if (n < 0)
        {
            fprintf(stderr, "wait failed\n");
            return 1;
        }
        for (int i = 0; i < n; i++)
        {
            if (events[i].events & DINO_EVENT_WAKE)
                running = 0;
            else if ((events[i].events & DINO_EVENT_TIMER) && ++ticks == 4 && !interactive)
                simulate_interrupt();
        }
    }

    // The cleanup a real server does here: stop accepting, finish or drop
    // requests, flush logs, close files.
    printf("stopping after %d ticks; cleaning up\n", ticks);
    dino_event_del_timer(loop, tick);
    dino_event_loop_destroy(loop);
    printf("stopped cleanly\n");
    return 0;
}
