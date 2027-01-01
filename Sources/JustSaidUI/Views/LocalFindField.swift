import AppKit
import SwiftUI

/// 沿用系统文本编辑器。候选字、光标、选择、剪贴板与撤销均由输入框处理。
struct LocalFindField: NSViewRepresentable {
  @MainActor final class Focus {
    weak var field: Field?
    weak var shade: NSView?
    weak var trigger: NSView?

    // 仅查找打开时读窗口内的实际位置，不猜测侧栏宽度、滚动或提示条的高度。
    func isExposed(_ event: NSEvent) -> Bool {
      guard let shade, let trigger, shade.window === event.window, trigger.window === event.window else { return false }
      return ![shade, trigger].contains { $0.bounds.contains($0.convert(event.locationInWindow, from: nil)) }
    }

    func dismiss(_ coordinator: AppCoordinator) {
      if let field { field.dismiss() }
      else { coordinator.isLocalFindPresented = false }
    }
  }
  struct Region: NSViewRepresentable {
    let register: (NSView) -> Void
    final class Bounds: NSView {
      override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Bounds { Bounds() }
    func updateNSView(_ view: Bounds, context: Context) { register(view) }
  }

  let focus: Focus
  let text: String
  let selection: String?
  let change: (String) -> Void
  let step: (Int) -> Void
  let submit: () -> Void
  let dismiss: () -> Void

  func makeNSView(context: Context) -> Field {
    let field = Field(string: text)
    field.handler = self
    focus.field = field
    field.identifier = .init("local-find.input")
    field.placeholderString = "搜索会名、原话和待办"
    field.setAccessibilityLabel("搜索会名、原话和待办")
    field.setAccessibilityIdentifier("local-find.input")
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.font = .systemFont(ofSize: Tokens.V1.Text.title.size)
    field.textColor = NSColor(Tokens.V1.Color.ink)
    field.usesSingleLineMode = true
    field.lineBreakMode = .byClipping
    field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    field.delegate = field
    return field
  }

  func updateNSView(_ field: Field, context: Context) {
    field.handler = self
    field.setAccessibilityHelp(selection)
    if field.stringValue != text, field.window?.isComposingText != true {
      field.stringValue = text
      if text.isEmpty { field.window?.makeFirstResponder(field) }
    }
  }

  static func dismantleNSView(_ field: Field, coordinator: ()) {
    field.stop()
    field.handler = nil
  }

  final class Field: NSTextField, NSTextFieldDelegate {
    var handler: LocalFindField?
    private var monitor: Any?
    private weak var previous: NSResponder?
    private var range: NSRange?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      stop()
      guard let window else { return }
      if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor {
        previous = editor.delegate as? NSResponder
        range = editor.selectedRange()
      } else {
        previous = window.firstResponder
      }
      focusNextTurn { [weak self] in
        guard let self, let window = self.window, self.handler != nil else { return }
        window.makeFirstResponder(self)
        self.selectText(nil)
      }
      monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
        guard let self, let window = self.window, event.window === window,
          window.attachedSheet == nil else { return event }
        if event.type == .leftMouseDown {
          // 会中首行、提示条和侧栏仍可用。先退出查找，原事件交回按钮或拖窗区域。
          if handler?.focus.isExposed(event) == true { dismiss() }
          return event
        }
        guard event.modifierFlags.contains(.command),
          ["f", "k"].contains(event.charactersIgnoringModifiers?.lowercased() ?? "")
        else { return event }
        // 关闭并放行原事件。菜单和各页继续拥有自己的快捷键。
        self.dismiss()
        return event
      }
    }

    func stop() {
      if let monitor { NSEvent.removeMonitor(monitor) }
      monitor = nil
    }

    func dismiss() {
      if let window, let target = previous as? NSView, target.window === window {
        window.makeFirstResponder(target)
        if let range, let editor = (target as? NSTextField)?.currentEditor() as? NSTextView,
          NSMaxRange(range) <= (editor.string as NSString).length {
          editor.setSelectedRange(range)
        }
      }
      handler?.dismiss()
    }

    func controlTextDidChange(_ notification: Notification) {
      if window?.isComposingText != true { handler?.change(stringValue) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
      guard !textView.hasMarkedText(), let handler else { return false }
      switch selector {
      case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.insertBacktab(_:)): handler.step(-1)
      case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertTab(_:)): handler.step(1)
      case #selector(NSResponder.insertNewline(_:)): handler.submit()
      case #selector(NSResponder.cancelOperation(_:)): dismiss()
      default: return false
      }
      return true
    }
  }
}
