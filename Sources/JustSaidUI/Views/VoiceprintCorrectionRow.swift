import SwiftUI

/// 昵称框下面那一行：左边一句话，右边一两个回答。
package struct VoiceprintCorrectionRow: View {
  let text: String
  let line: String?
  /// 有两个回答时两颗一样；只有一个时是安静档。
  let confirm: (title: String, action: () -> Void)?
  let reject: (title: String, action: () -> Void)
  private let key: String

  /// 自动识别出来的名字。`confirm` 只在整个编号自动写成「我」时才有：在这一行就能认下来。
  package init(name: String, line: String?, confirm: (() -> Void)? = nil, reject: @escaping () -> Void) {
    text = "自动识别为" + name
    self.line = line
    self.confirm = confirm.map { ("是" + name, $0) }
    self.reject = ("不是" + name, reject)
    key = line ?? "label"
  }

  /// 声音像你的编号，问一句。
  init(askingIfMe label: String, confirm: @escaping () -> Void, reject: @escaping () -> Void) {
    text = label + " 是你吗？"
    line = nil
    self.confirm = ("是我", confirm)
    self.reject = ("不是", reject)
    key = "is-me"
  }

  package var body: some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      if let line {
        Text(String(line.prefix { $0 != "#" })).font(Tokens.V1.Text.timecode.font)
      }
      Text(text).font(Tokens.V1.Text.meta.font)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: Tokens.V1.Space.xs)
      if let confirm {
        Button(confirm.title, action: confirm.action)
          .buttonStyle(.v1Outline.height(Tokens.V1.Size.controlSm))
          .runtimeAccessibilityIdentifier("voiceprint.confirm." + key)
      }
      Button(reject.title, action: reject.action)
        .buttonStyle(confirm == nil ? .v1Quiet : .v1Outline.height(Tokens.V1.Size.controlSm))
        .runtimeAccessibilityIdentifier("voiceprint.reject." + key)
    }
    .foregroundStyle(Tokens.V1.Color.ink2)
  }
}
