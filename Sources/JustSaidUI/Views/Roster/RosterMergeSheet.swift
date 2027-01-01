import SwiftUI

/// first 为默认名字。调用方提供随名字、客户选择变化的预览和试听区。
struct RosterMergeSheet<Middle: View>: View {
  let first: String
  let second: String
  var summary: ((String) -> String)? = nil
  var canMerge = true
  var reason: String? = nil
  var retry: (() -> Void)? = nil
  var identifier = "roster.merge"
  let cancel: () -> Void
  let merge: (Bool) -> Void
  @ViewBuilder let middle: () -> Middle
  @State private var useFirst = true
  @FocusState private var cancelFocused: Bool

  var body: some View {
    ChoiceSheet(title: first == second ? "把两个「\(first)」合成一条？" : "把「\(first)」和「\(second)」合成一条？") {
      if first != second {
        VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
          Text("名字用哪个").font(Tokens.V1.Text.label.font)
          VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
            nameOption(first, firstOption: true)
            nameOption(second, firstOption: false)
          }
          .accessibilityRepresentation {
            Picker("名字用哪个", selection: $useFirst) {
              Text(first).tag(true)
              Text(second).tag(false)
            }
            .pickerStyle(.radioGroup)
          }
          Text("另一个变成别的叫法")
            .font(Tokens.V1.Text.meta.font)
            .foregroundStyle(Tokens.V1.Color.ink2)
        }
      }
      middle()
      if canMerge || summary != nil {
        VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
          if let summary { Text(summary(useFirst ? first : second)) }
          Text("合成后，右下角的提示还在时可以撤销。")
        }
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.ink2)
      }
      HStack(spacing: Tokens.V1.Space.xs) {
        if let reason {
          Text(reason).font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.ink2)
        }
        Spacer()
        if let retry { Button("重试", action: retry).buttonStyle(.v1Outline) }
        Button("取消", action: cancel)
          .buttonStyle(.v1Outline)
          .keyboardShortcut(.cancelAction)
          .focused($cancelFocused)
          .runtimeAccessibilityIdentifier("\(identifier).cancel")
        if retry == nil {
          confirm.buttonStyle(.v1Primary).disabled(!canMerge)
        }
      }
    }
    .onAppear { cancelFocused = true }
  }

  private func nameOption(_ name: String, firstOption: Bool) -> some View {
    ChoiceButton(name, selected: useFirst == firstOption) { useFirst = firstOption }
      .runtimeAccessibilityIdentifier("\(identifier).name.\(firstOption ? "first" : "second")")
  }

  private var confirm: some View {
    Button("合成一条") { merge(useFirst) }
      .runtimeAccessibilityIdentifier("\(identifier).confirm")
  }
}
