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
      if model.pendingRecovery {
        heading()
        if model.blockedField != .voice { text("上次合成两个人没存完，现在还不能做这一步。", warns: true) }
      } else if model.voicesDamaged {
        heading()
        text("声音档案坏了，见上面的提示。", warns: true).runtimeAccessibilityIdentifier("roster.voice.damaged")
      } else if row.isMe {
        enrollment
      } else {
        introduction()
        if profile != nil { HStack(spacing: Tokens.V1.Space.xs) { actions } }
      }
      RosterFailure(model: model, field: .voice)
    }
    .runtimeAccessibilityIdentifier("roster.voice.\(row.voice)")
  }

  /// 只把本人的短状态放到题头。故障原因、来源场次和「查看」仍占自己的一行。
  private var inlineStatus: String? {
    guard row.isMe, sources.isEmpty else { return nil }
    switch row.voice {
    case .none: return "未登记"
    case .enrolled: return "已登记"
    case .paused: return "已暂停识别"
    default: return nil
    }
  }

  private func heading(state: String? = nil, replacement: String? = nil) -> some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      Text("声音").font(Tokens.V1.Text.heading.font).foregroundStyle(Tokens.V1.Color.readInk)
        .fixedSize().accessibilityAddTraits(.isHeader)
      RecapTypeTag(label: "实验")
      Spacer(minLength: 0)
      if let state { text(state).fixedSize() }
      if let replacement {
        Text(replacement).font(Tokens.V1.Text.meta.font.weight(.medium))
          .foregroundStyle(Tokens.V1.Color.warn).fixedSize(horizontal: false, vertical: true)
      }
    }
    .frame(minHeight: Tokens.V1.Text.heading.lineHeight)
  }

  private func introduction(replacement: String? = nil) -> some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      heading(state: inlineStatus, replacement: replacement)
      if inlineStatus == nil { status }
      if let models, !models.isReady, models.status != .checking {
        VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
          text("声纹模型没装好，下载后才能登记和识别。", warns: true)
            .runtimeAccessibilityIdentifier("voiceprint.model-missing")
          link("去本机模型 ›", identifier: "roster.voice.to-models") { model.showSettings(.providers) }
        }
      }
      if showsMeetings, let profile { meetings(profile) }
    }
  }

  private func text(_ text: String, warns: Bool = false) -> some View {
    Text(text)
      .readingText(Tokens.V1.Text.meta).foregroundStyle(warns ? Tokens.V1.Color.warn : Tokens.V1.Color.quietInk)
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
        text(row.isMe ? "还没登记。" : "还没记住")
      case .unknown: EmptyView()
      case .deleting: text("声音没删完。", warns: true)
      case .outdated:
        text(
          row.isMe
            ? "你的声音是旧版本登记的，需要重新登记。" : "需要重新记住",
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
    view.introduction = { replacement in AnyView(introduction(replacement: replacement)) }
    view.deletionInProgress = row.voice == .deleting && model.isBusy
    #if DEBUG
      view.verificationMenu = dependencies.verificationMenu
    #endif
    return view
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
