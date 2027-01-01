import AppKit
import JustSaidCore
import SwiftUI

/// The recording title owns its edit session; recording and persistence stay in RecordingSession.
///
/// 平时是一行纯文字(顶栏左边是会名,README「页面骨架」),悬停出描边、点进去就地编辑,
/// 编辑中描边换焦点色。原来常驻一个描边框,看着像一只待填的输入框(ui-polish A-15)。
struct CurrentMeetingTitleField: View {
  @ObservedObject var session: RecordingSession
  @Binding var title: String
  @FocusState private var isFocused: Bool
  @State private var isHovering = false

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm)
    // 宽度跟着会名走、最宽 520 后省略(README「页面骨架」顶栏会名):底下这行纯文字定宽、
    // 平时也由它来画(编辑框不会在尾部画省略号)。真正的编辑框叠在上面,平时字是透明的
    // (整体透明会连点击一起丢),点进去才显出字来;空标题时占位字由编辑框自己画。
    Text(title.isEmpty ? "会议名称" : title)
      .font(Tokens.V1.Text.barTitle.font)
      .foregroundStyle(Tokens.V1.Color.ink)
      .lineLimit(1)
      .truncationMode(.tail)
      .opacity(isFocused || title.isEmpty ? 0 : 1)
      .accessibilityHidden(true)
      .overlay(alignment: .leading) {
        TextField("会议名称", text: $title)
          .textFieldStyle(.plain)
          .font(Tokens.V1.Text.barTitle.font)
          .foregroundStyle(isFocused ? Tokens.V1.Color.ink : .clear)
          .focused($isFocused)
          .onSubmit {
            isFocused = false
            commit()
          }
          .background(TitleEditingBoundary(isEditing: isFocused, onEndEditing: commit))
          .help(title)
          .accessibilityLabel("当前会议名称，可编辑")
          .runtimeAccessibilityIdentifier("cockpit.meeting-title")
      }
      .transformEffect(CGAffineTransform(translationX: 0, y: -Tokens.V1.Size.liveBarTitleLift))
      .padding(.horizontal, Tokens.V1.Space.xs)
      .frame(height: Tokens.V1.Size.control)
      .background(isFocused ? Tokens.V1.Color.raised : .clear, in: shape)
      .overlay(
        shape.strokeBorder(
          isFocused ? Tokens.V1.Color.focus : (isHovering ? Tokens.V1.Color.controlRule : .clear),
          lineWidth: Tokens.V1.Size.controlRuleWidth)
      )
      .contentShape(shape)
      .onHover { isHovering = $0 }
      .onChange(of: isFocused) { _, focused in
        if !focused { commit() }
      }
      .onChange(of: session.currentTitle) { _, current in
        if let current, !isFocused { title = current }
      }
      .onAppear { title = session.currentTitle ?? title }
  }

  private func commit() {
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    let desired = trimmed.isEmpty ? "会议" : trimmed
    guard desired != session.currentTitle else {
      title = desired
      return
    }
    if session.renameCurrentMeeting(to: desired) {
      title = desired
    } else {
      title = session.currentTitle ?? desired
    }
  }
}

/// Blank SwiftUI views are not focus targets. End just this editor before an outside mouseDown
/// reaches its destination, so buttons and other text fields still receive the original event.
struct TitleEditingBoundary: NSViewRepresentable {
  let isEditing: Bool
  let onEndEditing: () -> Void

  func makeNSView(context: Context) -> BoundaryView { BoundaryView() }

  func updateNSView(_ view: BoundaryView, context: Context) {
    view.onEndEditing = onEndEditing
    view.isEditing = isEditing
  }

  static func dismantleNSView(_ view: BoundaryView, coordinator: ()) {
    view.isEditing = false
  }

  final class BoundaryView: NSView {
    var isEditing = false { didSet { updateMonitor() } }
    var onEndEditing: () -> Void = {}
    private var monitor: Any?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      updateMonitor()
    }

    private func updateMonitor() {
      if isEditing, window != nil {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
          [weak self] event in
          guard let self, let window = self.window, event.window === window,
            !self.bounds.contains(self.convert(event.locationInWindow, from: nil)),
            let editor = window.firstResponder as? NSTextView, editor.isFieldEditor,
            self.bounds.intersects(editor.convert(editor.bounds, to: self))
          else { return event }
          // Only resign this title, before the destination has acquired focus. Do not also
          // clear SwiftUI FocusState here: its deferred update can steal the new field's focus.
          if window.makeFirstResponder(nil) {
            // A destination button can unmount this view before SwiftUI observes lost focus.
            self.onEndEditing()
          }
          return event
        }
      } else if let monitor {
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
      }
    }

    isolated deinit {
      if let monitor { NSEvent.removeMonitor(monitor) }
    }
  }
}
