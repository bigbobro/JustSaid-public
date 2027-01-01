import JustSaidCore
import SwiftUI

private struct LiveTranscriptListeningKey: EnvironmentKey {
  static let defaultValue = false
}

extension EnvironmentValues {
  /// 会中正在收音（会话活跃且没有整场暂停）。还没有转写时只在这时写「还没识别到说话」，
  /// 没在录不出字（ui-polish A-12）。默认 false：不知道在不在录时不说在听。
  var liveTranscriptListening: Bool {
    get { self[LiveTranscriptListeningKey.self] }
    set { self[LiveTranscriptListeningKey.self] = newValue }
  }
}

/// 一份正文用于 quick/pinned；窗口只决定尺寸，不复制跳转消费者。
public struct TranscriptPaneView: View {
  private let segments: [TranscriptSegment]
  private let speakerLabels: [LiveTranscriptRowID: LiveSpeakerLabel]
  @Binding var presentation: LiveTranscriptPresentationState
  private let excludedRanges: [ExcludedRange]
  /// 本场睡眠暂停;闭合的那几条在接缝处画一条分隔行(只在界面里,实时转写文件不动)。
  private let sleepPauses: [SleepPause]
  private let onMarkChatFrom: ((TimeInterval) -> Void)?
  private let onRemoveExclusion: ((UUID) -> Void)?
  /// 标题行右端的动作，排在图钉左边。
  private let actions: AnyView?

  @Environment(\.textScale) private var textScale
  @Environment(\.liveTranscriptListening) private var isListening
  @Environment(\.meetingClockUsesHours) private var usesHours
  @Environment(\.liveColumns) private var columns
  @Environment(\.liveReferenceNames) private var referenceNames
  @State private var position = ScrollPosition(idType: LiveTranscriptRowID.self)
  @State private var visibleRows: [LiveTranscriptRowID] = []
  @State private var isUserScrolling = false

  public init(
    segments: [TranscriptSegment],
    speakerLabels: [LiveTranscriptRowID: LiveSpeakerLabel] = [:],
    presentation: Binding<LiveTranscriptPresentationState>,
    excludedRanges: [ExcludedRange] = [],
    sleepPauses: [SleepPause] = [],
    onMarkChatFrom: ((TimeInterval) -> Void)? = nil,
    onRemoveExclusion: ((UUID) -> Void)? = nil,
    actions: AnyView? = nil
  ) {
    self.segments = segments
    self.speakerLabels = speakerLabels
    _presentation = presentation
    self.excludedRanges = excludedRanges
    self.sleepPauses = sleepPauses
    self.onMarkChatFrom = onMarkChatFrom
    self.onRemoveExclusion = onRemoveExclusion
    self.actions = actions
  }

  private struct Row: Identifiable {
    let id: LiveTranscriptRowID
    let index: Int
    let segment: TranscriptSegment
    /// 同一个人连说几句只在第一句标名（ui-polish A-14）：同一路、同一个编号算同一个人，
    /// 接缝分隔行之后重新标。
    let startsSpeakerRun: Bool
  }

  private var rowIDs: [LiveTranscriptRowID] { LiveTranscriptRowID.rows(for: segments) }

  /// 一次走完全部段：行身份只算一遍，连说开头只和前一行比，整体 O(n)。原先每画一行都重算
  /// 全部行身份，长会（几千段）时每行要十来毫秒（#501 评审）。
  private func rows(seamsBefore: [Int: [String]]) -> [Row] {
    var result: [Row] = []
    result.reserveCapacity(segments.count)
    for (index, (id, segment)) in zip(rowIDs, segments).enumerated() {
      var startsRun = true
      if let previous = result.last, seamsBefore[index] == nil {
        let label = speakerLabels[id]
        let previousLabel = speakerLabels[previous.id]
        startsRun = previous.segment.source != segment.source
          || previousLabel?.number != label?.number
          || previousLabel?.isProvisional != label?.isProvisional
      }
      result.append(Row(id: id, index: index, segment: segment, startsSpeakerRun: startsRun))
    }
    return result
  }

  private enum SeamItem {
    case row(Int)
    case seam(String)
  }

  /// 接缝分隔行挂在哪一行之前(键为行序);接缝之后还没有转写的放在 `trailing`。
  private var seamPlacement: (before: [Int: [String]], trailing: [String]) {
    let items = SleepPause.insertingSeams(
      into: segments.indices.map(SeamItem.row), pauses: sleepPauses,
      time: { item in
        guard case .row(let index) = item else { return nil }
        return segments[index].t0
      },
      seam: { $0.seamText.map(SeamItem.seam) })
    var before: [Int: [String]] = [:]
    var pending: [String] = []
    for item in items {
      switch item {
      case .seam(let text):
        pending.append(text)
      case .row(let index):
        if !pending.isEmpty {
          before[index] = pending
          pending = []
        }
      }
    }
    return (before, pending)
  }

  /// 上下排时和上面的小结同一左缘；单独一列时离分隔线近一些。
  private var inset: CGFloat { columns.splits ? Tokens.V1.Space.lg : columns.summaryInset }

  private var firstVisibleRow: LiveTranscriptRowID? {
    rowIDs.first { visibleRows.contains($0) }
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: Tokens.V1.Space.sm) {
        TranscriptToggleButton(presentation: $presentation)
          .fixedSize()
        if !presentation.isFollowing {
          Button { presentation.returnToLatest() } label: {
            Label(latestLabel, systemImage: "arrow.down")
          }
          .buttonStyle(.v1Outline.height(Tokens.V1.Size.controlSm))
          .fixedSize()
          .runtimeAccessibilityIdentifier("transcript.live.latest")
        }
        Spacer(minLength: 0)
        actions
        // 单独一列时通高，没有可固定的高度。
        if !columns.splits {
          Button {
            presentation.rememberReadingAnchor(firstVisibleRow)
            presentation.togglePin()
          } label: {
            Image(systemName: presentation.mode == .pinned ? "pin.fill" : "pin")
              .foregroundStyle(presentation.mode == .pinned ? Tokens.V1.Color.accent : Tokens.V1.Color.ink2)
              .padding(Tokens.V1.Space.xs)
              .contentShape(Rectangle())
          }
          .buttonStyle(.iconHover)
          .help(presentation.mode == .pinned ? "取消固定" : "固定在整理区")
          .accessibilityLabel(presentation.mode == .pinned ? "取消固定" : "固定在整理区")
          .runtimeAccessibilityIdentifier("transcript.live.pin")
          // 图标自己的热区留白不算，右缘和转写对齐。
          .padding(.trailing, -Tokens.V1.Space.xs)
        }
      }
      .padding(.horizontal, inset)
      .frame(minHeight: Tokens.V1.Size.tabRowHeight)
      // 单独一列时标题和左边的「实时小结」差不多高。
      .padding(.top, columns.splits ? Tokens.V1.Space.md : 0)
      ScrollView {
        LazyVStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
          if segments.isEmpty {
            // 录制中还没有转写时只说一句；没在录不出字（ui-polish A-12）。
            if isListening {
              Text("还没识别到说话")
                .font(.system(size: textScale.size(Tokens.V1.Text.body.size)))
                .foregroundStyle(Tokens.V1.Color.ink3)
                .padding(.horizontal, Tokens.V1.Space.sm)
                .runtimeAccessibilityIdentifier("transcript.live.empty")
            }
          } else {
            let seams = seamPlacement
            ForEach(rows(seamsBefore: seams.before)) { row in
              let startsRun = row.startsSpeakerRun
              let confirmed = row.segment.source == .me || speakerLabels[row.id]?.isProvisional == false
              VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
                ForEach(Array((seams.before[row.index] ?? []).enumerated()), id: \.offset) {
                  SleepPauseSeamDivider(text: $0.element)
                }
                TranscriptRow(
                  segment: row.segment,
                  speakerLabel: speakerLabels[row.id],
                  showsSpeaker: startsRun,
                  fontSize: textScale.size(Tokens.V1.Text.body.size),
                  isHighlighted: presentation.highlightedRow == row.id,
                  isLatest: row.index == segments.count - 1,
                  excludedRangeID: ExclusionUI.coveringRange(
                    at: row.segment.t0, in: excludedRanges)?.id,
                  restorable: ExclusionUI.restorable(
                    quoting: row.segment.t0, in: excludedRanges, names: referenceNames),
                  onMarkChatFrom: onMarkChatFrom,
                  onRemoveExclusion: onRemoveExclusion
                )
                .background {
                  Color.clear.runtimeAccessibilityIdentifier("transcript.live.row.\(row.index)")
                }
              }
              // 只有已知的同人续句贴近。编号未知或还是暂定时，保留普通句间距。
              .padding(.top, row.index > 0 && (startsRun || !confirmed) ? Tokens.V1.Space.xs : 0)
              .id(row.id)
            }
            ForEach(Array(seams.trailing.enumerated()), id: \.offset) {
              SleepPauseSeamDivider(text: $0.element)
            }
          }
        }
        .scrollTargetLayout()
        // 行自己左右各有 12，定位时的底色伸到正文左缘外面，字仍和标题对齐。
        .padding(.horizontal, inset - Tokens.V1.Space.sm)
        .padding(.bottom, columns.splits ? Tokens.V1.Space.md : columns.isCompact ? Tokens.V1.Space.xs : Tokens.V1.Space.sm)
      }
      .scrollPosition($position)
      .onScrollTargetVisibilityChange(idType: LiveTranscriptRowID.self, threshold: 0.01) {
        visibleRows = $0
      }
      .onScrollPhaseChange { _, phase, context in
        if phase == .tracking || phase == .interacting {
          if !isUserScrolling { presentation.userScrollBegan() }
          isUserScrolling = true
        } else if phase == .idle, isUserScrolling {
          isUserScrolling = false
          if presentation.pendingJump != nil || presentation.isFollowing {
            // 手势/惯性期间的新定位或「回最新」暂缓到这里，不被旧手势的落点覆盖。
            applyScrollIntent()
          } else {
            let geometry = context.geometry
            presentation.userScrollEnded(
              anchor: firstVisibleRow,
              atBottom: geometry.contentOffset.y + geometry.containerSize.height
                >= geometry.contentSize.height - Tokens.V1.Space.lg
            )
          }
        }
      }
      .onScrollGeometryChange(for: CGSize.self) {
        $0.contentSize
      } action: { _, _ in
        if presentation.isFollowing { scrollToLatest() }
      }
      .onScrollGeometryChange(for: CGSize.self) {
        $0.containerSize
      } action: { _, _ in
        applyScrollIntent(restoringReading: true)
      }
      .onChange(of: segments) { _, _ in applyScrollIntent() }
      .onChange(of: presentation.pendingJump) { _, _ in applyScrollIntent() }
      .onChange(of: presentation.latestRequest) { _, _ in applyScrollIntent() }
      .onAppear { applyScrollIntent(restoringReading: true) }
    }
    .onFieldEscape { presentation.close() }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(Tokens.V1.Color.warmPaper)
    .runtimeAccessibilityIdentifier("transcript.live.expanded")
  }

  private var latestLabel: String {
    guard let latest = segments.last else { return "回到最新" }
    return "回到最新 \(MeetingClock.label(seconds: latest.t0, usesHours: usesHours))"
  }

  private func applyScrollIntent(restoringReading: Bool = false) {
    guard !isUserScrolling, !segments.isEmpty else { return }
    let rows = rowIDs
    if let request = presentation.pendingJump,
      let target = rows.min(by: { abs($0.t0 - request.seconds) < abs($1.t0 - request.seconds) })
    {
      position.scrollTo(id: target, anchor: .top)
      presentation.consumeJump(request, row: target)
    } else if presentation.isFollowing {
      scrollToLatest()
    } else if let anchor = presentation.readingAnchor,
      restoringReading || !rows.contains(anchor),
      let target = anchor.resolved(in: rows)
    {
      presentation.rememberReadingAnchor(target)
      position.scrollTo(id: target, anchor: .top)
    }
  }

  private func scrollToLatest() {
    guard !isUserScrolling, presentation.pendingJump == nil, !segments.isEmpty else { return }
    // 普通展开与后续增长走同一条真实滚动接线；.bottom 指向整段原文的末尾。
    position.scrollTo(edge: .bottom)
  }
}

extension TranscriptSegment {
  /// 会中行的说话人：「我」、有编号的「发言人 N」，其余「对方」。
  fileprivate func liveSpeakerName(_ label: LiveSpeakerLabel?) -> String {
    guard source == .others else { return "我" }
    return label.map { "发言人 \($0.number)" } ?? "对方"
  }

  /// 暂定编号和灰字同色，其余沿用这一路的颜色。
  fileprivate func liveSpeakerColor(_ label: LiveSpeakerLabel?) -> Color {
    if source == .me { return Tokens.V1.Color.me }
    return label?.isProvisional == true ? Tokens.V1.Color.ink3 : Tokens.V1.Color.ink2
  }
}

private struct TranscriptRow: View {
  @Environment(\.meetingClockUsesHours) private var usesHours
  @Environment(\.textScale) private var textScale
  @Environment(\.voiceprintSession) private var voiceprint
  @State private var editing = false
  /// 昵称没存上：填昵称弹层开着时写在输入框下面，弹层不关、输入保留；从「不是某某」来的
  /// 写在这一行正文下面。不再弹只有一颗「好」的系统框（ui-polish D-22）。
  @State private var saveFailed = false
  /// 是「加到名册」没成，昵称也还没存。
  @State private var addFailed = false
  @State private var isSaving = false

  private func save(_ nickname: String?, person: Roster.Person? = nil, addsToRoster: Bool = false) {
    guard let voiceprint, let number, !isSaving else { return }
    saveFailed = false
    addFailed = false
    isSaving = true
    Task {
      do {
        var person = person
        if addsToRoster, let nickname {
          addFailed = true
          person = try await RosterPeople.shared.add(nickname)
          addFailed = false
        }
        try await voiceprint.correctLiveVoiceprint(
          number: number, nickname: person?.name ?? nickname, person: person?.id)
        if let person { RosterPeople.shared.note(person.id) }
        editing = false
      } catch {
        saveFailed = true
      }
      isSaving = false
    }
  }

  /// 回车和「保存」：正好是名册里唯一一个人的名字，就算选了他。没改过字的，还是原来那个人。
  private func saveDraft() {
    let roster = RosterPeople.shared.roster
    if let candidate = candidates.first(where: { $0.id == highlighted }) {
      return save(nil, person: candidate.person)
    }
    if let number, !draft.isEmpty, draft == voiceprint?.liveVoiceprintNames[number],
      let person = voiceprint?.liveVoiceprintPerson(number).flatMap({ roster?.person($0) })
    {
      return save(nil, person: person)
    }
    if case .person(let person) = roster?.choice(for: draft, offersMe: false) { return save(nil, person: person) }
    save(draft)
  }

  /// 打开时全列，改了字才按字搜。
  private var candidates: [RosterCandidate] {
    let isEdited = draft != (number.flatMap { voiceprint?.liveVoiceprintNames[$0] } ?? "")
    return RosterPeople.shared.roster?.candidates(matching: isEdited ? draft : "", offersMe: false) ?? []
  }

  @State private var draft = ""
  @State private var highlighted: UUID?
  private var number: Int? {
    guard segment.source == .others, speakerLabel?.isProvisional == false,
      excludedRangeID == nil else { return nil }
    return speakerLabel?.number
  }
  private var displayName: String {
    number.flatMap { voiceprint?.liveVoiceprintNames[$0] } ?? segment.liveSpeakerName(speakerLabel)
  }
  let segment: TranscriptSegment
  let speakerLabel: LiveSpeakerLabel?
  /// 同一个人连说的后几句不再标名，只留时间（ui-polish A-14）。
  var showsSpeaker = true
  let fontSize: CGFloat
  let isHighlighted: Bool
  /// 最新一句只把时码换成墨青，不垫底、不加字。
  var isLatest = false
  /// 覆盖本段 t0 的排除区间 id;nil = 没被排除。
  let excludedRangeID: UUID?
  let restorable: [ExclusionUI.Restorable]
  let onMarkChatFrom: ((TimeInterval) -> Void)?
  let onRemoveExclusion: ((UUID) -> Void)?

  var body: some View {
    // 两个回调都没有时连空菜单都不挂——空 contextMenu 会把文本选中态的
    // 系统菜单也吃掉。
    if excludedRangeID != nil || onMarkChatFrom != nil || (voiceprint != nil && number != nil) {
      content.contextMenu { exclusionMenu }
        .popover(isPresented: $editing, arrowEdge: .bottom) { nicknameEditor }
    } else {
      content
    }
  }

  /// 填昵称：挂在这一行上的小弹层。保存失败时不关，输入保留，框下一行写原因。
  private var nicknameEditor: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      Text("填昵称")
        .font(Tokens.V1.Text.strong.font)
        .foregroundStyle(Tokens.V1.Color.ink)
      TextField(
        "昵称", text: $draft, prompt: Text("昵称").foregroundColor(Tokens.V1.Color.ink3)
      )
      .textFieldStyle(.plain)
      .font(Tokens.V1.Text.body.font)
      .foregroundStyle(Tokens.V1.Color.ink)
      .padding(.horizontal, Tokens.V1.Space.sm)
      .frame(minHeight: Tokens.V1.Size.control)
      .modifier(V1FormSurface())
      .onSubmit { saveDraft() }
      .onVerticalArrows { highlighted = RosterCandidateList.move(highlighted, by: $0, in: candidates.map(\.id)) }
      .onChange(of: draft) { highlighted = nil }
      .runtimeAccessibilityIdentifier("transcript.live.nickname.input")
      if !candidates.isEmpty {
        RosterCandidateList(candidates: candidates, highlighted: highlighted, identifier: "transcript.live.nickname") {
          save(nil, person: $0.person)
        }
        .disabled(isSaving)
      }
      let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
      if let number, name != voiceprint?.liveVoiceprintNames[number],
        let newcomer = RosterPeople.shared.roster?.newcomer(name, offersMe: false)
      {
        AddToRosterPrompt(
          name: name, newcomer: newcomer, offersMe: false, identifier: "transcript.live.nickname",
          onChoose: { save(nil, person: $0.person) }, onAdd: { save(name, addsToRoster: true) })
          .disabled(isSaving)
      }
      if saveFailed {
        saveFailedNote
      }
      HStack(spacing: Tokens.V1.Space.xs) {
        Spacer(minLength: 0)
        Button("取消", role: .cancel) { editing = false }
          .buttonStyle(.v1Quiet)
          .keyboardShortcut(.cancelAction)
        Button("保存") { saveDraft() }
          .buttonStyle(.v1Primary)
          .keyboardShortcut(.defaultAction)
          .disabled(isSaving)
          .runtimeAccessibilityIdentifier("transcript.live.nickname.save")
      }
    }
    .padding(Tokens.V1.Space.md)
    .frame(width: Tokens.V1.Size.sideWidth)
    .onDisappear { saveFailed = false }
  }

  private var saveFailedNote: some View {
    Text(addFailed ? RosterPeople.addFailure(nicknameSaved: false) : "昵称未保存，请重试。")
      .font(Tokens.V1.Text.meta.font)
      .foregroundStyle(Tokens.V1.Color.warn)
      .runtimeAccessibilityIdentifier("transcript.live.nickname.failed")
  }

  /// 时码、发言人、正文三列。130% 起时码和发言人排在上一行，正文独占一行。
  /// 换人、跳到原话时重新标明发言人。
  private var content: some View {
    let stacked = textScale.percentage >= 130
    let arrangement = stacked
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: Tokens.V1.Space.s2xs))
      : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 0))
    return arrangement {
      HStack(alignment: .firstTextBaseline, spacing: 0) {
        Text(MeetingClock.label(seconds: segment.t0, usesHours: usesHours))
          .font(Tokens.V1.Text.timecode.font.weight(isLatest ? .semibold : .regular))
          .foregroundStyle(isHighlighted || isLatest ? Tokens.V1.Color.accent : Tokens.V1.Color.quietInk)
          .fixedSize()
          .frame(width: Tokens.V1.Size.transcriptColTime, alignment: .leading)
          .runtimeAccessibilityIdentifier("transcript.live.chrome.timestamp")
        Group {
          if showsSpeaker || isHighlighted {
            Text(displayName)
              .font(Tokens.V1.Text.meta.font.weight(.medium))
              .foregroundStyle(segment.liveSpeakerColor(speakerLabel))
              .lineLimit(1)
              .truncationMode(.tail)
              .help(displayName)
              .padding(.trailing, Tokens.V1.Space.xs)
          } else {
            Color.clear.frame(height: 0)
          }
        }
        .frame(width: stacked ? nil : Tokens.V1.Size.transcriptColName, alignment: .leading)
      }
      VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
        Text(segment.text)
          .readingText(size: fontSize)
          // 未定稿的那一句只降一档灰，不用斜体：中文没有斜体，系统是把字硬推斜的（README「字体」）。
          .foregroundStyle(segment.isFinal ? Tokens.V1.Color.content : Tokens.V1.Color.quietInk)
          .fixedSize(horizontal: false, vertical: true)
          .textSelection(.enabled)
          .runtimeAccessibilityIdentifier("transcript.live.body")
        if excludedRangeID != nil {
          ExcludedMarker()
            .runtimeAccessibilityIdentifier("transcript.live.excluded")
        }
        if saveFailed && !editing {
          saveFailedNote
        }
      }
      .frame(maxWidth: Tokens.V1.Size.readingMeasure, alignment: .leading)
    }
    .frame(maxWidth: .infinity, minHeight: Tokens.V1.Text.body.lineHeight, alignment: .leading)
    .padding(.horizontal, Tokens.V1.Space.sm)
    .background(
      RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm)
        .fill(isHighlighted ? Tokens.V1.Color.rowHover : Color.clear)
    )
    // 排除态只用不透明度,不占色相——与发言人高亮(并行任务)不冲突。
    .opacity(excludedRangeID != nil ? 0.45 : 1)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(
      "\(displayName)，\(MeetingClock.label(seconds: segment.t0, usesHours: usesHours))：\(segment.text)"
    )
  }

  @ViewBuilder
  private var exclusionMenu: some View {
    if let voiceprint, let number {
      Button("填昵称") {
        draft = voiceprint.liveVoiceprintNames[number] ?? ""
        highlighted = nil
        saveFailed = false
        editing = true
      }
      if let name = voiceprint.liveVoiceprintNames[number], voiceprint.canRejectVoiceprint(number) {
        Button("不是\(name)") { save(nil) }
      }
    }
    if let excludedRangeID, let onRemoveExclusion {
      Button("撤销排除") {
        onRemoveExclusion(excludedRangeID)
      }
    } else if let onRemoveExclusion {
      ForEach(restorable) { entry in
        Button(entry.title) { onRemoveExclusion(entry.id) }
      }
    }
    // 已落入区间的段不再提供「从这里开始」——在它内部再开一段没有新语义。
    if excludedRangeID == nil, let onMarkChatFrom {
      Button("从这里开始是闲聊") {
        onMarkChatFrom(segment.t0)
      }
    }
  }
}

/// 睡眠暂停的接缝分隔行:居中一行 `type-meta` `color-ink-3`,两侧 `color-rule` 细线
/// (与会中问答「新问题」分隔线同一写法,设计系统「电脑睡眠暂停」)。
struct SleepPauseSeamDivider: View {
  let text: String

  var body: some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
      Text(text)
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.ink3)
        .fixedSize()
      Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
    }
    .accessibilityElement(children: .combine)
    .runtimeAccessibilityIdentifier("transcript.live.sleep-seam")
  }
}

/// 展开时只有标题和箭头可点；收成细条时整行可点。
private struct TranscriptToggleButton: View {
  @Environment(\.liveColumns) private var columns
  @Environment(\.meetingClockUsesHours) private var usesHours
  @Environment(\.liveTranscriptListening) private var isListening
  @Binding var presentation: LiveTranscriptPresentationState
  var preview: TranscriptSegment?
  var previewLabel: LiveSpeakerLabel?
  /// 细条右端给动作让出的宽度，最新一句在它前面截断。
  var trailingRoom: CGFloat = 0

  var body: some View {
    Button {
      presentation.toggle()
    } label: {
      HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
        Text("实时转写")
          .font(Tokens.V1.Text.title.font)
          .foregroundStyle(Tokens.V1.Color.readInk)
          .fixedSize()
        V1Disclosure.chevron(isExpanded: presentation.isExpanded)
          .foregroundStyle(Tokens.V1.Color.quietInk)
        if !presentation.isExpanded {
          Group {
            if let preview {
              Text(MeetingClock.label(seconds: preview.t0, usesHours: usesHours))
                .font(Tokens.V1.Text.timecode.font)
                .foregroundStyle(Tokens.V1.Color.ink3)
                .fixedSize()
              Text(preview.liveSpeakerName(previewLabel))
                .font(Tokens.V1.Text.meta.font.weight(.medium))
                .foregroundStyle(preview.liveSpeakerColor(previewLabel))
                .fixedSize()
              Text(preview.text)
                .font(Tokens.V1.Text.label.font)
                .foregroundStyle(Tokens.V1.Color.ink2)
                .lineLimit(1)
            } else if isListening {
              // 与展开态同一句；没在录不出字（ui-polish A-12）。
              Text("还没识别到说话")
                .font(Tokens.V1.Text.meta.font)
                .foregroundStyle(Tokens.V1.Color.ink3)
                .lineLimit(1)
            }
          }
          .padding(.leading, Tokens.V1.Space.s2xs)
          Spacer(minLength: 0)
        }
      }
      .frame(minHeight: Tokens.V1.Size.stripHeight)
      .padding(.trailing, trailingRoom > 0 ? trailingRoom + Tokens.V1.Space.sm : 0)
      .padding(.horizontal, presentation.isExpanded ? 0 : columns.summaryInset)
      .contentShape(Rectangle())
      .modifier(StripHover(isStrip: !presentation.isExpanded))
    }
    .buttonStyle(.plain)
    .help(presentation.toggleLabel)
    .accessibilityLabel(presentation.toggleLabel)
    .runtimeAccessibilityIdentifier("transcript.live.toggle")
  }
}

/// 细条整行悬停变色；展开后标题那一小块不变。
private struct StripHover: ViewModifier {
  let isStrip: Bool

  func body(content: Content) -> some View {
    if isStrip { content.hoverRowBackground(cornerRadius: 0) } else { content }
  }
}

struct TranscriptStripView: View {
  @Environment(\.liveColumns) private var columns
  let segments: [TranscriptSegment]
  var speakerLabels: [LiveTranscriptRowID: LiveSpeakerLabel] = [:]
  @Binding var presentation: LiveTranscriptPresentationState
  /// 右端的动作，不在展开那颗按钮里面：点它不会把转写展开。
  var actions: AnyView? = nil
  @State private var actionsWidth: CGFloat = 0

  var body: some View {
    TranscriptToggleButton(
      presentation: $presentation, preview: segments.last,
      // 不开分离时表是空的，不用为最后一行算行身份。
      previewLabel: speakerLabels.isEmpty
        ? nil : LiveTranscriptRowID.rows(for: segments).last.flatMap { speakerLabels[$0] },
      trailingRoom: actionsWidth)
      .overlay(alignment: .trailing) {
        actions
          .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { actionsWidth = $0 }
          .padding(.trailing, columns.summaryInset)
      }
      .background(Tokens.V1.Color.warmPaper)
      .runtimeAccessibilityIdentifier("cockpit.transcript-strip")
  }
}
