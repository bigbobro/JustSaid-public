import SwiftUI

package struct VoiceprintCorrectionRow: View {
  let name: String
  let line: String?
  let reject: () -> Void

  package init(name: String, line: String?, reject: @escaping () -> Void) {
    self.name = name
    self.line = line
    self.reject = reject
  }

  package var body: some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      if let line {
        Text(String(line.prefix { $0 != "#" })).font(Tokens.V1.Text.timecode.font)
      }
      Text("自动识别为" + name).font(Tokens.V1.Text.meta.font)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: Tokens.V1.Space.xs)
      Button("不是" + name, action: reject)
        .buttonStyle(.v1Quiet)
        .runtimeAccessibilityIdentifier("voiceprint.reject." + (line ?? "label"))
    }
    .foregroundStyle(Tokens.V1.Color.ink2)
  }
}
