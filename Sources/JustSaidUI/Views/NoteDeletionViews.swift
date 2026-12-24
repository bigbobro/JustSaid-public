import SwiftUI

/// 三处补充记录共用的行操作。右边留出按钮宽度，悬停时正文和来源标签都不挪动。
struct NoteDeleteAction: ViewModifier {
  @ObservedObject var deletion: NoteDeletion
  let id: AnyHashable
  let identifier: String
  let enabled: Bool
  let delete: () -> Void
  var failureIndent = Tokens.V1.Size.transcriptColTime

  @State private var hovering = false
  @FocusState private var focused: Bool

  func body(content: Content) -> some View {
    let available = enabled && !deletion.busy
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s3xs) {
      HStack(alignment: .bottom, spacing: Tokens.V1.Space.s2xs) {
        content
          .frame(maxWidth: .infinity, alignment: .leading)
          .accessibilityElement(children: .contain)
          .accessibilityActions {
            if available { Button("删除", action: delete) }
          }
        Button(action: delete) {
          Image(systemName: "trash")
            .font(Tokens.V1.Text.micro.font)
            .foregroundStyle(Tokens.V1.Color.accent)
            .frame(width: Tokens.V1.Space.md, height: Tokens.V1.Size.controlSm)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(available)
        .focused($focused)
        .onKeyPress(.space) {
          guard available else { return .ignored }
          delete()
          return .handled
        }
        .disabled(!available)
        // 和词典行一样，透明度为零时 Tab 会跳过按钮。
        .opacity(hovering || focused ? 1 : 0.01)
        .help("删除")
        .accessibilityLabel("删除")
        .runtimeAccessibilityIdentifier(identifier, probeLabel: focused ? "focused" : "删除")
      }
      if let failure = deletion.failure(for: id) {
        Text(failure)
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.warn)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.leading, failureIndent)
          .runtimeAccessibilityIdentifier(identifier + ".failure", probeLabel: failure)
      }
    }
    .contentShape(Rectangle())
    .onHover { hovering = $0 }
    .contextMenu {
      Button("删除", action: delete).disabled(!available)
    }
  }
}

struct NoteDeletionReceipt: View {
  @ObservedObject var deletion: NoteDeletion
  var enabled = true
  var fallback: AnyView?
  @FocusState private var undoFocused: Bool

  var body: some View {
    ZStack(alignment: .bottomTrailing) {
      // 让会中排除回执自己的计时继续走，避免撤销后重新出现。
      fallback
        .opacity(deletion.message == nil ? 1 : 0)
        .allowsHitTesting(deletion.message == nil)
        .accessibilityHidden(deletion.message != nil)
      if let message = deletion.message {
        V1Receipt(message: message) {
          Button("撤销") { deletion.undo() }
            .focusable(enabled && !deletion.busy)
            .focused($undoFocused)
            .onKeyPress(.space) {
              guard enabled && !deletion.busy else { return .ignored }
              deletion.undo()
              return .handled
            }
            .disabled(!enabled || deletion.busy)
            .runtimeAccessibilityIdentifier("notes.undo", probeLabel: undoFocused ? "focused" : "撤销")
        }
        .runtimeAccessibilityIdentifier("notes.deletion.receipt", probeLabel: message)
        .onHover { deletion.hover($0) }
      }
    }
  }
}

/// 复制和导出的提示由原来的回执计时，撤销可用时优先留出正文列右下角。
struct MeetingNoteReceipts: View {
  @ObservedObject var deletion: NoteDeletion
  let notice: String?

  var body: some View {
    MeetingExportReceipt(notice: notice)
      .opacity(deletion.message == nil ? 1 : 0)
      .receiptCorner { NoteDeletionReceipt(deletion: deletion) }
      .onDisappear { deletion.dismiss() }
  }
}

struct MeetingExportReceipt: View {
  let notice: String?

  var body: some View {
    Color.clear
      .allowsHitTesting(false)
      .receipt(notice, identifier: "library.export.receipt")
  }
}
