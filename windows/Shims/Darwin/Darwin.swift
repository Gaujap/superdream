// The part of Darwin the game uses, over ucrt and Win32.
//
// ucrt already provides `stat`, `close`, memcpy and the math functions, and Foundation re-exports them. Calls that take
// a path are overloads for String here: Swift prefers them to ucrt's, they accept UTF-8 and share files like POSIX.
@_exported import CRT
import DarwinNative
import ucrt

public typealias off_t = Int64
public typealias mode_t = UInt16
public typealias ssize_t = Int

public var PROT_NONE: Int32 { 0 }
public var PROT_READ: Int32 { 1 }
public var PROT_WRITE: Int32 { 2 }
public var PROT_EXEC: Int32 { 4 }
public var MAP_SHARED: Int32 { 0x0001 }
public var MAP_PRIVATE: Int32 { 0x0002 }
public var MAP_ANON: Int32 { 0x1000 }
public var MAP_ANONYMOUS: Int32 { 0x1000 }
public var MAP_FAILED: UnsafeMutableRawPointer! { UnsafeMutableRawPointer(bitPattern: -1) }
public var O_CLOEXEC: Int32 { _O_NOINHERIT }
public var F_RDADVISE: Int32 { 44 }

public var S_IFMT: mode_t { 0o170000 }
public var S_IFREG: mode_t { 0o100000 }
public var S_IFDIR: mode_t { 0o040000 }

// MARK: Files

public func open(_ path: String, _ flags: Int32) -> Int32 { sd_open(path, flags, 0o600) }
public func open(_ path: String, _ flags: Int32, _ mode: mode_t) -> Int32 { sd_open(path, flags, Int32(mode)) }
public func read(_ fd: Int32, _ bytes: UnsafeMutableRawPointer!, _ count: Int) -> Int { Int(sd_read(fd, bytes, count)) }
public func write(_ fd: Int32, _ bytes: UnsafeRawPointer!, _ count: Int) -> Int { Int(sd_write(fd, bytes, count)) }
@discardableResult public func rename(_ from: String, _ to: String) -> Int32 { sd_rename(from, to) }
public func getxattr(_ path: String, _ name: String, _ value: UnsafeMutableRawPointer?, _ size: Int, _ position: UInt32, _ options: Int32) -> Int {
  Int(sd_getxattr(path, name, value, size))
}
@discardableResult public func setxattr(_ path: String, _ name: String, _ value: UnsafeRawPointer?, _ size: Int, _ position: UInt32, _ options: Int32) -> Int32 {
  sd_setxattr(path, name, value, size)
}
@discardableResult public func unlink(_ path: String) -> Int32 { sd_unlink(path) }

/// Nil is the present time. Otherwise two values follow: access, which is ignored, and modification.
@discardableResult public func utimes(_ path: String, _ times: UnsafePointer<timeval>?) -> Int32 {
  guard let times else { return sd_touch(path, 0) }
  let time = times[1]  // the first is the access time
  return sd_touch(path, 116_444_736_000_000_000 + Int64(time.tv_sec) * 10_000_000 + Int64(time.tv_usec) * 10)
}

public struct timeval {
  public var tv_sec: Int
  public var tv_usec: Int32
  public init(tv_sec: Int = 0, tv_usec: Int32 = 0) { (self.tv_sec, self.tv_usec) = (tv_sec, tv_usec) }
}

public func stat(_ path: String, _ info: UnsafeMutablePointer<ucrt.stat>) -> Int32 {
  var raw = sd_file_info()
  let status = sd_stat(path, &raw)
  if status == 0 { info.pointee.fill(raw) }
  return status
}

public struct timespec_t {
  public var tv_sec: Int
  public var tv_nsec: Int
}

extension ucrt.stat {
  /// ucrt's structure has no fraction of a second. Its unused owner fields hold it, in units of 100 ns.
  public var st_mtimespec: timespec_t {
    let ticks = UInt32(UInt16(bitPattern: st_uid)) | UInt32(UInt16(bitPattern: st_gid)) << 16
    return timespec_t(tv_sec: Int(st_mtime), tv_nsec: Int(ticks) * 100)
  }

  mutating func fill(_ raw: sd_file_info) {
    self = ucrt.stat()
    st_size = Int32(clamping: raw.size)
    st_mode = raw.mode
    st_nlink = 1
    st_mtime = raw.seconds
    st_ctime = raw.seconds
    st_atime = raw.seconds
    let folded = raw.identity ^ raw.identity >> 16 ^ raw.identity >> 32 ^ raw.identity >> 48
    st_ino = UInt16(truncatingIfNeeded: folded)
    let ticks = UInt32(raw.nanoseconds / 100)
    st_uid = Int16(truncatingIfNeeded: ticks)
    st_gid = Int16(truncatingIfNeeded: ticks >> 16)
  }
}

public struct radvisory {
  public var ra_offset: off_t
  public var ra_count: Int32
  public init(ra_offset: off_t = 0, ra_count: Int32 = 0) { (self.ra_offset, self.ra_count) = (ra_offset, ra_count) }
}

/// Only F_RDADVISE.
public func fcntl(_ fd: Int32, _ command: Int32, _ advice: UnsafeMutablePointer<radvisory>) -> Int32 {
  guard command == F_RDADVISE else { return -1 }
  return sd_read_ahead(fd, advice.pointee.ra_offset, Int64(advice.pointee.ra_count))
}

// MARK: Memory

public func getpagesize() -> Int32 { sd_page_size() }

/// Anonymous memory, or a file from offset zero (or another multiple of 64 KB). `address` is only a hint and ignored.
public func mmap(
  _ address: UnsafeMutableRawPointer!, _ length: Int, _ protection: Int32, _ flags: Int32, _ fd: Int32, _ offset: off_t
) -> UnsafeMutableRawPointer! {
  sd_mmap(length, protection, flags, fd, offset)
}

/// Releases a whole mapping. Parts cannot be released on Windows.
@discardableResult public func munmap(_ address: UnsafeMutableRawPointer!, _ length: Int) -> Int32 { sd_munmap(address) }

/// Swift objects need no pool without the Objective-C runtime.
@inlinable public func autoreleasepool<Result>(invoking body: () throws -> Result) rethrows -> Result { try body() }
