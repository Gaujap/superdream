// POSIX file and mapping calls over Win32, with UTF-8 paths. Each returns -1 (or MAP_FAILED) and sets errno on failure.
#pragma once
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
  int64_t size;
  int64_t seconds;       // modification time, Unix epoch
  int32_t nanoseconds;   // a multiple of 100
  uint64_t identity;     // file index, folded to 64 bits
  uint16_t mode;
} sd_file_info;

int sd_open(const char *path, int flags, int mode);
int sd_stat(const char *path, sd_file_info *info);
int sd_rename(const char *from, const char *to);
int sd_unlink(const char *path);
int sd_touch(const char *path, int64_t ticks);  // FILETIME ticks since 1601, 0 means now
int64_t sd_read(int fd, void *bytes, size_t count);
int64_t sd_write(int fd, const void *bytes, size_t count);
void *sd_mmap(size_t length, int protection, int flags, int fd, int64_t offset);
int sd_munmap(void *base);
int sd_read_ahead(int fd, int64_t offset, int64_t count);
int sd_page_size(void);
// Extended attributes as NTFS streams. They move with the file, and a copy to another file system loses them.
int64_t sd_getxattr(const char *path, const char *name, void *value, size_t size);
int sd_setxattr(const char *path, const char *name, const void *value, size_t size);

#ifdef __cplusplus
}
#endif
