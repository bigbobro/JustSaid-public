import AppKit
import JustSaidCore
import SwiftUI
import UniformTypeIdentifiers

/// 仅在输入框有焦点时接收本进程的 ⌘V。文字交回原来的 field editor。
struct NoteImagePaste: NSViewRepresentable {
  let focused: Bool
  let receive: (Data, Date) -> Void

  static func read(_ board: NSPasteboard) -> Data? {
    guard let type = board.availableType(from: [.png, .tiff, .init(UTType.jpeg.identifier)]) else { return nil }
    return board.data(forType: type)
  }

  func makeNSView(context: Context) -> Anchor { Anchor() }

  func updateNSView(_ view: Anchor, context: Context) {
    view.receive = focused ? receive : nil
  }

  final class Anchor: NSView {
    var receive: ((Data, Date) -> Void)? { didSet { updateMonitor() } }
    private var monitor: Any?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      updateMonitor()
    }

    private func updateMonitor() {
      if window != nil, receive != nil {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
          guard event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
            event.charactersIgnoringModifiers?.lowercased() == "v",
            let self, let receive = self.receive, let window = self.window, event.window === window,
            !self.isHiddenOrHasHiddenAncestor, let editor = window.firstResponder as? NSTextView,
            self.bounds.intersects(editor.convert(editor.bounds, to: self))
          else { return event }
          let now = Date()
          guard let bytes = NoteImagePaste.read(.general) else { return event }
          receive(bytes, now)
          return nil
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

struct NoteThumbnail: View {
  let image: NoteImage
  let paths: MeetingPaths?
  var draft: Data?
  var alignment: Alignment = .leading
  @Environment(\.colorScheme) private var colorScheme
  @State private var presented = false
  @FocusState private var focused: Bool

  var body: some View {
    Button { presented = true } label: {
      Group {
        if let preview = NSImage(data: image.thumbnail) {
          Image(nsImage: preview).resizable().scaledToFit()
            .overlay {
              if colorScheme == .light {
                Rectangle().strokeBorder(Tokens.V1.Color.rule, lineWidth: Tokens.V1.Size.controlRuleWidth)
              }
            }
        } else {
          Image(systemName: "photo")
        }
      }
      .frame(width: Tokens.V1.Size.noteImageWidth, height: Tokens.V1.Size.noteImageHeight, alignment: alignment)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .focusable()
    .focused($focused)
    .onKeyPress(.return) { presented = true; return .handled }
    .help("查看截图")
    .accessibilityLabel("查看截图")
    .sheet(isPresented: $presented, onDismiss: { focused = true }) {
      NoteImageViewer(image: image, paths: paths, draft: draft)
    }
  }
}

private struct NoteImageViewer: View {
  let image: NoteImage
  let paths: MeetingPaths?
  let draft: Data?
  var context: String?
  var closeReference: (() -> Void)?
  @Environment(\.dismiss) private var dismiss
  @State private var original: NSImage?
  @State private var failed = false
  @State private var actual = false

  var body: some View {
    VStack(spacing: Tokens.V1.Space.sm) {
      HStack {
        Button(actual ? "适应窗口" : "原始大小") { actual.toggle() }
          .disabled(original == nil)
        Spacer()
        if let context {
          Text(context).lineLimit(2).font(Tokens.V1.Text.meta.font)
            .runtimeAccessibilityIdentifier("qa.image.context", probeLabel: context)
          Spacer()
        }
        Button("关闭") {
          if let closeReference { closeReference() } else { dismiss() }
        }
        .keyboardShortcut(.cancelAction)
        .runtimeAccessibilityIdentifier("note.image.close", probeLabel: "关闭")
      }
      .buttonStyle(.v1Quiet.height(Tokens.V1.Size.controlSm))
      Group {
        if let original {
          if actual {
            ScrollView([.horizontal, .vertical]) { Image(nsImage: original).fixedSize() }
          } else {
            Image(nsImage: original).resizable().scaledToFit()
          }
        } else if failed {
          Text("无法打开截图").foregroundStyle(Tokens.V1.Color.warn)
        } else {
          ProgressView()
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .padding(Tokens.V1.Space.md)
    .frame(width: Tokens.V1.Size.noteViewerWidth, height: Tokens.V1.Size.noteViewerHeight)
    .task(id: image.id) {
      var data = draft
      if data == nil, let paths {
        let image = image
        data = await Task.detached(priority: .userInitiated) {
          try? MeetingStore(rootDirectory: paths.directory.deletingLastPathComponent())
            .noteImage(image, at: paths).original
        }.value
      }
      guard !Task.isCancelled else { return }
      original = data.flatMap { NSImage(data: $0) }
      failed = original == nil
    }
  }
}

struct NoteImageBody: View {
  let image: NoteImage
  let paths: MeetingPaths?
  let color: Color
  @Environment(\.textScale) private var textScale

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      NoteThumbnail(image: image, paths: paths)
      if !image.caption.isEmpty {
        Text(image.caption)
          .readingText(size: textScale.size(Tokens.V1.Text.body.size))
          .foregroundStyle(color)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

extension MeetingLibraryItem {
  var imageOwner: NotesController.ImageOwner {
    .init(meetingID, directory: paths.directory)
  }
}

struct FailedImageRow: View {
  @ObservedObject var controller: NotesController
  let item: MeetingLibraryItem
  let saved: () async -> Void
  @Environment(\.textScale) private var textScale

  var body: some View {
    if let draft = controller.failedImage(for: item.imageOwner) {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
        NoteThumbnail(image: draft.record, paths: nil, draft: draft.original)
        if !draft.record.caption.isEmpty {
          Text(draft.record.caption)
            .readingText(size: textScale.size(Tokens.V1.Text.body.size))
            .foregroundStyle(Tokens.V1.Color.ink2)
            .fixedSize(horizontal: false, vertical: true)
        }
        HStack(spacing: Tokens.V1.Space.xs) {
          Text(draft.record.caption.isEmpty ? "截图未保存" : "这条补充记录未保存")
            .font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.warn)
          Button("重试") {
            Task {
              if await controller.retryImage(item.meetingID, at: item.paths) { await saved() }
            }
          }
          .buttonStyle(.v1Outline.height(Tokens.V1.Size.controlSm))
          .disabled(controller.retryingImages.contains(item.imageOwner))
        }
      }
    }
  }
}

/// 引用按钮只认本地创建的引用。每次打开都重新核对原件，不按时码补选。
struct QAImageButton: View {
  let reference: QAImageReference
  let paths: MeetingPaths
  let identifier: String
  @Environment(\.meetingClockUsesHours) private var usesHours
  @State private var selected: NoteImage?
  @State private var missing = false
  @State private var opening = false
  @FocusState private var focused: Bool

  var body: some View {
    let time = MeetingClock.label(seconds: reference.elapsed, usesHours: usesHours)
    Button {
      opening = true
    } label: {
      HStack(spacing: Tokens.V1.Space.s2xs) {
        Text("查看原图")
        Text(time).font(Tokens.V1.Text.timecode.font)
      }
      .font(Tokens.V1.Text.meta.font)
      .foregroundStyle(Tokens.V1.Color.accent)
      .padding(.vertical, Tokens.V1.Space.s2xs)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .focusable()
    .focused($focused)
    .onKeyPress(.return) { opening = true; return .handled }
    .accessibilityLabel("查看原图 \(time)")
    .help("查看截图和配文")
    .runtimeAccessibilityIdentifier(identifier, probeLabel: "查看原图 \(time)")
    .task(id: opening) {
      guard opening else { return }
      let image = await Task.detached(priority: .userInitiated) { try? reference.resolve(at: paths) }.value
      guard !Task.isCancelled else { return }
      selected = image
      missing = image == nil
      opening = false
    }
    .sheet(item: $selected, onDismiss: { focused = true }) { image in
      NoteImageViewer(image: image, paths: paths, draft: nil, context: "截图 \(time)  \(image.caption)",
        closeReference: { selected = nil })
    }
    if missing {
      Text("截图已删除或无法打开")
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.ink2)
        .runtimeAccessibilityIdentifier("qa.image.missing", probeLabel: "截图已删除或无法打开")
    }
  }
}
