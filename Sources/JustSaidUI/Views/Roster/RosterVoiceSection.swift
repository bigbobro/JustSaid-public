import JustSaidCore
import SwiftUI

/// 详情里的「声音」：原来「声纹管理」里对一个人能做的都在这里。本人能登记，别人只能从会议里记住。
struct RosterVoiceSection: View {
  @Bindable var model: RosterPageModel
  @ObservedObject var manager: LocalModelAssetManager
  let isRecording: Bool
  let row: RosterRow
  @State private var showsMeetings = false

  private var dependencies: VoiceprintTrialDependencies { model.dependencies }
  private var profile: VoiceprintProfile? { model.voices.first { $0.id == row.id } }

  private var models: LocalModelCapabilitySnapshot? {
    #if DEBUG
      if let injected = dependencies.modelSnapshot { return injected }
    #endif
    return manager.snapshot(forCapabilityID: LocalModelKnownIDs.voiceprint)
  }

  private var isModelReady: Bool { models?.isReady == true }

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      HStack(spacing: Tokens.V1.Space.xs) {
        Text("声音").font(Tokens.V1.Text.strong.font).foregroundStyle(Tokens.V1.Color.ink)
        RecapTypeTag(label: "实验")
      }
      if model.pendingRecovery {
        if model.blockedField != .voice { text("上次合成两个人没存完，现在还不能做这一步。", warns: true) }
      } else if model.voicesDamaged {
        text("声音档案坏了，见上面的提示。", warns: true).runtimeAccessibilityIdentifier("roster.voice.damaged")
      } else {
        status
        if let models, !models.isReady, models.status != .checking {
          VStack(alignment: .leading, spacing: 0) {
            text("声纹模型没装好，下载后才能登记和识别。", warns: true)
              .runtimeAccessibilityIdentifier("voiceprint.model-missing")
            link("去本机模型 ›", identifier: "roster.voice.to-models") { model.showSettings(.providers) }
          }
        }
        if showsMeetings, let profile { meetings(profile) }
        if row.isMe { enrollment } else if profile != nil { HStack(spacing: Tokens.V1.Space.xs) { actions } }
      }
      RosterFailure(model: model, field: .voice)
    }
    .runtimeAccessibilityIdentifier("roster.voice.\(row.voice)")
  }

  private func text(_ text: String, warns: Bool = false) -> some View {
    Text(text)
      .font(Tokens.V1.Text.meta.font).foregroundStyle(warns ? Tokens.V1.Color.warn : Tokens.V1.Color.ink3)
      .fixedSize(horizontal: false, vertical: true)
  }

  private func link(_ title: String, identifier: String, action: @escaping () -> Void) -> some View {
    Button(title, action: action)
      .buttonStyle(.textAction).font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.accent)
      .runtimeAccessibilityIdentifier(identifier)
  }

  // MARK: 现在怎样

  private var sources: [VoiceprintMeeting] { profile?.meetings.filter { $0.track != .reading } ?? [] }

  @ViewBuilder private var status: some View {
    HStack(spacing: Tokens.V1.Space.s2xs) {
      switch row.voice {
      case .none:
        text(row.isMe ? "还没登记。" : "还没记住。在一场会的「发言人核对」里勾选「记住此人的声音」。")
      case .unknown: EmptyView()
      case .deleting: text("声音没删完。", warns: true)
      case .outdated:
        text(
          row.isMe
            ? "你的声音是旧版本登记的，需要重新登记。" : "这个人的声音是旧版本记的，已经认不出来。先忘记声音，再到一场会的「发言人核对」里重新勾选「记住此人的声音」。",
          warns: true)
      case .insufficient:
        text(
          row.isMe
            ? "现在没有可用的声音，要重新登记。" : "现在没有可用的声音，认不出这个人。在一场会的「发言人核对」里重新勾选「记住此人的声音」。",
          warns: true)
      case .enrolled, .paused:
        let state = row.voice == .paused ? "已暂停识别" : row.isMe ? "已登记" : "已记住"
        text(sources.isEmpty ? state : "\(state)，来自 \(sources.count) 场会")
      }
      if !sources.isEmpty, row.voice != .deleting, row.voice != .outdated {
        link(showsMeetings ? "收起" : "查看 ›", identifier: "roster.voice.meetings") { showsMeetings.toggle() }
      }
    }
    .foregroundStyle(Tokens.V1.Color.ink2)
  }

  private func meetings(_ profile: VoiceprintProfile) -> some View {
    VStack(spacing: 0) {
      ForEach(sources.sorted { $0.date > $1.date }, id: \.meetingID) { meeting in
        HStack(spacing: Tokens.V1.Space.xs) {
          VStack(alignment: .leading, spacing: 0) {
            if let title = model.meetingTitle(meeting.meetingID) {
              Text(title).font(Tokens.V1.Text.label.font).foregroundStyle(Tokens.V1.Color.ink)
                .lineLimit(1).truncationMode(.tail).help(title)
            }
            Text(ChineseDateText.dayAndTime(meeting.date))
              .font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.ink3)
          }
          Spacer(minLength: 0)
          Button("移除") { model.removeMeeting(meeting.meetingID, from: row) }
            .buttonStyle(.v1Quiet.height(Tokens.V1.Size.controlSm))
            .disabled(model.isBusy)
            .runtimeAccessibilityIdentifier("roster.voice.remove.\(meeting.meetingID)")
        }
        .padding(.vertical, Tokens.V1.Space.s2xs)
      }
    }
  }

  // MARK: 能做什么

  private var enrollment: some View {
    var view = VoiceprintTrialEnrollmentView(
      manager: manager, isRecording: isRecording, devices: dependencies.devices(), store: dependencies.store,
      makeReading: dependencies.makeReading, makeExtractor: dependencies.makeExtractor)
    view.isEnrolled = profile != nil
    view.modelReady = isModelReady
    view.isReading = $model.isReading
    view.actions = profile == nil ? nil : AnyView(actions)
    #if DEBUG
      view.verificationMenu = dependencies.verificationMenu
    #endif
    return view.disabled(row.voice == .deleting && model.isBusy)
  }

  @ViewBuilder private var actions: some View {
    Group {
      if row.voice == .deleting {
        Button("重试删除") { model.forgetVoice(row) }
          .buttonStyle(.v1Outline)
          .runtimeAccessibilityIdentifier("roster.voice.retry")
      } else {
        if row.voice == .enrolled || row.voice == .paused {
          Button(row.voice == .paused ? "恢复识别" : "暂停识别") { model.editVoice(row, .enabled(row.voice == .paused)) }
            .buttonStyle(.v1Outline)
            .runtimeAccessibilityIdentifier("roster.voice.enabled")
        }
        Button("忘记声音…") { model.forgetting = row }
          .buttonStyle(.v1DestructiveText)
          // 左边没有按钮时，字和上面的说明左缘对齐。
          .padding(.leading, (row.voice == .insufficient || row.voice == .outdated) && !row.isMe ? -Tokens.V1.Space.sm : 0)
          .runtimeAccessibilityIdentifier("roster.voice.forget")
      }
    }
    .fixedSize()
    .disabled(model.isBusy)
  }
}
