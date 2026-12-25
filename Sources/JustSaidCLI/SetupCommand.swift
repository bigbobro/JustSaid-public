import Foundation
import JustSaidCore

/// 装好 skill 和命令。成的写到标准输出，没成的写到标准错误：设置页把标准错误原样给用户看。
enum SetupCommand {
  static func run(removing: Bool) -> (done: [String], failed: [String]) {
    let executable = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
    // 经 ~/.local/bin 的链接启动时，先解开才找得到 App。
    let app = executable.resolvingSymlinksInPath()
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let links = AgentToolLinks(app: app)
    return removing ? remove(links) : install(links)
  }

  private static func install(_ links: AgentToolLinks) -> ([String], [String]) {
    guard links.isInApplications else {
      return ([], ["先把 JustSaid 移到「应用程序」，重新打开后再安装。现在在 \(links.app.path)。"])
    }
    var (done, failed): ([String], [String]) = ([], [])
    for place in links.places {
      do {
        try links.install(place)
        done.append("已装好：\(place.name)")
      } catch {
        failed.append("没装上：\(place.name)，\(error.localizedDescription)。")
      }
    }
    let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin").path
    let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
    if !path.split(separator: ":").contains(Substring(folder)) {
      done.append("~/.local/bin 不在 PATH 里，终端里直接打 justsaid 会找不到。skill 不受影响。")
    }
    return (done, failed)
  }

  private static func remove(_ links: AgentToolLinks) -> ([String], [String]) {
    var (done, failed): ([String], [String]) = ([], [])
    for place in links.places {
      switch links.state(of: place) {
      case .absent: continue
      case .taken(let reason): done.append("没有动：\(place.name)，\(reason)。")
      case .unreadable(let reason): failed.append("没移除：\(place.name)，\(reason)。")
      case .linked:
        do {
          try links.remove(place)
          done.append("已移除：\(place.name)")
        } catch {
          failed.append("没移除：\(place.name)，\(error.localizedDescription)。")
        }
      }
    }
    return (done.isEmpty && failed.isEmpty ? ["没有要移除的。"] : done, failed)
  }
}
