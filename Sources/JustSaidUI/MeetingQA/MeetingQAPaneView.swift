import JustSaidCore
import SwiftUI

/// 右栏页签。默认「记录」,之后记住上次用的。
enum MeetingQASidebarTab: String {
  case records
  case qa
  case focus
}

/// 驾驶舱交给问答的东西。nil = 这处不出问答(验证夹具、非会中)。
struct MeetingQAHost {
  let settings: ProviderSettingsStore
  let meetingDirectory: URL?
  /// 此刻的会议时刻(扣掉睡眠暂停);nil = 不在会中。提问时现取。
  let meetingElapsed: () -> TimeInterval?
  let onOpenMeeting: (URL) -> Void
  var focusSource: (() -> MeetingFocusSource?)? = nil
  /// 会中页正摆在用户面前。去设置时它只是藏起来,回来要重查一次配置。
  var isShown = true
}

/// 右栏整栏页签「记录 / 问答 / 视角」。「记录」就是原来的替你记与补充记录,原样传进来。
/// 规格见设计系统 README「会中问答」;上线后的样子以真实截图为准。
struct MeetingQASidebar<Records: View>: View {
  let host: MeetingQAHost
  let excludedRanges: [ExcludedRange]?
  let segments: [TranscriptSegment]
  let topics: [SummaryTopic]
  let actionItemCount: Int
  let onJumpToTranscript: (TimeInterval) -> Void
  @ViewBuilder let records: () -> Records

  @ObservedObject private var controller: MeetingQAController
  @ObservedObject private var focus: MeetingFocusController
  @ObservedObject private var settings: ProviderSettingsStore
  @State private var editor: FocusEditorRequest?
  @AppStorage(MeetingQASettings.sidebarTabDefaultsKey) private var tabRaw =
    MeetingQASidebarTab.records.rawValue
  /// 问答页期间替你记变多就亮,切回「记录」清掉。
  @State private var hasNewRecords = false
  @State private var seenActionItemCount = 0

  init(
    host: MeetingQAHost, segments: [TranscriptSegment], topics: [SummaryTopic],
    excludedRanges: [ExcludedRange]? = nil,
    actionItemCount: Int, onJumpToTranscript: @escaping (TimeInterval) -> Void,
    @ViewBuilder records: @escaping () -> Records
  ) {
    self.host = host
    self.excludedRanges = excludedRanges
    self.segments = segments
    self.topics = topics
    self.actionItemCount = actionItemCount
    self.onJumpToTranscript = onJumpToTranscript
    self.records = records
    let owner = MeetingQAControllerRegistry.shared.controller(for: host.meetingDirectory)
    _controller = ObservedObject(wrappedValue: owner)
    _focus = ObservedObject(wrappedValue: owner.focus)
    _settings = ObservedObject(wrappedValue: host.settings)
  }

  private var tab: MeetingQASidebarTab { MeetingQASidebarTab(rawValue: tabRaw) ?? .records }

  var body: some View {
    VStack(spacing: 0) {
      tabRow
      switch tab {
      case .records:
        records()
      case .qa:
        MeetingQAPaneView(
          controller: controller,
          snapshot: snapshot,
          host: host,
          onJumpToTranscript: onJumpToTranscript,
          onOpenRecords: { tabRaw = MeetingQASidebarTab.records.rawValue },
          offer: offer)
      case .focus:
        MeetingFocusPane(
          controller: focus, missingSetup: controller.missingSetup,
          paths: host.meetingDirectory.map(MeetingPaths.init(directory:)),
          onJump: onJumpToTranscript,
          edit: { editor = $0 })
      }
    }
    .sheet(item: $editor) { request in
      MeetingFocusEditor(request: request, topics: topics, controller: focus) {
        tabRaw = MeetingQASidebarTab.focus.rawValue
      }
    }
    .task(id: setupKey) {
      guard host.isShown, tab != .records else { return }
      await controller.refreshSetup(settings: settings)
    }
    .onChange(of: host.focusSource?()?.meetingID, initial: true) { _, _ in
      focus.attach(host, owner: controller)
    }
    .onChange(of: excludedRanges, initial: true) { _, ranges in
      if ranges != nil { focus.refreshExclusions(for: host) }
    }
    .onAppear {
      seenActionItemCount = actionItemCount
      MeetingQAControllerRegistry.shared.consumePendingFocus(into: controller)
    }
    .onChange(of: actionItemCount) { _, count in
      if tab != .records, count > seenActionItemCount { hasNewRecords = true }
      if tab == .records { seenActionItemCount = count }
    }
    .onChange(of: tabRaw) { _, _ in
      if tab == .records {
        hasNewRecords = false
        seenActionItemCount = actionItemCount
      }
    }
    .runtimeAccessibilityIdentifier("dashboard.meeting-qa.sidebar")
  }

  /// 变了就重查配置:页面出现、从设置回来、问答的渠道或密钥改了、视角更新失败。
  private struct SetupKey: Equatable {
    let meeting: URL?
    let shown: Bool
    let tab: MeetingQASidebarTab
    let selection: RoleChannelSelection?
    let channel: ProviderChannel?
    let secrets: Int
    let account: ChatGPTAccountState?
    let focusFailed: Bool
  }

  private var setupKey: SetupKey {
    let selection = settings.selection(for: .meetingQA)
    let channel = selection.flatMap { settings.configuration.channel(id: $0.channelID) }
    return SetupKey(
      meeting: host.meetingDirectory, shown: host.isShown, tab: tab, selection: selection, channel: channel,
      secrets: settings.secretRevision,
      account: channel.flatMap { settings.chatGPTPlan?.snapshots[$0.id]?.state },
      focusFailed: focus.message == MeetingFocusController.updateFailed)
  }

  @Environment(\.liveSpeakerLabels) private var speakerLabels

  private var snapshot: () -> MeetingQASnapshot {
    let labels = speakerLabels
    let segments = segments
    let topics = topics
    let host = host
    return {
      MeetingQASnapshot(
        segments: segments, topics: topics, meetingDirectory: host.meetingDirectory,
        meetingElapsed: host.meetingElapsed(), speakerLabels: labels)
    }
  }

  private func offer(_ question: String) {
    if let item = focus.existing(question) {
      focus.selectedID = item.id
      tabRaw = MeetingQASidebarTab.focus.rawValue
    } else if controller.missingSetup != nil {
      // 现在加不了,过去看原因。
      tabRaw = MeetingQASidebarTab.focus.rawValue
    } else {
      editor = FocusEditorRequest(draft: question)
    }
  }

  private var tabRow: some View {
    V1SegmentedPicker(
      "会中记录、问答与视角", selection: Binding(get: { tab }, set: { tabRaw = $0.rawValue }),
      options: [
        .init(.records, hasNewRecords ? "记录 •" : "记录"),
        .init(.qa, "问答"),
        .init(.focus, focus.unseen.isEmpty ? "视角" : "视角 •"),
      ], fills: true,
      optionIdentifier: { "dashboard.meeting-qa.tab.\($0.rawValue)" },
      optionHelp: { value in
        if value == .records && hasNewRecords { return "记录有新内容" }
        if value == .focus && !focus.unseen.isEmpty { return "视角有新进展" }
        return nil
      })
    .padding(.horizontal, Tokens.V1.Space.md)
    .padding(.top, Tokens.V1.Space.sm)
  }
}

/// 问答页:线程(问题靠右的气泡、回答左侧通栏)+ 底部输入框。
struct MeetingQAPaneView: View {
  @Environment(\.liveReferenceNames) private var names
  @ObservedObject var controller: MeetingQAController
  let snapshot: () -> MeetingQASnapshot
  let host: MeetingQAHost
  let onJumpToTranscript: (TimeInterval) -> Void
  let onOpenRecords: () -> Void

  let offer: (String) -> Void
  @FocusState private var inputFocused: Bool
  @Environment(\.textScale) private var textScale
  @Environment(\.meetingClockUsesHours) private var usesHours
  @State private var followsLatest = true

  private var bodySize: CGFloat { textScale.size(Tokens.V1.Text.body.size) }

  /// 预置问题,文字照 `docs/features/meeting-qa/prd.md` §4 逐字。点了直接发。
  static let presets = ["刚才 5 分钟说了什么？", "到现在定了哪几件事？", "还有哪些事没定、有分歧？"]
  /// 只在这一问会带上历史纪要时出现。
  static let pastMeetingPreset = "上次会留了哪些事没了结？"

  private var presets: [String] {
    Self.presets + (controller.hasPastMinutes ? [Self.pastMeetingPreset] : [])
  }

  var body: some View {
    VStack(spacing: 0) {
      if controller.items.isEmpty {
        ScrollView { emptyState }
      } else {
        thread
      }
      composer
    }
    .focusedOnAppear($inputFocused, when: controller.focusToken > 0)
    .onChange(of: controller.focusToken) { _, _ in inputFocused = true }
    // 问答页出现、开始有转写、话题变多、每问一次时重新判断有没有历史纪要可带。
    .task(id: pastMinutesRefreshKey) { await controller.refreshPastMinutes(snapshot: snapshot()) }
  }

  private var pastMinutesRefreshKey: [String] {
    let current = snapshot()
    return [
      current.meetingDirectory?.path ?? "", String(current.segments.isEmpty),
      String(current.topics.count), String(controller.items.count),
    ]
  }

  private var emptyState: some View {
    Text("根据这场会、补充记录、同项目之前的会和通用知识回答。说「搜一下」才联网。")
      .readingText(size: bodySize)
      .foregroundStyle(Tokens.V1.Color.ink2)
      .fixedSize(horizontal: false, vertical: true)
      .padding(Tokens.V1.Space.md)
      .frame(maxWidth: .infinity, alignment: .topLeading)
  }

  private var thread: some View {
    ScrollViewReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: Tokens.V1.Space.md) {
          ForEach(controller.items) { item in
            switch item {
            case .turn(let turn):
              turnView(turn).id(turn.id)
            case .divider(let id):
              divider.id(id)
            }
          }
        }
        .padding(.horizontal, Tokens.V1.Space.md)
        .padding(.vertical, Tokens.V1.Space.md)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .defaultScrollAnchor(.bottom, for: .initialOffset)
      .defaultScrollAnchor(.topLeading, for: .alignment)
      // 用户向上翻时让他读完旧回答。回到底部或发起新问题才恢复跟随。
      .onScrollPhaseChange { _, phase, context in
        if phase == .interacting {
          followsLatest = false
        } else if phase == .idle {
          let geometry = context.geometry
          followsLatest = geometry.visibleRect.maxY >= geometry.contentSize.height - Tokens.V1.Space.xs
        }
      }
      .onChange(of: controller.items) { old, items in
        guard let last = items.last else { return }
        if last.id != old.last?.id { followsLatest = true }
        if followsLatest { proxy.scrollTo(last.id, anchor: .bottom) }
      }
      .accessibilityLabel("本场问答")
      .runtimeAccessibilityIdentifier("dashboard.meeting-qa.thread")
    }
  }

  private var divider: some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
      Text("新问题")
        .font(Tokens.V1.Text.micro.font)
        .foregroundStyle(Tokens.V1.Color.ink3)
        .fixedSize()
      Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
    }
  }

  private func turnView(_ turn: MeetingQATurn) -> some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      question(turn)
      answer(turn)
    }
  }

  private func question(_ turn: MeetingQATurn) -> some View {
    HStack(spacing: 0) {
      Spacer(minLength: 0)
      VStack(alignment: .trailing, spacing: Tokens.V1.Space.s3xs) {
        Text(turn.question)
          .readingText(size: bodySize)
          .foregroundStyle(Tokens.V1.Color.ink)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.horizontal, Tokens.V1.Space.sm)
          .padding(.vertical, Tokens.V1.Space.s2xs)
          .background(
            UnevenRoundedRectangle(
              topLeadingRadius: Tokens.V1.Radius.lg, bottomLeadingRadius: Tokens.V1.Radius.lg,
              bottomTrailingRadius: Tokens.V1.Radius.xs, topTrailingRadius: Tokens.V1.Radius.lg
            )
            .fill(Tokens.V1.Color.paper3))
        Text(MeetingClock.label(seconds: turn.askedAt, usesHours: usesHours))
          .font(Tokens.V1.Text.timecode.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
      }
      // 气泡最宽为栏内宽的 84%。
      .containerRelativeFrame(.horizontal, alignment: .trailing) { width, _ in width * 0.84 }
    }
  }

  @ViewBuilder
  private func answer(_ turn: MeetingQATurn) -> some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      if let notice = webFallbackNotice(turn) {
        Text(notice)
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
          .fixedSize(horizontal: false, vertical: true)
          .runtimeAccessibilityIdentifier(
            "dashboard.meeting-qa.web.notice.\(turn.id)", probeLabel: notice)
      }
      answerContent(turn)
    }
  }

  private func webFallbackNotice(_ turn: MeetingQATurn) -> String? {
    if case .failed = turn.state { return nil }
    switch turn.webSearch {
    case .fallback(.unsupported): return "这个模型不能联网，下面按已有知识回答。"
    case .fallback(.rejected): return "模型服务没开联网，下面按已有知识回答。"
    case .fallback(.timedOut): return "联网太久没结果，下面按已有知识回答。"
    case .fallback(.off): return "联网已关，下面按已有知识回答。"
    default: return nil
    }
  }

  @ViewBuilder
  private func answerContent(_ turn: MeetingQATurn) -> some View {
    switch turn.state {
    case .answering(let partial):
      // 流式写出时末尾一枚墨青块形光标(与纪要生成中的光标同一写法)。
      let waitingForWeb = partial.isEmpty && turn.webSearch == .attached
      let text = waitingForWeb ? "正在联网查…" : partial
      (Text(text) + Text("▌").foregroundStyle(Tokens.V1.Color.accent))
        .readingText(size: bodySize)
        .foregroundStyle(waitingForWeb || partial.hasPrefix("会里没提到")
          ? Tokens.V1.Color.ink3 : Tokens.V1.Color.ink)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel(text.isEmpty ? "正在回答" : text)
        .runtimeAccessibilityIdentifier(
          "dashboard.meeting-qa.answering.\(turn.id)", probeLabel: text)
    case .answered(let answer):
      VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
        if answer.citationMarks.isEmpty || answer.body.isEmpty {
          answerText(answer.body.isEmpty ? "模型没有给出正文" : answer.displayText(answer.body, names: names))
        } else {
          // 整段写完才画角标；流式写出时走上面的 `.answering`，不带角标。
          MeetingQACitedText(
            answer: answer, dimmed: answer.body.hasPrefix("会里没提到"),
            identifier: "dashboard.meeting-qa.answer.\(turn.id)")
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        if !answer.sources.isEmpty {
          sourceChips(answer.sources, answer: answer, turnID: turn.id)
        }
        Button {
          offer(turn.question)
        } label: {
          Label(controller.focus.existing(turn.question) == nil ? "设为视角" : "查看视角", systemImage: "scope")
            .font(Tokens.V1.Text.meta.font)
            .foregroundStyle(Tokens.V1.Color.accent)
        }
        .buttonStyle(.plain)
        .frame(minHeight: Tokens.V1.Size.controlSm)
        .runtimeAccessibilityIdentifier("dashboard.meeting-qa.focus.\(turn.id)")
      }
    case .failed(let advice, let message):
      VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
        if let advice {
          LLMRecoveryNotice(
            advice: advice,
            paths: host.meetingDirectory.map(MeetingPaths.init(directory:)),
            affectedArea: "这一问没有答完")
        } else {
          Text(message)
            .font(Tokens.V1.Text.meta.font)
            .foregroundStyle(Tokens.V1.Color.warn)
            .fixedSize(horizontal: false, vertical: true)
        }
        Button("重试") {
          controller.retry(turnID: turn.id, snapshot: snapshot(), settings: host.settings)
        }
        .buttonStyle(.v1Outline.height(Tokens.V1.Size.controlSm))
        .disabled(controller.isAnswering)
        .runtimeAccessibilityIdentifier("dashboard.meeting-qa.retry")
      }
    }
  }

  private func answerText(_ text: String) -> some View {
    let isMiss = text.hasPrefix("会里没提到")
    return Text(text)
      .readingText(size: bodySize)
      .foregroundStyle(isMiss ? Tokens.V1.Color.ink3 : Tokens.V1.Color.ink)
      .textSelection(.enabled)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func sourceChips(
    _ sources: [MeetingQASource], answer: MeetingQAAnswer, turnID: UUID
  ) -> some View {
    // 胶囊不折行;放不下时整行换到下一行由 ViewThatFits 退成竖排。
    ViewThatFits(in: .horizontal) {
      HStack(spacing: Tokens.V1.Space.s2xs) { chips(sources, answer: answer, turnID: turnID) }
      VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
        chips(sources, answer: answer, turnID: turnID)
      }
    }
  }

  @ViewBuilder
  private func chips(_ sources: [MeetingQASource], answer: MeetingQAAnswer, turnID: UUID)
    -> some View
  {
    ForEach(Array(sources.enumerated()), id: \.element) { index, source in
      switch source {
      case .thisMeeting(let seconds):
        Button {
          onJumpToTranscript(seconds)
        } label: {
          HStack(spacing: Tokens.V1.Space.s2xs) {
            Text("本场")
            Text(MeetingClock.label(seconds: seconds, usesHours: usesHours)).font(Tokens.V1.Text.timecode.font)
          }
          // 能跳的时间写成墨青文字；浅墨青底只留给点名。
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.accent)
          .lineLimit(1)
          .padding(.vertical, Tokens.V1.Space.s3xs)
          .padding(.trailing, Tokens.V1.Space.xs)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("跳到转写原话")
      case .pastMeeting(let meeting):
        Button {
          host.onOpenMeeting(meeting.directory)
        } label: {
          Text("\(Self.dayLabel(meeting.startedAt)) \(meeting.title)")
            .truncationMode(.tail)
            .modifier(
              MeetingQAChip(background: Tokens.V1.Color.paper3, foreground: Tokens.V1.Color.ink2))
        }
        .buttonStyle(.plain)
        .help("打开这场会")
      case .notes:
        // 回到「记录」,不跳转写:它不是会上原话。
        Button(action: onOpenRecords) {
          Text("补充记录")
            .modifier(
              MeetingQAChip(background: Tokens.V1.Color.paper3, foreground: Tokens.V1.Color.ink2))
        }
        .buttonStyle(.plain)
        .help("打开「记录」")
        .runtimeAccessibilityIdentifier(
          "dashboard.meeting-qa.notes.source.\(turnID)", probeLabel: "补充记录")
      case .generalKnowledge:
        // 中性胶囊,同历史会议:它不是要你处理的警示(ui-polish A-19)。
        Text("通用知识")
          .modifier(
            MeetingQAChip(background: Tokens.V1.Color.paper3, foreground: Tokens.V1.Color.ink2))
          .help("这一条不是会上说的")
      case .web(let citation):
        webChip(
          citation, number: citation.flatMap(answer.number(of:)),
          identifier: "dashboard.meeting-qa.web.source.\(turnID).\(index)")
      }
    }
  }

  @ViewBuilder
  private func webChip(_ citation: LLMWebCitation?, number: Int?, identifier: String) -> some View {
    let style = MeetingQAChip(background: Tokens.V1.Color.paper3, foreground: Tokens.V1.Color.ink2)
    let siteName = citation?.siteName?.trimmingCharacters(in: .whitespacesAndNewlines)
    let domain = citation?.url.host(percentEncoded: false).map { host in
      host.lowercased().hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
    let label = siteName.flatMap { $0.isEmpty ? nil : $0 } ?? domain ?? "网上"
    if let citation {
      // 站点名前是编号，和正文角标同号（prd §3.9 W2）。
      let spoken = number.map { "\($0) \(label)" } ?? label
      Link(destination: citation.url) {
        HStack(spacing: Tokens.V1.Space.s2xs) {
          if let number { Text("\(number)").fontWeight(.semibold) }
          Text(label)
        }
        .modifier(style)
      }
      .buttonStyle(.plain)
      .help(citation.title)
      .accessibilityLabel(spoken)
      .runtimeAccessibilityIdentifier(identifier, probeLabel: spoken)
    } else {
      Text(label).modifier(style).runtimeAccessibilityIdentifier(identifier, probeLabel: label)
    }
  }

  private static func dayLabel(_ date: Date) -> String {
    let parts = Calendar.current.dateComponents([.month, .day], from: date)
    return "\(parts.month ?? 0) 月 \(parts.day ?? 0) 日"
  }

  private var suggestionsHeader: some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      Text("建议提问")
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.ink3)
      Spacer(minLength: 0)
      if controller.hasTurns {
        Button {
          controller.reset(snapshot: snapshot())
        } label: {
          Label("新问题", systemImage: "square.and.pencil")
        }
        .buttonStyle(.v1Quiet.height(Tokens.V1.Size.controlSm))
        .disabled(controller.isAnswering)
        .help("之后的提问不再带上前面的问答")
        .runtimeAccessibilityIdentifier("dashboard.meeting-qa.reset")
      }
    }
    .frame(minHeight: Tokens.V1.Size.controlSm)
  }

  @ViewBuilder
  private var presetButtons: some View {
    ForEach(Array(presets.enumerated()), id: \.element) { index, preset in
      Button {
        controller.ask(preset, snapshot: snapshot(), settings: host.settings)
      } label: {
        MeetingQAPresetLabel(text: preset)
      }
      .buttonStyle(V1PlainButtonStyle())
      // 和输入框回车同一条规则:一问答完才能接着问。
      .disabled(controller.isAnswering)
      .runtimeAccessibilityIdentifier("dashboard.meeting-qa.preset.\(index)")
    }
  }

  private var composer: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      if let missing = controller.missingSetup {
        LLMRecoveryNotice(
          advice: missing, paths: host.meetingDirectory.map(MeetingPaths.init(directory:)),
          affectedArea: "还不能提问")
      } else {
        suggestionsHeader
        ScrollView {
          VStack(alignment: .leading, spacing: 0) { presetButtons }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: Tokens.V1.Size.controlSm * CGFloat(presets.count))
        .fixedSize(horizontal: false, vertical: true)
      }
      input.padding(.top, Tokens.V1.Space.s2xs)
    }
    .padding(.horizontal, Tokens.V1.Space.md)
    .padding(.top, Tokens.V1.Space.xs)
    .padding(.bottom, Tokens.V1.Space.md)
    .overlay(alignment: .top) {
      Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
    }
  }

  private func submitDraft() {
    controller.submitDraft(snapshot: snapshot(), settings: host.settings)
  }

  private var input: some View {
    let enabled = controller.canAsk
      && !controller.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    return HStack(alignment: .bottom, spacing: Tokens.V1.Space.s2xs) {
      TextField(
        "问这场会，或同项目之前的会", text: $controller.draft,
        prompt: Text("问这场会").foregroundColor(Tokens.V1.Color.ink3),
        axis: .vertical
      )
      .textFieldStyle(.plain)
      .font(.system(size: bodySize))
      .foregroundStyle(Tokens.V1.Color.content)
      .lineLimit(1...4)
      .frame(maxWidth: .infinity, minHeight: Tokens.V1.Size.controlSm, alignment: .leading)
      .focused($inputFocused)
      .onSubmit(submitDraft)
      .help(controller.isAnswering ? "这一问答完后才能接着问" : "回车提问")
      .accessibilityLabel("问这场会，或同项目之前的会")
      .runtimeAccessibilityIdentifier("dashboard.meeting-qa.input")
      V1SubmitButton(title: "发送问题", enabled: enabled, action: submitDraft)
        .runtimeAccessibilityIdentifier("dashboard.meeting-qa.submit")
    }
    .padding(.leading, Tokens.V1.Space.sm)
    .padding([.vertical, .trailing], Tokens.V1.Space.xs)
    .modifier(V1FormSurface(focused: inputFocused))
  }
}

private struct MeetingQAPresetLabel: View {
  let text: String
  @Environment(\.isEnabled) private var isEnabled
  @State private var hovering = false

  var body: some View {
    Text(text)
      .font(Tokens.V1.Text.label.font)
      .underline(hovering && isEnabled)
      .fixedSize(horizontal: false, vertical: true)
      .foregroundStyle(.control(Tokens.V1.Color.accent))
    .frame(maxWidth: .infinity, minHeight: Tokens.V1.Size.controlSm, alignment: .leading)
    .contentShape(Rectangle())
    .onHover { hovering = $0 }
    .accessibilityLabel(text)
  }
}

/// 来源胶囊:`radius-pill`、`type-micro`、不折行;颜色只表示来源。
private struct MeetingQAChip: ViewModifier {
  let background: Color
  let foreground: Color

  func body(content: Content) -> some View {
    content
      .font(Tokens.V1.Text.micro.font)
      .foregroundStyle(foreground)
      .lineLimit(1)
      .padding(.horizontal, Tokens.V1.Space.xs)
      .padding(.vertical, Tokens.V1.Space.s3xs)
      .background(Capsule().fill(background))
  }
}
