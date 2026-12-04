#include <io.h>
#include <stdint.h>
#include <sys/mman.h>

#include "libc_win32_internal.h"

// MinGW has no mmap. A file mapping can only start at a multiple of the
// allocation granularity (64 KiB), while Linux takes any multiple of the page
// size: the view starts at the granule below, and the caller gets a pointer
// into it. The mapping's handle is closed at once; the view keeps it alive.
void *mmap(void *addr, size_t length, int prot, int flags, int fd, off_t offset)
{
    (void)addr; // a hint, which Linux may ignore too
    SYSTEM_INFO si;
    GetSystemInfo(&si);
    int type = flags & (MAP_SHARED | MAP_PRIVATE);
    if (length == 0 || offset < 0 || offset % si.dwPageSize != 0 || (flags & MAP_FIXED)
        || (type != MAP_SHARED && type != MAP_PRIVATE)
        || (prot & ~(PROT_READ | PROT_WRITE | PROT_EXEC)))
    {
        errno = EINVAL;
        return MAP_FAILED;
    }

    int      anon  = (flags & MAP_ANONYMOUS) != 0;
    HANDLE   file  = INVALID_HANDLE_VALUE;
    uint64_t start = 0, delta = 0;
    if (!anon)
    {
        file = (HANDLE)_get_osfhandle(fd);
        LARGE_INTEGER size;
        if (file == INVALID_HANDLE_VALUE || !GetFileSizeEx(file, &size))
        {
            errno = EBADF;
            return MAP_FAILED;
        }
        // Linux maps past the end and faults on access there; a view can't
        // reach past the end without growing the file.
        if ((uint64_t)offset + length > (uint64_t)size.QuadPart)
        {
            errno = ENXIO;
            return MAP_FAILED;
        }
        start = (uint64_t)offset - (uint64_t)offset % si.dwAllocationGranularity;
        delta = (uint64_t)offset - start;
    }

    // Anonymous pages (zeroed, from the page file) are mapped writable, then
    // narrowed like PROT_NONE below: a mapping can't be read-only and empty.
    int   write = (prot & PROT_WRITE) || anon, exec = prot & PROT_EXEC;
    int   copy = write && type == MAP_PRIVATE && !anon;
    DWORD page, access;
    if (copy)
        page = exec ? PAGE_EXECUTE_WRITECOPY : PAGE_WRITECOPY, access = FILE_MAP_COPY;
    else if (write)
        page = exec ? PAGE_EXECUTE_READWRITE : PAGE_READWRITE, access = FILE_MAP_WRITE;
    else
        page = exec ? PAGE_EXECUTE_READ : PAGE_READONLY, access = FILE_MAP_READ;
    if (exec)
        access |= FILE_MAP_EXECUTE;

    uint64_t size = anon ? length : 0; // 0: the whole file
    HANDLE   map  = CreateFileMappingW(file, NULL, page, (DWORD)(size >> 32), (DWORD)size, NULL);
    if (!map)
    {
        errno = dino__libc_errno();
        return MAP_FAILED;
    }
    char *view
        = MapViewOfFile(map, access, (DWORD)(start >> 32), (DWORD)start, (SIZE_T)(delta + length));
    if (!view)
        errno = dino__libc_errno();
    CloseHandle(map);
    if (!view)
        return MAP_FAILED;
    DWORD narrow = 0, old;
    if (prot == PROT_NONE)
        narrow = PAGE_NOACCESS;
    else if (anon && !(prot & PROT_WRITE))
        narrow = exec ? PAGE_EXECUTE_READ : PAGE_READONLY;
    if (narrow && !VirtualProtect(view, length, narrow, &old))
    {
        errno = dino__libc_errno();
        UnmapViewOfFile(view);
        return MAP_FAILED;
    }
    return view + delta;
}

// A view goes away whole: munmap takes the address mmap returned, and any
// length releases all of it, where Linux could release part of a mapping.
int munmap(void *addr, size_t length)
{
    MEMORY_BASIC_INFORMATION mbi;
    SYSTEM_INFO              si;
    GetSystemInfo(&si);
    if (length == 0 || !VirtualQuery(addr, &mbi, sizeof(mbi)) || mbi.Type != MEM_MAPPED
        || (uintptr_t)addr - (uintptr_t)mbi.AllocationBase >= si.dwAllocationGranularity
        || !UnmapViewOfFile(mbi.AllocationBase))
    {
        errno = EINVAL;
        return -1;
    }
    return 0;
}

// Writes the range's changed pages to the file, which is as far as MS_SYNC
// goes on Linux too. For them to reach the disk on Windows, fsync the file.
int msync(void *addr, size_t length, int flags)
{
    SYSTEM_INFO si;
    GetSystemInfo(&si);
    int how = flags & (MS_ASYNC | MS_SYNC);
    if ((uintptr_t)addr % si.dwPageSize != 0 || how == (MS_ASYNC | MS_SYNC)
        || (flags & ~(MS_ASYNC | MS_SYNC | MS_INVALIDATE)))
    {
        errno = EINVAL;
        return -1;
    }
    if (!FlushViewOfFile(addr, length))
    {
        errno = GetLastError() == ERROR_INVALID_ADDRESS ? ENOMEM : dino__libc_errno();
        return -1;
    }
    return 0;
}
