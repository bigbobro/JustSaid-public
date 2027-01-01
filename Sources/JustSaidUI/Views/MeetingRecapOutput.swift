import AppKit
import SwiftUI

/// Freeze the selected, already rendered body when opening the preview.
/// Never fetch a replacement from the current tab when confirming.
struct MeetingRecapOutput: Identifiable {
  let id = UUID()
  let title: String
  let scope: String
  let text: String?

  private init(title: String, scope: String, text: String? = nil) {
    self.title = title
    self.scope = scope
    self.text = text
  }

  static func minutes(body: String?, version: String) -> Self? {
    guard let body, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return nil }
    return Self(title: "复制本版纪要", scope: version, text: body)
  }

  /// 会中速记拼的占位稿。只有标题和说明、没记下内容的不给复制。
  static func quickDraft(body: String?) -> Self? {
    guard let body,
      body.components(separatedBy: .newlines).contains(where: { line in
        let line = line.trimmingCharacters(in: .whitespaces)
        return !line.isEmpty && !line.hasPrefix("#") && !line.hasPrefix(">") && line != "- 暂无稳定话题块。"
      })
    else { return nil }
    return Self(title: "复制会中速记", scope: "会中速记", text: body)
  }

  static func actions(text: String?) -> Self? {
    guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    return Self(title: "复制行动清单", scope: "", text: text)
  }

  static func package(hasImages: Bool) -> Self {
    Self(title: "导出会议包", scope: """
      会议包包含完整转写（含已排除的内容）和补充记录，不含录音。

      transcript.md　完整转写
      minutes.md　最新中文版，不含历史版或英文版
      onepager.md　会议概览
      actions.md　行动清单
      notes.md　补充记录，没有时为空文件
      """ + (hasImages ? "\nimages　补充记录中的原图" : ""))
  }

  @MainActor
  func copy(to board: NSPasteboard) -> Bool {
    guard let text else { return false }
    board.clearContents()
    return board.setString(text, forType: .string)
  }
}

struct MeetingRecapOutputSheet: View {
  let output: MeetingRecapOutput
  let onCopied: (String) -> Void
  let onExport: () -> Void
  /// 确认写剪贴板前重核:来源那一版还在、内容没被改写(02 规则表 1)。不成立就不写、收起预览。
  var isCurrent: () -> Bool = { true }
  var verifySource: @MainActor () async -> Bool = { true }
  var cancel: () -> Void = {}
  var closePreview: (() -> Void)?
  var pasteboard: NSPasteboard = .general
  @Environment(\.dismiss) private var dismiss
  @State private var copyFailed = false
  @State private var verifying = false
  @State private var invalid = false
  @State private var textHeight: CGFloat = 0

  func confirmCopy(write: (MeetingRecapOutput) -> Bool) -> Bool {
    guard output.text != nil, isCurrent(), write(output) else { return false }
    onCopied("已复制")
    return true
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.md) {
      Text(output.title).font(Tokens.V1.Text.heading.font)
      if !output.scope.isEmpty {
        Text(output.scope)
          .font(Tokens.V1.Text.body.font)
          .foregroundStyle(Tokens.V1.Color.ink2)
          .fixedSize(horizontal: false, vertical: true)
      }
      if let text = output.text, !invalid {
        ScrollView {
          Text(verbatim: text)
            .font(Tokens.V1.Text.body.font)
            .textSelection(.disabled)
            .runtimeAccessibilityIdentifier("recap-output.body")
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { textHeight = $0 }
        }
        // 随内容，最高 264，超出自己滚。
        .frame(height: min(max(textHeight, 1), Tokens.V1.Size.dictionaryWordsMinHeight))
      }
      HStack(spacing: Tokens.V1.Space.sm) {
        if copyFailed {
          Text("复制失败，请重试").foregroundStyle(Tokens.V1.Color.warn)
        }
        Spacer()
        Button("取消") {
          verifying = false
          invalid = true
          cancel()
          close()
        }
          .buttonStyle(.v1Quiet)
          .keyboardShortcut(.cancelAction)
          .runtimeAccessibilityIdentifier("recap-output.cancel")
        Button(output.text == nil ? "选择位置导出…" : "复制") {
          if output.text == nil {
            close()
            onExport()
          } else {
            verifying = true
          }
        }
        .disabled(verifying || invalid)
        .buttonStyle(.v1Primary)
        .runtimeAccessibilityIdentifier(
          "recap-output.confirm", probeLabel: output.text == nil ? "选择位置导出…" : "复制")
      }
    }
    .padding(Tokens.V1.Space.lg)
    .frame(width: Tokens.V1.Size.meetingEditorWidth)
    .onDisappear { cancel() }
    .task(id: verifying) {
      guard verifying else { return }
      let matches = await verifySource()
      guard verifying, !Task.isCancelled else { return }
      if !matches || !isCurrent() {
        invalid = true
        cancel()
        close()
      } else if confirmCopy(write: { $0.copy(to: pasteboard) }) {
        close()
      } else {
        copyFailed = true
        verifying = false
      }
    }
  }

  private func close() {
    if let closePreview { closePreview() } else { dismiss() }
  }
}
