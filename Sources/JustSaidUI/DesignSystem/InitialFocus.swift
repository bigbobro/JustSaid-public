import AppKit
import SwiftUI

extension View {
  /// 这个框一出现光标就在里面。当场设 `FocusState` 时框还没登记好：有读屏这类辅助工具在读界面，
  /// SwiftUI 会把焦点给窗口里第一个输入框（macOS 27.2 实测）。隔一轮再要。
  func focusedOnAppear(_ focus: FocusState<Bool>.Binding, when requested: Bool = true) -> some View {
    onAppear {
      guard requested else { return }
      focusNextTurn { focus.wrappedValue = true }
    }
  }

  /// 放在窗口或弹层的最外层：打开时没有框在编辑。
  /// 不放的话，窗口每次上屏、还没有焦点时，系统会选中第一个输入框里的字，一打字就改掉。
  func opensWithoutEditing() -> some View {
    background { RestingFocus().frame(width: 0, height: 0).accessibilityHidden(true) }
  }
}

/// 同一轮里刚加进来的框还接不住焦点，隔一轮再给。见 `focusedOnAppear`。
@MainActor
func focusNextTurn(_ focus: @escaping @MainActor () -> Void) {
  DispatchQueue.main.async { focus() }
}

extension NSWindow {
  /// 有的地方要接焦点，但看不出焦点停在上面。按 Tab 走到那里就接着去下一处；点出来的、代码给的焦点照留。
  /// 在本地按键监听里调，按键照常往下走。SwiftUI 的焦点回调来得晚，那时已经不知道是不是 Tab 带来的。
  func passesTab(_ event: NSEvent, over hides: @escaping @MainActor (NSView) -> Bool) {
    guard event.keyCode == 48, event.window === self else { return }
    let isBackward = event.modifierFlags.contains(.shift)
    // 等焦点先走完这一步。
    DispatchQueue.main.async { [weak self] in
      guard let self, let focused = self.firstResponder as? NSView, focused !== self.contentView, hides(focused) else { return }
      if isBackward { self.selectKeyView(preceding: focused) } else { self.selectKeyView(following: focused) }
    }
  }
}

struct RestingFocus: NSViewRepresentable {
  func makeNSView(context: Context) -> RestingView { RestingView() }
  func updateNSView(_ view: RestingView, context: Context) {}

  /// 没有框在编辑时焦点停在这里。Tab 从第一个控件开始，Esc 照旧退一层，其余按键往上交。
  final class RestingView: NSView {
    override var acceptsFirstResponder: Bool { true }
    /// 只在窗口上屏那一下让系统选中；平时不进 Tab 环，不然 Tab 会多停一次看不见的地方。
    override var canBecomeKeyView: Bool { window?.isVisible != true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      rest()
      // SwiftUI 建窗口时随后会把初始焦点改回它自己的根视图。
      DispatchQueue.main.async { [weak self] in self?.rest() }
    }

    private func rest() {
      guard let window else { return }
      window.initialFirstResponder = self
      if window.firstResponder === window { window.makeFirstResponder(self) }
    }

    override func keyDown(with event: NSEvent) {
      switch event.keyCode {
      case 48:
        if event.modifierFlags.contains(.shift) {
          window?.selectKeyView(preceding: self)
        } else {
          window?.selectKeyView(following: self)
        }
      // SwiftUI 的根视图收到转上来的 Esc 按键不当退出，要直接给命令，`onExitCommand` 才接得到。
      case 53: doCommand(by: #selector(cancelOperation(_:)))
      default: super.keyDown(with: event)
      }
    }
  }
}
