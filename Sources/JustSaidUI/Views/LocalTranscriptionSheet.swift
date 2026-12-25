import JustSaidCore
import SwiftUI

struct LocalTranscriptionPrompt: Identifiable {
  let id = UUID()
  var confirmation: LocalOfflineConfirmation
  let paths: MeetingPaths
  let hasMinutes: Bool
  let speakersEnabled: Bool
  let speakersReady: Bool
  var updated = false

  fileprivate var severalUnavailable: String? {
    if !speakersEnabled { return "要先在设置里打开「区分发言人」。" }
    if !speakersReady { return "「区分发言人」的模型还没装好。" }
    return nil
  }

  fileprivate var clearedItems: String {
    var items: [String] = []
    if confirmation.names > 0 { items.append("\(confirmation.names) 个昵称") }
    if confirmation.corrections > 0 { items.append("\(confirmation.corrections) 处更正") }
    if confirmation.exclusions > 0 { items.append("\(confirmation.exclusions) 个排除的人") }
    return items.joined(separator: "、")
  }
}

struct LocalTranscriptionSheet: View {
  let prompt: LocalTranscriptionPrompt
  let onCancel: () -> Void
  let onStart: (MicrophoneSpeakers) -> Void
  let onSettings: () -> Void
  @State private var choice: MicrophoneSpeakers

  init(
    prompt: LocalTranscriptionPrompt, onCancel: @escaping () -> Void,
    onStart: @escaping (MicrophoneSpeakers) -> Void, onSettings: @escaping () -> Void
  ) {
    self.prompt = prompt
    self.onCancel = onCancel
    self.onStart = onStart
    self.onSettings = onSettings
    let several = prompt.confirmation.lostSystemAudio || prompt.confirmation.preferred == .several
    _choice = State(initialValue: several ? .several : .onlyMe)
  }

  private var selection: MicrophoneSpeakers? {
    switch choice {
    case .onlyMe: prompt.confirmation.lostSystemAudio ? nil : .onlyMe
    case .several: prompt.severalUnavailable == nil ? .several : nil
    }
  }

  private var replacing: Bool { prompt.confirmation.source != .noTranscript }

  var body: some View {
    let cleared = prompt.clearedItems
    ChoiceSheet(title: prompt.confirmation.source == .localOffline ? "重新本机转写" : "本机转写") {
      if prompt.updated {
        Text("这场会刚有变化，数目已经更新，请再看一遍。")
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.warn)
      }
      VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
        VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
          Text("你这边有几个人说话？")
            .font(Tokens.V1.Text.meta.font.weight(.medium))
            .foregroundStyle(Tokens.V1.Color.ink2)
          Text("线上的对方不算。")
            .font(Tokens.V1.Text.meta.font)
            .foregroundStyle(Tokens.V1.Color.ink3)
        }
        option(
          .onlyMe, title: "只有我", detail: "麦克风里的话都写成「我」。",
          reason: prompt.confirmation.lostSystemAudio ? "电脑里的声音没录全，分不清哪些话是对方的。" : nil)
        option(
          .several, title: "不止我一个", detail: "分成发言人 1、2、3，转完再标出哪个是你。",
          reason: prompt.severalUnavailable)
      }
      if !cleared.isEmpty {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
          Image(systemName: "exclamationmark.triangle").accessibilityHidden(true)
          let replacement = replacing ? "会替换现有转写。" : ""
          Text("\(replacement)你填的 \(cleared)会清掉，要重新填。")
        }
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.warn)
      }
      VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
        if replacing {
          Text(cleared.isEmpty ? "会替换现有转写。旧稿备份在会议文件夹里，在 App 里换不回来。" : "旧稿备份在会议文件夹里，在 App 里换不回来。")
        }
        if prompt.hasMinutes { Text("已有纪要不会自动更新。") }
        Text("录音不上传。")
      }
      .font(Tokens.V1.Text.meta.font)
      .foregroundStyle(Tokens.V1.Color.ink2)
      HStack(spacing: Tokens.V1.Space.xs) {
        if selection == nil && (!prompt.confirmation.lostSystemAudio || prompt.severalUnavailable == nil) {
          Text("先选一个。").font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.ink3)
        }
        Spacer()
        Button("取消", action: onCancel).buttonStyle(.v1Outline).keyboardShortcut(.cancelAction)
        Group {
          if cleared.isEmpty {
            start.buttonStyle(.v1Primary).keyboardShortcut(.defaultAction)
          } else {
            start.buttonStyle(.v1Outline)
          }
        }
        .disabled(selection == nil)
      }
      .padding(.top, Tokens.V1.Space.s2xs)
    }
    .foregroundStyle(Tokens.V1.Color.ink)
  }

  private var start: some View {
    Button(replacing ? "替换并转写" : "开始转写") {
      if let selection { onStart(selection) }
    }
  }

  private func option(_ value: MicrophoneSpeakers, title: String, detail: String, reason: String?) -> some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      ChoiceButton(title, selected: selection == value, expand: true) { choice = value }
        .foregroundStyle(reason == nil ? Tokens.V1.Color.ink : Tokens.V1.Color.ink3)
        .disabled(reason != nil)
        .accessibilityAddTraits(selection == value ? .isSelected : [])
      HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
        Text(reason ?? detail)
          .foregroundStyle(reason == nil ? Tokens.V1.Color.ink3 : Tokens.V1.Color.ink2)
        if value == .several, reason != nil {
          Button("去设置", action: onSettings)
            .buttonStyle(.plain)
            .foregroundStyle(Tokens.V1.Color.accent)
            .fixedSize()
        }
      }
      .font(Tokens.V1.Text.meta.font)
      .padding(.leading, Tokens.V1.Size.checkBox + Tokens.V1.Space.xs)
    }
  }
}
