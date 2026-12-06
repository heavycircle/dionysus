# Processes

`#include <dino/core/process.h>` · `dino_core`

Run other programs, talk to them through their stdin, stdout and stderr, and collect their exit
codes. On Linux and macOS this is `posix_spawn` and `waitpid`; on Windows, `CreateProcess`. The differences
that matter are handled for you:

- **Arguments** reach the child exactly as given. Windows has no argument array, only one command
  line, so the SDK quotes each argument by the rules the child's C runtime uses to split it again. The exception is a Windows program that reads its command line itself; `cmd.exe` is one, as described under the function table below.
- **How it ended** comes back the same way, as a `dino_process_status_t`: `signal` is `0` when the program exited and `code` is its exit code (`0`-`255` on Linux and macOS, the full 32-bit value on Windows). A signal on Linux and macOS, or a crash on Windows, sets `signal` to the matching `<signal.h>` number (`SIGSEGV` for an access violation, ...), so `if (status.signal)` is a portable crash test. After `dino_process_kill`, both platforms report `signal` `9` and `code` `DINO_EXIT_KILLED` (137).
- **Inheritance:** the child gets only its stdin, stdout and stderr, never the parent's other files,
  sockets or pipes. That includes descriptors you opened yourself without close-on-exec: on Linux
  the SDK closes them in the child by listing `/proc/self/fd`, or, without `/proc` (a chroot, an initramfs, a container that doesn't mount it), by checking every descriptor up to the limit, which is slower. One another thread opens during the spawn can still get through. macOS closes everything the spawn doesn't name itself (`POSIX_SPAWN_CLOEXEC_DEFAULT`), so nothing gets through there. On Windows the SDK's own spawns are airtight, but a `CreateProcess` with inheritance on another thread outside the SDK (`system()`, `_popen`, a library) can inherit the child's pipe ends while a spawn runs; the pipe then sees no end of file until that program exits.
- **Console windows:** on Windows, a parent without a console (a GUI program, a service) starts console programs without a window of their own, instead of flashing one per child.

The program you run is still platform-specific: there's no `/bin/sh` on Windows. For a shell command, `dino_process_run_shell` picks the shell (`/bin/sh -c --` or `cmd.exe /d /s /v:OFF /c`), so a command both shells read the same way, like the one below, needs no `#ifdef`.

## Example: run a command and collect its output

```c
#include <stdio.h>
#include <string.h>

#include <dino/core/process.h>

int main(void)
{
    dino_process_run_opts_t opts = { 0 };
    dino_process_result_t   result;
    opts.timeout_ms = 10000; // killed if it takes longer

    // sh and cmd.exe both read this line the same way.
    int rc = dino_process_run_shell("echo out&& echo err 1>&2&& exit 3", &opts, &result);
    if (rc == -1) // couldn't start it: out and err may be NULL
    {
        dino_process_result_free(&result);
        return 1;
    }
    printf("rc %d, exit code %d\n", rc, result.status.code);
    printf("stdout: %s", result.out);
    printf("stderr: %s", result.err);

    int ok = rc == 0 && result.status.code == 3 && strncmp(result.out, "out", 3) == 0
        && strncmp(result.err, "err", 3) == 0;
    dino_process_result_free(&result);
    return ok ? 0 : 1;
}
```

## Running to completion: `dino_process_run`

`dino_process_run(argv, opts, &result)` starts the program, feeds it `opts->input`, collects
everything it writes to stdout and stderr, and waits for it to exit.

- **No deadlocks:** it reads both outputs and writes the input at the same time, so a child that
  fills one pipe while the parent is busy with another can't deadlock.
- **Options:** `dino_process_run_opts_t` has `cwd`, `env`, `env_add` (since 1.2), `input`/`input_len` (`NULL`: stdin is empty),
  `timeout_ms` (`0`: no limit; otherwise it gives up after that long, killing the child if it's
  still running) and `max_output` (`0`: no limit; otherwise at most that many bytes of stdout, and as many of stderr, are kept and the rest is read and dropped, so the child isn't blocked). Without `max_output`, a child that writes without end (`yes`, a tool that logs gigabytes) grows the parent until memory runs out.
- **Results:** `dino_process_result_t` has `out`/`out_len`, `err`/`err_len` (both NUL-terminated),
  `status`, how the child ended, and `truncated`, `1` when an output was cut at `max_output`.
- **Return value:** `0` when the child ran to the end, `DINO_TIMEOUT` when it was killed for taking
  too long (`result` still holds what it wrote first), or `-1` if it couldn't be started or something failed afterwards: reading an output, waiting for the child, running out of memory (then `dino_error()` says why; `out` and `err` may be `NULL`, or hold what was read so far). Call
  `dino_process_result_free` in every case.
- **A shell command:** `dino_process_run_shell(command, opts, &result)` is `dino_process_run` for one command line, run by `/bin/sh -c -- command` on POSIX and by the system directory's `cmd.exe /d /s /v:OFF /c "command"` on Windows (no AutoRun scripts, `!` stays literal), with the line passed to `cmd.exe` as written, quotes included. A command starting with `-` is a command on both. Pipes, redirections and variables follow each shell's rules, so a command using them is as portable as its syntax. A line break is refused with `DINO_EINVAL`, since `cmd.exe` would end the command there. Since 1.0.
- **Background processes:** a process the child started that keeps stdout, stderr or stdin open
  keeps `dino_process_run` waiting after the child exits. With a timeout it stops at the deadline
  and returns `DINO_TIMEOUT`, with what was read so far and the child's own `status`. Without
  one it waits as long as they stay open, as a shell's `$(...)` does.

## Talking to a running program: `dino_process_spawn`

For a long-running child, or to stream its output, spawn it and use the pipes:

```
dino_process_spawn_opts_t    opts = { 0 };
dino_process_pipes_t pipes;
opts.stdout_mode = DINO_STDIO_PIPE;      // pipes.out: read the child's stdout
opts.stdin_mode  = DINO_STDIO_NULL;      // reads see end of file

dino_process_t child;
if (dino_process_spawn(&child, argv, &opts, &pipes) != 0) { ... }

char buf[256];
int  n;
while ((n = dino_pipe_read(pipes.out, buf, sizeof(buf))) > 0)
    fwrite(buf, 1, n, stdout);
dino_pipe_close(pipes.out);

dino_process_status_t status;
dino_process_wait(child, &status);
```

| Function                                            | Does                                                                                                                                           | Returns                             |
| --------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------- |
| `dino_process_spawn(&p, argv, opts, &pipes)`        | Start `argv[0]` with arguments. `opts` may be `NULL`, and `pipes` too when no stream is `DINO_STDIO_PIPE`.                                     | `0`, `-1` if it couldn't be started |
| `dino_process_wait(p, &status)`                     | Wait for it to end, store how it ended, release it.                                                                                            | `0`, `-1`                           |
| `dino_process_wait_timeout(p, timeout_ms, &status)` | The same, giving up after `timeout_ms`. On `DINO_TIMEOUT` it keeps running and the handle stays valid.                                         | `0`, `DINO_TIMEOUT`, `-1`           |
| `dino_process_kill(p)`                              | End it now (`SIGKILL` / `TerminateProcess`); `0` if it already exited. Still wait for it afterwards.                                           | `0`, `-1`                           |
| `dino_process_terminate(p)`                         | Ask it to stop, so it can clean up (`SIGTERM` / `CTRL_BREAK_EVENT`); see [stopping a child](#stopping-a-child-and-what-it-started). Since 1.2. | `0`, `-1`                           |
| `dino_process_kill_tree(p)`                         | End a child spawned with `new_group` and everything it started. Since 1.2.                                                                     | `0`, `-1`                           |
| `dino_process_id(p)`                                | Its OS process ID, for logs.                                                                                                                   | the ID                              |
| `dino_process_detach(p)`                            | Let it run on without waiting for it; the SDK reaps it when it ends (its exit code is lost). The handle is released. Since 1.0.                | `0`, `-1`                           |

- **`argv[0]`:** a path, or a bare name looked up on `PATH`. Windows also adds `.exe` and looks in a
  few system directories first. A relative path such as `./tool` or `bin/tool` is found from `cwd`
  when that is set, on both platforms (Windows adds `.exe` to it too).
- **Batch files:** a `.bat` or `.cmd` file runs under `cmd.exe`, which reads `&`, `|`, `<`, `>` and
  `^` in its command line as commands of its own. The SDK quotes every argument so they stay literal,
  and refuses (returns `-1` for) an argument containing `"`, `%` or a line break, which quoting can't
  protect. The script gets each argument with its quotes: `%1` is `"a b"`, `%~1` is `a b`. Passing
  untrusted input to a batch file is still risky, since the script itself may expand `%~1` unquoted.
- **Stdio modes:** each of `stdin_mode`, `stdout_mode` and `stderr_mode` is `DINO_STDIO_INHERIT` (the
  parent's own, the default), `DINO_STDIO_NULL` (`/dev/null` or `NUL`) or `DINO_STDIO_PIPE` (a new
  [pipe](pipe.md), whose parent end appears in `pipes.in`, `.out` or `.err`). Since 1.0 also:
  - `DINO_STDIO_PIPE_END`: an existing pipe end, in `stdin_pipe`, `stdout_pipe` or `stderr_pipe`, made by `dino_pipe_create_ex` with `DINO_PIPE_CHILD_READS` (for stdin) or `DINO_PIPE_CHILD_WRITES` (for stdout and stderr). The caller keeps it, and closes its copy once the spawn returns. A child's C runtime needs a blocking handle, which `dino_pipe_create`'s overlapped Windows handles aren't, so an end that isn't marked is refused on every platform.
  - `DINO_STDIO_STDOUT`, for stderr only: wherever stdout goes, as `2>&1` does, in order.

  Since 1.2 also, a file, at the UTF-8 path in `stdin_path`, `stdout_path` or `stderr_path`:

  - `DINO_STDIO_FILE`: read for stdin (`< file`); for stdout and stderr, created, or emptied if it exists (`> file`).
  - `DINO_STDIO_FILE_APPEND`, for stdout and stderr: created if it doesn't exist, with every write added at its end (`>> file`), even from several processes at once.

  A file that can't be opened fails the spawn as the open would (`DINO_ENOENT`, `DINO_EACCES`, ...). `stderr_mode = DINO_STDIO_STDOUT` after a file for stdout sends both to it, as `> file 2>&1` does.

  One child's output into another's input (`a | b`) is one pipe marked at both ends:

  ```c
  dino_pipe_t r, w;
  dino_pipe_create_ex(&r, &w, DINO_PIPE_CHILD_READS | DINO_PIPE_CHILD_WRITES);
  dino_process_spawn_opts_t a = { 0 }, b = { 0 };
  a.stdout_mode = DINO_STDIO_PIPE_END;
  a.stdout_pipe = w;
  b.stdin_mode  = DINO_STDIO_PIPE_END;
  b.stdin_pipe  = r;
  dino_process_spawn(&pa, writer_argv, &a, NULL);
  dino_process_spawn(&pb, reader_argv, &b, NULL);
  dino_pipe_close(r); // the children have their own copies
  dino_pipe_close(w);
  ```

- **Wait for every process exactly once,** or detach it. On Linux and macOS an unwaited child stays a zombie. `dino_process_detach` hands it to the SDK, which reaps it (with a small thread per detached child on Linux and macOS, until it ends).
- **A handle is dead after a successful wait.** It is the raw process ID (a `HANDLE` on Windows), and the system may give that ID to another process, so a `dino_process_kill` or a second wait on it can reach a stranger. Set it to `DINO_INVALID_PROCESS` right after the wait, and have cleanup paths kill only a handle that isn't:

  ```c
  if (dino_process_wait(p, &status) == 0)
      p = DINO_INVALID_PROCESS;
  /* ... on every exit path: */
  if (p != DINO_INVALID_PROCESS) {
      dino_process_kill(p);
      dino_process_wait(p, NULL);
  }
  ```

- **Signals the parent ignores stay ignored** in the child on Linux and macOS, as POSIX says (that is how `nohup` works), except `SIGPIPE`, which the child gets at its default; no signal is blocked in it. A parent that ignores `SIGINT` starts children that ignore it too.
- **Leave `SIGCHLD` alone, and let nothing else wait for the child** (Linux and macOS). If the program ignores `SIGCHLD` (`SIG_IGN` or `SA_NOCLDWAIT`), or other code in it calls `wait()` or `waitpid(-1, ...)`, the exit status goes there. Every wait then returns `-1` although the child ran, `dino_process_run` included, and the exit code is lost. The process ID may also be reused by then, so don't `dino_process_kill` that handle afterwards.
- **Killing ends one process, not what it started.** `dino_process_kill` and the timeout of `dino_process_run` end the process you spawned. Programs it started keep running: whatever a `sh -c` command launched without `exec`, and everything a `.bat` or `.cmd` file started, because the process you hold there is the `cmd.exe` that runs the script. To end them too, spawn with `new_group` and use `dino_process_kill_tree` ([stopping a child](#stopping-a-child-and-what-it-started)).
- **A watchdog doesn't kill from another thread.** While one thread is in `dino_process_wait`, a `dino_process_kill` from another can land after the wait ended the process, and reach whatever got its ID next. Wait with `dino_process_wait_timeout` instead, and kill from that thread when the time runs out.
- **`cmd.exe` and quotes:** `cmd.exe` parses its command line itself and doesn't understand the `\"` that the SDK's quoting produces. `{ "cmd.exe", "/d", "/c", command, NULL }` works as long as `command` contains no `"`; a command with a quoted path in it (`dir "C:\Program Files"`) arrives mangled. Use `dino_process_run_shell`, which passes the line as written.
- **Read every pipe you asked for.** A child that fills a 64 KB stderr pipe nobody reads blocks
  forever, while the parent waits on stdout. Read both (or use `dino_process_run`), or send the one
  you don't need to `DINO_STDIO_NULL`.
- **`opts.env`:** a complete environment for the child as `"NAME=value"` strings ending with `NULL`;
  `NULL` copies the parent's. An entry that is empty or has no `=` fails the spawn with `DINO_EINVAL` (Windows would otherwise end the environment there and drop every later variable). Many Windows programs need `SYSTEMROOT` in it.
- **`opts.env_add`** (since 1.2): changes to that environment, the parent's or `env`, without copying it yourself. `"NAME=value"` sets a variable and a bare `"NAME"` removes it; a later entry for the same name wins, and names match case-insensitively on Windows, as Windows matches them. The parent's own environment is left alone.

  ```c
  const char *const add[] = { "LANG=C", "DEBUG", NULL }; // set LANG, remove DEBUG
  opts.env_add = add;
  ```

- **Waiting in an event loop:** to wait for a process along with sockets and timers, use
  [`dino_event_add_process`](event.md#pipes-and-processes).

## Stopping a child and what it started

Set `new_group` in the spawn options to give the child and everything it starts a group of their own (since 1.2). Then:

- **`dino_process_terminate(p)`** asks every process in the group to stop: `SIGTERM` on Linux and macOS, `CTRL_BREAK_EVENT` on Windows. A child that wants to clean up first reacts as [the event loop docs](event.md#stopping-on-ctrl-c-sigterm-or-a-closed-console) show; one that doesn't ends at once (on Windows, as a Ctrl-C would end it: `status.signal` is `SIGINT`).
- **`dino_process_kill_tree(p)`** ends the whole group at once, as `dino_process_kill` ends one process. Its status is the same: `signal` `9`, `code` `DINO_EXIT_KILLED`.

Ask first, and kill what's left after a grace period:

```c
dino_process_spawn_opts_t opts = { 0 };
opts.new_group  = 1;
opts.stdin_mode = DINO_STDIO_NULL; // see below
dino_process_spawn(&p, argv, &opts, NULL);
/* ... */
dino_process_terminate(p);
if (dino_process_wait_timeout(p, 5000, &status) == DINO_TIMEOUT)
{
    dino_process_kill_tree(p);
    dino_process_wait(p, &status);
}
```

- **The group is a process group on Linux and macOS, and a process group plus a job object on Windows.** On Linux and macOS a descendant that leaves the group (`setsid`, as daemons do) survives `dino_process_kill_tree`; on Windows nothing leaves the job.
- **The terminal's Ctrl-C no longer reaches the group,** on either platform: the parent decides when it stops.
- **On Linux and macOS, a child in its own group that reads the terminal is stopped** (`SIGTTIN`), since the terminal belongs to the parent's group. Give it `DINO_STDIO_NULL` or a pipe for stdin.
- **Without `new_group`,** `dino_process_terminate` sends `SIGTERM` to the child alone on Linux and macOS, and fails with `DINO_ENOTSUP` on Windows, which can only ask a whole group. `dino_process_kill_tree` fails with `DINO_EINVAL`.
- **Windows needs a console** to send `CTRL_BREAK_EVENT`: in a program without one (a GUI program, a service), `dino_process_terminate` fails with `DINO_ENOTSUP`. Use `dino_process_kill_tree`.

## This process and the environment

Use the C library: `getpid()` from `<unistd.h>` for this process's ID, and `getenv`, `setenv` and `unsetenv` from `<stdlib.h>` for the environment, on every target. MinGW has no `setenv` or `unsetenv`, so the SDK defines them on Windows (opt out with `DINO_NO_LIBC_SHIMS`). Children spawned afterwards with a `NULL` env see the changes.

Values are UTF-8 on Windows too (Windows 10 1903 and later), through the manifest dino links. One difference remains: Windows' C runtime can't hold an empty variable, so after `setenv(name, "", 1)` `getenv` returns `NULL` there. Changing the environment isn't safe while other threads read or change it.

See also: [`examples/process_example`](../../examples/process_example/main.c).
