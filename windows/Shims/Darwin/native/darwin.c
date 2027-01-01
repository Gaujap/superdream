// Win32 implementation of DarwinNative.h.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <errno.h>
#include <fcntl.h>
#include <io.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include "DarwinNative.h"

static int fail(void) {
  switch (GetLastError()) {
  case ERROR_FILE_NOT_FOUND: case ERROR_PATH_NOT_FOUND: case ERROR_INVALID_NAME: errno = ENOENT; break;
  case ERROR_ACCESS_DENIED: case ERROR_SHARING_VIOLATION: case ERROR_USER_MAPPED_FILE: errno = EACCES; break;
  case ERROR_FILE_EXISTS: case ERROR_ALREADY_EXISTS: errno = EEXIST; break;
  case ERROR_NOT_ENOUGH_MEMORY: case ERROR_COMMITMENT_LIMIT: errno = ENOMEM; break;
  case ERROR_DISK_FULL: case ERROR_HANDLE_DISK_FULL: errno = ENOSPC; break;
  case ERROR_TOO_MANY_OPEN_FILES: errno = EMFILE; break;
  default: errno = EIO;
  }
  return -1;
}

// UTF-8 to a UTF-16 path. "/C:/x", which URL can produce, loses its leading slash. Long paths get the \\?\ prefix.
static wchar_t *wide(const char *path) {
  if (path && path[0] == '/' && path[1] && path[2] == ':') path++;
  int n = path ? MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, NULL, 0) : 0;
  if (n <= 1) { errno = ENOENT; return NULL; }
  wchar_t *text = malloc((size_t)n * sizeof(wchar_t));
  if (!text) { errno = ENOMEM; return NULL; }
  MultiByteToWideChar(CP_UTF8, 0, path, -1, text, n);
  if (n < MAX_PATH) return text;
  DWORD full = GetFullPathNameW(text, 0, NULL, NULL);
  wchar_t *extended = full ? malloc(((size_t)full + 8) * sizeof(wchar_t)) : NULL;
  if (!extended) return text;
  GetFullPathNameW(text, full, extended + 4, NULL);
  if (extended[4] == L'\\') { free(extended); return text; }
  CopyMemory(extended, L"\\\\?\\", 4 * sizeof(wchar_t));
  free(text);
  return extended;
}

#define SHARE (FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE)

int sd_open(const char *path, int flags, int mode) {
  wchar_t *name = wide(path);
  if (!name) return -1;
  int way = flags & (_O_RDONLY | _O_WRONLY | _O_RDWR);
  DWORD access = way == _O_RDWR ? GENERIC_READ | GENERIC_WRITE : way == _O_WRONLY ? GENERIC_WRITE : GENERIC_READ;
  DWORD make = flags & _O_CREAT ? (flags & _O_EXCL ? CREATE_NEW : OPEN_ALWAYS) : OPEN_EXISTING;
  DWORD kind = (flags & _O_CREAT) && !(mode & _S_IWRITE) ? FILE_ATTRIBUTE_READONLY : FILE_ATTRIBUTE_NORMAL;
  HANDLE file = CreateFileW(name, access, SHARE, NULL, make, kind, NULL);
  free(name);
  if (file == INVALID_HANDLE_VALUE) return fail();
  if ((flags & _O_TRUNC) && !SetEndOfFile(file)) { fail(); CloseHandle(file); return -1; }
  int fd = _open_osfhandle((intptr_t)file, (flags & (_O_APPEND | _O_RDONLY)) | _O_BINARY | _O_NOINHERIT);
  if (fd < 0) CloseHandle(file);
  return fd;
}

static int inspect(HANDLE file, sd_file_info *info) {
  BY_HANDLE_FILE_INFORMATION raw;
  if (!GetFileInformationByHandle(file, &raw)) return fail();
  int64_t ticks = (int64_t)((uint64_t)raw.ftLastWriteTime.dwHighDateTime << 32 | raw.ftLastWriteTime.dwLowDateTime) - 116444736000000000LL;
  info->size = (int64_t)((uint64_t)raw.nFileSizeHigh << 32 | raw.nFileSizeLow);
  info->seconds = ticks / 10000000;
  info->nanoseconds = (int32_t)(ticks % 10000000) * 100;
  info->identity = (uint64_t)raw.nFileIndexHigh << 32 | raw.nFileIndexLow;
  info->mode = raw.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY ? _S_IFDIR | 0755
    : _S_IFREG | (raw.dwFileAttributes & FILE_ATTRIBUTE_READONLY ? 0444 : 0644);
  return 0;
}

int sd_stat(const char *path, sd_file_info *info) {
  wchar_t *name = wide(path);
  if (!name) return -1;
  HANDLE file = CreateFileW(name, FILE_READ_ATTRIBUTES, SHARE, NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);
  free(name);
  if (file == INVALID_HANDLE_VALUE) return fail();
  int status = inspect(file, info);
  CloseHandle(file);
  return status;
}

static HANDLE handle(int fd) {
  HANDLE file = fd < 0 ? INVALID_HANDLE_VALUE : (HANDLE)_get_osfhandle(fd);
  if (file == INVALID_HANDLE_VALUE) errno = EBADF;
  return file;
}

int sd_rename(const char *from, const char *to) {
  wchar_t *a = wide(from), *b = a ? wide(to) : NULL;
  int status = b ? (MoveFileExW(a, b, MOVEFILE_REPLACE_EXISTING) ? 0 : fail()) : -1;
  free(a); free(b);
  return status;
}

static HANDLE stream(const char *path, const char *name, DWORD access, DWORD how) {
  size_t n = strlen(path) + strlen(name) + 2;
  char *both = malloc(n);
  if (!both) return INVALID_HANDLE_VALUE;
  snprintf(both, n, "%s:%s", path, name);
  wchar_t *w = wide(both);
  free(both);
  HANDLE f = w ? CreateFileW(w, access, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, how, 0, NULL) : INVALID_HANDLE_VALUE;
  free(w);
  return f;
}
int64_t sd_getxattr(const char *path, const char *name, void *value, size_t size) {
  HANDLE f = stream(path, name, GENERIC_READ, OPEN_EXISTING);
  LARGE_INTEGER length;
  DWORD n = 0;
  if (f == INVALID_HANDLE_VALUE) return fail();
  BOOL good = GetFileSizeEx(f, &length);
  if (good && value) good = length.QuadPart <= (LONGLONG)size && ReadFile(f, value, (DWORD)length.QuadPart, &n, NULL);
  CloseHandle(f);
  return good ? length.QuadPart : fail();
}
int sd_setxattr(const char *path, const char *name, const void *value, size_t size) {
  // Creating a stream of a file that does not exist would make an empty file.
  wchar_t *w = wide(path);
  BOOL there = w && GetFileAttributesW(w) != INVALID_FILE_ATTRIBUTES;
  free(w);
  if (!there) { errno = ENOENT; return -1; }
  HANDLE f = stream(path, name, GENERIC_WRITE, CREATE_ALWAYS);
  DWORD n = 0;
  if (f == INVALID_HANDLE_VALUE) return fail();
  BOOL good = WriteFile(f, value, (DWORD)size, &n, NULL) && n == size;
  CloseHandle(f);
  return good ? 0 : fail();
}

int sd_unlink(const char *path) {
  wchar_t *name = wide(path);
  if (!name) return -1;
  int status = DeleteFileW(name) ? 0 : fail();
  free(name);
  return status;
}

int sd_touch(const char *path, int64_t ticks) {
  wchar_t *name = wide(path);
  if (!name) return -1;
  HANDLE file = CreateFileW(name, FILE_WRITE_ATTRIBUTES, SHARE, NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);
  free(name);
  if (file == INVALID_HANDLE_VALUE) return fail();
  FILETIME time = {(DWORD)ticks, (DWORD)(ticks >> 32)};
  if (!ticks) GetSystemTimeAsFileTime(&time);
  int status = SetFileTime(file, NULL, &time, &time) ? 0 : fail();
  CloseHandle(file);
  return status;
}

int64_t sd_read(int fd, void *bytes, size_t count) { return _read(fd, bytes, count > 1u << 30 ? 1u << 30 : (unsigned)count); }
int64_t sd_write(int fd, const void *bytes, size_t count) { return _write(fd, bytes, count > 1u << 30 ? 1u << 30 : (unsigned)count); }

int sd_page_size(void) {
  SYSTEM_INFO info;
  GetSystemInfo(&info);
  return (int)info.dwPageSize;
}

// Values of Darwin's <sys/mman.h>.
enum { Write = 2, Execute = 4, Shared = 1, Private = 2, Fixed = 0x10, Anonymous = 0x1000 };

void *sd_mmap(size_t length, int protection, int flags, int fd, int64_t offset) {
  void *const failed = (void *)-1;
  if (!length || (protection & Execute) || (flags & Fixed) || !(flags & (Shared | Private))) { errno = EINVAL; return failed; }
  if (flags & Anonymous) {
    void *base = VirtualAlloc(NULL, length, MEM_RESERVE | MEM_COMMIT, protection & Write ? PAGE_READWRITE : protection ? PAGE_READONLY : PAGE_NOACCESS);
    if (!base) { errno = ENOMEM; return failed; }
    return base;
  }
  HANDLE file = handle(fd);
  if (file == INVALID_HANDLE_VALUE) return failed;
  LARGE_INTEGER size;
  if (!GetFileSizeEx(file, &size)) { fail(); return failed; }
  // Views start at a multiple of 64 KB. A view may run to the end of the file's last page, whose tail is zero.
  if (offset & 0xffff || offset < 0 || offset >= size.QuadPart) { errno = EINVAL; return failed; }
  int page = sd_page_size();
  uint64_t rest = (uint64_t)(size.QuadPart - offset), whole = (rest + page - 1) / page * page;
  if (length > whole) { errno = EINVAL; return failed; }
  int writes = protection & Write, copies = writes && (flags & Private);
  HANDLE section = CreateFileMappingW(file, NULL, copies ? PAGE_WRITECOPY : writes ? PAGE_READWRITE : PAGE_READONLY, 0, 0, NULL);
  if (!section) { fail(); return failed; }
  void *base = MapViewOfFile(section, copies ? FILE_MAP_COPY : writes ? FILE_MAP_WRITE : FILE_MAP_READ,
    (DWORD)((uint64_t)offset >> 32), (DWORD)offset, length < rest ? length : 0);
  if (!base) fail();
  CloseHandle(section);
  return base ? base : failed;
}

int sd_munmap(void *base) {
  MEMORY_BASIC_INFORMATION info;
  if (!VirtualQuery(base, &info, sizeof info) || info.AllocationBase != base) { errno = EINVAL; return -1; }
  BOOL done = info.Type == MEM_MAPPED ? UnmapViewOfFile(base) : VirtualFree(base, 0, MEM_RELEASE);
  return done ? 0 : fail();
}

typedef struct { HANDLE file; int64_t offset, count; } Ahead;

static DWORD WINAPI read_ahead(void *context) {
  Ahead *job = context;
  const DWORD step = 1 << 20;
  void *room = malloc(step);
  LARGE_INTEGER at;
  at.QuadPart = job->offset;
  if (room && SetFilePointerEx(job->file, at, NULL, FILE_BEGIN)) {
    DWORD got = 1;
    for (int64_t left = job->count; left > 0 && got; left -= got)
      if (!ReadFile(job->file, room, left < step ? (DWORD)left : step, &got, NULL)) break;
  }
  free(room);
  CloseHandle(job->file);
  free(job);
  return 0;
}

// Fills the system's file cache in the background, like F_RDADVISE.
int sd_read_ahead(int fd, int64_t offset, int64_t count) {
  HANDLE file = handle(fd);
  if (file == INVALID_HANDLE_VALUE) return -1;
  Ahead *job = malloc(sizeof *job);
  if (!job) { errno = ENOMEM; return -1; }
  job->file = ReOpenFile(file, GENERIC_READ, SHARE, FILE_FLAG_SEQUENTIAL_SCAN);
  job->offset = offset;
  job->count = count;
  if (job->file == INVALID_HANDLE_VALUE) { free(job); return fail(); }
  if (!QueueUserWorkItem(read_ahead, job, WT_EXECUTELONGFUNCTION)) { CloseHandle(job->file); free(job); return fail(); }
  return 0;
}
