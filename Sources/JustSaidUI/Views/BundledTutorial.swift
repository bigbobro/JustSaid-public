import AppKit
import OSLog

/// 随 App 打包的申请教程。`Scripts/package-app.sh` 把 `Distribution/InternalBeta/docs/` 下的
/// Markdown 渲染成 HTML，放进 `Contents/Resources/Tutorials/`；两份教程互相链接，放同一目录。
///
/// 用默认浏览器打开包内的本地文件：不依赖 GitHub（国内访问不稳），离线也能看。
/// 用 `swift run` 或验证程序起的进程没有这个目录，点了只响一声并记日志。
enum BundledTutorial: String {
  case doubaoASR = "豆包录音文件识别-申请教程"
  case cloudflareR2 = "Cloudflare-R2-申请教程"

  private static let logger = Logger(subsystem: "com.justsaid.app", category: "Tutorial")

  var url: URL? {
    Bundle.main.url(forResource: rawValue, withExtension: "html", subdirectory: "Tutorials")
  }

  @MainActor
  func open() {
    guard let url else {
      Self.logger.error("包内没有教程 \(rawValue, privacy: .public).html")
      NSSound.beep()
      return
    }
    // .html 的默认打开方式可能被设成编辑器；优先交给默认浏览器（处理 https 的那个 App）。
    let workspace = NSWorkspace.shared
    guard let probe = URL(string: "https://example.com"),
      let browser = workspace.urlForApplication(toOpen: probe)
    else {
      workspace.open(url)
      return
    }
    workspace.open(
      [url], withApplicationAt: browser, configuration: NSWorkspace.OpenConfiguration()
    ) { _, error in
      if let error {
        Self.logger.error(
          "用默认浏览器打开教程失败：\(error.localizedDescription, privacy: .public)")
        DispatchQueue.main.async { NSWorkspace.shared.open(url) }
      }
    }
  }
}
