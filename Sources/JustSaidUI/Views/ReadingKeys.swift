import AppKit
import SwiftUI

/// 会后正文的方向键、翻页、空格、Home、End，和按 Tab 时跳过整页。垫在正文后面，三个分页共用。
///
/// 完整转写是文本视图，焦点在它上面时自己会滚。另外两签是 SwiftUI 的滚动区，它不接焦点：点一下正文，
/// 焦点落在窗口的根视图上，`onKeyPress` 也收不到，所以在窗口这一层接。
struct ReadingKeys: NSViewRepresentable {
  let header: MeetingHeaderScroll
  let isEnabled: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func makeNSView(context: Context) -> KeyView { KeyView() }

  func updateNSView(_ view: KeyView, context: Context) {
    view.header = header
    view.isEnabled = isEnabled
    view.reducesMotion = reduceMotion
  }

  static func dismantleNSView(_ view: KeyView, coordinator: ()) { view.stop() }

  enum Move {
    case line(CGFloat), page(CGFloat), start, end

    init?(_ event: NSEvent) {
      let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
      switch (event.keyCode, modifiers) {
      case (125, []): self = .line(1)
      case (126, []): self = .line(-1)
      case (121, []), (49, []): self = .page(1)
      case (116, []), (49, .shift): self = .page(-1)
      case (115, []): self = .start
      case (119, []): self = .end
      default: return nil
      }
    }

    /// 选项、滑块也用方向键，按钮用空格。
    func isUsedByControls(_ event: NSEvent) -> Bool {
      if case .line = self { return true }
      return event.keyCode == 49
    }
  }

  final class KeyView: NSView {
    weak var header: MeetingHeaderScroll?
    var isEnabled = true
    var reducesMotion = false
    private var monitor: Any?
    /// 动画还没走完时接着按，从要去的地方往下算。
    private var destination: (y: CGFloat, until: TimeInterval)?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      stop()
      guard window != nil else { return }
      monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
        self?.handles(event) == true ? nil : event
      }
    }

    func stop() {
      if let monitor { NSEvent.removeMonitor(monitor) }
      monitor = nil
    }

    private func handles(_ event: NSEvent) -> Bool {
      // 整页自己也接焦点，Esc 靠它，但看不出焦点停在上面。
      window?.passesTab(event) { [weak self] focused in
        !(focused is NSText) && !(focused is RestingFocus.RestingView) && self?.coversPage(focused) == true
      }
      guard isEnabled, let window, event.window === window, window.attachedSheet == nil, let move = Move(event),
        // 弹层开着时系统把主窗的焦点借给它，按键归它。
        (window.firstResponder as? NSView)?.window ?? window === window, let scroll = readingScroll
      else { return false }
      if let text = window.firstResponder as? NSText {
        // 光标在输入框里，或焦点已经在完整转写上，都用它自己的。选得中字的一句话照样滚正文。
        if text.isEditable || text === scroll.documentView { return false }
      } else if let focused = window.firstResponder as? NSView, move.isUsedByControls(event), !coversPage(focused) {
        return false
      }
      if let transcript = scroll.documentView as? NSTextView {
        transcript.keyDown(with: event)
      } else {
        self.scroll(scroll, move)
      }
      return true
    }

    /// 焦点停在整页上，或没停在哪个控件上。
    private func coversPage(_ focused: NSView) -> Bool {
      focused is RestingFocus.RestingView
        || focused.convert(focused.bounds, to: nil).insetBy(dx: -1, dy: -1).contains(convert(bounds, to: nil))
    }

    /// 有几份旧版纪要的滚动区没接页头，照位置找。
    private var readingScroll: NSScrollView? {
      if let scroll = header?.scrollView, scroll.window === window { return scroll }
      let area = convert(bounds, to: nil).insetBy(dx: -1, dy: -1)
      func largest(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, area.contains(scroll.convert(scroll.bounds, to: nil)) { return scroll }
        return view.subviews.compactMap(largest).max { $0.frame.height < $1.frame.height }
      }
      return window?.contentView.flatMap(largest)
    }

    private func scroll(_ scroll: NSScrollView, _ move: Move) {
      let clip = scroll.contentView
      let line = Tokens.V1.Text.body.lineHeight
      let reach = max(0, (scroll.documentView?.frame.height ?? 0) - clip.bounds.height)
      let now = ProcessInfo.processInfo.systemUptime
      let from = destination.flatMap { $0.until > now ? $0.y : nil } ?? clip.bounds.minY
      let y: CGFloat =
        switch move {
        case .line(let direction): from + direction * line
        // 吸顶的议题题名盖住最上面一条，多留一行接得上。
        case .page(let direction): from + direction * (clip.bounds.height - Tokens.V1.Size.control - Tokens.V1.Space.xs - line)
        case .start: 0
        case .end: reach
        }
      let target = min(reach, max(0, y))
      header?.readerTookOver()
      let isShown = window?.screen?.frame.intersects(window?.frame ?? .zero) == true
      guard !reducesMotion, isShown else {
        destination = nil
        clip.scroll(to: NSPoint(x: 0, y: target))
        scroll.reflectScrolledClipView(clip)
        return
      }
      destination = (target, now + Tokens.V1.Motion.base)
      NSAnimationContext.runAnimationGroup { context in
        context.duration = Tokens.V1.Motion.base
        context.timingFunction = CAMediaTimingFunction(name: .easeOut)
        clip.animator().setBoundsOrigin(NSPoint(x: 0, y: target))
      }
    }

    isolated deinit { stop() }
  }
}
