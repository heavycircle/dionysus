// Linked into Windows executables by dino_executable() and dino_test(), with
// the manifest that makes the process's code page UTF-8 (cmake/utf8.manifest,
// cmake/interface.cmake). printf then writes UTF-8, which the console shows
// right only if its own code page is UTF-8 too. ANSI escape sequences (colors)
// work only once the console processes them, as Linux terminals always do.
// The console belongs to whoever started the program, so what this changes is
// put back at exit.
#include <stdlib.h>

#include <windows.h>

#ifndef ENABLE_VIRTUAL_TERMINAL_PROCESSING
#define ENABLE_VIRTUAL_TERMINAL_PROCESSING 0x0004
#endif

static UINT   saved_output, saved_input;
static HANDLE vt_handles[2];
static DWORD  vt_modes[2];

static void restore_console(void)
{
    if (saved_output)
        SetConsoleOutputCP(saved_output);
    if (saved_input)
        SetConsoleCP(saved_input);
    for (int i = 1; i >= 0; i--)
        if (vt_handles[i])
            SetConsoleMode(vt_handles[i], vt_modes[i]);
}

// Fails, and changes nothing, when the handle isn't a console (a pipe or a
// file) or the console predates Windows 10.
static void enable_vt(int i, DWORD std)
{
    HANDLE h = GetStdHandle(std);
    DWORD  mode;
    if (h == NULL || h == INVALID_HANDLE_VALUE || !GetConsoleMode(h, &mode)
        || (mode & ENABLE_VIRTUAL_TERMINAL_PROCESSING))
        return;
    if (SetConsoleMode(h, mode | ENABLE_VIRTUAL_TERMINAL_PROCESSING))
    {
        vt_handles[i] = h;
        vt_modes[i]   = mode;
    }
}

__attribute__((constructor(101))) void dino__utf8_console(void)
{
    enable_vt(0, STD_OUTPUT_HANDLE);
    enable_vt(1, STD_ERROR_HANDLE);
    // Where the manifest has no effect (Windows before 10 1903) the process
    // code page isn't UTF-8, and the console's is left alone too: its text
    // would otherwise be in two encodings.
    if (GetACP() == CP_UTF8)
    {
        UINT output = GetConsoleOutputCP();
        UINT input  = GetConsoleCP();
        // 0: no console, as for a program whose output goes to a pipe.
        if (output && output != CP_UTF8 && SetConsoleOutputCP(CP_UTF8))
            saved_output = output;
        if (input && input != CP_UTF8 && SetConsoleCP(CP_UTF8))
            saved_input = input;
    }
    if (saved_output || saved_input || vt_handles[0] || vt_handles[1])
        atexit(restore_console);
}
