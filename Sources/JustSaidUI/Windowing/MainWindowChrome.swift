import AppKit
import SwiftUI

extension View {
  /// 主窗的外框：内容顶到窗口顶，系统标题栏透明、不给内容留安全区，整窗至少 1040 × 640。
  /// App 的主窗和检查都用这一个，挂在窗口内容的最外层。
  public func mainWindowChrome() -> some View {
    frame(
      minWidth: AppCoordinator.mainWindowMinSize.width,
      minHeight: AppCoordinator.mainWindowMinSize.height
    )
    // 全屏时系统工具栏是一条不透明的底，会盖住顶带；指针顶到屏幕上沿才让它落下来。
    .windowToolbarFullScreenVisibility(.onHover)
    .background(MainWindowConfigurator())
  }
}

/// 让内容真的顶到 y=0。`.windowStyle(.hiddenTitleBar)` 只把标题栏做成透明并藏掉标题,
/// 内容仍旧从标题栏底下开始,顶上因此留了一条约 28 点的白带,图标轨的底色进不去,
/// 红绿灯浮在白带上而不是浮在轨上(2026-09-20 真机放大实测)。真正管用的开关是
/// `.fullSizeContentView`,SwiftUI 不暴露它,所以到 NSWindow 上直接加。
private struct MainWindowConfigurator: NSViewRepresentable {
  func makeNSView(context: Context) -> NSView { ConfiguratorView() }

  func updateNSView(_ nsView: NSView, context: Context) {}

  private final class ConfiguratorView: NSView {
    private var layoutObservation: NSKeyValueObservation?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      layoutObservation = nil
      guard let window else { return }
      // 标题栏给内容留的安全区也是 `bar-h`（52）高。留着它，紧贴顶带的滚动区会自己伸到窗口顶，
      // 盖住标题栏。这里跟着标题栏的高度把它抵掉。不要改用 `NSHostingView.safeAreaRegions = []`：
      // 那样一改窗口大小，SwiftUI 就会把窗口一次次加高到满屏。
      layoutObservation = window.observe(\.contentLayoutRect, options: [.initial, .new]) { window, _ in
        // Safety invariant: `contentLayoutRect` 只在主线程的窗口布局里变，KVO 在改它的线程上同步回调。
        MainActor.assumeIsolated {
          guard let content = window.contentView else { return }
          let titlebar = max(0, content.frame.height - window.contentLayoutRect.maxY)
          if content.additionalSafeAreaInsets.top != -titlebar {
            content.additionalSafeAreaInsets.top = -titlebar
          }
        }
      }
      // 宿主可能在 AppKit 的首次 setFrame 中挂载。等这次布局结束再设置，
      // 否则 AppKit 会用旧的内容区高度覆盖整窗布局。
      DispatchQueue.main.async { [weak self, weak window] in
        guard let self, let window, self.window === window else { return }
        let frame = window.frame
        window.styleMask.insert(.fullSizeContentView)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.toolbarStyle = .unified
        // 让系统排布窗口按钮。图文工具栏会另占一行，遮住自绘页头。
        let toolbar = window.toolbar ?? NSToolbar(identifier: "JustSaid.Workspace")
        toolbar.displayMode = .iconOnly
        toolbar.showsBaselineSeparator = false
        if window.toolbar == nil { window.toolbar = toolbar }
        if !window.styleMask.contains(.fullScreen), frame != window.frame {
          window.setFrame(frame, display: false)
        }
      }
    }
  }
}
