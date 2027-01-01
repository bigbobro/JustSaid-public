import Darwin
import Foundation

/// 同步目录里的文件可能是链接、目录或超大文件。只按实际打开的那一个判断，不跟随链接，最多读到上限。
enum ConfinedFile: Equatable {
  /// 确实不存在。
  case missing
  /// 有东西，但不能当普通文件读。不等于没有。
  case unusable
  case data(Data)

  static func read(_ url: URL, limit: Int, allowingLocked: Bool = true) -> Self {
    let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else { return errno == ENOENT ? .missing : .unusable }
    let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= limit,
      allowingLocked || info.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE) == 0,
      // 多读一个字节：读的时候被换长或截短的不算。
      let data = try? file.read(upToCount: Int(info.st_size) + 1) ?? Data(), data.count == info.st_size
    else { return .unusable }
    return .data(data)
  }

  /// 文件的样子，不读内容。
  struct Shape: Equatable, Sendable {
    private var mode: mode_t = 0
    private var inode: ino_t = 0
    private var size: off_t = 0
    private var flags: UInt32 = 0
    private var modified = [0, 0]
    private var failure: Int32 = 0

    /// nil 只表示确实不存在。看不了的也算有。
    init?(_ url: URL) {
      var info = stat()
      guard lstat(url.path, &info) == 0 else {
        failure = errno
        if failure == ENOENT { return nil }
        return
      }
      (mode, inode, size, flags) = (info.st_mode, info.st_ino, info.st_size, info.st_flags)
      modified = [info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec]
    }
  }
}
