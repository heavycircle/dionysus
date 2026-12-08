// Before utest.h, which declares QueryPerformanceCounter itself on Windows.
#ifdef _WIN32
// clang-format off: <shellapi.h> needs <windows.h> first.
#include <windows.h>
#include <shellapi.h>
// clang-format on
#endif

#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <utest.h>
#ifndef _WIN32
#include <pthread.h>
#endif
#ifndef _WIN32
#include <sys/stat.h>
#include <sys/wait.h>
#endif

#include <dino/core/error.h>
#include <dino/core/pipe.h>
#include <dino/core/process.h>
#include <dino/core/time.h>

// Linux children are /bin/sh: under qemu-user an emulated program can exec
// host binaries but not another emulated one. Windows children are cmd.exe or
// this test program itself, in one of the --child-* modes handled in main().

#ifdef _WIN32
static char self_path[1024];

#define SHELL(cmd) { "cmd.exe", "/d", "/c", cmd, NULL }
#else
#define SHELL(cmd) { "/bin/sh", "-c", cmd, NULL }
#endif

// Reads a pipe to end of file into buf (NUL-terminated); returns the length.
static int read_all(dino_pipe_t p, char *buf, int size)
{
    int total = 0, n;
    while (total < size - 1 && (n = dino_pipe_read(p, buf + total, size - 1 - total)) > 0)
        total += n;
    buf[total] = '\0';
    return total;
}

// Drops the \r that Windows programs write before each \n.
static void strip_cr(char *s)
{
    char *out = s;
    for (; *s; s++)
        if (*s != '\r')
            *out++ = *s;
    *out = '\0';
}

// Runs argv with stdout piped; returns its exit code (or -1) and its output.
static int run(const char *const argv[], const dino_process_spawn_opts_t *base, char *out, int size)
{
    dino_process_spawn_opts_t opts = base ? *base : (dino_process_spawn_opts_t) { 0 };
    opts.stdout_mode               = DINO_STDIO_PIPE;
    dino_process_t       p;
    dino_process_pipes_t pipes;
    if (dino_process_spawn(&p, argv, &opts, &pipes) != 0)
        return -1;
    read_all(pipes.out, out, size);
    strip_cr(out);
    dino_pipe_close(pipes.out);
    dino_process_status_t status = { -1, 0 };
    if (dino_process_wait(p, &status) != 0)
        return -1;
    return status.code;
}

UTEST(process, exit_code_is_reported)
{
    const char *const argv[] = SHELL("exit 7");
    dino_process_t    p;
    ASSERT_EQ(0, dino_process_spawn(&p, argv, NULL, NULL));
    ASSERT_NE(DINO_INVALID_PROCESS, p);
    EXPECT_NE(0u, dino_process_id(p));
    dino_process_status_t status = { -1, 0 };
    EXPECT_EQ(0, dino_process_wait(p, &status));
    EXPECT_EQ(7, status.code);
}

UTEST(process, stdout_is_captured)
{
    const char *const argv[] = SHELL("echo hello");
    char              out[64];
    EXPECT_EQ(0, run(argv, NULL, out, sizeof(out)));
    EXPECT_STREQ("hello\n", out);
}

UTEST(process, stdin_and_stderr_pipes)
{
#ifdef _WIN32
    const char *const argv[] = { self_path, "--child-cat", NULL };
#else
    const char *const argv[] = { "/bin/sh", "-c", "cat; echo oops >&2", NULL };
#endif
    dino_process_spawn_opts_t opts = { 0 };
    opts.stdin_mode                = DINO_STDIO_PIPE;
    opts.stdout_mode               = DINO_STDIO_PIPE;
    opts.stderr_mode               = DINO_STDIO_PIPE;
    dino_process_t       p;
    dino_process_pipes_t pipes;
    ASSERT_EQ(0, dino_process_spawn(&p, argv, &opts, &pipes));

    EXPECT_EQ(8, dino_pipe_write(pipes.in, "from in\n", 8));
    EXPECT_EQ(0, dino_pipe_close(pipes.in));
    char out[64], err[64];
    read_all(pipes.out, out, sizeof(out));
    read_all(pipes.err, err, sizeof(err));
    strip_cr(out);
    strip_cr(err);
    EXPECT_STREQ("from in\n", out);
    EXPECT_STREQ("oops\n", err);

    dino_pipe_close(pipes.out);
    dino_pipe_close(pipes.err);
    dino_process_status_t status = { -1, 0 };
    EXPECT_EQ(0, dino_process_wait(p, &status));
    EXPECT_EQ(0, status.code);
}

UTEST(process, null_stdio)
{
#ifdef _WIN32
    const char *const argv[] = { self_path, "--child-cat", NULL };
#else
    const char *const argv[] = { "/bin/sh", "-c", "cat", NULL };
#endif
    // stdin at end of file at once, so the copy ends; its output goes nowhere.
    dino_process_spawn_opts_t opts = { 0 };
    opts.stdin_mode                = DINO_STDIO_NULL;
    opts.stdout_mode               = DINO_STDIO_NULL;
    opts.stderr_mode               = DINO_STDIO_NULL;
    dino_process_t p;
    ASSERT_EQ(0, dino_process_spawn(&p, argv, &opts, NULL));
    dino_process_status_t status = { -1, 0 };
    EXPECT_EQ(0, dino_process_wait(p, &status));
    EXPECT_EQ(0, status.code);
}

#ifndef _WIN32
// A parent with stdin and stdout closed gets fds 0 and 1 for the stderr pipe,
// so the child's end sat at fd 1, where the child opens /dev/null for its
// stdout before it moves that end to fd 2.
UTEST(process, pipes_survive_a_parent_with_closed_stdio)
{
    int saved_in = dup(0), saved_out = dup(1);
    ASSERT_TRUE(saved_in >= 0 && saved_out >= 0);
    close(0);
    close(1);

    const char *const         argv[] = { "/bin/sh", "-c", "echo err >&2", NULL };
    dino_process_spawn_opts_t opts   = { 0 };
    opts.stdout_mode                 = DINO_STDIO_NULL;
    opts.stderr_mode                 = DINO_STDIO_PIPE;
    dino_process_t        p;
    dino_process_pipes_t  pipes;
    char                  err[64] = "";
    int                   spawned = dino_process_spawn(&p, argv, &opts, &pipes);
    dino_process_status_t status  = { -1, 0 };
    if (spawned == 0)
    {
        read_all(pipes.err, err, sizeof(err));
        dino_pipe_close(pipes.err);
        dino_process_wait(p, &status);
    }

    dup2(saved_in, 0);
    dup2(saved_out, 1);
    close(saved_in);
    close(saved_out);
    ASSERT_EQ(0, spawned);
    EXPECT_STREQ("err\n", err);
    EXPECT_EQ(0, status.code);
}
#endif

UTEST(process, working_directory)
{
#ifdef _WIN32
    const char *const argv[] = SHELL("cd");
    const char       *dir = "C:\\", *expected = "C:\\\n";
#else
    const char *const argv[] = SHELL("pwd");
    const char       *dir = "/", *expected = "/\n";
#endif
    dino_process_spawn_opts_t opts = { 0 };
    opts.cwd                       = dir;
    char out[256];
    EXPECT_EQ(0, run(argv, &opts, out, sizeof(out)));
    EXPECT_STREQ(expected, out);
}

#ifndef _WIN32
// Windows passes a child only the handles it lists; Linux children likewise get
// nothing but stdin, stdout and stderr, even of descriptors the program opened
// without close-on-exec.
UTEST(process, child_gets_only_the_standard_streams)
{
    int fd = dup(1);
    ASSERT_GE(fd, 3);
    char cmd[128];
    snprintf(cmd, sizeof(cmd), "[ -e /dev/fd/%d ] && echo inherited || echo closed", fd);
    const char *const argv[] = SHELL(cmd);
    char              out[64];
    EXPECT_EQ(0, run(argv, NULL, out, sizeof(out)));
    EXPECT_STREQ("closed\n", out);
    close(fd);
}
#endif

// A program path with a separator is found from the child's working
// directory, not the parent's. On Windows .exe is added, as for bare names.
UTEST(process, relative_program_is_found_from_cwd)
{
    dino_process_spawn_opts_t opts = { 0 };
#ifdef _WIN32
    // Run as "<its directory>\test_process" from that directory's parent.
    char parent[1024], prog[1024];
    snprintf(parent, sizeof(parent), "%s", self_path);
    char *file = strrchr(parent, '\\');
    ASSERT_TRUE(file != NULL);
    *file++   = '\0';
    char *dir = strrchr(parent, '\\');
    ASSERT_TRUE(dir != NULL);
    *dir++ = '\0';
    snprintf(prog, sizeof(prog), "%s/%s", dir, file);
    char *ext = strrchr(prog, '.');
    if (ext)
        *ext = '\0';
    const char *const argv[] = { prog, "--child-echo", "ok", NULL };
    opts.cwd                 = parent;
    const char *expected     = "[ok]\n";
#else
    const char *const argv[] = { "./sh", "-c", "echo ok", NULL };
    opts.cwd                 = "/bin";
    const char *expected     = "ok\n";
#endif
    char out[256];
    EXPECT_EQ(0, run(argv, &opts, out, sizeof(out)));
    EXPECT_STREQ(expected, out);
}

#ifdef _WIN32
// "./tool" with a cwd is the documented example. The parent stands somewhere
// else here, so looking from the parent's own directory can't find it, which
// is what Windows' own search does with a name that starts with a dot.
UTEST(process, dot_relative_program_is_found_from_cwd)
{
    char dir[1024], prog[1024], here[1024], elsewhere[1024];
    snprintf(dir, sizeof(dir), "%s", self_path);
    char *file = strrchr(dir, '\\');
    ASSERT_TRUE(file != NULL);
    *file++ = '\0';
    snprintf(prog, sizeof(prog), "./%s", file);
    char *ext = strrchr(prog, '.');
    if (ext && ext != prog)
        *ext = '\0';
    ASSERT_NE(0u, GetCurrentDirectoryA(sizeof(here), here));
    ASSERT_NE(0u, GetTempPathA(sizeof(elsewhere), elsewhere));

    const char *const         argv[] = { prog, "--child-echo", "ok", NULL };
    dino_process_spawn_opts_t opts   = { 0 };
    opts.cwd                         = dir;
    char out[256]                    = "";
    ASSERT_TRUE(SetCurrentDirectoryA(elsewhere));
    int rc = run(argv, &opts, out, sizeof(out));
    SetCurrentDirectoryA(here);

    EXPECT_EQ(0, rc);
    EXPECT_STREQ("[ok]\n", out);
}
#endif

UTEST(process, environment_replaces_the_parents)
{
#ifdef _WIN32
    const char *const argv[] = SHELL("echo %DINO_TEST_VAR%");
    // cmd.exe needs SYSTEMROOT; the parent's DINO_TEST_OTHER must not leak in.
    char        systemroot[MAX_PATH + 16] = "SYSTEMROOT=";
    const char *root                      = getenv("SYSTEMROOT");
    snprintf(systemroot + 11, MAX_PATH, "%s", root ? root : "");
    const char *const env[] = { "DINO_TEST_VAR=from env", systemroot, NULL };
#else
    const char *const argv[] = SHELL("echo \"$DINO_TEST_VAR${HOME:+ home leaked}\"");
    const char *const env[]  = { "DINO_TEST_VAR=from env", NULL };
#endif
    dino_process_spawn_opts_t opts = { 0 };
    opts.env                       = env;
    char out[256];
    EXPECT_EQ(0, run(argv, &opts, out, sizeof(out)));
    EXPECT_STREQ("from env\n", out);
}

// Windows ends its environment block at an empty entry, dropping every later
// variable, so both platforms refuse one, and one without '='.
// Prints each named variable's value, or "unset".
#ifdef _WIN32
#define ENV_CHILD(...) { self_path, "--child-env", __VA_ARGS__, NULL }
#else
// ${X-unset} prints "unset" only for a variable that isn't set at all.
#define ENV_CHILD(...)                                                                             \
    { "/bin/sh", "-c", "for v; do eval \"echo \\\"\\${$v-unset}\\\"\"; done", "sh", __VA_ARGS__,   \
        NULL }
#endif

UTEST(process, env_add_changes_the_parents)
{
    ASSERT_EQ(0, setenv("DINO_ADD_KEEP", "kept", 1));
    ASSERT_EQ(0, setenv("DINO_ADD_CHANGE", "old", 1));
    ASSERT_EQ(0, setenv("DINO_ADD_GONE", "gone", 1));
    const char *const argv[]
        = ENV_CHILD("DINO_ADD_KEEP", "DINO_ADD_CHANGE", "DINO_ADD_GONE", "DINO_ADD_NEW");
    const char *const add[]        = { "DINO_ADD_NEW=first", "DINO_ADD_CHANGE=new", "DINO_ADD_GONE",
               "DINO_ADD_NEW=last", NULL };
    dino_process_spawn_opts_t opts = { 0 };
    opts.env_add                   = add;
    char out[256];
    EXPECT_EQ(0, run(argv, &opts, out, sizeof(out)));
    EXPECT_STREQ("kept\nnew\nunset\nlast\n", out);
    // The parent's own environment is unchanged.
    EXPECT_STREQ("old", getenv("DINO_ADD_CHANGE"));
    unsetenv("DINO_ADD_KEEP");
    unsetenv("DINO_ADD_CHANGE");
    unsetenv("DINO_ADD_GONE");
}

UTEST(process, env_add_changes_a_given_env)
{
    const char *const argv[] = ENV_CHILD("DINO_A", "DINO_B", "DINO_C");
#ifdef _WIN32
    char        systemroot[MAX_PATH + 16] = "SYSTEMROOT=";
    const char *root                      = getenv("SYSTEMROOT");
    snprintf(systemroot + 11, MAX_PATH, "%s", root ? root : "");
    const char *const env[] = { "DINO_A=1", "DINO_B=2", systemroot, NULL };
#else
    const char *const env[] = { "DINO_A=1", "DINO_B=2", NULL };
#endif
    const char *const         add[] = { "DINO_B", "DINO_C=3", NULL };
    dino_process_spawn_opts_t opts  = { 0 };
    opts.env                        = env;
    opts.env_add                    = add;
    char out[256];
    EXPECT_EQ(0, run(argv, &opts, out, sizeof(out)));
    EXPECT_STREQ("1\nunset\n3\n", out);
}

#ifdef _WIN32
UTEST(process, env_add_names_ignore_case_on_windows)
{
    ASSERT_EQ(0, setenv("DINO_ADD_CASE", "upper", 1));
    const char *const         argv[] = ENV_CHILD("DINO_ADD_CASE");
    const char *const         add[]  = { "dino_add_case=lower", NULL };
    dino_process_spawn_opts_t opts   = { 0 };
    opts.env_add                     = add;
    char out[256];
    EXPECT_EQ(0, run(argv, &opts, out, sizeof(out)));
    EXPECT_STREQ("lower\n", out);
    unsetenv("DINO_ADD_CASE");
}
#endif

UTEST(process, env_add_in_run_and_its_errors)
{
    const char *const       argv[] = ENV_CHILD("DINO_RUN");
    const char *const       add[]  = { "DINO_RUN=ran", NULL };
    dino_process_run_opts_t ropts  = { 0 };
    ropts.env_add                  = add;
    dino_process_result_t r;
    ASSERT_EQ(0, dino_process_run(argv, &ropts, &r));
    strip_cr(r.out);
    EXPECT_STREQ("ran\n", r.out);
    dino_process_result_free(&r);

    const char *const         empty[] = { "DINO_RUN=ran", "", NULL };
    dino_process_spawn_opts_t opts    = { 0 };
    opts.env_add                      = empty;
    dino_process_t p;
    EXPECT_EQ(-1, dino_process_spawn(&p, argv, &opts, NULL));
    EXPECT_EQ(DINO_EINVAL, dino_error());
}

UTEST(process, environment_entries_must_be_name_value)
{
    const char *const         argv[]  = SHELL("exit 0");
    const char *const         empty[] = { "A=1", "", "B=2", NULL };
    const char *const         no_eq[] = { "A=1", "JUSTNAME", NULL };
    dino_process_spawn_opts_t opts    = { 0 };
    dino_process_t            p;
    opts.env = empty;
    EXPECT_EQ(-1, dino_process_spawn(&p, argv, &opts, NULL));
    EXPECT_EQ(DINO_EINVAL, dino_error());
    opts.env = no_eq;
    EXPECT_EQ(-1, dino_process_spawn(&p, argv, &opts, NULL));
    EXPECT_EQ(DINO_EINVAL, dino_error());

    // A name starting with '=' is how Windows keeps each drive's directory.
#ifdef _WIN32
    char        systemroot[MAX_PATH + 16] = "SYSTEMROOT=";
    const char *root                      = getenv("SYSTEMROOT");
    snprintf(systemroot + 11, MAX_PATH, "%s", root ? root : "");
    const char *const drive[] = { "=C:=C:\\", systemroot, NULL };
#else
    const char *const drive[] = { "=C:=C:\\", NULL };
#endif
    opts.env = drive;
    char out[16];
    EXPECT_EQ(0, run(argv, &opts, out, sizeof(out)));
}

UTEST(process, arguments_arrive_unchanged)
{
    // Spaces, empty strings, quotes and backslashes: everything the MSVCRT
    // quoting rules must survive on Windows.
#ifdef _WIN32
    const char *const argv[]
        = { self_path, "--child-echo", "plain", "two words", "", "quote\"inside", "trailing\\",
              "back\\\\slash \"q\"", "tab\tin", "\xc3\xa9t\xc3\xa9", NULL };
#else
    const char *const argv[] = { "/bin/sh", "-c", "printf '[%s]\\n' \"$@\"", "sh", "plain",
        "two words", "", "quote\"inside", "trailing\\", "back\\\\slash \"q\"", "tab\tin",
        "\xc3\xa9t\xc3\xa9", NULL };
#endif
    char out[512];
    EXPECT_EQ(0, run(argv, NULL, out, sizeof(out)));
    EXPECT_STREQ("[plain]\n[two words]\n[]\n[quote\"inside]\n[trailing\\]\n"
                 "[back\\\\slash \"q\"]\n[tab\tin]\n[\xc3\xa9t\xc3\xa9]\n",
        out);
}

// The same through the child's C runtime, the parser process.h promises,
// which differs from CommandLineToArgvW for some quotes. Backslashes before
// a quote or at the end of an argument are the hard part.
UTEST(process, arguments_arrive_unchanged_in_the_childs_argv)
{
    const char *const args[] = { "a\"\"b", "\"\"", "ends\\\\", "a b", "\\\\\"", "x\\\\ y\\\\",
        "\"lead", "trail\"", " ", NULL };
#ifdef _WIN32
    const char *argv[16] = { self_path, "--child-argv" };
    int         argc     = 2;
#else
    const char *argv[16] = { "/bin/sh", "-c", "printf '[%s]\\n' \"$@\"", "sh" };
    int         argc     = 4;
#endif
    char expected[256] = "";
    for (int i = 0; args[i]; i++)
    {
        argv[argc++] = args[i];
        snprintf(
            expected + strlen(expected), sizeof(expected) - strlen(expected), "[%s]\n", args[i]);
    }
    argv[argc] = NULL;
    char out[512];
    EXPECT_EQ(0, run(argv, NULL, out, sizeof(out)));
    EXPECT_STREQ(expected, out);
}

#ifdef _WIN32
// A program path with spaces in it, as under "Program Files".
UTEST(process, program_path_with_spaces)
{
    CreateDirectoryA("dino test dir", NULL);
    ASSERT_TRUE(CopyFileA(self_path, "dino test dir\\test process.exe", FALSE));
    const char *const argv[] = { "dino test dir\\test process.exe", "--child-argv", "ok", NULL };
    char              out[64];
    EXPECT_EQ(0, run(argv, NULL, out, sizeof(out)));
    EXPECT_STREQ("[ok]\n", out);
    DeleteFileA("dino test dir\\test process.exe");
    RemoveDirectoryA("dino test dir");
}
#endif

#ifdef _WIN32
// cmd.exe runs batch files and parses their command line itself, where & | < >
// ^ ( ) start new commands unless quoted.
UTEST(process, batch_file_arguments_cant_run_commands)
{
    FILE *f = fopen("dino_test_args.cmd", "wb");
    ASSERT_TRUE(f != NULL);
    fputs("@echo off\r\necho [%1]\r\n", f);
    fclose(f);

    char              out[512];
    const char *const plain[] = { "dino_test_args.cmd", "a&echo INJECTED", NULL };
    EXPECT_EQ(0, run(plain, NULL, out, sizeof(out)));
    EXPECT_STREQ("[\"a&echo INJECTED\"]\n", out);

    const char *const specials[] = { "dino_test_args.CMD", "^(x)|y<z> !v!", NULL };
    EXPECT_EQ(0, run(specials, NULL, out, sizeof(out)));
    EXPECT_STREQ("[\"^(x)|y<z> !v!\"]\n", out);

    // What quoting can't protect is refused.
    dino_process_t    p;
    const char *const quote[]   = { "dino_test_args.cmd", "a\" & echo INJECTED & \"", NULL };
    const char *const percent[] = { "dino_test_args.cmd", "%PATH%", NULL };
    const char *const newline[] = { "dino_test_args.cmd", "a\necho INJECTED", NULL };
    const char *const dotted[]  = { "dino_test_args.cmd. ", "\"", NULL };
    EXPECT_EQ(-1, dino_process_spawn(&p, quote, NULL, NULL));
    EXPECT_EQ(-1, dino_process_spawn(&p, percent, NULL, NULL));
    EXPECT_EQ(-1, dino_process_spawn(&p, newline, NULL, NULL));
    EXPECT_EQ(-1, dino_process_spawn(&p, dotted, NULL, NULL));
    remove("dino_test_args.cmd");
}
#endif

#ifdef _WIN32
// A batch file with spaces in its directory and name, which reports its first
// argument (or that it has none) and exits 3. Removed even when a test stops
// early.
struct batch
{
    int unused;
};

#define BATCH_DIR  "dino batch dir"
#define BATCH_FILE BATCH_DIR "\\run me.cmd"

UTEST_F_SETUP(batch)
{
    (void)utest_fixture;
    CreateDirectoryA(BATCH_DIR, NULL);
    FILE *f = fopen(BATCH_FILE, "wb");
    ASSERT_TRUE(f != NULL);
    fputs("@echo off\r\nif \"%~1\"==\"\" (echo [none]) else (echo [%1])\r\nexit /b 3\r\n", f);
    fclose(f);
}

UTEST_F_TEARDOWN(batch)
{
    (void)utest_fixture;
    (void)utest_result;
    remove(BATCH_FILE);
    RemoveDirectoryA(BATCH_DIR);
}

UTEST_F(batch, relative_path_with_spaces_and_no_arguments)
{
    (void)utest_fixture;
    const char *const argv[] = { BATCH_FILE, NULL };
    char              out[64];
    EXPECT_EQ(3, run(argv, NULL, out, sizeof(out)));
    EXPECT_STREQ("[none]\n", out);
}

UTEST_F(batch, found_from_cwd_with_an_argument)
{
    (void)utest_fixture;
    const char *const         argv[] = { ".\\run me.cmd", "a & b", NULL };
    dino_process_spawn_opts_t opts   = { 0 };
    opts.cwd                         = BATCH_DIR;
    char out[64];
    EXPECT_EQ(3, run(argv, &opts, out, sizeof(out)));
    EXPECT_STREQ("[\"a & b\"]\n", out);
}
#endif

UTEST(process, empty_environment)
{
#ifdef _WIN32
    const char *const argv[]   = { self_path, "--child-argv", "ok", NULL };
    const char       *expected = "[ok]\n";
#else
    const char *const argv[]   = SHELL("echo \"${HOME-none}\"");
    const char       *expected = "none\n";
#endif
    const char *const         env[] = { NULL };
    dino_process_spawn_opts_t opts  = { 0 };
    opts.env                        = env;
    char out[64];
    EXPECT_EQ(0, run(argv, &opts, out, sizeof(out)));
    EXPECT_STREQ(expected, out);
}

UTEST(process, id_is_the_childs_own)
{
#ifdef _WIN32
    const char *const argv[] = { self_path, "--child-pid", NULL };
#else
    const char *const argv[] = SHELL("echo $$");
#endif
    dino_process_spawn_opts_t opts = { 0 };
    opts.stdout_mode               = DINO_STDIO_PIPE;
    dino_process_t       p;
    dino_process_pipes_t pipes;
    ASSERT_EQ(0, dino_process_spawn(&p, argv, &opts, &pipes));
    unsigned long id = (unsigned long)dino_process_id(p);
    char          out[32];
    read_all(pipes.out, out, sizeof(out));
    dino_pipe_close(pipes.out);
    EXPECT_EQ(id, strtoul(out, NULL, 10));
    EXPECT_EQ(0, dino_process_wait(p, NULL));
}

#ifndef _WIN32
UTEST(process, bare_name_is_found_on_path)
{
    const char *const argv[] = { "sh", "-c", "echo ok", NULL };
    char              out[16];
    EXPECT_EQ(0, run(argv, NULL, out, sizeof(out)));
    EXPECT_STREQ("ok\n", out);
}
#endif

// Under valgrind, glibc can't report a failure in the child (see
// missing_program_fails_to_spawn), which then exits 127.
static int spawn_fails(const char *const argv[], const dino_process_spawn_opts_t *opts)
{
    dino_process_t p;
    if (dino_process_spawn(&p, argv, opts, NULL) != 0)
        return p == DINO_INVALID_PROCESS;
    dino_process_status_t status = { -1, 0 };
    dino_process_wait(p, &status);
    const char *preload = getenv("LD_PRELOAD");
    return preload && strstr(preload, "vgpreload") && status.code == 127;
}

UTEST(process, missing_working_directory_fails_to_spawn)
{
    const char *const         argv[] = SHELL("exit 0");
    dino_process_spawn_opts_t opts   = { 0 };
    opts.cwd                         = "dino-test-no-such-directory";
    EXPECT_TRUE(spawn_fails(argv, &opts));
}

#ifndef _WIN32
UTEST(process, file_without_execute_permission_fails_to_spawn)
{
    FILE *f = fopen("dino_test_not_executable", "w");
    ASSERT_TRUE(f != NULL);
    fputs("#!/bin/sh\nexit 0\n", f);
    fclose(f);
    chmod("dino_test_not_executable", 0644);
    const char *const argv[] = { "./dino_test_not_executable", NULL };
    int               failed = spawn_fails(argv, NULL);
    remove("dino_test_not_executable");
    EXPECT_TRUE(failed);
}
#endif

UTEST(process, kill_ends_a_running_child)
{
#ifdef _WIN32
    const char *const argv[] = { self_path, "--child-sleep", NULL };
#else
    const char *const argv[] = SHELL("exec sleep 60");
#endif
    dino_process_t p;
    ASSERT_EQ(0, dino_process_spawn(&p, argv, NULL, NULL));
    EXPECT_EQ(0, dino_process_kill(p));
    dino_process_status_t status = { -1, 0 };
    EXPECT_EQ(0, dino_process_wait(p, &status));
    EXPECT_EQ(DINO_EXIT_KILLED, status.code);
    EXPECT_EQ(9, status.signal);
}

// How a process ended, told apart the same way on every platform: an exit
// with a code, or a signal (on Windows, a crash). The Windows child ends with
// the status an access violation gives, without crashing for real, which
// would start a debugger under wine.
UTEST(process, exit_and_crash_are_told_apart)
{
#ifdef _WIN32
    const char *const exits[]   = { self_path, "--child-exit", "200", NULL };
    const char *const crashes[] = { self_path, "--child-exit", "0xC0000005", NULL };
#else
    const char *const exits[]   = SHELL("exit 200");
    const char *const crashes[] = SHELL("kill -SEGV $$");
#endif
    dino_process_t        p;
    dino_process_status_t status = { -1, -1 };
    ASSERT_EQ(0, dino_process_spawn(&p, exits, NULL, NULL));
    ASSERT_EQ(0, dino_process_wait(p, &status));
    EXPECT_EQ(200, status.code);
    EXPECT_EQ(0, status.signal);

#ifdef _WIN32
    // The whole 32 bits, not just the low byte POSIX keeps.
    const char *const large[] = { self_path, "--child-exit", "70000", NULL };
    ASSERT_EQ(0, dino_process_spawn(&p, large, NULL, NULL));
    ASSERT_EQ(0, dino_process_wait(p, &status));
    EXPECT_EQ(70000, status.code);
    EXPECT_EQ(0, status.signal);
#endif

    ASSERT_EQ(0, dino_process_spawn(&p, crashes, NULL, NULL));
    ASSERT_EQ(0, dino_process_wait(p, &status));
    EXPECT_EQ(SIGSEGV, status.signal);
#ifdef _WIN32
    EXPECT_EQ((int)0xC0000005, status.code);
#else
    EXPECT_EQ(128 + SIGSEGV, status.code);
#endif
}

// Nothing is left to kill, which isn't an error; the exit code stands.
UTEST(process, kill_after_the_child_exited_succeeds)
{
#ifdef _WIN32
    const char *const argv[] = { self_path, "--child-echo", NULL };
#else
    const char *const argv[] = SHELL("exit 0");
#endif
    dino_process_t p;
    ASSERT_EQ(0, dino_process_spawn(&p, argv, NULL, NULL));
    dino_sleep_ms(1500);
    EXPECT_EQ(0, dino_process_kill(p));
    dino_process_status_t status = { -1, 0 };
    ASSERT_EQ(0, dino_process_wait(p, &status));
    EXPECT_EQ(0, status.code);
}

#ifndef _WIN32
// Reads one line (without its line ending) from p, or "" at end of file.
static void read_line(dino_pipe_t p, char *buf, int size)
{
    int n = 0;
    while (n < size - 1 && dino_pipe_read(p, buf + n, 1) == 1 && buf[n] != '\n')
        n++;
    buf[n] = '\0';
    strip_cr(buf);
}

UTEST(process, terminate_lets_a_child_in_its_own_group_clean_up)
{
#ifdef _WIN32
    const char *const argv[] = { self_path, "--child-stop", NULL };
#else
    const char *const argv[]
        = SHELL("trap 'echo bye; exit 3' TERM; echo ready; while :; do sleep 1; done");
#endif
    dino_process_spawn_opts_t opts = { 0 };
    opts.new_group                 = 1;
    opts.stdin_mode                = DINO_STDIO_NULL;
    opts.stdout_mode               = DINO_STDIO_PIPE;
    dino_process_t       p;
    dino_process_pipes_t pipes;
    ASSERT_EQ(0, dino_process_spawn(&p, argv, &opts, &pipes));
    char line[64];
    read_line(pipes.out, line, sizeof(line));
    EXPECT_STREQ("ready", line);
    EXPECT_EQ(0, dino_process_terminate(p));
    read_line(pipes.out, line, sizeof(line));
    EXPECT_STREQ("bye", line);
    dino_pipe_close(pipes.out);
    dino_process_status_t status = { -1, 0 };
    EXPECT_EQ(0, dino_process_wait(p, &status));
    EXPECT_EQ(3, status.code);
}

UTEST(process, terminate_without_a_group)
{
#ifdef _WIN32
    const char *const argv[] = { self_path, "--child-sleep", NULL };
#else
    const char *const argv[] = SHELL("exec sleep 60");
#endif
    dino_process_t p;
    ASSERT_EQ(0, dino_process_spawn(&p, argv, NULL, NULL));
    dino_process_status_t status = { -1, 0 };
#ifdef _WIN32
    // Windows can ask only a process group to stop.
    EXPECT_EQ(-1, dino_process_terminate(p));
    EXPECT_EQ(DINO_ENOTSUP, dino_error());
    dino_process_kill(p);
    EXPECT_EQ(0, dino_process_wait(p, &status));
#else
    EXPECT_EQ(0, dino_process_terminate(p));
    EXPECT_EQ(0, dino_process_wait(p, &status));
    EXPECT_EQ(SIGTERM, status.signal);
#endif
}

// The grandchild holds the stdout pipe, so its end of file means the whole
// tree is gone.
UTEST(process, kill_tree_ends_what_the_child_started)
{
#ifdef _WIN32
    const char *const argv[] = { self_path, "--child-tree", NULL };
#else
    const char *const argv[] = SHELL("sleep 60 & echo ready; wait");
#endif
    dino_process_spawn_opts_t opts = { 0 };
    opts.new_group                 = 1;
    opts.stdin_mode                = DINO_STDIO_NULL;
    opts.stdout_mode               = DINO_STDIO_PIPE;
    dino_process_t       p;
    dino_process_pipes_t pipes;
    ASSERT_EQ(0, dino_process_spawn(&p, argv, &opts, &pipes));
    char line[64];
    read_line(pipes.out, line, sizeof(line));
    EXPECT_STREQ("ready", line);
    EXPECT_EQ(0, dino_process_kill_tree(p));
    char rest[64];
    EXPECT_EQ(0, read_all(pipes.out, rest, sizeof(rest)));
    dino_pipe_close(pipes.out);
    dino_process_status_t status = { -1, 0 };
    EXPECT_EQ(0, dino_process_wait(p, &status));
    EXPECT_EQ(DINO_EXIT_KILLED, status.code);
    EXPECT_EQ(9, status.signal);
}

#ifndef _WIN32
// The leader has exited, unreaped, while what it started still runs: macOS
// can no longer look up the zombie's group, Linux can (#346).
UTEST(process, kill_tree_after_the_leader_exits)
{
    const char *const         argv[] = SHELL("sleep 60 & echo ready; exit 0");
    dino_process_spawn_opts_t opts   = { 0 };
    opts.new_group                   = 1;
    opts.stdin_mode                  = DINO_STDIO_NULL;
    opts.stdout_mode                 = DINO_STDIO_PIPE;
    dino_process_t       p;
    dino_process_pipes_t pipes;
    ASSERT_EQ(0, dino_process_spawn(&p, argv, &opts, &pipes));
    char line[64];
    read_line(pipes.out, line, sizeof(line));
    EXPECT_STREQ("ready", line);
    siginfo_t info;
    ASSERT_EQ(
        0, DINO_PLATFORM_CALL(waitid(P_PID, (id_t)dino_process_id(p), &info, WEXITED | WNOWAIT)));

    EXPECT_EQ(0, dino_process_kill_tree(p));
    // The sleep holds the stdout pipe: its end of file means it's gone.
    char rest[64];
    EXPECT_EQ(0, read_all(pipes.out, rest, sizeof(rest)));
    dino_pipe_close(pipes.out);
    dino_process_status_t status = { -1, 0 };
    EXPECT_EQ(0, dino_process_wait(p, &status));
    EXPECT_EQ(0, status.code);
}

// A relative program and a relative cwd: newer macOS resolves the program
// after the chdir, macOS 15 before it (#346).
UTEST(process, relative_program_and_relative_cwd)
{
    const char *dir = "dino-test-relative-cwd";
    ASSERT_TRUE(mkdir(dir, 0755) == 0 || errno == EEXIST);
    FILE *f = fopen("dino-test-relative-cwd/tool", "w");
    ASSERT_TRUE(f != NULL);
    fputs("#!/bin/sh\necho tool\n", f);
    fclose(f);
    ASSERT_EQ(0, chmod("dino-test-relative-cwd/tool", 0755));

    const char *const         argv[] = { "./tool", NULL };
    dino_process_spawn_opts_t opts   = { 0 };
    opts.cwd                         = dir;
    char out[64];
    EXPECT_EQ(0, run(argv, &opts, out, sizeof(out)));
    EXPECT_STREQ("tool\n", out);
    remove("dino-test-relative-cwd/tool");
    rmdir(dir);
}
#endif

UTEST(process, kill_tree_needs_a_group)
{
#ifdef _WIN32
    const char *const argv[] = { self_path, "--child-sleep", NULL };
#else
    const char *const argv[] = SHELL("exec sleep 60");
#endif
    dino_process_t p;
    ASSERT_EQ(0, dino_process_spawn(&p, argv, NULL, NULL));
    EXPECT_EQ(-1, dino_process_kill_tree(p));
    EXPECT_EQ(DINO_EINVAL, dino_error());
    EXPECT_EQ(-1, dino_process_kill_tree(DINO_INVALID_PROCESS));
    EXPECT_EQ(-1, dino_process_terminate(DINO_INVALID_PROCESS));
    dino_process_kill(p);
    EXPECT_EQ(0, dino_process_wait(p, NULL));
}

#define STDIO_FILE "test_process_stdio.txt"

// Spawns argv with stdout (and stderr after it) going to STDIO_FILE in mode,
// and waits for it.
static int run_to_file(const char *const argv[], dino_stdio_t mode)
{
    dino_process_spawn_opts_t opts = { 0 };
    opts.stdin_mode                = DINO_STDIO_NULL;
    opts.stdout_mode               = mode;
    opts.stdout_path               = STDIO_FILE;
    opts.stderr_mode               = DINO_STDIO_STDOUT;
    dino_process_t p;
    if (dino_process_spawn(&p, argv, &opts, NULL) != 0)
        return -1;
    dino_process_status_t status = { -1, 0 };
    return dino_process_wait(p, &status) == 0 ? status.code : -1;
}

static void read_file(const char *path, char *buf, int size)
{
    FILE *f = fopen(path, "rb");
    int   n = f ? (int)fread(buf, 1, (size_t)size - 1, f) : 0;
    if (f)
        fclose(f);
    buf[n] = '\0';
    strip_cr(buf);
}

UTEST(process, stdout_into_a_file_replaces_it)
{
#ifdef _WIN32
    const char *const argv[] = { self_path, "--child-argv", "hi", NULL };
    const char       *want   = "[hi]\n";
#else
    const char *const argv[] = SHELL("echo hi; echo err >&2");
    const char       *want   = "hi\nerr\n";
#endif
    FILE *f = fopen(STDIO_FILE, "wb");
    ASSERT_TRUE(f != NULL);
    fputs("older and longer content\n", f);
    fclose(f);
    EXPECT_EQ(0, run_to_file(argv, DINO_STDIO_FILE));
    char buf[128];
    read_file(STDIO_FILE, buf, sizeof(buf));
    EXPECT_STREQ(want, buf);
    remove(STDIO_FILE);
}

UTEST(process, stdout_appended_to_a_file)
{
#ifdef _WIN32
    const char *const argv[] = { self_path, "--child-argv", "hi", NULL };
    const char       *want   = "[hi]\n[hi]\n";
#else
    const char *const argv[] = SHELL("echo hi");
    const char       *want   = "hi\nhi\n";
#endif
    remove(STDIO_FILE);
    EXPECT_EQ(0, run_to_file(argv, DINO_STDIO_FILE_APPEND));
    EXPECT_EQ(0, run_to_file(argv, DINO_STDIO_FILE_APPEND));
    char buf[128];
    read_file(STDIO_FILE, buf, sizeof(buf));
    EXPECT_STREQ(want, buf);
    remove(STDIO_FILE);
}

UTEST(process, stdin_from_a_file)
{
#ifdef _WIN32
    const char *const argv[] = { self_path, "--child-cat", NULL };
#else
    const char *const argv[] = SHELL("cat");
#endif
    FILE *f = fopen(STDIO_FILE, "wb");
    ASSERT_TRUE(f != NULL);
    fputs("from the file\n", f);
    fclose(f);
    dino_process_spawn_opts_t opts = { 0 };
    opts.stdin_mode                = DINO_STDIO_FILE;
    opts.stdin_path                = STDIO_FILE;
    opts.stderr_mode               = DINO_STDIO_NULL;
    char out[128];
    EXPECT_EQ(0, run(argv, &opts, out, sizeof(out)));
    EXPECT_STREQ("from the file\n", out);
    remove(STDIO_FILE);
}

UTEST(process, stdio_file_errors)
{
    const char *const         argv[] = SHELL("exit 0");
    dino_process_spawn_opts_t opts   = { 0 };
    dino_process_t            p;
    // A stdin file that isn't there fails the spawn as the open would.
    remove(STDIO_FILE);
    opts.stdin_mode = DINO_STDIO_FILE;
    opts.stdin_path = STDIO_FILE;
    EXPECT_TRUE(spawn_fails(argv, &opts));
    const char *preload = getenv("LD_PRELOAD");
    if (!preload || !strstr(preload, "vgpreload"))
        EXPECT_EQ(DINO_ENOENT, dino_error());
    // Appending to stdin, and a file mode without a path, are refused.
    opts.stdin_mode = DINO_STDIO_FILE_APPEND;
    EXPECT_EQ(-1, dino_process_spawn(&p, argv, &opts, NULL));
    EXPECT_EQ(DINO_EINVAL, dino_error());
    opts.stdin_mode  = DINO_STDIO_INHERIT;
    opts.stdout_mode = DINO_STDIO_FILE;
    EXPECT_EQ(-1, dino_process_spawn(&p, argv, &opts, NULL));
    EXPECT_EQ(DINO_EINVAL, dino_error());
}

UTEST(process, signal_is_reported_as_128_plus_its_number)
{
    const char *const argv[] = SHELL("kill -TERM $$");
    char              out[8];
    EXPECT_EQ(128 + 15, run(argv, NULL, out, sizeof(out)));
}
#endif

UTEST(process, missing_program_fails_to_spawn)
{
    const char *const         argv[] = { "dino-test-no-such-program", NULL };
    dino_process_t            p      = (dino_process_t)1;
    dino_process_spawn_opts_t opts   = { 0 };
    dino_process_pipes_t      pipes;
    opts.stdout_mode = DINO_STDIO_PIPE;
    int rc           = dino_process_spawn(&p, argv, &opts, &pipes);
#ifndef _WIN32
    // glibc's posix_spawn (the --memcheck build) reports a failed exec through
    // memory shared with a CLONE_VM child; valgrind runs that child as a plain
    // fork, so the error is lost and the child just exits 127.
    const char *preload = getenv("LD_PRELOAD");
    if (rc == 0 && preload && strstr(preload, "vgpreload"))
    {
        dino_pipe_close(pipes.out);
        dino_process_status_t status = { -1, 0 };
        EXPECT_EQ(0, dino_process_wait(p, &status));
        EXPECT_EQ(127, status.code);
        return;
    }
#endif
    EXPECT_EQ(-1, rc);
    EXPECT_EQ(DINO_INVALID_PROCESS, p);
    EXPECT_EQ(DINO_INVALID_PIPE, pipes.out);
}

UTEST(process, invalid_arguments_are_rejected)
{
    dino_process_t    p;
    const char *const empty[] = { NULL };
    EXPECT_EQ(-1, dino_process_spawn(&p, NULL, NULL, NULL));
    EXPECT_EQ(-1, dino_process_spawn(&p, empty, NULL, NULL));

    // Asking for a pipe without somewhere to put it.
    const char *const         argv[] = SHELL("exit 0");
    dino_process_spawn_opts_t opts   = { 0 };
    opts.stdout_mode                 = DINO_STDIO_PIPE;
    EXPECT_EQ(-1, dino_process_spawn(&p, argv, &opts, NULL));

    // Stdio modes outside the enum, on every stream.
    dino_process_pipes_t pipes;
    for (int stream = 0; stream < 3; stream++)
    {
        dino_stdio_t bad[] = { (dino_stdio_t)3, (dino_stdio_t)-1 };
        for (int i = 0; i < 2; i++)
        {
            dino_process_spawn_opts_t o                                                    = { 0 };
            *(stream == 0 ? &o.stdin_mode : stream == 1 ? &o.stdout_mode : &o.stderr_mode) = bad[i];
            EXPECT_EQ(-1, dino_process_spawn(&p, argv, &o, &pipes));
        }
    }

    EXPECT_EQ(-1, dino_process_spawn(NULL, argv, NULL, NULL));
    EXPECT_EQ(-1, dino_process_wait(DINO_INVALID_PROCESS, NULL));
    EXPECT_EQ(-1, dino_process_kill(DINO_INVALID_PROCESS));
    EXPECT_EQ(0u, dino_process_id(DINO_INVALID_PROCESS));
}

#ifdef _WIN32
// A parent whose standard handle is stale (it closed it, or was started with
// handles it didn't inherit) still spawns: the child gets NUL, as on POSIX.
UTEST(process, stale_standard_handle_inherits_nul)
{
    HANDLE saved = GetStdHandle(STD_OUTPUT_HANDLE);
    SetStdHandle(STD_OUTPUT_HANDLE, (HANDLE)(intptr_t)0x7ff0);
    const char *const argv[] = SHELL("exit 3");
    dino_process_t    p;
    int               rc = dino_process_spawn(&p, argv, NULL, NULL);
    SetStdHandle(STD_OUTPUT_HANDLE, saved);
    ASSERT_EQ(0, rc);
    dino_process_status_t status;
    EXPECT_EQ(0, dino_process_wait(p, &status));
    EXPECT_EQ(3, status.code);
}
#endif

/* ---- wait_timeout ---- */

UTEST(process, wait_timeout_times_out_then_reaps)
{
#ifdef _WIN32
    const char *const argv[] = { self_path, "--child-sleep", NULL };
#else
    const char *const argv[] = SHELL("exec sleep 60");
#endif
    dino_process_t p;
    ASSERT_EQ(0, dino_process_spawn(&p, argv, NULL, NULL));
    EXPECT_EQ(DINO_TIMEOUT, dino_process_wait_timeout(p, 0, NULL));
    uint64_t start = dino_time_monotonic_ns();
    EXPECT_EQ(DINO_TIMEOUT, dino_process_wait_timeout(p, 50, NULL));
    EXPECT_GE((dino_time_monotonic_ns() - start) / 1000000, 50u);

    // Still valid after a timeout.
    EXPECT_EQ(0, dino_process_kill(p));
    dino_process_status_t status = { -1, 0 };
    EXPECT_EQ(0, dino_process_wait_timeout(p, 10000, &status));
    EXPECT_EQ(DINO_EXIT_KILLED, status.code);
}

UTEST(process, wait_timeout_returns_the_exit_code)
{
    const char *const argv[] = SHELL("exit 5");
    dino_process_t    p;
    ASSERT_EQ(0, dino_process_spawn(&p, argv, NULL, NULL));
    dino_process_status_t status = { -1, 0 };
    EXPECT_EQ(0, dino_process_wait_timeout(p, 10000, &status));
    EXPECT_EQ(5, status.code);
    EXPECT_EQ(-1, dino_process_wait_timeout(DINO_INVALID_PROCESS, 0, NULL));
}

UTEST(process, wait_timeout_returns_when_the_child_exits)
{
#ifdef _WIN32
    const char *const argv[] = SHELL("ping -n 1 127.0.0.1 >NUL & exit 6");
#else
    const char *const argv[] = SHELL("sleep 0.2; exit 6");
#endif
    dino_process_t p;
    ASSERT_EQ(0, dino_process_spawn(&p, argv, NULL, NULL));
    uint64_t              start  = dino_time_monotonic_ns();
    dino_process_status_t status = { -1, 0 };
    EXPECT_EQ(0, dino_process_wait_timeout(p, 20000, &status));
    EXPECT_EQ(6, status.code);
    // Long before the timeout: the wait ends with the child, not the clock.
    EXPECT_LT((dino_time_monotonic_ns() - start) / 1000000, 10000u);
}

/* ---- run ---- */

// Well past the 64 KB a pipe holds, on stdout and stderr at once: reading one
// to the end before the other would deadlock.
#define FLOOD_LINES 2000

UTEST(process, run_reads_both_outputs_without_deadlock)
{
#ifdef _WIN32
    const char *const argv[] = { self_path, "--child-flood", NULL };
#else
    const char *const argv[]
        = SHELL("i=0; while [ $i -lt 2000 ]; do "
                "echo 0123456789012345678901234567890123456789012345678901234567890; "
                "echo abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghij >&2; "
                "i=$((i+1)); done; exit 4");
#endif
    dino_process_result_t r;
    ASSERT_EQ(0, dino_process_run(argv, NULL, &r));
    EXPECT_EQ(4, r.status.code);
    // 61 and 60 characters, a newline, and a \r before it on Windows.
    size_t eol = 1;
#ifdef _WIN32
    eol = 2;
#endif
    EXPECT_EQ((size_t)FLOOD_LINES * (61 + eol), r.out_len);
    EXPECT_EQ((size_t)FLOOD_LINES * (60 + eol), r.err_len);
    EXPECT_EQ(r.out_len, strlen(r.out));
    dino_process_result_free(&r);
    EXPECT_EQ(NULL, r.out);
}

// Past max_output the rest is read and dropped: the child isn't blocked and
// runs to the end.
UTEST(process, run_caps_collected_output)
{
#ifdef _WIN32
    const char *const argv[] = { self_path, "--child-flood", NULL };
#else
    const char *const argv[]
        = SHELL("i=0; while [ $i -lt 2000 ]; do "
                "echo 0123456789012345678901234567890123456789012345678901234567890; "
                "echo abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghij >&2; "
                "i=$((i+1)); done; exit 4");
#endif
    dino_process_run_opts_t opts = { 0 };
    opts.max_output              = 1000;
    dino_process_result_t r;
    ASSERT_EQ(0, dino_process_run(argv, &opts, &r));
    EXPECT_EQ(4, r.status.code);
    EXPECT_EQ(1, r.truncated);
    EXPECT_EQ((size_t)1000, r.out_len);
    EXPECT_EQ((size_t)1000, r.err_len);
    EXPECT_EQ(r.out_len, strlen(r.out));
    EXPECT_EQ(0, strncmp(r.out, "0123456789", 10));
    dino_process_result_free(&r);

    // SIZE_MAX, a natural way to write "no limit", as 0 is (#345).
    size_t limits[] = { 1u << 20, SIZE_MAX };
    for (int i = 0; i < 2; i++)
    {
        opts.max_output = limits[i];
        ASSERT_EQ(0, dino_process_run(argv, &opts, &r));
        EXPECT_EQ(0, r.truncated);
        EXPECT_GT(r.out_len, (size_t)100000);
        dino_process_result_free(&r);
    }
}

UTEST(process, run_feeds_input_while_reading)
{
#ifdef _WIN32
    const char *const argv[] = { self_path, "--child-cat", NULL };
#else
    const char *const argv[] = { "/bin/sh", "-c", "cat; echo oops >&2", NULL };
#endif
    // Larger than a pipe in both directions.
    enum
    {
        SIZE = 200000
    };
    static char input[SIZE];
    for (int i = 0; i < SIZE; i++)
        input[i] = (i % 64 == 63) ? '\n' : (char)('a' + i % 26);

    dino_process_run_opts_t opts = { 0 };
    opts.input                   = input;
    opts.input_len               = SIZE;
    dino_process_result_t r;
    ASSERT_EQ(0, dino_process_run(argv, &opts, &r));
    EXPECT_EQ(0, r.status.code);
    strip_cr(r.out);
    EXPECT_EQ((size_t)SIZE, strlen(r.out));
    EXPECT_EQ(0, memcmp(input, r.out, SIZE));
    strip_cr(r.err);
    EXPECT_STREQ("oops\n", r.err);
    dino_process_result_free(&r);
}

UTEST(process, run_survives_a_child_that_ignores_its_input)
{
    // Exits without reading; the writer's EPIPE must not kill this process.
    const char *const argv[] = SHELL("exit 0");
    enum
    {
        SIZE = 1 << 20
    };
    char *input = calloc(1, SIZE);
    ASSERT_TRUE(input != NULL);
    dino_process_run_opts_t opts = { 0 };
    opts.input                   = input;
    opts.input_len               = SIZE;
    dino_process_result_t r;
    EXPECT_EQ(0, dino_process_run(argv, &opts, &r));
    EXPECT_EQ(0, r.status.code);
    dino_process_result_free(&r);
    free(input);
}

UTEST(process, run_kills_after_the_timeout)
{
#ifdef _WIN32
    const char *const argv[] = { self_path, "--child-sleep", NULL };
#else
    const char *const argv[] = SHELL("echo started; exec sleep 60");
#endif
    dino_process_run_opts_t opts = { 0 };
    opts.timeout_ms              = 2000;
    dino_process_result_t r;
    uint64_t              start = dino_time_monotonic_ns();
    EXPECT_EQ(DINO_TIMEOUT, dino_process_run(argv, &opts, &r));
    EXPECT_GE((dino_time_monotonic_ns() - start) / 1000000, 2000u);
    EXPECT_EQ(DINO_EXIT_KILLED, r.status.code);
#ifndef _WIN32
    EXPECT_STREQ("started\n", r.out);
#endif
    dino_process_result_free(&r);
}

// Every deadline here is seconds, not the time a child takes to start: under
// qemu-user on a busy runner /bin/sh can take most of a second to print.

// The child exits at once, but a background process it started holds stdout
// open for seconds: run stops reading at its timeout.
UTEST(process, run_stops_reading_at_the_timeout_when_a_grandchild_holds_the_output)
{
#ifdef _WIN32
    const char *const argv[] = { self_path, "--child-start-linger", NULL };
    // A process can take most of a second to start under wine.
    int timeout = 1500;
#else
    const char *const argv[]  = SHELL("sleep 10 & echo hi");
    int               timeout = 2000;
#endif
    dino_process_run_opts_t opts = { 0 };
    opts.timeout_ms              = timeout;
    dino_process_result_t r;
    uint64_t              start = dino_time_monotonic_ns();
    EXPECT_EQ(DINO_TIMEOUT, dino_process_run(argv, &opts, &r));
    EXPECT_LT((dino_time_monotonic_ns() - start) / 1000000, (uint64_t)timeout + 1500);
    EXPECT_EQ(0, r.status.code);
    strip_cr(r.out);
    EXPECT_STREQ("hi\n", r.out);
    dino_process_result_free(&r);
}

#ifndef _WIN32
// The same for the input: a background process holds stdin without reading,
// so the writer would block once the pipe is full.
UTEST(process, run_stops_writing_at_the_timeout_when_a_grandchild_holds_the_input)
{
    // Through fd 3: sh gives a background job /dev/null as stdin before its own
    // redirections apply.
    const char *const argv[] = SHELL("exec 3<&0; sleep 10 <&3 3<&- >/dev/null 2>&1 & exit 0");
    enum
    {
        SIZE = 1 << 20
    };
    char *input = calloc(1, SIZE);
    ASSERT_TRUE(input != NULL);
    dino_process_run_opts_t opts = { 0 };
    opts.input                   = input;
    opts.input_len               = SIZE;
    opts.timeout_ms              = 2000;
    dino_process_result_t r;
    uint64_t              start = dino_time_monotonic_ns();
    EXPECT_EQ(DINO_TIMEOUT, dino_process_run(argv, &opts, &r));
    EXPECT_LT((dino_time_monotonic_ns() - start) / 1000000, 5000u);
    EXPECT_EQ(0, r.status.code);
    dino_process_result_free(&r);
    free(input);
}
#endif

UTEST(process, wait_timeout_forever_returns_the_exit_code)
{
    const char *const argv[] = SHELL("exit 5");
    dino_process_t    p;
    ASSERT_EQ(0, dino_process_spawn(&p, argv, NULL, NULL));
    dino_process_status_t status = { -1, 0 };
    EXPECT_EQ(0, dino_process_wait_timeout(p, -1, &status));
    EXPECT_EQ(5, status.code);
}

UTEST(process, run_passes_cwd_env_and_empty_input)
{
#ifdef _WIN32
    const char *const argv[]                    = SHELL("cd&echo %DINO_TEST_VAR%");
    char              systemroot[MAX_PATH + 16] = "SYSTEMROOT=";
    const char       *root                      = getenv("SYSTEMROOT");
    snprintf(systemroot + 11, MAX_PATH, "%s", root ? root : "");
    const char *const env[] = { "DINO_TEST_VAR=set", systemroot, NULL };
    const char       *cwd   = "C:\\";
    const char       *want  = "C:\\\nset\n";
#else
    const char *const argv[] = SHELL("pwd; echo \"$DINO_TEST_VAR\"; cat");
    const char *const env[]  = { "DINO_TEST_VAR=set", NULL };
    const char       *cwd    = "/";
    const char       *want   = "/\nset\n";
#endif
    dino_process_run_opts_t opts = { 0 };
    opts.cwd                     = cwd;
    opts.env                     = env;
    opts.input                   = "";
    opts.input_len               = 0;
    dino_process_result_t r;
    ASSERT_EQ(0, dino_process_run(argv, &opts, &r));
    EXPECT_EQ(0, r.status.code);
    strip_cr(r.out);
    EXPECT_STREQ(want, r.out);
    dino_process_result_free(&r);
}

UTEST(process, run_reports_a_missing_program)
{
    const char *const     argv[] = { "dino-test-no-such-program", NULL };
    dino_process_result_t r;
    int                   rc = dino_process_run(argv, NULL, &r);
    // See missing_program_fails_to_spawn: under valgrind glibc can't tell.
    if (rc == 0)
        EXPECT_EQ(127, r.status.code);
    else
        EXPECT_EQ(-1, rc);
    dino_process_result_free(&r);
    EXPECT_EQ(-1, dino_process_run(argv, NULL, NULL));
}

/* ---- stdio from existing pipes, 2>&1, detach, shell ---- */

// a | b: one pipe, marked for children at both ends, from a's stdout to b's
// stdin. The parent closes its copies once both have started.
UTEST(process, one_childs_output_into_anothers_input)
{
#ifdef _WIN32
    const char *const writer[] = { self_path, "--child-argv", "hi", NULL };
    const char *const reader[] = { self_path, "--child-cat", NULL };
#else
    const char *const writer[] = SHELL("printf '[hi]\\n'");
    const char *const reader[] = SHELL("cat");
#endif
    dino_pipe_t r, w;
    ASSERT_EQ(0, dino_pipe_create_ex(&r, &w, DINO_PIPE_CHILD_READS | DINO_PIPE_CHILD_WRITES));
    dino_process_spawn_opts_t a = { 0 }, b = { 0 };
    a.stdout_mode = DINO_STDIO_PIPE_END;
    a.stdout_pipe = w;
    b.stdin_mode  = DINO_STDIO_PIPE_END;
    b.stdin_pipe  = r;
    b.stdout_mode = DINO_STDIO_PIPE;
    b.stderr_mode = DINO_STDIO_NULL;
    dino_process_t       pa, pb;
    dino_process_pipes_t pipes;
    ASSERT_EQ(0, dino_process_spawn(&pa, writer, &a, NULL));
    ASSERT_EQ(0, dino_process_spawn(&pb, reader, &b, &pipes));
    dino_pipe_close(r);
    dino_pipe_close(w);

    char out[64];
    read_all(pipes.out, out, sizeof(out));
    strip_cr(out);
    EXPECT_STREQ("[hi]\n", out);
    dino_pipe_close(pipes.out);
    EXPECT_EQ(0, dino_process_wait(pa, NULL));
    EXPECT_EQ(0, dino_process_wait(pb, NULL));
}

// The child gets one end; the parent reads the other, which it can still wait
// for, since only the child's end is marked.
UTEST(process, child_writes_into_a_pipe_the_parent_made)
{
    const char *const argv[] = SHELL("echo made");
    dino_pipe_t       r, w;
    ASSERT_EQ(0, dino_pipe_create_ex(&r, &w, DINO_PIPE_CHILD_WRITES));
    dino_process_spawn_opts_t opts = { 0 };
    opts.stdout_mode               = DINO_STDIO_PIPE_END;
    opts.stdout_pipe               = w;
    dino_process_t p;
    ASSERT_EQ(0, dino_process_spawn(&p, argv, &opts, NULL));
    dino_pipe_close(w);
    EXPECT_EQ(0, dino_pipe_wait(r, 10000));
    char out[64];
    read_all(r, out, sizeof(out));
    strip_cr(out);
    EXPECT_STREQ("made\n", out);
    dino_pipe_close(r);
    EXPECT_EQ(0, dino_process_wait(p, NULL));
}

UTEST(process, stderr_into_stdout_keeps_the_order)
{
#ifdef _WIN32
    // Copies stdin to stdout, then writes "oops" to stderr.
    const char *const argv[] = { self_path, "--child-cat", NULL };
#else
    const char *const argv[] = SHELL("cat; echo oops >&2");
#endif
    dino_process_spawn_opts_t opts = { 0 };
    opts.stdin_mode                = DINO_STDIO_PIPE;
    opts.stdout_mode               = DINO_STDIO_PIPE;
    opts.stderr_mode               = DINO_STDIO_STDOUT;
    dino_process_t       p;
    dino_process_pipes_t pipes;
    ASSERT_EQ(0, dino_process_spawn(&p, argv, &opts, &pipes));
    EXPECT_EQ(DINO_INVALID_PIPE, pipes.err);
    EXPECT_EQ(4, dino_pipe_write(pipes.in, "out\n", 4));
    dino_pipe_close(pipes.in);
    char out[64];
    read_all(pipes.out, out, sizeof(out));
    strip_cr(out);
    EXPECT_STREQ("out\noops\n", out);
    dino_pipe_close(pipes.out);
    EXPECT_EQ(0, dino_process_wait(p, NULL));
}

#ifndef _WIN32
// A parent with stdout closed: an inherited stdout is /dev/null, as Windows
// gives NUL, so stderr has something to follow and the spawn works. The
// child's stdin pipe is made after the check, and mustn't be mistaken for the
// parent's stdout when it takes descriptor 1.
UTEST(process, stderr_into_a_closed_stdout)
{
    int saved = dup(1);
    ASSERT_GE(saved, 0);
    close(1);
    const char *const         argv[] = SHELL("echo out; echo err >&2; exit 3");
    dino_process_spawn_opts_t opts   = { 0 };
    opts.stdin_mode                  = DINO_STDIO_PIPE;
    opts.stderr_mode                 = DINO_STDIO_STDOUT;
    dino_process_t        p;
    dino_process_pipes_t  pipes;
    dino_process_status_t status  = { -1, 0 };
    int                   spawned = dino_process_spawn(&p, argv, &opts, &pipes);
    if (spawned == 0)
    {
        dino_pipe_close(pipes.in);
        dino_process_wait(p, &status);
    }
    dup2(saved, 1);
    close(saved);
    ASSERT_EQ(0, spawned);
    EXPECT_EQ(3, status.code);
}

// A command starting with '-' is a command, not an option to sh.
UTEST(process, run_shell_takes_a_leading_dash_as_a_command)
{
    dino_process_result_t r;
    ASSERT_EQ(0, dino_process_run_shell("-dino-no-such-command", NULL, &r));
    EXPECT_EQ(127, r.status.code); // not found, where an option error is 2
    dino_process_result_free(&r);
}

static volatile sig_atomic_t g_signal_on_main;
static pthread_t             g_main_thread;

static void note_thread(int sig)
{
    (void)sig;
    g_signal_on_main = pthread_equal(pthread_self(), g_main_thread);
}

// The reaper thread blocks every signal: one sent to the process waits for a
// thread of the program to take it.
UTEST(process, detach_takes_no_signals)
{
    struct sigaction sa = { 0 }, old;
    sa.sa_handler       = note_thread;
    sigemptyset(&sa.sa_mask);
    ASSERT_EQ(0, sigaction(SIGUSR1, &sa, &old));
    g_main_thread    = pthread_self();
    g_signal_on_main = -1;

    const char *const argv[] = SHELL("sleep 1");
    dino_process_t    p;
    ASSERT_EQ(0, dino_process_spawn(&p, argv, NULL, NULL));
    ASSERT_EQ(0, dino_process_detach(p));

    sigset_t usr1, before;
    sigemptyset(&usr1);
    sigaddset(&usr1, SIGUSR1);
    pthread_sigmask(SIG_BLOCK, &usr1, &before);
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wdeprecated-declarations" // signalling this process, not a child
    kill(getpid(), SIGUSR1);
#pragma GCC diagnostic pop
    dino_sleep_ms(50);
    EXPECT_EQ(-1, (int)g_signal_on_main); // nobody took it while blocked here
    pthread_sigmask(SIG_SETMASK, &before, NULL);
    EXPECT_EQ(1, (int)g_signal_on_main);
    sigaction(SIGUSR1, &old, NULL);
}
#endif

UTEST(process, stdio_from_pipes_is_checked)
{
    const char *const         argv[] = SHELL("exit 0");
    dino_process_spawn_opts_t opts   = { 0 };
    dino_process_t            p;
    dino_pipe_t               r, w;

    // An end not marked for a child: a Windows child couldn't use it.
    ASSERT_EQ(0, dino_pipe_create(&r, &w));
    opts.stdout_mode = DINO_STDIO_PIPE_END;
    opts.stdout_pipe = w;
    EXPECT_EQ(-1, dino_process_spawn(&p, argv, &opts, NULL));
    EXPECT_EQ(DINO_EINVAL, dino_error());
    dino_pipe_close(r);
    dino_pipe_close(w);

    // The wrong direction: a read end as stdout, a write end as stdin.
    ASSERT_EQ(0, dino_pipe_create_ex(&r, &w, DINO_PIPE_CHILD_READS | DINO_PIPE_CHILD_WRITES));
    opts.stdout_pipe = r;
    EXPECT_EQ(-1, dino_process_spawn(&p, argv, &opts, NULL));
    opts            = (dino_process_spawn_opts_t) { 0 };
    opts.stdin_mode = DINO_STDIO_PIPE_END;
    opts.stdin_pipe = w;
    EXPECT_EQ(-1, dino_process_spawn(&p, argv, &opts, NULL));
    // No end at all.
    opts.stdin_pipe = DINO_INVALID_PIPE;
    EXPECT_EQ(-1, dino_process_spawn(&p, argv, &opts, NULL));
    dino_pipe_close(r);
    dino_pipe_close(w);

    // DINO_STDIO_STDOUT is for stderr only.
    opts             = (dino_process_spawn_opts_t) { 0 };
    opts.stdout_mode = DINO_STDIO_STDOUT;
    EXPECT_EQ(-1, dino_process_spawn(&p, argv, &opts, NULL));
    EXPECT_EQ(DINO_EINVAL, dino_error());
}

UTEST(process, detached_child_runs_on_and_is_reaped)
{
#ifdef _WIN32
    const char *const argv[] = { self_path, "--child-exit", "0", NULL };
#else
    const char *const argv[] = SHELL("sleep 0.2");
#endif
    dino_process_t p;
    ASSERT_EQ(0, dino_process_spawn(&p, argv, NULL, NULL));
    uint64_t id = dino_process_id(p);
    ASSERT_EQ(0, dino_process_detach(p));
#ifndef _WIN32
    // Reaped, not left a zombie: once it ends, its pid is gone (a zombie's
    // would still accept a signal).
    int gone = 0;
    for (int i = 0; i < 100 && !gone; i++)
    {
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wdeprecated-declarations" // probing a pid, not ending a child
        gone = kill((pid_t)id, 0) != 0 && errno == ESRCH;
#pragma GCC diagnostic pop
        if (!gone)
            dino_sleep_ms(50);
    }
    EXPECT_TRUE(gone);
#else
    (void)id;
#endif
    EXPECT_EQ(-1, dino_process_detach(DINO_INVALID_PROCESS));
}

UTEST(process, run_shell_runs_a_command_line)
{
    dino_process_result_t r;
    ASSERT_EQ(0, dino_process_run_shell("echo hi", NULL, &r));
    strip_cr(r.out);
    EXPECT_STREQ("hi\n", r.out);
    EXPECT_EQ(0, r.status.code);
    dino_process_result_free(&r);

    ASSERT_EQ(0, dino_process_run_shell("exit 3", NULL, &r));
    EXPECT_EQ(3, r.status.code);
    dino_process_result_free(&r);

    // Quotes reach the shell as written: cmd.exe keeps them in what it echoes,
    // and the & inside stays text on both.
    ASSERT_EQ(0, dino_process_run_shell("echo \"a&b\"", NULL, &r));
    EXPECT_NE(NULL, strstr(r.out, "a&b"));
    EXPECT_EQ(NULL, strstr(r.out, "is not recognized"));
    dino_process_result_free(&r);

    EXPECT_EQ(-1, dino_process_run_shell("echo a\necho b", NULL, &r));
    EXPECT_EQ(DINO_EINVAL, dino_error());
    EXPECT_EQ(-1, dino_process_run_shell(NULL, NULL, &r));
    dino_process_result_free(&r);
}

UTEST_STATE();

#ifdef _WIN32
static volatile LONG g_stop;

static BOOL WINAPI on_stop(DWORD event)
{
    (void)event;
    g_stop = 1;
    return TRUE;
}

// The child side of the Windows tests. --child-echo splits the command line
// with CommandLineToArgvW, Windows' own parser, and prints each argument as
// UTF-8, so it checks the quoting and the UTF-16 conversion.
static int child_main(const char *mode)
{
    if (strcmp(mode, "--child-echo") == 0)
    {
        int       argc;
        wchar_t **wargv = CommandLineToArgvW(GetCommandLineW(), &argc);
        for (int i = 2; i < argc; i++)
        {
            char arg[256];
            WideCharToMultiByte(CP_UTF8, 0, wargv[i], -1, arg, sizeof(arg), NULL, NULL);
            printf("[%s]\n", arg);
        }
        LocalFree(wargv);
        return 0;
    }
    if (strcmp(mode, "--child-pid") == 0)
    {
        printf("%lu\n", (unsigned long)getpid());
        return 0;
    }
    if (strcmp(mode, "--child-cat") == 0)
    {
        char buf[256];
        while (fgets(buf, sizeof(buf), stdin))
            fputs(buf, stdout);
        fputs("oops\n", stderr);
        return 0;
    }
    if (strcmp(mode, "--child-flood") == 0)
    {
        for (int i = 0; i < 2000; i++)
        {
            fputs("0123456789012345678901234567890123456789012345678901234567890\n", stdout);
            fputs("abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghij\n", stderr);
        }
        return 4;
    }
    if (strcmp(mode, "--child-sleep") == 0)
    {
        dino_sleep_ms(60000);
        return 0;
    }
    if (strcmp(mode, "--child-start-linger") == 0)
    {
        // The grandchild inherits this process's stdout and outlives it.
        const char *const argv[] = { self_path, "--child-linger", NULL };
        dino_process_t    p;
        if (dino_process_spawn(&p, argv, NULL, NULL) != 0)
            return 1;
        puts("hi");
        return 0;
    }
    if (strcmp(mode, "--child-linger") == 0)
    {
        dino_sleep_ms(6000);
        return 0;
    }
    if (strcmp(mode, "--child-stop") == 0)
    {
        SetConsoleCtrlHandler(on_stop, TRUE);
        puts("ready");
        fflush(stdout);
        for (int i = 0; i < 3000 && !g_stop; i++)
            dino_sleep_ms(10);
        puts(g_stop ? "bye" : "never asked");
        return 3;
    }
    if (strcmp(mode, "--child-tree") == 0)
    {
        // The grandchild inherits this process's stdout.
        const char *const argv[] = { self_path, "--child-sleep", NULL };
        dino_process_t    p;
        if (dino_process_spawn(&p, argv, NULL, NULL) != 0)
            return 1;
        puts("ready");
        fflush(stdout);
        dino_sleep_ms(60000);
        return 0;
    }
    return 2;
}

// --child-env NAME...: print each variable's value, or "unset".
static int child_env(int argc, const char *const argv[])
{
    for (int i = 2; i < argc; i++)
    {
        const char *value = getenv(argv[i]);
        printf("%s\n", value ? value : "unset");
    }
    return 0;
}

// --child-argv: print each argument as the C runtime split it.
static int child_argv(int argc, const char *const argv[])
{
    for (int i = 2; i < argc; i++)
        printf("[%s]\n", argv[i]);
    return 0;
}

// --child-exit <code>: end with that code, decimal or 0x hex, as the process's
// own exit status, which can be one an exception would give.
static int child_exit(const char *code)
{
    ExitProcess((UINT)strtoul(code, NULL, 0));
}
#endif

int main(int argc, const char *const argv[])
{
#ifdef _WIN32
    GetModuleFileNameA(NULL, self_path, sizeof(self_path));
    if (argc > 2 && strcmp(argv[1], "--child-exit") == 0)
        return child_exit(argv[2]);
    if (argc > 1 && strcmp(argv[1], "--child-argv") == 0)
        return child_argv(argc, argv);
    if (argc > 1 && strcmp(argv[1], "--child-env") == 0)
        return child_env(argc, argv);
    if (argc > 1 && strncmp(argv[1], "--child-", 8) == 0)
        return child_main(argv[1]);
#endif
    return utest_main(argc, argv);
}
