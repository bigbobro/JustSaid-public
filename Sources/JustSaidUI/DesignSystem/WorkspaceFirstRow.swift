import AppKit
import SwiftUI

private enum WorkspaceTopHeightKey: EnvironmentKey {
  static let defaultValue = Tokens.V1.Size.topRegularHeight
}

extension EnvironmentValues {
  /// 只影响工作区首行。窗控热区、吸顶栏与原生弹层继续使用 barHeight。
  var workspaceTopHeight: CGFloat {
    get { self[WorkspaceTopHeightKey.self] }
    set { self[WorkspaceTopHeightKey.self] = newValue }
  }
}

/// 必须在外壳内容中读取高度。会中工具栏由外层视图构造，在外层读取只会得到默认值。
struct WorkspaceFirstRowSurface: ViewModifier {
  @Environment(\.workspaceTopHeight) private var topHeight

  func body(content: Content) -> some View {
    content.frame(height: topHeight)
      .background { WindowDragArea() }
  }
}

/// 工作区第一行。常规高 64，矮窗为 52。
/// 左边是这一列的名称和计数，或找和排的工具；右缘是动作。没有本页工具的页不画这一行。
/// 控件之间的空白能拖动窗口。
struct WorkspaceFirstRow<Leading: View, Trailing: View>: View {
  @ViewBuilder var leading: () -> Leading
  @ViewBuilder var trailing: () -> Trailing

  var body: some View {
    HStack(spacing: Tokens.V1.Space.sm) {
      leading()
      Spacer(minLength: Tokens.V1.Space.sm)
      HStack(spacing: Tokens.V1.Space.xs) { trailing() }
    }
    .padding(.horizontal, Tokens.V1.Size.pagePad)
    .modifier(WorkspaceFirstRowSurface())
  }
}

/// 栏头和第一行里跟在名称后面的计数：等宽灰字，不垫底。
struct V1CountText: View {
  let text: String

  init(_ text: String) { self.text = text }
  init(_ count: Int) { text = "\(count)" }

  var body: some View {
    Text(text)
      .font(Tokens.V1.Text.meta.font.monospacedDigit())
      .foregroundStyle(Tokens.V1.Color.ink3)
      .fixedSize()
      .allowsHitTesting(false)
  }
}

/// 墨青底的角标：有几件等着处理。左侧栏「名册」和名册「术语」一段用同一个。
struct V1CountBadge: View {
  let count: Int
  var onRail = false

  var body: some View {
    Text(count.formatted())
      .font(Tokens.V1.Text.micro.font)
      .foregroundStyle(onRail ? Tokens.V1.Color.onHot : Tokens.V1.Color.accentInk)
      .padding(.horizontal, Tokens.V1.Space.s2xs)
      .background(onRail ? Tokens.V1.Color.hot : Tokens.V1.Color.accent, in: Capsule())
  }
}

extension View {
  /// 铺底色。凡是盖到窗口顶带的底色（页根、标题栏、各栏、第一行）都用它，不要写 `.background(颜色)`。
  /// 系统会在标题栏的可拖区域里给按钮和输入框挖洞；后面垫一层接收点击的底色，洞就没了，
  /// 从控件上按住拖会带走窗口，松手还会误触发。给一整栏挂 `.contentShape(Rectangle())` 也会这样。
  /// 底色不接收点击，点空白会落到底下那一层：叠着放的页面，要把底下那层 `.allowsHitTesting(false)`。
  func surfaceBackground(_ color: Color) -> some View {
    background { color.allowsHitTesting(false) }
  }

  /// 挂在会滚进窗口顶带（最上面 `bar-h`）的正文或列表上。顶带里的纯文字和空白默认能拖窗口，滚上来的
  /// 正文一拖就把窗口带走；这里接住它，不影响里面的按钮、选字和滚动。
  /// 可以拖窗口的空白不要挂，改垫 `WindowDragArea`。
  func blocksWindowDrag() -> some View {
    contentShape(Rectangle()).simultaneousGesture(TapGesture())
  }
}

/// 垫在顶带控件下面的拖动区：拖动移动窗口，双击照系统设置缩放或最小化（透明标题栏不处理双击）。
/// 顶带里不能点的文字加 `.allowsHitTesting(false)`，按下才落得到这里。
struct WindowDragArea: NSViewRepresentable {
  func makeNSView(context: Context) -> NSView { DragView() }
  func updateNSView(_ nsView: NSView, context: Context) {}

  private final class DragView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
      guard let window else { return }
      guard event.clickCount == 2 else { return window.performDrag(with: event) }
      switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
      case "None": break
      case "Minimize": window.performMiniaturize(nil)
      // 没设过时系统也是缩放；「填充」没有公开接口，用缩放代替。
      default: window.performZoom(nil)
      }
    }
  }
}
