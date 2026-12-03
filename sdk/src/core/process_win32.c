#include <dino/core/process.h>

#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>

#include <windows.h>

#include <dino/core/time.h>

#include "error_internal.h"
#include "pipe_internal.h"
#include "process_internal.h"

struct buf
{
    char  *data;
    size_t len, cap;
};

static int put(struct buf *b, const char *s, size_t n)
{
    if (b->len + n + 1 > b->cap)
    {
        size_t cap  = (b->len + n + 1) * 2;
        char  *data = realloc(b->data, cap);
        if (!data)
            return -1;
        b->data = data;
        b->cap  = cap;
    }
    memcpy(b->data + b->len, s, n);
    b->len += n;
    b->data[b->len] = '\0';
    return 0;
}

static int put_backslashes(struct buf *b, size_t n)
{
    for (size_t i = 0; i < n; i++)
        if (put(b, "\\", 1) != 0)
            return -1;
    return 0;
}

// The inverse of how the MSVCRT (and CommandLineToArgvW) split a command line:
// backslashes are literal unless they precede a quote, where each pair becomes
// one backslash and an odd one escapes the quote.
static int quote_arg(struct buf *b, const char *arg)
{
    if (*arg && !strpbrk(arg, " \t\n\v\""))
        return put(b, arg, strlen(arg));

    if (put(b, "\"", 1) != 0)
        return -1;
    for (const char *p = arg;; p++)
    {
        size_t backslashes = 0;
        while (*p == '\\')
        {
            p++;
            backslashes++;
        }
        int rc;
        if (!*p)
        {
            // Doubled so they don't escape the closing quote.
            rc = put_backslashes(b, backslashes * 2);
            if (rc == 0)
                rc = put(b, "\"", 1);
            return rc;
        }
        if (*p == '"')
            rc = put_backslashes(b, backslashes * 2 + 1);
        else
            rc = put_backslashes(b, backslashes);
        if (rc != 0 || put(b, p, 1) != 0)
            return -1;
    }
}

static wchar_t *widen(const char *s, int len)
{
    int n = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, s, len, NULL, 0);
    if (n <= 0)
        return NULL;
    wchar_t *w = malloc(((size_t)n + 1) * sizeof(wchar_t));
    if (w)
    {
        MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, s, len, w, n);
        w[n] = L'\0';
    }
    return w;
}

static wchar_t *command_line(const char *const argv[])
{
    struct buf b = { 0 };
    for (int i = 0; argv[i]; i++)
        if ((i > 0 && put(&b, " ", 1) != 0) || quote_arg(&b, argv[i]) != 0)
        {
            free(b.data);
            return NULL;
        }
    wchar_t *w = widen(b.data, (int)b.len);
    free(b.data);
    return w;
}

// CreateProcessW runs a .bat or .cmd file through cmd.exe, which splits the
// command line by its own rules: an unquoted & | < > ^ ( ) ends the argument
// and starts another command. Windows ignores trailing dots and spaces in the
// name, so "x.bat. " is a batch file too.
static int is_batch(const char *path)
{
    size_t n = strlen(path);
    while (n > 0 && (path[n - 1] == '.' || path[n - 1] == ' '))
        n--;
    return n >= 4
        && (_strnicmp(path + n - 4, ".bat", 4) == 0 || _strnicmp(path + n - 4, ".cmd", 4) == 0);
}

// cmd.exe from the system directory, never one found through the PATH, with
// AutoRun scripts off (/d) and delayed expansion off (/v:OFF) so ! is literal.
// Every argument is quoted, which makes the operators literal. What quoting
// can't protect is refused: " ends the quoted part, % expands variables even
// inside it, and a line break ends the command. /c strips the outer quotes.
static wchar_t *batch_command_line(const char *const argv[], wchar_t **application)
{
    for (int i = 0; argv[i]; i++)
        if (strpbrk(argv[i], "\"%\r\n"))
            return NULL;
    struct buf b        = { 0 };
    const char prefix[] = "cmd.exe /d /e:ON /v:OFF /c \"";
    int        ok       = put(&b, prefix, sizeof(prefix) - 1) == 0;
    for (int i = 0; ok && argv[i]; i++)
        ok = (i == 0 || put(&b, " ", 1) == 0) && put(&b, "\"", 1) == 0
            && put(&b, argv[i], strlen(argv[i])) == 0 && put(&b, "\"", 1) == 0;
    ok = ok && put(&b, "\"", 1) == 0;

    wchar_t dir[MAX_PATH];
    UINT    len  = GetSystemDirectoryW(dir, MAX_PATH);
    *application = ok && len > 0 && len < MAX_PATH - 8 ? malloc((len + 9) * sizeof(wchar_t)) : NULL;
    wchar_t *w   = *application ? widen(b.data, (int)b.len) : NULL;
    free(b.data);
    if (!w)
    {
        free(*application);
        *application = NULL;
        return NULL;
    }
    wcscpy(*application, dir);
    wcscat(*application, L"\\cmd.exe");
    return w;
}

// A program path with a separator but no root (./tool, bin\tool) is looked up
// in the child's working directory, as on Linux; CreateProcessW alone would
// look in the parent's. The match becomes lpApplicationName, so the child's
// argv[0] stays as given.
static int is_relative_path(const char *path)
{
    if (!strpbrk(path, "/\\") || path[0] == '/' || path[0] == '\\')
        return 0;
    return !(path[0] && path[1] == ':');
}

// The full path of dir\name if that is a file, or NULL.
static wchar_t *file_at(const wchar_t *dir, const wchar_t *name, const wchar_t *extension)
{
    size_t   len    = wcslen(dir) + 1 + wcslen(name) + wcslen(extension) + 1;
    wchar_t *joined = malloc(len * sizeof(wchar_t));
    if (!joined)
        return NULL;
    wcscpy(joined, dir);
    wcscat(joined, L"\\");
    wcscat(joined, name);
    wcscat(joined, extension);

    // Also resolves "." and "..", turns / into \, and makes a relative dir
    // absolute from the parent's directory, as the child's cwd will be.
    wchar_t *full = NULL;
    DWORD    need = GetFullPathNameW(joined, 0, NULL, NULL);
    if (need)
        full = malloc(need * sizeof(wchar_t));
    DWORD attributes = INVALID_FILE_ATTRIBUTES;
    if (full && GetFullPathNameW(joined, need, full, NULL) < need)
        attributes = GetFileAttributesW(full);
    free(joined);
    if (attributes == INVALID_FILE_ATTRIBUTES || (attributes & FILE_ATTRIBUTE_DIRECTORY))
    {
        free(full);
        return NULL;
    }
    return full;
}

// A relative program path as the child's working directory sees it: as given,
// or with .exe added. Not SearchPathW: for a name that starts with ".\" or
// "..\" it ignores the directory it is given and looks from the parent's.
static wchar_t *find_in(const wchar_t *dir, const char *program)
{
    wchar_t *name = widen(program, -1);
    if (!name)
        return NULL;
    wchar_t *found = file_at(dir, name, L"");
    if (!found)
        found = file_at(dir, name, L".exe");
    free(name);
    return found;
}

// "A=1\0B=2\0\0" in UTF-16.
static wchar_t *environment_block(const char *const env[])
{
    struct buf b = { 0 };
    for (int i = 0; env[i]; i++)
        if (put(&b, env[i], strlen(env[i]) + 1) != 0)
        {
            free(b.data);
            return NULL;
        }
    // An empty environment still needs its double terminator.
    if (put(&b, "", 1) != 0)
    {
        free(b.data);
        return NULL;
    }
    wchar_t *w = widen(b.data, (int)b.len);
    free(b.data);
    return w;
}

// The parent's environment, which a child gets when env is NULL, as UTF-8
// "NAME=value" strings: one allocation, the NULL-terminated pointers first.
static char **parent_environment(void)
{
    wchar_t *block = GetEnvironmentStringsW();
    if (!block)
        return NULL;
    size_t count = 1, bytes = 0;
    for (wchar_t *w = block; *w; w += wcslen(w) + 1)
    {
        count++;
        bytes += (size_t)WideCharToMultiByte(CP_UTF8, 0, w, -1, NULL, 0, NULL, NULL);
    }
    char **list = (char **)malloc(count * sizeof(char *) + bytes);
    if (list)
    {
        char  *at = (char *)(list + count);
        size_t i  = 0;
        for (wchar_t *w = block; *w; w += wcslen(w) + 1)
        {
            list[i++] = at;
            at += WideCharToMultiByte(CP_UTF8, 0, w, -1, at, (int)bytes, NULL, NULL);
        }
        list[i] = NULL;
    }
    FreeEnvironmentStringsW(block);
    return list;
}

// An inheritable duplicate, so the original stays private to the parent.
static HANDLE inheritable(HANDLE h)
{
    HANDLE dup = NULL;
    if (!DuplicateHandle(
            GetCurrentProcess(), h, GetCurrentProcess(), &dup, 0, TRUE, DUPLICATE_SAME_ACCESS))
        return NULL;
    return dup;
}

static HANDLE open_null(void)
{
    SECURITY_ATTRIBUTES sa = { sizeof(sa), NULL, TRUE };
    HANDLE h = CreateFileW(L"NUL", GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE,
        &sa, OPEN_EXISTING, 0, NULL);
    return h == INVALID_HANDLE_VALUE ? NULL : h;
}

// FILE_APPEND_DATA without FILE_WRITE_DATA: Windows puts every write at the
// end, as O_APPEND does.
static HANDLE open_file(const char *path, int i, dino_stdio_t mode)
{
    wchar_t *wpath = widen(path, -1);
    if (!wpath)
    {
        SetLastError(ERROR_INVALID_NAME);
        return NULL;
    }
    DWORD               access = i == 0                ? GENERIC_READ
                      : mode == DINO_STDIO_FILE_APPEND ? FILE_APPEND_DATA | SYNCHRONIZE
                                                       : GENERIC_WRITE;
    DWORD               create = i == 0                ? OPEN_EXISTING
                      : mode == DINO_STDIO_FILE_APPEND ? OPEN_ALWAYS
                                                       : CREATE_ALWAYS;
    SECURITY_ATTRIBUTES sa     = { sizeof(sa), NULL, TRUE };
    HANDLE h = CreateFileW(wpath, access, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
        &sa, create, FILE_ATTRIBUTE_NORMAL, NULL);
    free(wpath);
    return h == INVALID_HANDLE_VALUE ? NULL : h;
}

static const DWORD std_ids[3] = { STD_INPUT_HANDLE, STD_OUTPUT_HANDLE, STD_ERROR_HANDLE };

// The child's handle for stream i: always a new inheritable handle. given is
// the caller's pipe end for DINO_STDIO_PIPE_END (a blocking one: see
// dino_pipe_create_ex), stdout the child's stdout for DINO_STDIO_STDOUT.
static HANDLE child_handle(int i, dino_stdio_t mode, dino_process_pipes_t *pipes, dino_pipe_t given,
    HANDLE stdout_handle, const char *path)
{
    if (mode == DINO_STDIO_FILE || mode == DINO_STDIO_FILE_APPEND)
        return open_file(path, i, mode);
    if (mode == DINO_STDIO_PIPE_END)
        return inheritable((HANDLE)dino__pipe_to_os(given));
    if (mode == DINO_STDIO_STDOUT)
        return inheritable(stdout_handle);
    if (mode == DINO_STDIO_PIPE)
    {
        dino_pipe_t end;
        if (dino__process_make_pipe(i, pipes, &end) != 0)
            return NULL;
        HANDLE h = inheritable((HANDLE)dino__pipe_to_os(end));
        dino_pipe_close(end);
        return h;
    }
    if (mode == DINO_STDIO_INHERIT)
    {
        HANDLE own = GetStdHandle(std_ids[i]);
        // GUI programs have no standard handles, and a parent can hold a stale
        // one (it closed its stdout, or was started without inheriting the
        // handles it was given): the child gets NUL instead, as on POSIX.
        HANDLE dup = own && own != INVALID_HANDLE_VALUE ? inheritable(own) : NULL;
        if (dup)
            return dup;
    }
    return open_null();
}

// cmd.exe from the system directory with the command line as written: /s
// strips the outer quotes and keeps every other character, so quotes inside
// the command work; /d skips AutoRun scripts, /v:OFF keeps ! literal.
static wchar_t *shell_command_line(const char *command, wchar_t **application)
{
    struct buf b        = { 0 };
    const char prefix[] = "cmd.exe /d /s /v:OFF /c \"";
    int ok = put(&b, prefix, sizeof(prefix) - 1) == 0 && put(&b, command, strlen(command)) == 0
        && put(&b, "\"", 1) == 0;

    wchar_t dir[MAX_PATH];
    UINT    len  = GetSystemDirectoryW(dir, MAX_PATH);
    *application = ok && len > 0 && len < MAX_PATH - 8 ? malloc((len + 9) * sizeof(wchar_t)) : NULL;
    wchar_t *w   = *application ? widen(b.data, (int)b.len) : NULL;
    free(b.data);
    if (!w)
    {
        free(*application);
        *application = NULL;
        return NULL;
    }
    wcscpy(*application, dir);
    wcscat(*application, L"\\cmd.exe");
    return w;
}

// The code dino_process_kill gives TerminateProcess: the one Windows uses
// itself for a process ended from outside, so that it can't be mistaken for
// an exit(137) of the program's own.
#define KILLED_BY_DINO 0x40010004 // DBG_TERMINATE_PROCESS

// The job object of each child spawned with new_group, and whether it shares
// this process's console (CTRL_BREAK_EVENT reaches only that). A table rather
// than a field: a dino_process_t is the process HANDLE itself.
struct group
{
    HANDLE process, job;
    int    on_console;
};

static SRWLOCK       groups_lock = SRWLOCK_INIT;
static struct group *groups;
static size_t        groups_len, groups_cap;

static int group_add(HANDLE process, HANDLE job, int on_console)
{
    int ok = 1;
    AcquireSRWLockExclusive(&groups_lock);
    if (groups_len == groups_cap)
    {
        size_t        cap  = groups_cap ? groups_cap * 2 : 8;
        struct group *more = realloc(groups, cap * sizeof(*groups));
        if (more)
        {
            groups     = more;
            groups_cap = cap;
        }
        else
            ok = 0;
    }
    if (ok)
        groups[groups_len++] = (struct group) { process, job, on_console };
    ReleaseSRWLockExclusive(&groups_lock);
    return ok;
}

// The group of process, if it has one; 0 otherwise.
static int group_find(HANDLE process, struct group *out)
{
    int found = 0;
    AcquireSRWLockShared(&groups_lock);
    for (size_t i = 0; i < groups_len && !found; i++)
        if (groups[i].process == process)
        {
            *out  = groups[i];
            found = 1;
        }
    ReleaseSRWLockShared(&groups_lock);
    return found;
}

// Before the process handle is closed, so a new process given the same
// handle value can't match. The job stays while processes are in it.
static void group_forget(HANDLE process)
{
    HANDLE job = NULL;
    AcquireSRWLockExclusive(&groups_lock);
    for (size_t i = 0; i < groups_len; i++)
        if (groups[i].process == process)
        {
            job       = groups[i].job;
            groups[i] = groups[--groups_len];
            break;
        }
    ReleaseSRWLockExclusive(&groups_lock);
    if (job)
        CloseHandle(job);
}

// Either argv, or a shell command line (dino__process_spawn_shell).
static int spawn(dino_process_t *process, const char *const argv[], const char *shell,
    const dino_process_spawn_opts_t *opts, dino_process_pipes_t *pipes)
{
    if (!process)
        return dino__fail(DINO_EINVAL);
    *process = DINO_INVALID_PROCESS;
    dino_process_pipes_t unused;
    if (!pipes)
    {
        if (dino__process_any_pipe(opts))
            return dino__fail(DINO_EINVAL);
        pipes = &unused;
    }
    pipes->in = pipes->out = pipes->err = DINO_INVALID_PIPE;
    dino_stdio_t modes[3];
    dino_pipe_t  given[3];
    if ((!shell && (!argv || !argv[0])) || !dino__process_modes(opts, modes, given)
        || !dino__process_valid_env(opts ? opts->env : NULL)
        || !dino__process_valid_env_add(opts ? opts->env_add : NULL))
        return dino__fail(DINO_EINVAL);
    char             **parent    = NULL;
    const char       **merged    = NULL;
    const char *const *child_env = opts ? opts->env : NULL;
    if (opts && opts->env_add)
    {
        parent = opts->env ? NULL : parent_environment();
        merged = opts->env || parent
            ? dino__process_merge_env(
                  opts->env ? opts->env : (const char *const *)parent, opts->env_add, 1)
            : NULL;
        if (!merged)
        {
            free((void *)parent);
            return dino__fail(DINO_ENOMEM);
        }
        child_env = merged;
    }

    HANDLE                       std[3]  = { NULL, NULL, NULL };
    wchar_t                     *app     = NULL;
    wchar_t                     *cmd     = shell    ? shell_command_line(shell, &app)
                                : is_batch(argv[0]) ? batch_command_line(argv, &app)
                                                    : command_line(argv);
    wchar_t                     *cwd     = opts && opts->cwd ? widen(opts->cwd, -1) : NULL;
    wchar_t                     *env     = child_env ? environment_block(child_env) : NULL;
    LPPROC_THREAD_ATTRIBUTE_LIST attrs   = NULL;
    HANDLE                       job     = NULL;
    int                          started = 0;
    // What failed is recorded at the end, after the cleanup, whose own calls
    // must not replace it.
    int reason = DINO_EOTHER;

    // A string that isn't UTF-8, or a batch-file argument that quoting can't
    // protect; running out of memory is the unlikely third.
    if (!cmd || (opts && opts->cwd && !cwd) || (child_env && !env))
    {
        reason = DINO_EINVAL;
        goto done;
    }
    // A batch file's app is cmd.exe, which already finds it from the new cwd.
    if (!app && cwd && !shell && is_relative_path(argv[0]))
    {
        app = find_in(cwd, argv[0]);
        if (!app)
        {
            reason = DINO_ENOENT;
            goto done;
        }
    }
    for (int i = 0; i < 3; i++)
    {
        std[i] = child_handle(i, modes[i], pipes, given[i], std[1], dino__process_path(opts, i));
        if (!std[i])
        {
            reason = dino__error_from_os();
            goto done;
        }
    }

    // Only these three handles reach the child, even if the parent has other
    // inheritable ones (bInheritHandles would otherwise pass them all).
    SIZE_T size = 0;
    InitializeProcThreadAttributeList(NULL, 1, 0, &size);
    attrs = malloc(size);
    if (!attrs || !InitializeProcThreadAttributeList(attrs, 1, 0, &size))
    {
        reason = attrs ? dino__error_from_os() : DINO_ENOMEM;
        free(attrs);
        attrs = NULL;
        goto done;
    }
    if (!UpdateProcThreadAttribute(
            attrs, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST, (void *)std, sizeof(std), NULL, NULL))
    {
        reason = dino__error_from_os();
        goto done;
    }

    STARTUPINFOEXW si         = { 0 };
    si.StartupInfo.cb         = sizeof(si);
    si.StartupInfo.dwFlags    = STARTF_USESTDHANDLES;
    si.StartupInfo.hStdInput  = std[0];
    si.StartupInfo.hStdOutput = std[1];
    si.StartupInfo.hStdError  = std[2];
    si.lpAttributeList        = attrs;
    PROCESS_INFORMATION pi    = { 0 };
    DWORD               flags = EXTENDED_STARTUPINFO_PRESENT | CREATE_UNICODE_ENVIRONMENT;
    // A parent without a console (a GUI program, a service) would otherwise
    // open a console window for every console child.
    if (!GetConsoleWindow())
        flags |= CREATE_NO_WINDOW;
    // Suspended until it's in the job, so nothing it starts escapes the job.
    if (opts && opts->new_group)
    {
        job = CreateJobObjectW(NULL, NULL);
        if (!job)
        {
            reason = dino__error_from_os();
            goto done;
        }
        flags |= CREATE_NEW_PROCESS_GROUP | CREATE_SUSPENDED;
    }
    if (CreateProcessW(app, cmd, NULL, NULL, TRUE, flags, env, cwd, &si.StartupInfo, &pi))
    {
        int assigned = !job || AssignProcessToJobObject(job, pi.hProcess);
        if (!assigned || (job && !group_add(pi.hProcess, job, !(flags & CREATE_NO_WINDOW))))
        {
            reason = assigned ? DINO_ENOMEM : dino__error_from_os();
            TerminateProcess(pi.hProcess, KILLED_BY_DINO);
            CloseHandle(pi.hThread);
            CloseHandle(pi.hProcess);
            goto done;
        }
        job = NULL; // the table's now
        ResumeThread(pi.hThread);
        CloseHandle(pi.hThread);
        *process = (dino_process_t)pi.hProcess;
        started  = 1;
    }
    else
    {
        // DINO_ENOENT for a program or a cwd that isn't there, DINO_EACCES for
        // a file that can't be executed.
        reason = dino__error_from_os();
    }

done:
    if (job)
        CloseHandle(job);
    if (attrs)
    {
        DeleteProcThreadAttributeList(attrs);
        free(attrs);
    }
    for (int i = 0; i < 3; i++)
        if (std[i])
            CloseHandle(std[i]);
    free(app);
    free(cmd);
    free(cwd);
    free(env);
    free((void *)merged);
    free((void *)parent);
    if (!started)
        dino__process_close_parent_ends(pipes);
    return started ? 0 : dino__fail(reason);
}

int dino_process_spawn(dino_process_t *process, const char *const argv[],
    const dino_process_spawn_opts_t *opts, dino_process_pipes_t *pipes)
{
    return spawn(process, argv, NULL, opts, pipes);
}

int dino__process_spawn_shell(dino_process_t *process, const char *command,
    const dino_process_spawn_opts_t *opts, dino_process_pipes_t *pipes)
{
    return spawn(process, NULL, command, opts, pipes);
}

// How a process ended, in the terms POSIX uses: a crash is the signal that
// would have ended it there. NTSTATUS values with both severity bits set are
// errors; anything else is an exit code the program chose.
static dino_process_status_t decode_exit(DWORD code)
{
    dino_process_status_t s = { (int)code, 0 };
    switch (code)
    {
    case KILLED_BY_DINO:
        s.code   = DINO_EXIT_KILLED;
        s.signal = 9; // SIGKILL's number; <signal.h> has no SIGKILL here
        break;
    case 0xC0000005: // access violation
    case 0xC0000006: // in-page error
    case 0xC00000FD: // stack overflow
        s.signal = SIGSEGV;
        break;
    case 0xC000001D: // illegal instruction
    case 0xC0000096: // privileged instruction
        s.signal = SIGILL;
        break;
    case 0xC000008C: // array bounds exceeded
    case 0xC000008D: // floating-point denormal operand
    case 0xC000008E: // floating-point divide by zero
    case 0xC000008F: // floating-point inexact result
    case 0xC0000090: // floating-point invalid operation
    case 0xC0000091: // floating-point overflow
    case 0xC0000092: // floating-point stack check
    case 0xC0000093: // floating-point underflow
    case 0xC0000094: // integer divide by zero
    case 0xC0000095: // integer overflow
        s.signal = SIGFPE;
        break;
    case 0xC000013A: // Ctrl-C
        s.signal = SIGINT;
        break;
    default:
        if ((code & 0xC0000000) == 0xC0000000)
            s.signal = SIGABRT;
        break;
    }
    return s;
}

int dino_process_wait(dino_process_t process, dino_process_status_t *status)
{
    if (process == DINO_INVALID_PROCESS)
        return dino__fail(DINO_EINVAL);
    HANDLE h = (HANDLE)process;
    DWORD  code;
    if (WaitForSingleObject(h, INFINITE) != WAIT_OBJECT_0 || !GetExitCodeProcess(h, &code))
        return dino__fail_os();
    group_forget(h);
    CloseHandle(h);
    if (status)
        *status = decode_exit(code);
    return 0;
}

int dino_process_kill(dino_process_t process)
{
    if (process == DINO_INVALID_PROCESS)
        return dino__fail(DINO_EINVAL);
    if (TerminateProcess((HANDLE)process, KILLED_BY_DINO))
        return 0;
    // Fails with access denied once the process has exited. Nothing is left to
    // kill, which Linux reports as success.
    DWORD why = GetLastError();
    return WaitForSingleObject((HANDLE)process, 0) == WAIT_OBJECT_0 ? 0
                                                                    : dino__fail_code((long)why);
}

// Windows reaps a process itself once nothing holds a handle to it.
int dino_process_detach(dino_process_t process)
{
    if (process == DINO_INVALID_PROCESS)
        return dino__fail(DINO_EINVAL);
    group_forget((HANDLE)process);
    return CloseHandle((HANDLE)process) ? 0 : dino__fail_os();
}

int dino_process_terminate(dino_process_t process)
{
    if (process == DINO_INVALID_PROCESS)
        return dino__fail(DINO_EINVAL);
    struct group g;
    if (!group_find((HANDLE)process, &g) || !g.on_console)
        return dino__fail(DINO_ENOTSUP);
    if (WaitForSingleObject((HANDLE)process, 0) == WAIT_OBJECT_0)
        return 0;
    // A process group's ID is its first process's ID.
    return GenerateConsoleCtrlEvent(CTRL_BREAK_EVENT, GetProcessId((HANDLE)process))
        ? 0
        : dino__fail_os();
}

int dino_process_kill_tree(dino_process_t process)
{
    struct group g;
    if (process == DINO_INVALID_PROCESS || !group_find((HANDLE)process, &g))
        return dino__fail(DINO_EINVAL);
    return TerminateJobObject(g.job, KILLED_BY_DINO) ? 0 : dino__fail_os();
}

uint64_t dino_process_id(dino_process_t process)
{
    return process == DINO_INVALID_PROCESS ? 0 : GetProcessId((HANDLE)process);
}

// The timeout counts scheduler ticks and can end up to a tick early, so keep
// waiting until the monotonic deadline has really passed.
int dino_process_wait_timeout(dino_process_t process, int timeout_ms, dino_process_status_t *status)
{
    if (process == DINO_INVALID_PROCESS)
        return dino__fail(DINO_EINVAL);
    if (timeout_ms < 0)
        return dino_process_wait(process, status);

    uint64_t deadline = dino_time_monotonic_ns() + (uint64_t)timeout_ms * 1000000;
    for (;;)
    {
        uint64_t now  = dino_time_monotonic_ns();
        DWORD    wait = now >= deadline ? 0 : (DWORD)((deadline - now + 999999) / 1000000);
        DWORD    rc   = WaitForSingleObject((HANDLE)process, wait);
        if (rc == WAIT_OBJECT_0)
            return dino_process_wait(process, status);
        if (rc != WAIT_TIMEOUT)
            return dino__fail_os();
        if (dino_time_monotonic_ns() >= deadline)
            return DINO_TIMEOUT;
    }
}

intptr_t dino__process_to_os(dino_process_t process)
{
    return (intptr_t)process;
}
