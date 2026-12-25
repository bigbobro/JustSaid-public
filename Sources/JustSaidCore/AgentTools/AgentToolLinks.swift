import Foundation

/// 设置里「Claude Code、Codex」放的三个链接，都指向 App 里的文件，所以换包以后不用动。
/// `justsaid setup` 用它装和移除，设置页只用它看装没装。从不覆盖别人的文件，只删指向这个 App 的链接。
package struct AgentToolLinks: Sendable {
  package struct Place: Sendable {
    /// 放链接的位置。
    package let link: URL
    /// App 里的文件。
    package let target: URL
    let home: URL

    /// 给人看的位置，家目录写成 `~`。
    package var name: String {
      link.path.hasPrefix(home.path + "/") ? "~" + link.path.dropFirst(home.path.count) : link.path
    }
  }

  package enum State: Equatable, Sendable {
    case linked, absent
    /// 已有同名的，写明是什么。用户要自己移走。
    case taken(String)
    /// 看不了，写明原因。
    case unreadable(String)
  }

  package struct Failure: LocalizedError {
    package let errorDescription: String?
  }

  package static let skillName = "justsaid-meetings"

  /// 解开软链接以后的 App 位置。
  package let app: URL
  private let home: URL

  package init(app: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
    self.app = Self.real(app) ?? app.standardizedFileURL
    self.home = home
  }

  /// 「应用程序」只认 `/Applications` 和 `~/Applications`：从 DMG 直接打开的，链接指过去推出就断了。
  /// 名字也要对，skill 里写的是固定路径。
  package var isInApplications: Bool {
    guard app.lastPathComponent == "JustSaid.app" else { return false }
    let parent = app.deletingLastPathComponent().path
    return [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")].contains {
      Self.real($0)?.path == parent
    }
  }

  /// 两个 skill 目录其实是同一个时只算一处。
  package var places: [Place] {
    let skill = app.appendingPathComponent("Contents/Resources/AgentSkills/\(Self.skillName)")
    let command = app.appendingPathComponent("Contents/Helpers/justsaid")
    var paths: Set<String> = []
    return [(".claude/skills", skill), (".agents/skills", skill), (".local/bin", command)].compactMap { directory, target in
      let folder = home.appendingPathComponent(directory)
      let name = target.lastPathComponent
      let path = (Self.real(folder) ?? folder).appendingPathComponent(name).path
      guard paths.insert(path).inserted else { return nil }
      return Place(link: folder.appendingPathComponent(name), target: target, home: home)
    }
  }

  package func state(of place: Place) -> State {
    var info = stat()
    guard lstat(place.link.path, &info) == 0 else {
      return errno == ENOENT ? .absent : .unreadable(Self.reason(errno))
    }
    guard info.st_mode & S_IFMT == S_IFLNK else {
      return .taken(info.st_mode & S_IFMT == S_IFDIR ? "已有同名的文件夹" : "已有同名的文件")
    }
    if (try? FileManager.default.destinationOfSymbolicLink(atPath: place.link.path)) == place.target.path {
      return .linked
    }
    if let real = Self.real(place.link), real.path == Self.real(place.target)?.path { return .linked }
    return .taken("已有同名的链接")
  }

  /// 已经放好的不动；位置被占就报原因。
  package func install(_ place: Place) throws {
    guard Self.real(place.target) != nil else { throw Failure(errorDescription: "App 里没有这个文件") }
    switch state(of: place) {
    case .linked: return
    case .taken(let reason): throw Failure(errorDescription: "\(reason)。把它移走或改名，再重试")
    case .unreadable(let reason): throw Failure(errorDescription: reason)
    case .absent: break
    }
    do {
      try FileManager.default.createDirectory(
        at: place.link.deletingLastPathComponent(), withIntermediateDirectories: true)
    } catch {
      throw Failure(errorDescription: Self.reason(of: error))
    }
    // symlink 遇到同名的会失败，查过以后才冒出来的文件也不会被盖掉。
    guard symlink(place.target.path, place.link.path) == 0 else {
      throw Failure(errorDescription: Self.reason(errno))
    }
  }

  /// 只删指向这个 App 的链接。
  package func remove(_ place: Place) throws {
    guard state(of: place) == .linked else { return }
    guard unlink(place.link.path) == 0 else { throw Failure(errorDescription: Self.reason(errno)) }
  }

  private static func real(_ url: URL) -> URL? {
    guard let resolved = realpath(url.path, nil) else { return nil }
    defer { free(resolved) }
    return URL(fileURLWithPath: String(cString: resolved))
  }

  private static func reason(of error: Error) -> String {
    var next: NSError? = error as NSError
    while let error = next {
      if error.domain == NSPOSIXErrorDomain { return reason(Int32(error.code)) }
      next = error.userInfo[NSUnderlyingErrorKey] as? NSError
    }
    return error.localizedDescription
  }

  private static func reason(_ code: Int32) -> String {
    switch code {
    case EACCES, EPERM, EROFS: "没有权限"
    case EEXIST: "已有同名的文件。把它移走或改名，再重试"
    case ENOTDIR: "上一级不是文件夹"
    case ENOSPC: "磁盘满了"
    default: String(cString: strerror(code))
    }
  }
}
