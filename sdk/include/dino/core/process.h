#ifndef DINO_CORE_PROCESS_H
#define DINO_CORE_PROCESS_H

#include <stddef.h>
#include <stdint.h>

#include <dino/core/pipe.h>

#ifdef __cplusplus
extern "C"
{
#endif

typedef struct dino_process *dino_process_t;

#define DINO_INVALID_PROCESS ((dino_process_t)0)

/** Exit code of a process ended by dino_process_kill, on every platform. */
#define DINO_EXIT_KILLED 137

/**
 * How a process ended, the same way on every platform: signal says whether it
 * exited or was ended by a signal or a crash, code is the number to pass on.
 */
typedef struct
{
    /** The exit code the program passed to exit() or returned from main().
     *  When signal is set: 128 + signal on POSIX, as a shell reports it, and
     *  the operating system's own code on Windows (an NTSTATUS such as
     *  0xC0000005, negative as an int). DINO_EXIT_KILLED after
     *  dino_process_kill, on both. */
    int code;
    /** 0 if the program exited. Otherwise what ended it, as the number
     *  <signal.h> gives: on POSIX the signal; on Windows the signal matching
     *  the crash (SIGSEGV for an access violation or a stack overflow, SIGILL,
     *  SIGFPE, SIGINT for Ctrl-C, SIGABRT for any other crash). 9 (SIGKILL's
     *  number) after dino_process_kill, on both. */
    int signal;
} dino_process_status_t;

/** What a child's stdin, stdout or stderr is connected to. */
typedef enum
{
    /** The parent's own stream (the default); /dev/null or NUL when the parent
     *  has none (it's closed, or a GUI program). */
    DINO_STDIO_INHERIT = 0,
    DINO_STDIO_NULL, /**< /dev/null or NUL: reads see end of file, writes vanish. */
    DINO_STDIO_PIPE, /**< A new pipe; the parent's end is in dino_process_pipes_t. */
    /** An existing pipe end, from dino_pipe_create_ex with the flag for this
     *  direction, in the options' stdin_pipe, stdout_pipe or stderr_pipe: a
     *  read end for stdin, a write end for stdout and stderr. The caller keeps
     *  it, and closes its copy once the spawn returns. Since 1.0. */
    DINO_STDIO_PIPE_END,
    /** stderr only: wherever stdout goes, as 2>&1 does. Since 1.0. */
    DINO_STDIO_STDOUT,
    /** The file at the options' stdin_path, stdout_path or stderr_path (UTF-8):
     *  read for stdin; created, or emptied if it exists, for stdout and stderr.
     *  Since 1.2. */
    DINO_STDIO_FILE,
    /** stdout and stderr only: the file at the path, created if it doesn't
     *  exist, with every write added at its end, as >> does. Since 1.2. */
    DINO_STDIO_FILE_APPEND,
} dino_stdio_t;

/** Options for dino_process_spawn; zero-initialize and set what you need. */
typedef struct
{
    /** Working directory of the child; NULL for the parent's. */
    const char *cwd;
    /**
     * The child's whole environment as "NAME=value" strings, ending with NULL;
     * NULL for a copy of the parent's. An entry that is empty or has no '='
     * fails the spawn with DINO_EINVAL. On Windows many programs need
     * SYSTEMROOT.
     */
    const char *const *env;
    dino_stdio_t       stdin_mode, stdout_mode, stderr_mode;
    /** The pipe ends for streams set to DINO_STDIO_PIPE_END. Since 1.0. */
    dino_pipe_t stdin_pipe, stdout_pipe, stderr_pipe;
    /**
     * Nonzero: the child and everything it starts form a group of their own,
     * which dino_process_terminate asks to stop and dino_process_kill_tree
     * ends as one. A process group on POSIX; a new process group and a job
     * object on Windows. The terminal's Ctrl-C no longer reaches the group,
     * and on POSIX a child in it that reads the terminal is stopped (SIGTTIN):
     * give it DINO_STDIO_NULL or a pipe for stdin. Since 1.2.
     */
    int new_group;
    /** The files for streams set to DINO_STDIO_FILE or DINO_STDIO_FILE_APPEND.
     *  Since 1.2. */
    const char *stdin_path, *stdout_path, *stderr_path;
    /**
     * Changes to the environment the child gets (env, or a copy of the
     * parent's when env is NULL), ending with NULL: "NAME=value" sets a
     * variable, a bare "NAME" removes it, and a later entry for a name wins.
     * Names match case-insensitively on Windows, as Windows matches them. An
     * empty entry fails the spawn with DINO_EINVAL. Since 1.2.
     */
    const char *const *env_add;
} dino_process_spawn_opts_t;

/**
 * The parent's ends of the pipes asked for with DINO_STDIO_PIPE; the others
 * are DINO_INVALID_PIPE. Close them with dino_pipe_close. Closing in makes the
 * child see end of file on stdin.
 */
typedef struct
{
    dino_pipe_t in;  /**< Write here to feed the child's stdin. */
    dino_pipe_t out; /**< Read the child's stdout here. */
    dino_pipe_t err; /**< Read the child's stderr here. */
} dino_process_pipes_t;

/**
 * Start a program.
 *
 * argv[0] is the program: a path, or a bare name looked up on PATH (Windows
 * also looks in the parent's directory, the current directory and the system
 * directories first, and adds .exe). A relative path (./tool, bin/tool) is
 * found from opts->cwd when that is set, on Windows too, where .exe is added.
 * The arguments reach the child exactly as given: on Windows they are quoted
 * by the MSVCRT rules that the child's C runtime uses to split them again.
 * A Windows program that reads its command line itself sees that quoting.
 * cmd.exe is one: it doesn't know \", so { "cmd.exe", "/c", command } only
 * works for a command without a " in it. All strings are UTF-8.
 *
 * A Windows .bat or .cmd file runs under cmd.exe, which splits its command
 * line by different rules. Each argument is quoted so that cmd.exe operators
 * (& | < > ^ ...) in it stay literal, and an argument that quoting can't
 * protect, one containing ", % or a line break, is refused with -1. The
 * script still receives each argument with its quotes (%1 is "a b"; %~1
 * removes them).
 *
 * The child inherits only its stdin, stdout and stderr, never other handles or
 * sockets of the parent, even ones opened without the SDK and without
 * close-on-exec. On Linux those are closed in the child by listing
 * /proc/self/fd, or without /proc by checking every descriptor up to the limit
 * (slower). Either way one that another thread opens during the spawn can still
 * reach it. macOS closes everything the spawn doesn't name itself
 * (POSIX_SPAWN_CLOEXEC_DEFAULT), so nothing gets through there. On Windows the
 * SDK's own spawns pass only the three handles, but a CreateProcess with
 * inheritance on another thread, outside the SDK (system(), _popen, a library),
 * can inherit the child's pipe ends while a spawn runs, and then the pipe sees
 * no end of file until that program exits.
 *
 * On Windows a parent without a console (a GUI program, a service) starts
 * console programs without a console window of their own.
 *
 * On POSIX the child keeps the signals the parent ignores, as POSIX says,
 * except SIGPIPE, which it gets at its default; none is blocked in it.
 *
 * Reading only stdout while the child also fills a stderr pipe can deadlock
 * once that pipe's 64 KB are full; read both, or redirect one to
 * DINO_STDIO_NULL or DINO_STDIO_INHERIT.
 *
 * @param  process  Receives the handle, or DINO_INVALID_PROCESS on failure.
 * @param  argv     Program and arguments, ending with NULL.
 * @param  opts     Options, or NULL for the defaults.
 * @param  pipes    Receives the parent's pipe ends; may be NULL if no stream
 *                  is DINO_STDIO_PIPE.
 * @return 0 on success, -1 if the program couldn't be started. dino_error()
 *         (dino/core/error.h) says why: DINO_ENOENT when the program or the
 *         cwd isn't there, DINO_EACCES when it can't be executed, DINO_EINVAL
 *         for bad arguments, a stdio mode outside dino_stdio_t, DINO_STDIO_STDOUT
 *         for stdin or stdout, or a DINO_STDIO_PIPE_END end that isn't marked
 *         for a child or goes the wrong way, a DINO_STDIO_FILE stream without
 *         a path, or DINO_STDIO_FILE_APPEND for stdin. A file that can't be
 *         opened fails as the open would: DINO_ENOENT, DINO_EACCES, ...
 */
int dino_process_spawn(dino_process_t *process, const char *const argv[],
    const dino_process_spawn_opts_t *opts, dino_process_pipes_t *pipes);

/**
 * Wait for a process to end and release it. The handle is invalid afterwards:
 * it is the raw process ID (a HANDLE on Windows), which the system may give
 * to another process. Passing it to dino_process_kill or a second wait can
 * reach that process, so set it to DINO_INVALID_PROCESS after the wait, and
 * have cleanup paths kill only a handle that isn't:
 *
 *     if (dino_process_wait(p, &status) == 0)
 *         p = DINO_INVALID_PROCESS;
 *     ...
 *     if (p != DINO_INVALID_PROCESS)
 *         dino_process_kill(p), dino_process_wait(p, NULL);
 *
 * Every spawned process must be waited for exactly once; on POSIX it stays a
 * zombie until then.
 *
 * On POSIX the exit status goes to whoever asks first. The program must not
 * ignore SIGCHLD (SIG_IGN or SA_NOCLDWAIT), and nothing else in it may wait
 * for the child (wait(), waitpid(-1, ...)): the kernel or that code then takes
 * the status, and every wait here, dino_process_run included, fails with -1
 * although the child ran. The child's process ID is then free to be reused,
 * so don't call dino_process_kill on the handle after that.
 *
 * @param  process  Handle from dino_process_spawn.
 * @param  status   Receives how it ended (see dino_process_status_t). May be
 *                  NULL.
 * @return 0 on success, -1 on error.
 */
int dino_process_wait(dino_process_t process, dino_process_status_t *status);

/**
 * End a process immediately (SIGKILL / TerminateProcess). It can't clean up.
 * Still wait for it afterwards. Never after a successful wait: see
 * dino_process_wait. A process that already exited is left as it
 * was, keeping its own exit code.
 *
 * Only this one process ends. What it started keeps running: the programs a
 * shell script runs, and for a Windows .bat or .cmd file, where the process
 * is the cmd.exe that runs it, everything the script started. To end those
 * too, spawn with new_group and use dino_process_kill_tree.
 *
 * Not from another thread while one is in dino_process_wait on the same
 * handle: the wait may end it first, and the kill then reaches whatever
 * process was given the ID next. Wait with dino_process_wait_timeout instead
 * and kill from that thread when the time runs out.
 *
 * @param  process  Handle from dino_process_spawn, not yet waited for.
 * @return 0 on success (including when it had already exited), -1 on error.
 */
int dino_process_kill(dino_process_t process);

/**
 * Ask a process to stop, so it can clean up: SIGTERM on POSIX, and on Windows
 * CTRL_BREAK_EVENT, which only a child spawned with new_group can be sent. For
 * a child spawned with new_group, every process in its group is asked. Since
 * 1.2.
 *
 * The child may take its time or ignore the request: wait with
 * dino_process_wait_timeout, then dino_process_kill or dino_process_kill_tree.
 * See docs/sdk/event.md for a child that wants to react. One that doesn't
 * react ends at once: on Windows as a Ctrl-C would end it (status.signal is
 * SIGINT), on POSIX by SIGTERM.
 *
 * @param  process  Handle from dino_process_spawn, not yet waited for.
 * @return 0 on success (including when it had already exited), -1 on error:
 *         DINO_ENOTSUP on Windows for a child spawned without new_group, or
 *         when this process has no console to send the event through (a GUI
 *         program, a service).
 */
int dino_process_terminate(dino_process_t process);

/**
 * End a process spawned with new_group and everything it started, at once,
 * as dino_process_kill ends one process: SIGKILL to its process group on
 * POSIX, TerminateJobObject on Windows. Still wait for it afterwards. Since 1.2.
 *
 * On POSIX a descendant that left the group (setsid or setpgid, as daemons
 * do) keeps running. On Windows none can leave the job.
 *
 * @param  process  Handle from dino_process_spawn with new_group, not yet
 *                  waited for.
 * @return 0 on success (including when they had already exited), -1 on error:
 *         DINO_EINVAL for a process spawned without new_group.
 */
int dino_process_kill_tree(dino_process_t process);

/**
 * Let a process run on without waiting for it: start and forget. The handle
 * is released, and the process is reaped by the SDK when it ends, so it never
 * lingers as a zombie on POSIX (there, a small thread waits for it) or holds a
 * handle on Windows. Its exit code is lost. Since 1.0.
 *
 * Pipes from the spawn stay the caller's: close them, or the child may block
 * writing to a full one.
 *
 * @param  process  Handle from dino_process_spawn, not yet waited for. Not
 *                  usable after a success.
 * @return 0 on success, -1 on error, when nothing was changed and the handle
 *         is still the caller's to wait for (on POSIX, no thread could be
 *         started to reap it).
 */
int dino_process_detach(dino_process_t process);

/**
 * Get the OS process ID, for logs or OS tools.
 *
 * @param  process  Handle from dino_process_spawn.
 * @return The process ID, or 0 for DINO_INVALID_PROCESS.
 */
uint64_t dino_process_id(dino_process_t process);

/**
 * Like dino_process_wait, but give up after timeout_ms. On DINO_TIMEOUT the
 * process keeps running and the handle stays valid; on 0 it is released.
 *
 * On Linux 5.3 and later it sleeps until the process exits (on a pidfd); older
 * kernels check every few milliseconds instead.
 *
 * @param  process     Handle from dino_process_spawn.
 * @param  timeout_ms  Milliseconds to wait; -1 to wait forever; 0 to check.
 * @param  status      As for dino_process_wait; may be NULL.
 * @return 0 when it ended, DINO_TIMEOUT when the time ran out, -1 on error.
 */
int dino_process_wait_timeout(
    dino_process_t process, int timeout_ms, dino_process_status_t *status);

/* ---- Run to completion ---- */

/** Options for dino_process_run; zero-initialize and set what you need. */
typedef struct
{
    const char        *cwd; /**< As in dino_process_spawn_opts_t. */
    const char *const *env; /**< As in dino_process_spawn_opts_t. */
    /** Bytes for the child's stdin, then end of file. NULL: stdin is null. */
    const void *input;
    size_t      input_len;
    /** Give up after this many milliseconds, killing the child if it is still
     *  running; 0 waits forever. As with dino_process_kill, what the child
     *  started is not killed. */
    int timeout_ms;
    /** Keep at most this many bytes of stdout, and as many of stderr; 0 for no
     *  limit. The rest is read and dropped, so the child isn't blocked, and
     *  truncated is set in the result. Without a limit a child that writes
     *  without end (`yes`) grows the parent until memory runs out. */
    size_t max_output;
    /** As in dino_process_spawn_opts_t. Since 1.2. */
    const char *const *env_add;
} dino_process_run_opts_t;

/** What dino_process_run collected; release with dino_process_result_free. */
typedef struct
{
    char  *out; /**< Everything written to stdout, NUL-terminated. */
    size_t out_len;
    char  *err; /**< Everything written to stderr, NUL-terminated. */
    size_t err_len;
    /** As from dino_process_wait; { -1, 0 } if it couldn't be waited for. */
    dino_process_status_t status;
    /** 1 if out or err was cut at opts->max_output. */
    int truncated;
} dino_process_result_t;

/**
 * Run a program to completion, collecting its stdout and stderr.
 *
 * Both outputs are read, and the input written, at the same time, so a child
 * that fills one pipe while the parent waits on another can't deadlock. It
 * returns once the child has exited and both outputs are closed. A process the
 * child started that keeps the pipes open keeps it waiting, up to the timeout:
 * then it stops reading and writing and returns DINO_TIMEOUT with the child's
 * own exit code.
 *
 * @param  argv    Program and arguments, as for dino_process_spawn.
 * @param  opts    Options, or NULL for the defaults.
 * @param  result  Receives the output and exit code, even on DINO_TIMEOUT
 *                 (what was written before the kill). Free it either way.
 * @return 0 when the child ran to the end, DINO_TIMEOUT when opts->timeout_ms
 *         ran out (the child was killed, or something it started still held
 *         the pipes), -1 if it couldn't be started or on error.
 */
int dino_process_run(
    const char *const argv[], const dino_process_run_opts_t *opts, dino_process_result_t *result);

/**
 * dino_process_run for a shell command line: /bin/sh -c -- command on POSIX,
 * the system directory's cmd.exe /d /s /v:OFF /c "command" on Windows (no
 * AutoRun scripts, and ! stays literal), with the line passed to cmd.exe as
 * written, quotes included (a { "cmd.exe", "/c", command } argv would quote
 * it again). Pipes, redirections and variables follow each shell's own rules,
 * so a command that uses them is as portable as its syntax. Since 1.0.
 *
 * @param  command  One line, UTF-8; a line break is refused with DINO_EINVAL
 *                  (cmd.exe would end the command there).
 * @param  opts     As for dino_process_run.
 * @param  result   As for dino_process_run.
 * @return As dino_process_run.
 */
int dino_process_run_shell(
    const char *command, const dino_process_run_opts_t *opts, dino_process_result_t *result);

/**
 * Free what dino_process_run collected. Safe on a zeroed result.
 *
 * @param  result  Result to release; its fields are reset.
 */
void dino_process_result_free(dino_process_result_t *result);

#ifdef __cplusplus
}
#endif

#endif // DINO_CORE_PROCESS_H
