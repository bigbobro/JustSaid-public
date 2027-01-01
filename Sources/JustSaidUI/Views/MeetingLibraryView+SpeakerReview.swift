import JustSaidCore
import SwiftUI

/// 完整转写的右栏在看什么。默认看哪一样只在进入这个分页时定一次，用户点过以后以他点的为准，直到切走。
@MainActor @Observable
final class TranscriptRailState {
  enum Content { case speakers, actions }

  /// 还没定时为空，转写读完才定。
  var content: Content?
  /// 名单里默认选中的编号。只决定核对区显示谁，不高亮、不滚动、不抢焦点。
  var defaultLabel: String?
  var navigation = SpeakerNavigation()
  var showsDetails = false
  /// 窗口窄、右栏放不下时用户点开的。
  var isRequested = false
  var railFits = true
  /// 正在处理待办候选。右边默认是处理面，点了「发言人」才换成这一签的栏。
  var isProcessing = false
  /// 窄窗点开之前三个页签共用的收起状态，收起后还原。
  @ObservationIgnored var collapsedBefore = false
  @ObservationIgnored fileprivate var actions: (key: ActionsKey, input: RecapActionInput?)?
  @ObservationIgnored fileprivate var people: (key: PeopleKey, value: People)?

  /// 正在看的那场会和那一稿。后台重读时指纹会短暂变空，不算换稿。
  fileprivate struct Visit: Equatable {
    let meeting: String
    let transcript: String?
    let isRead: Bool
  }
  @ObservationIgnored fileprivate var visit: Visit?
  /// 现在挂着的那份正文。正文重挂时旧的可能后退场，不能把新的刚定好的清掉。
  @ObservationIgnored fileprivate var owner: UUID?

  fileprivate struct ActionsKey: Equatable {
    let meeting: String
    let load: Int
    let editable: Bool
    let names: ActionNameSource?
  }

  /// 要把正文从头数到尾才有的几样。长会一次重画会用到好几处，正文和名字没变就不重数。
  fileprivate struct People {
    let roster: [MeetingLibraryModel.SpeakerRosterEntry]
    let todo: Int
    let viewing: [String]
    var count: Int { roster.count + viewing.count }
    let moved: [String: Int]
    let exclusions: ExclusionPolicy
    /// 逐句阅读按生效署名，编辑仍由 roster 的原标签决定。
    let lines: [String: [TranscriptSpeechLine]]
    let permissions: OriginalQuoteLinePermissions
  }

  fileprivate struct PeopleKey: Equatable {
    let meeting: String
    let load: Int
    let build: Int
    let names: [String: String]
    let dismissed: [String]
    let duration: TimeInterval?
    let exclusions: ExclusionPolicy
  }

  func forget() {
    content = nil
    defaultLabel = nil
    navigation = SpeakerNavigation()
    showsDetails = false
    isRequested = false
    visit = nil
    people = nil
  }
}

// MARK: - 右栏看哪一样

extension MeetingLibraryView {
  /// 完整转写的右栏：发言人核对，或者和「这场会」同一份的行动清单。
  func transcriptRailPart(_ item: MeetingLibraryItem) -> MeetingDetailRail? {
    guard transcriptRail.content != nil || model.artifactCache[item.id] != nil else { return nil }
    let list = transcriptActions(item).flatMap { actionListRail(item, input: $0) }
    let showsSpeakers = transcriptRailContent(item) == .speakers
    return MeetingDetailRail(
      title: "行动清单", count: list?.count, isRequested: transcriptRail.isRequested,
      staysStandard: list == nil, showsEntry: list != nil && transcriptPeople(item).count == 0,
      reveal: { showTranscriptRail(.actions) },
      panel: { width in
        if !showsSpeakers, let list { return list.panel(width) }
        return AnyView(speakerNamingRail(item, width: width))
      })
  }

  /// 右栏的行动。看英文版、旧版时没有。每次读完正文或改名只取一次，正文滚动、选段时不重算。
  private func transcriptActions(_ item: MeetingLibraryItem) -> RecapActionInput? {
    let key = TranscriptRailState.ActionsKey(
      meeting: item.id, load: model.artifactLoadRevision,
      editable: model.isReadingLatestChinese && model.activeLiveMinutesDraft(for: item) == nil,
      names: model.artifactCache[item.id].map(ActionNameSource.init))
    if let cached = transcriptRail.actions, cached.key == key { return cached.input }
    let input = model.recapReading(for: item).map {
      RecapActionInput(recap: $0.recap, meetingID: item.meetingID, editable: true, references: $0.references)
    }
    let usable = input.flatMap { $0.rows.isEmpty ? nil : $0 }
    transcriptRail.actions = (key, usable)
    return usable
  }

  private func transcriptPeople(_ item: MeetingLibraryItem) -> TranscriptRailState.People {
    let rows = model.transcriptRows(for: item)
    let metadata = model.artifactCache[item.id]?.transcript.metadata
    let key = TranscriptRailState.PeopleKey(
      meeting: item.id, load: model.artifactLoadRevision, build: model.transcriptPresentationBuildCount,
      names: metadata?.speakerNames ?? [:], dismissed: metadata?.dismissedSpeakerSuggestions ?? [],
      duration: metadata?.recordedDuration, exclusions: metadata.map(ExclusionPolicy.init(metadata:)) ?? .none)
    if let cached = transcriptRail.people, cached.key == key { return cached.value }
    var lines: [String: [TranscriptSpeechLine]] = [:]
    var moved: [String: Int] = [:]
    for case .speech(let line) in rows {
      for speaker in line.speakers { lines[speaker, default: []].append(line) }
      if !line.isSpoken(by: line.speakerWithoutOverride) { moved[line.originalSpeaker, default: 0] += 1 }
    }
    // 原稿可能后补早先的句子。稳定排序只动阅读顺序，保留同秒的原文次序与行键。
    lines = lines.mapValues { group in
      let timed = group.map { (line: $0, seconds: TranscriptAnchor(timecode: $0.timestamp).seconds ?? .infinity) }
      return timed.sorted { $0.seconds < $1.seconds }.map(\.line)
    }
    let roster = model.speakerRoster(for: item)
    let names = Set(roster.map { $0.isUnnamed ? $0.label : $0.name })
    let viewing = model.displaySpeakers(for: item).filter {
      !names.contains($0) || $0 == TranscriptSpeakerNaming.selfSpeakerLabel
        || ($0 == "其他人" && !roster.contains { $0.label == "其他人" })
    }
    let value = TranscriptRailState.People(
      roster: roster, todo: model.namingTodoCount(for: item), viewing: viewing, moved: moved, exclusions: key.exclusions,
      lines: lines,
      permissions: OriginalQuoteLinePermissions(rows: rows, duration: key.duration, exclusions: key.exclusions))
    transcriptRail.people = (key, value)
    return value
  }

  private func transcriptRailContent(_ item: MeetingLibraryItem) -> TranscriptRailState.Content {
    guard transcriptActions(item) != nil else { return .speakers }
    if let content = transcriptRail.content { return content }
    // 收起着进来不算在看核对，点「发言人」才换成它。
    return transcriptPeople(item).todo > 0 && !meetingPageMemory.railCollapsed ? .speakers : .actions
  }

  /// 右栏这会儿画着核对。
  private func showsSpeakerRail(_ item: MeetingLibraryItem) -> Bool {
    transcriptRailContent(item) == .speakers && !hasOpenTodoForm(item)
      && (!transcriptRail.isProcessing || meetingPageMemory.tabsShowingOwnRail.contains(.transcript))
      && (transcriptRail.isRequested || (transcriptRail.railFits && !meetingPageMemory.railCollapsed))
  }

  /// 只给主动选来核对的名字留侧线。默认组、跟读和登记选段各自保留自己的状态。
  func inspectedTranscriptSpeaker(_ item: MeetingLibraryItem) -> String? {
    let navigation = transcriptRail.navigation
    guard !model.isTranscriptBatchSelecting, model.speakerHighlight == nil, !navigation.registration,
      !asking(item), showsSpeakerRail(item) else { return nil }
    if let viewing = navigation.viewing { return viewing }
    guard let label = navigation.pickedLabel ?? model.speakerReviewLabel,
      let entry = transcriptPeople(item).roster.first(where: { $0.label == label }) else { return nil }
    return entry.isUnnamed ? entry.label : entry.name
  }

  /// 补全表单占着右栏，不让位。
  private func hasOpenTodoForm(_ item: MeetingLibraryItem) -> Bool {
    guard let todoPage, todoPage.candidateSurface != .meeting else { return false }
    return todoPage.candidateContext?.meetingID == item.meetingID && model.canProcessActions(item)
  }

  func showTranscriptRail(_ content: TranscriptRailState.Content) {
    transcriptRail.content = content
    meetingPageMemory.tabsShowingOwnRail.insert(.transcript)
    guard !transcriptRail.isRequested else { return }
    transcriptRail.collapsedBefore = meetingPageMemory.railCollapsed
    meetingPageMemory.railCollapsed = false
    transcriptRail.isRequested = !transcriptRail.railFits
  }

  private func toggleSpeakerRail(_ item: MeetingLibraryItem) {
    if !showsSpeakerRail(item) {
      showTranscriptRail(.speakers)
    } else if transcriptRail.isProcessing {
      meetingPageMemory.tabsShowingOwnRail.remove(.transcript)
    } else if transcriptActions(item) != nil {
      transcriptRail.content = .actions
    } else {
      meetingPageMemory.railCollapsed = true
    }
  }

  /// 右栏被收起：窄窗点开的那一栏撤掉，三个页签共用的收起状态还原。
  private func transcriptRailCollapsed(_ item: MeetingLibraryItem) {
    if transcriptRail.isRequested {
      transcriptRail.isRequested = false
      meetingPageMemory.railCollapsed = transcriptRail.collapsedBefore
    }
    if transcriptActions(item) != nil { transcriptRail.content = .actions }
  }

  private func leaveTranscriptRail() {
    if transcriptRail.isRequested { meetingPageMemory.railCollapsed = transcriptRail.collapsedBefore }
    meetingPageMemory.tabsShowingOwnRail.remove(.transcript)
    transcriptRail.forget()
  }

  /// 挂在完整转写的正文上：进来、读完、换稿时定默认，切走就忘。
  func followsTranscriptRail<Content: View>(
    _ content: Content, item: MeetingLibraryItem, columns: MeetingDetailColumns
  ) -> some View {
    let visit = TranscriptRailState.Visit(
      meeting: item.id, transcript: item.transcriptFingerprint, isRead: model.artifactCache[item.id] != nil)
    return content
      // 清空和定默认写在同一处：分成两个监听时先后不定，刚定好的默认会被清掉。
      .modifier(TranscriptRailVisitor(rail: transcriptRail, visit: visit) { new in
        if let seen = transcriptRail.visit,
          seen.meeting != new.meeting || (new.isRead && seen.transcript != new.transcript)
        {
          leaveTranscriptRail()
        }
        guard new.isRead, transcriptRail.visit == nil else { return }
        transcriptRail.visit = new
        // 「去认名」可能先到，已经定了看核对。
        if transcriptRail.content == nil { transcriptRail.content = transcriptRailContent(item) }
        // 有要问「是你吗」的先给他看，不然埋在名单里没人点开。
        let roster = transcriptPeople(item).roster
        transcriptRail.defaultLabel =
          (roster.first { model.asksIfMe($0.label, of: item) } ?? roster.first(where: \.isUnnamed))?.label
      } leave: {
        leaveTranscriptRail()
      })
      .onChange(of: columns.mode, initial: true) { _, mode in transcriptRail.isProcessing = mode == .processing }
      // 补全表单在多窄的窗口里都占着右边，不算放得下。
      .onChange(of: columns.mode == .form ? nil : columns.railFits, initial: true) { _, fits in
        guard let fits else { return }
        transcriptRail.railFits = fits
        if fits { transcriptRail.isRequested = false }
      }
      .onChange(of: meetingPageMemory.railCollapsed) { _, collapsed in
        if collapsed { transcriptRailCollapsed(item) }
      }
      .onChange(of: ReviewEvent(jump: model.transcriptJumpRequest, awaitsName: lineAwaitingName)) { old, new in
        // 正文里改别的段也会走到这里，只收右栏自己那次。
        if let line = old.awaitsName, new.awaitsName == nil, line == transcriptRail.navigation.edited {
          finishReviewEdit(item)
        } else if let jump = new.jump, jump != old.jump, !jump.isReview {
          // 正文被带到别的句子了，不能两边各亮一句。
          transcriptRail.navigation.leaveLines()
        }
      }
      // 正文的名字菜单和生成纪要确认框的「去认名」，后者可能从首页点来。处理完设回去，下一次点才有反应。
      .onChange(of: meetingPageMemory.opensSpeakerReview, initial: true) { _, requested in
        guard requested else { return }
        meetingPageMemory.opensSpeakerReview = false
        transcriptRail.navigation = SpeakerNavigation()
        transcriptRail.showsDetails = true
        // 刚切进来时上面那几条不一定先跑，窄窗要在这里认出来才会打开。
        if columns.mode != .form { transcriptRail.railFits = columns.railFits }
        showTranscriptRail(.speakers)
      }
  }
}

/// 改完一段和正文跳走可能在同一轮里发生，放在一起才分得清先后。
private struct ReviewEvent: Equatable {
  let jump: TranscriptJumpRequest?
  let awaitsName: String?
}

private struct TranscriptRailVisitor: ViewModifier {
  let rail: TranscriptRailState
  let visit: TranscriptRailState.Visit
  let enter: (TranscriptRailState.Visit) -> Void
  let leave: () -> Void
  @State private var token = UUID()

  func body(content: Content) -> some View {
    content
      .onChange(of: visit, initial: true) { _, new in
        rail.owner = token
        enter(new)
      }
      .onDisappear { if rail.owner == token { leave() } }
  }
}

// MARK: - 分页行的工具

extension MeetingLibraryView {
  /// 没有别的发言人、右栏又有行动清单可看时，没有东西要核对。
  private func hasNobodyToReview(_ item: MeetingLibraryItem) -> Bool {
    transcriptPeople(item).count == 0 && transcriptActions(item) != nil
  }

  /// 「⋯」里的「发言人」，和分页那一行的是同一个开关。
  func speakersMenuItem(_ item: MeetingLibraryItem) -> some View {
    Button("发言人") { toggleSpeakerRail(item) }
      .disabled(hasOpenTodoForm(item) || hasNobodyToReview(item))
      .runtimeAccessibilityIdentifier("library.overflow.speakers")
  }

  /// 完整转写的三个工具，统一安静档（图标加字）；待认名数是「发言人」后面的提醒小字。
  func transcriptTools(_ item: MeetingLibraryItem, showsSpeakers: Bool, fit: MeetingToolsFit = .full) -> some View {
    let people = transcriptPeople(item)
    let todo = people.todo
    let isOn = showsSpeakerRail(item)
    let isBlocked = hasOpenTodoForm(item)
    let isPointless = hasNobodyToReview(item)
    let help =
      if isBlocked { "先在右栏完成或取消正在填写的表单" } else { "核对发言人" }
    return HStack(spacing: Tokens.V1.Space.xs) {
      if showsSpeakers {
        Button {
          toggleSpeakerRail(item)
        } label: {
          HStack(spacing: Tokens.V1.Space.s2xs) {
            Label("发言人", systemImage: "person.text.rectangle")
              .foregroundStyle(.control(isOn ? Tokens.V1.Color.accent : Tokens.V1.Color.ink2))
            if todo > 0 {
              Text("\(todo)")
                .font(Tokens.V1.Text.meta.font.monospacedDigit())
                .foregroundStyle(.control(Tokens.V1.Color.warn))
            }
          }
        }
        .buttonStyle(.v1Quiet)
        .background(
          isOn ? Tokens.V1.Color.accentSoft : .clear, in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm)
        )
        .disabled(isBlocked || isPointless)
        .accessibilityLabel(todo > 0 ? "发言人 · 待认名 \(todo)" : "发言人")
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .help(help)
        .runtimeAccessibilityIdentifier("transcript.naming.trigger", probeLabel: isOn ? "selected" : nil)
      }
      Button {
        model.beginTranscriptBatch(of: item)
      } label: {
        Label("选段", systemImage: "text.badge.checkmark")
      }
      .buttonStyle(fit == .tightIcons ? .v1Icon : .v1Quiet)
      .disabled(model.isTranscriptBatchSelecting || !model.canEditTranscript(for: item))
      .help(fit.isIconOnly ? "选段" : "选一段不进纪要")
      .accessibilityLabel("选段")
      .runtimeAccessibilityIdentifier("transcript.batch.start")
      Button {
        showTranscriptSearch()
      } label: {
        Label("搜索", systemImage: "magnifyingglass")
      }
      .buttonStyle(fit == .tightIcons ? .v1Icon : .v1Quiet)
      .help(fit.isIconOnly ? "搜索 ⌘F" : "搜索完整转写 ⌘F")
      .accessibilityLabel("搜索")
      .runtimeAccessibilityIdentifier("transcript.search.trigger")
    }
    .fixedSize()
    .runtimeAccessibilityIdentifier("library.transcript.tools")
  }
}

// MARK: - 核对栏

extension MeetingLibraryView {
  /// 默认逐句核对；更多和正文改名入口共用原编辑区。
  private func speakerNamingRail(_ item: MeetingLibraryItem, width: CGFloat) -> some View {
    let people = transcriptPeople(item)
    let navigation = transcriptRail.navigation
    let viewing = navigation.viewing
    let shown = viewing == nil ? navigation.pickedLabel ?? model.speakerReviewLabel ?? transcriptRail.defaultLabel : nil
    let entry = people.roster.first { $0.label == shown }
    let name = viewing ?? entry.map { $0.isUnnamed ? $0.label : $0.name }
    let revision = model.transcriptContextRevision
    let canRegister = entry.map { canEnroll($0, item: item) } ?? false
    let rows = VStack(spacing: .zero) {
      ForEach(people.roster) { person in
        speakerRosterRow(person, selected: person.label == entry?.label, item: item).id(person.label)
      }
      ForEach(people.viewing, id: \.self) { speaker in
        SpeakerViewingRow(name: speaker, count: people.lines[speaker]?.count ?? 0, selected: viewing == speaker) {
          guard model.isCurrentTranscriptUIContext(for: item, revision: revision) else { return }
          model.cancelTranscriptBatch()
          if model.speakerNameError == MeetingLibraryModel.textAdoptionFailure { model.speakerNameError = nil }
          transcriptRail.showsDetails = false
          transcriptRail.navigation = SpeakerNavigation(viewing: speaker)
        }.frame(height: SpeakerRosterMetrics.row).id("view:" + speaker)
      }
    }
    return V1DetailPanel(
      title: navigation.registration ? "登记声音" : "发言人核对",
      count: !navigation.registration && people.todo > 0 ? people.todo : nil, countNeedsAction: true, width: width,
      onCollapse: { meetingPageMemory.railCollapsed = true }, collapseIdentifier: "transcript.naming.collapse"
    ) {
      if transcriptRail.showsDetails {
        Button("返回核对") { closeSpeakerDetails(item) }
          .buttonStyle(.v1Quiet)
          .runtimeAccessibilityIdentifier("transcript.review.close-details")
      }
    } content: {
      VStack(alignment: .leading, spacing: .zero) {
        let identity = entry?.label ?? "view:" + (name ?? "")
        let shared = people.roster.filter { ($0.isUnnamed ? $0.label : $0.name) == name }.count
        let lines = SpeakerPlaybackLines(
          lines: people.lines[name ?? ""] ?? [], speaker: name, sharesName: shared > 1,
          canEdit: model.canEditTranscript(for: item) && !model.isTranscriptBatchSelecting,
          isBatchSelecting: model.isTranscriptBatchSelecting,
          error: model.pendingSpeakerOverride == nil ? model.speakerNameError : nil,
          permissions: people.permissions, exclusions: people.exclusions,
          model: model, item: item, revision: revision, navigation: navigation,
          look: { showReviewedLine($0, item: item) }, menu: { reviewMenu(for: $0, item: item) })
        if !transcriptRail.showsDetails {
          let moved = entry.flatMap { people.moved[$0.label] } ?? 0
          SpeakerReviewPanel(
            navigation: navigation, name: name, label: entry?.label,
            sharedCount: shared,
            originalCount: entry?.segmentCount ?? 0,
            moved: moved, canRegister: canRegister, lines: lines,
            showDetails: { registration in
              guard model.isCurrentTranscriptUIContext(for: item, revision: revision) else { return }
              guard let entry else { return }
              if registration {
                beginEnrollment(entry, item: item, navigation: navigation, revision: revision)
                return
              }
              model.beginSpeakerReview(entry.label, of: item, editingOnly: true)
              navigation.peopleOpen = false
              navigation.registration = registration
              transcriptRail.showsDetails = true
            },
            roster: {
              GeometryReader { area in
                SpeakerRosterList(count: people.count, limit: area.size.height, shown: identity, request: nil) { rows }
              }
            },
            suggestion: {
              if let entry {
                let suggestions = model.namingSuggestionRows(for: item).filter {
                  switch $0 {
                  case .prefill(let value), .corrected(let value): return value.label == entry.label
                  default: return false
                  }
                }
                if !suggestions.isEmpty {
                  namingBanner(suggestions, entry: entry, item: item, revision: revision, grouped: false)
                    .padding(.horizontal, Tokens.V1.Space.md)
                }
              }
            })
        } else if navigation.registration {
          if let entry, canRegister, let fingerprint = item.transcriptFingerprint {
            if entry.isUnnamed || model.speakerReviewDrafts[entry.label] != nil {
              speakerNameBlock(entry, item: item).padding(Tokens.V1.Space.md)
              Spacer()
            } else {
              let rows = model.transcriptRows(for: item)
              let close = {
                guard model.isCurrentTranscriptUIContext(for: item, revision: revision),
                  transcriptRail.navigation === navigation, navigation.registration else { return }
                closeSpeakerDetails(item)
              }
              EnrollmentPanel(context: .init(meetingID: item.meetingID, fingerprint: fingerprint,
                label: entry.label, revision: revision), paths: item.paths, meetings: model.meetingStore,
                line: { index in
                  for case .speech(let line) in rows where line.index == index { return line }
                  return nil
                }, look: { showReviewedLine($0, item: item) }, back: close, saved: { _ in close() },
                sharedName: people.roster.contains { $0.label != entry.label && $0.name == entry.name },
                navigation: navigation)
                .id(model.transcriptPresentationBuildCount)
            }
          } else {
            Text("内容已更新，请重新核对发言人").padding(Tokens.V1.Space.md)
          }
        } else if let entry {
          SpeakerReviewLayout(
            person: "\(item.id):\(item.transcriptFingerprint ?? ""):\(identity)",
            shown: identity, count: people.count, request: viewing == nil ? model.speakerReviewFocusRequest : navigation.pick,
            asked: people.roster.firstIndex { model.asksIfMe($0.label, of: item) }.map {
              .init(label: people.roster[$0].label, row: $0)
            },
            lines: lines
          ) {
            rows
          } name: {
            speakerNameBlock(entry, item: item)
              .padding(.horizontal, Tokens.V1.Space.md)
              .padding(.vertical, Tokens.V1.Space.sm)
          } controls: {
            VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
              // 已有昵称或被排除的人用不着等。放在会滚的这一块：核完消失时，名单和昵称框的位置、排法都不变。
              if entry.isUnnamed, !item.excludedSpeakers.contains(entry.label),
                LiveVoiceprintReview.shared.isPending(item.paths)
              {
                Text("正在核对声音")
                  .font(Tokens.V1.Text.meta.font)
                  .foregroundStyle(Tokens.V1.Color.quietInk)
                  .fixedSize(horizontal: false, vertical: true)
                  .runtimeAccessibilityIdentifier("transcript.naming.reviewing")
              }
              speakerSuggestions(entry, item: item)
              speakerReviewActions(entry, item: item)
            }
            .padding(.horizontal, Tokens.V1.Space.md)
            .padding(.bottom, Tokens.V1.Space.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
          }
        } else {
          GeometryReader { area in
            SpeakerRosterList(count: people.count, limit: area.size.height, shown: nil, request: nil) { rows }
          }
        }
        speakerRailFooter(item)
      }
    }
    // 只剩一个昵称框，换人、换成行动清单、收起或窗口变窄都会把它撤掉，等不到失焦：先存上没存的字。
    .onChange(of: shown) { old, _ in commitSpeakerDraft(old, of: item) }
    .onDisappear {
      commitSpeakerDraft(shown, of: item)
      model.speakerReviewFocusRequest = nil
      navigation.leaveLines()
    }
    .runtimeAccessibilityIdentifier("meeting.naming-rail")
  }

  // MARK: 核对一段

  /// 正文去右栏选中的那段，不出声。「只看」和搜索挡住它才清掉。
  private func showReviewedLine(_ line: TranscriptSpeechLine, item: MeetingLibraryItem) {
    guard item.transcriptFingerprint != nil else { return }
    if TranscriptDocumentView.filtering([.speech(line)], to: model.speakerFilters, matching: transcriptSearchQuery).isEmpty {
      closeTranscriptSearch()
      model.speakerFilters = []
    }
    model.clearSpeakerHighlight()
    var request = TranscriptJumpRequest(
      seconds: TranscriptAnchor(timecode: line.timestamp).seconds ?? 0, lineKey: line.overrideKey)
    request.requiresExactLine = true
    request.isReview = true
    model.transcriptJumpRequest = request
  }

  /// 和正文同一份菜单、同一条写入路径，多记一笔是从哪段改的。
  private func reviewMenu(for line: TranscriptSpeechLine, item: MeetingLibraryItem) -> TranscriptLineMenu {
    var actions = transcriptLineActions(item)
    let original = actions
    func edit(_ write: () -> Void) {
      transcriptRail.navigation.edited = line.overrideKey
      write()
      if lineAwaitingName == nil { finishReviewEdit(item) }
    }
    actions.onOverride = { line, label in edit { original.onOverride(line, label) } }
    actions.onChoosePerson = { line, person in edit { original.onChoosePerson(line, person) } }
    actions.onRequestNewName = { line in edit { original.onRequestNewName(line) } }
    actions.words = original.words.map { words in
      TranscriptWordsEditing(
        isEnabled: words.isEnabled,
        onAssign: { part, target in edit { words.onAssign(part, target) } },
        onRequestName: { part in edit { words.onRequestName(part) } },
        onClearUnusable: { line in edit { words.onClearUnusable(line) } })
    }
    return TranscriptLineMenu(
      line: line, labels: SpeakerLineChoices.choices(for: line, in: model.transcriptRows(for: item)),
      isUnusable: model.artifactCache[item.id]?.transcript.unusableSpanLines.contains(line.overrideKey) == true,
      excludedRanges: item.excludedRanges, excludedSpeakers: Set(item.excludedSpeakers), actions: actions)
  }

  /// 还在等人填名字，或者回答「只改发言人」那一问。
  private var lineAwaitingName: String? {
    model.pendingSpeakerOverride?.line.overrideKey ?? model.speakerWordsConfirmation?.edit.words.line.overrideKey
  }

  /// 右栏改完一段：焦点回列表，正文留在这段，让人看到改成了谁。
  private func finishReviewEdit(_ item: MeetingLibraryItem) {
    let navigation = transcriptRail.navigation
    navigation.focusList += 1
    guard model.speakerNameError == nil, let key = navigation.edited else { return }
    navigation.edited = nil
    navigation.moved = key
    for case .speech(let line) in model.transcriptRows(for: item) where line.overrideKey == key {
      navigation.listening.followEdit(to: key)
      return showReviewedLine(line, item: item)
    }
  }

  /// 没存上的原因写在右栏那段下面。右栏没开着就还在老地方写。
  func showsReviewError(_ item: MeetingLibraryItem) -> Bool {
    let navigation = transcriptRail.navigation
    return model.speakerNameError != nil && model.pendingSpeakerOverride == nil && navigation.edited != nil
      && navigation.edited == navigation.listening.selected && showsSpeakerRail(item)
  }

  private func canEnroll(_ entry: MeetingLibraryModel.SpeakerRosterEntry, item: MeetingLibraryItem) -> Bool {
    showsAcquaintance(entry, item: item) && item.hasAudio && entry.label != "其他人"
  }

  private func beginEnrollment(_ entry: MeetingLibraryModel.SpeakerRosterEntry,
    item: MeetingLibraryItem, navigation: SpeakerNavigation, revision: Int
  ) {
    guard model.isCurrentTranscriptUIContext(for: item, revision: revision),
      transcriptRail.navigation === navigation, navigation.viewing == nil,
      (navigation.pickedLabel ?? model.speakerReviewLabel ?? transcriptRail.defaultLabel) == entry.label,
      canEnroll(entry, item: item) else { return }
    commitSpeakerDraft(entry.label, of: item)
    guard model.speakerReviewDrafts[entry.label] == nil else { return }
    model.beginSpeakerReview(entry.label, of: item, editingOnly: true)
    navigation.peopleOpen = false
    navigation.leaveLines()
    navigation.registration = true
    transcriptRail.showsDetails = true
  }

  func closeSpeakerDetails(_ item: MeetingLibraryItem) {
    if transcriptRail.navigation.registration {
      transcriptRail.navigation.focusRegistration = true
      transcriptRail.navigation.leaveLines()
    }
    commitSpeakerDraft(transcriptRail.navigation.pickedLabel ?? model.speakerReviewLabel ?? transcriptRail.defaultLabel, of: item)
    transcriptRail.navigation.registration = false
    transcriptRail.showsDetails = false
    model.speakerReviewFocusRequest = nil
  }

  /// 存不上时草稿留着，回到这个人还在。
  func commitSpeakerDraft(_ label: String?, of item: MeetingLibraryItem) {
    guard let label, let draft = model.speakerReviewDrafts[label], model.selectedID == item.id,
      model.tab == .transcript, model.canEditTranscript(for: item), model.namingAvailable(for: item)
    else { return }
    model.fillSpeakerName(draft, for: label, of: item)
  }

  private func selectSpeaker(_ label: String, of item: MeetingLibraryItem) {
    if transcriptRail.navigation.viewing != nil || model.speakerReviewLabel != label {
      transcriptRail.navigation = SpeakerNavigation()
    }
    transcriptRail.navigation.peopleOpen = false
    closeTranscriptSearch()
    model.beginSpeakerReview(label, of: item)
  }

  // MARK: 名单

  private func speakerRosterRow(
    _ entry: MeetingLibraryModel.SpeakerRosterEntry, selected: Bool, item: MeetingLibraryItem
  ) -> some View {
    let excluded = item.excludedSpeakers.contains(entry.label)
    let contextRevision = model.transcriptContextRevision
    let asksIfMe = model.asksIfMe(entry.label, of: item)
    let isRecognized = model.recognizedSpeakers(entry.label, for: item).contains { $0.line == nil }
    let name = isRecognized ? "自动识别为" + entry.name : entry.name
    return HStack(spacing: Tokens.V1.Space.xs) {
      Button {
        guard model.isCurrentTranscriptUIContext(for: item, revision: contextRevision) else { return }
        model.cancelTranscriptBatch()
        if !selected, model.speakerNameError == MeetingLibraryModel.textAdoptionFailure { model.speakerNameError = nil }
        transcriptRail.showsDetails = false
        transcriptRail.navigation = SpeakerNavigation(pickedLabel: entry.label)
      } label: {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
          Text(entry.isUnnamed ? entry.label : name)
            .foregroundStyle(selected ? Tokens.V1.Color.accent : Tokens.V1.Color.ink)
            .truncationMode(.tail)
          Text(asksIfMe ? "是你吗？" : entry.isUnnamed ? "填昵称" : entry.label)
            .font(Tokens.V1.Text.meta.font)
            .foregroundStyle(entry.isUnnamed ? Tokens.V1.Color.warn : Tokens.V1.Color.quietInk)
            .fixedSize()
            .runtimeAccessibilityIdentifier("transcript.naming.tag.\(entry.label)", probeLabel: asksIfMe ? "asks-if-me" : nil)
          Spacer(minLength: .zero)
          if excluded {
            Text("不进纪要")
              .font(Tokens.V1.Text.meta.font)
              .foregroundStyle(Tokens.V1.Color.quietInk)
              .fixedSize()
              .runtimeAccessibilityIdentifier("library.speaker-chip.excluded")
          }
        }
        .lineLimit(1)
      }
      .buttonStyle(V1SecondaryPanelRowStyle(selected: selected, drawsSurface: false))
      .help(entry.isUnnamed ? "选择此人，查看发言并核对昵称" : "\(name)  \(entry.label)")
      .accessibilityLabel("核对「\(entry.label)」的发言" + (asksIfMe ? "，是你吗？" : entry.isUnnamed ? "" : "，\(name)"))
      .accessibilityAddTraits(selected ? .isSelected : [])
      .runtimeAccessibilityIdentifier(
        "transcript.naming.target.\(entry.label)", probeLabel: selected ? "selected" : nil)
      Button("\(entry.segmentCount) 段") {
        if let seconds = entry.longestLineSeconds { model.jumpToTranscript(seconds) }
      }
      .buttonStyle(.plain)
      .font(Tokens.V1.Text.meta.font.monospacedDigit())
      .foregroundStyle(Tokens.V1.Color.quietInk)
      .fixedSize()
      .pointerStyle(.link)
      .disabled(entry.longestLineSeconds == nil)
      .help("跳到最长的一段")
      .runtimeAccessibilityIdentifier("transcript.naming.longest.\(entry.label)")
      .padding(.trailing, Tokens.V1.Space.xs)
    }
    .frame(height: SpeakerRosterMetrics.row)
    .modifier(V1SecondaryPanelRowSurface(selected: selected))
    .overlay(alignment: .leading) { SpeakerReviewEdge(selected: selected) }
    .contextMenu {
      Button("只看「\(entry.isUnnamed ? entry.label : entry.name)」的发言") {
        showOnlySpeaker(entry.label, of: item)
      }
      Button(excluded ? "恢复这一组的纪要参与" : "这一组不进纪要") {
        guard model.isCurrentTranscriptUIContext(for: item, revision: contextRevision) else { return }
        model.setSpeakerExcluded(entry.label, excluded: !excluded, of: item)
      }
    }
  }

  // MARK: 核对区

  private func speakerNameBlock(
    _ entry: MeetingLibraryModel.SpeakerRosterEntry, item: MeetingLibraryItem
  ) -> some View {
    let contextRevision = model.transcriptContextRevision
    let marksSelf = model.canMarkSelf(entry.label, of: item)
    return VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
        Text("当前核对：\(entry.label)")
          .font(Tokens.V1.Text.strong.font)
          .foregroundStyle(Tokens.V1.Color.readInk)
          .runtimeAccessibilityIdentifier("transcript.naming.current")
        // 旧会议没有来源统计，不写。
        if let hint = SpeakerChannelHint.presentation(for: item.channelStats?[entry.label]) {
          Text(hint.text)
            .font(Tokens.V1.Text.meta.font)
            .foregroundStyle(Tokens.V1.Color.quietInk)
            .layoutPriority(1)
            .help(hint.help)
            .runtimeAccessibilityIdentifier(hint.probeIdentifier)
        }
        // 自动写成「我」的和声音像你的，在昵称框下面那一行问，这里不再问。
        if marksSelf, !model.isAutomaticSelf(entry.label, of: item), !model.asksIfMe(entry.label, of: item) {
          let isMe = model.isMarkedSelf(entry.label, of: item)
          Spacer(minLength: .zero)
          Button(isMe ? "不是我" : "这是我") {
            setSpeakerIsMe(!isMe, entry, item: item, revision: contextRevision)
          }
          .buttonStyle(.v1Outline.height(Tokens.V1.Size.controlSm))
          .fixedSize()
          .disabled(!canMarkSelf(entry, item: item))
          .runtimeAccessibilityIdentifier("transcript.naming.is-me", probeLabel: isMe ? "selected" : nil)
        }
      }
      .lineLimit(1)
      // 有没有按钮都一样高，换人时昵称框不挪位置。
      .frame(minHeight: marksSelf ? Tokens.V1.Size.controlSm : nil)
      SpeakerNameField(
        label: entry.label, name: entry.name,
        focusRequest: model.speakerReviewLabel == entry.label ? model.speakerReviewFocusRequest : nil,
        savedDraft: model.speakerReviewDrafts[entry.label],
        canCommit: model.canEditTranscript(for: item) && model.namingAvailable(for: item),
        onDraftChange: { draft in
          guard model.isCurrentTranscriptUIContext(for: item, revision: contextRevision)
          else { return }
          // 草稿字典不发布；有无草稿一变就重绘，两种「采纳」的置灰跟得上。
          let toggled = (model.speakerReviewDrafts[entry.label] == nil) != (draft == nil)
          model.speakerReviewDrafts[entry.label] = draft
          if toggled { model.objectWillChange.send() }
        },
        onExit: focusMeetingPage,
        roster: RosterPeople.shared.roster, offersMe: marksSelf, origin: nameOrigin(entry, item: item),
        onChoose: { choice in
          guard model.isCurrentTranscriptUIContext(for: item, revision: contextRevision),
            model.canEditTranscript(for: item)
          else { return }
          model.setSpeaker(choice, for: entry.label, of: item)
        },
        onAddToRoster: { name in
          guard model.isCurrentTranscriptUIContext(for: item, revision: contextRevision),
            model.canEditTranscript(for: item)
          else { return }
          Task { await model.addToRoster(name, for: entry.label, of: item) }
        },
        onCommit: { value in
          guard model.isCurrentTranscriptUIContext(for: item, revision: contextRevision),
            model.canEditTranscript(for: item)
          else { return false }
          model.fillSpeakerName(value, for: entry.label, of: item)
          return model.speakerNameError == nil
        }
      )
    }
  }

  private func nameOrigin(
    _ entry: MeetingLibraryModel.SpeakerRosterEntry, item: MeetingLibraryItem
  ) -> SpeakerNameField.Origin {
    if model.pickedPerson(entry.label, of: item) != nil { return .picked }
    let isRecognized = model.recognizedSpeakers(entry.label, for: item).contains { $0.line == nil }
    return entry.isUnnamed || isRecognized || model.isMarkedSelf(entry.label, of: item) ? .other : .typed
  }

  private func setSpeakerIsMe(
    _ isMe: Bool, _ entry: MeetingLibraryModel.SpeakerRosterEntry, item: MeetingLibraryItem, revision: Int
  ) {
    guard model.isCurrentTranscriptUIContext(for: item, revision: revision) else { return }
    model.setSpeakerIsMe(isMe, for: entry.label, of: item)
  }

  /// 昵称框里有没存的字时不能点，免得悄悄盖掉。
  private func canMarkSelf(_ entry: MeetingLibraryModel.SpeakerRosterEntry, item: MeetingLibraryItem) -> Bool {
    model.speakerReviewDrafts[entry.label] == nil && model.canEditTranscript(for: item)
      && model.namingAvailable(for: item)
  }

  /// 自动识别、文字建议和声音参考紧挨着昵称框，选一个采纳或直接手填。
  @ViewBuilder
  private func speakerSuggestions(
    _ entry: MeetingLibraryModel.SpeakerRosterEntry, item: MeetingLibraryItem
  ) -> some View {
    let contextRevision = model.transcriptContextRevision
    let suggestions = model.namingSuggestionRows(for: item).filter { row in
      switch row {
      case .prefill(let suggestion), .corrected(let suggestion): return suggestion.label == entry.label
      case .conflict(let label, _): return label == entry.label
      }
    }
    if model.asksIfMe(entry.label, of: item) {
      VoiceprintCorrectionRow(askingIfMe: entry.label) {
        setSpeakerIsMe(true, entry, item: item, revision: contextRevision)
      } reject: {
        setSpeakerIsMe(false, entry, item: item, revision: contextRevision)
      }
      .disabled(!canMarkSelf(entry, item: item))
    }
    ForEach(model.recognizedSpeakers(entry.label, for: item)) { match in
      let asksIfMe = match.line == nil && model.isAutomaticSelf(entry.label, of: item)
      VoiceprintCorrectionRow(
        name: match.name, line: match.line,
        confirm: asksIfMe ? { setSpeakerIsMe(true, entry, item: item, revision: contextRevision) } : nil
      ) {
        guard model.isCurrentTranscriptUIContext(for: item, revision: contextRevision) else { return }
        model.rejectVoiceprint(match, for: item)
      }
      .disabled(
        asksIfMe ? !canMarkSelf(entry, item: item)
          : !model.canEditTranscript(for: item) || !model.namingAvailable(for: item))
    }
    if showsAcquaintance(entry, item: item) {
      AcquaintanceView(
        item: item, label: entry.label, nickname: model.pickedPerson(entry.label, of: item)?.name ?? entry.name,
        person: model.pickedPerson(entry.label, of: item)?.id, meetings: model.meetingStore,
        textSuggestions: AnyView(
          namingBanner(suggestions, entry: entry, item: item, revision: contextRevision, grouped: true)),
        textNames: Set(
          suggestions.compactMap { row -> String? in
            if case .prefill(let suggestion) = row { return suggestion.name }
            return nil
          }),
        draftPending: model.speakerReviewDrafts[entry.label] != nil,
        openEnrollment: { [navigation = transcriptRail.navigation] in
          beginEnrollment(entry, item: item, navigation: navigation, revision: contextRevision)
        },
        adoptReference: { id, generation, store, context, uncontexted in
          guard model.isCurrentTranscriptUIContext(for: item, revision: contextRevision)
          else { return false }
          return await model.adoptVoiceprintReference(
            id, generation: generation, label: entry.label, of: item, store: store, context: context,
            allowsUncontexted: uncontexted)
        })
    } else {
      namingBanner(suggestions, entry: entry, item: item, revision: contextRevision, grouped: false)
    }
  }

  private func showsAcquaintance(
    _ entry: MeetingLibraryModel.SpeakerRosterEntry, item: MeetingLibraryItem
  ) -> Bool {
    VoiceprintMode.current.includesAcquaintances && model.canEditTranscript(for: item)
      && model.namingAvailable(for: item) && entry.name != TranscriptSpeakerNaming.selfSpeakerLabel
      && (item.transcriptSource == .liveTranscript || item.transcriptSource == .localOffline)
  }

  /// 文字认名建议。`grouped` 时与声音参考同组，标出来源。这个编号有没提交的草稿时「采纳」置灰（票 06 表第 16 行）。
  private func namingBanner(
    _ suggestions: [SpeakerNamingSuggestionRow], entry: MeetingLibraryModel.SpeakerRosterEntry,
    item: MeetingLibraryItem, revision contextRevision: Int, grouped: Bool
  ) -> some View {
    let isReviewing = model.speakerReviewLabel == entry.label
    return SpeakerNamingSuggestionBanner(
      rows: suggestions,
      onAdopt: {
        guard model.isCurrentTranscriptUIContext(for: item, revision: contextRevision)
        else { return }
        if !isReviewing { selectSpeaker(entry.label, of: item) }
        model.adoptNamingSuggestionChecked($0, of: item)
      },
      onDismiss: { suggestion in
        guard model.isCurrentTranscriptUIContext(for: item, revision: contextRevision)
        else { return }
        model.dismissNamingSuggestion(suggestion, of: item)
      },
      onJump: { seconds in
        // Evidence may be spoken by someone else; keep the selected original-label target.
        if !isReviewing { model.beginSpeakerReview(entry.label, of: item) }
        closeTranscriptSearch()
        model.jumpToTranscript(seconds)
      },
      resolve: { model.namingEvidence($0, of: item) },
      source: grouped ? "转写" : nil,
      adoptDisabled: model.speakerReviewDrafts[entry.label] != nil
    )
    .disabled(!model.canEditTranscript(for: item))
  }

  private func showOnlySpeaker(_ label: String, of item: MeetingLibraryItem) {
    if transcriptRail.navigation.viewing != nil || model.speakerReviewLabel != label { selectSpeaker(label, of: item) }
    model.showOnlyReviewedSpeaker(of: item)
  }

  private func showSpeakerContext(_ label: String, of item: MeetingLibraryItem) {
    closeTranscriptSearch()
    // 只有显式跟读才移动正文。
    if model.speakerReviewLabel == label {
      model.showSpeakerReviewContext(of: item)
    } else {
      model.beginSpeakerReview(label, of: item)
    }
  }

  private func speakerReviewActions(
    _ entry: MeetingLibraryModel.SpeakerRosterEntry, item: MeetingLibraryItem
  ) -> some View {
    let excluded = item.excludedSpeakers.contains(entry.label)
    let contextRevision = model.transcriptContextRevision
    let name = entry.name.isEmpty ? entry.label : entry.name
    let status = speakerReadingStatus(name, item: item)
    let reading = HStack(spacing: Tokens.V1.Space.xs) {
      Button("只看此人") { showOnlySpeaker(entry.label, of: item) }
        .runtimeAccessibilityIdentifier("transcript.naming.only")
      Button("跟读") { showSpeakerContext(entry.label, of: item) }
        .runtimeAccessibilityIdentifier("transcript.naming.context")
    }
    .buttonStyle(.v1Outline.height(Tokens.V1.Size.controlSm))
    .fixedSize()
    let participation = Button(excluded ? "恢复这一组的纪要参与" : "这一组不进纪要") {
      guard model.isCurrentTranscriptUIContext(for: item, revision: contextRevision)
      else { return }
      model.setSpeakerExcluded(entry.label, excluded: !excluded, of: item)
    }
    .buttonStyle(.v1Outline.height(Tokens.V1.Size.controlSm))
    .disabled(!model.canEditTranscript(for: item))
    .fixedSize()
    .runtimeAccessibilityIdentifier("transcript.naming.exclude")
    return VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      if let status {
        reading
        Text(status)
        participation
      } else {
        HStack(spacing: Tokens.V1.Space.xs) {
          reading
          Spacer(minLength: .zero)
          participation
        }
      }
    }
    .readingText(Tokens.V1.Text.meta)
    .foregroundStyle(Tokens.V1.Color.quietInk)
  }

  /// 只在要解释为什么没有上一处、下一处时写。
  private func speakerReadingStatus(_ name: String, item: MeetingLibraryItem) -> String? {
    if model.speakerFilters == [name] { return "点“跟读”逐处核对" }
    return model.displaySpeakers(for: item).contains(name) ? nil : "暂无可跟读发言"
  }

  // MARK: 底部

  @ViewBuilder
  private func speakerRailFooter(_ item: MeetingLibraryItem) -> some View {
    // 从核对栏改的写在那一段下面，这里不重复。
    let namingError = showsReviewError(item) ? nil : model.namingError(for: item)
    let error = namingError == MeetingLibraryModel.staleSpeakerNotice ? nil : namingError
    if error != nil || item.hasFormalMinutes {
      Rectangle().fill(Tokens.V1.Color.matrix).frame(height: Tokens.V1.Size.controlRuleWidth)
        .padding(.horizontal, Tokens.V1.Space.md)
        .allowsHitTesting(false)
      VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
        if let error {
          Text(error)
            .foregroundStyle(Tokens.V1.Color.warn)
            .fixedSize(horizontal: false, vertical: true)
            .runtimeAccessibilityIdentifier("transcript.naming.error")
        }
        if item.hasFormalMinutes {
          Text("纪要不会自动更新")
            .foregroundStyle(Tokens.V1.Color.quietInk)
            .fixedSize(horizontal: false, vertical: true)
          Button("重新生成纪要…") { model.requestMinutes(for: item) }
            .buttonStyle(.v1Outline)
            .disabled(!model.canGenerateMinutes(for: item))
            .runtimeAccessibilityIdentifier("transcript.naming.regenerate")
        }
      }
      .readingText(Tokens.V1.Text.meta)
      .padding(.horizontal, Tokens.V1.Space.md)
      .padding(.vertical, Tokens.V1.Space.sm)
    }
  }
}

private enum SpeakerRosterMetrics {
  static let row = Tokens.V1.Size.chipsRowHeight
  static let pad = Tokens.V1.Space.xs
  static let more = Tokens.V1.Size.controlSm

  static func full(_ count: Int) -> CGFloat { CGFloat(count) * row + 2 * pad }

  /// 下面还有人时，放得下几个整行；留出箭头那一条。
  static func rows(in height: CGFloat) -> CGFloat { max(((height - pad - more) / row).rounded(.down), 1) }

  static func height(_ count: Int, limit: CGFloat) -> CGFloat {
    full(count) <= limit ? full(count) : pad + rows(in: limit) * row + more
  }
}

/// 名单下面还有人时的箭头，点一下往下翻。读屏本来就能逐个走完名单，不另报。
private struct SpeakerRosterMore: View {
  let action: () -> Void

  var body: some View {
    Button(action: action) { Image(systemName: "chevron.down") }
      .buttonStyle(.v1Icon.height(SpeakerRosterMetrics.more))
      .frame(maxWidth: .infinity)
      .accessibilityHidden(true)
      .runtimeAccessibilityIdentifier("transcript.naming.roster-more")
  }
}

/// 名单里要问「是你吗」的那一行。
private struct AskedRow: Equatable {
  let label: String
  let row: Int
}

/// 名单。放不下时按整行收，下面留一条箭头，翻到底箭头消失。
private struct SpeakerRosterList<Rows: View>: View {
  let count: Int
  let limit: CGFloat
  let shown: String?
  let request: UUID?
  var asked: AskedRow?
  @ViewBuilder let rows: () -> Rows
  @State private var position = ScrollPosition()
  @State private var offset: CGFloat = 0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let height = SpeakerRosterMetrics.height(count, limit: limit)
    let isCut = height < SpeakerRosterMetrics.full(count)
    let visible = isCut ? height - SpeakerRosterMetrics.more : height
    // 最后一行露全就算到底，不计下面的留白。
    let end = SpeakerRosterMetrics.full(count) - SpeakerRosterMetrics.pad - visible
    VStack(spacing: .zero) {
      ScrollViewReader { proxy in
        ScrollView {
          VStack(alignment: .leading, spacing: .zero) { rows() }.padding(SpeakerRosterMetrics.pad)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollPosition($position)
        .onScrollGeometryChange(for: CGFloat.self, of: \.contentOffset.y) { offset = $1 }
        .onChange(of: shown, initial: true) { _, label in
          if let label { proxy.scrollTo(label) }
        }
        // 放在选中的人后面：比对晚到会重建名单，也要露出要问的那一行。选中的是谁，下面昵称框上写着。
        .onChange(of: asked, initial: true) { _, asked in
          if let asked { proxy.scrollTo(asked.label) }
        }
        .onChange(of: request) { _, _ in
          if let shown { proxy.scrollTo(shown) }
        }
      }
      .frame(height: visible)
      if isCut {
        SpeakerRosterMore {
          withAnimation(reduceMotion ? nil : .easeOut(duration: Tokens.V1.Motion.base)) {
            position.scrollTo(y: min(offset + visible - SpeakerRosterMetrics.pad, end))
          }
        }
        .opacity(offset < end - 1 ? 1 : 0)
        .disabled(offset >= end - 1)
      }
    }
  }
}

/// 有人选中时的核对栏。昵称框一直钉住。
/// 高窗：名单在上单独滚；操作和逐句列表够高时各占一块，不够就一起滚。
/// 矮窗：昵称框提到最上面，名单、操作和逐句列表合成一块滚，点了人就滚到他的操作，免得逐句列表露不出来。
/// 昵称框和操作在各种排法里都是同一个视图，拉窗口时光标和查到一半的声音参考不会丢。
private struct SpeakerReviewLayout<Rows: View, Name: View, Controls: View>: View {
  /// 换人、换稿就重来。
  let person: String
  let shown: String
  let count: Int
  /// 用户点了人才有；默认选中没有。
  let request: UUID?
  let asked: AskedRow?
  let lines: SpeakerPlaybackLines
  @ViewBuilder let rows: () -> Rows
  @ViewBuilder let name: () -> Name
  @ViewBuilder let controls: () -> Controls
  @State private var nameHeight: CGFloat = 0
  @State private var controlsHeight: CGFloat = 0
  @State private var position = ScrollPosition()
  @State private var offset: CGFloat = 0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  /// 名单最多占栏高的份额，超出自己滚。
  private static var rosterShare: CGFloat { 0.4 }
  /// 名单和昵称框下面至少留这么高才分开排：两排按钮、说明，加两三句。
  private static var minReviewHeight: CGFloat { Tokens.V1.Size.control * 11 }
  /// 列表单独滚时至少要有两句的高。
  private static var minLinesHeight: CGFloat { Tokens.V1.Size.control * 5 }

  private struct Follow: Equatable {
    let person: String
    let request: UUID?
    let isShort: Bool
  }

  var body: some View {
    GeometryReader { area in
      let maxRoster = (area.size.height + Tokens.V1.Size.barHeight) * Self.rosterShare
      // 给逐句列表留位。名单高度不随异步到达的核对提示变化，避免挪动昵称框。
      let limit = min(maxRoster, SpeakerRosterMetrics.pad + 4 * SpeakerRosterMetrics.row + SpeakerRosterMetrics.more)
      let rest = area.size.height - SpeakerRosterMetrics.height(count, limit: limit) - nameHeight
      let isShort = rest < Self.minReviewHeight
      let room = isShort ? area.size.height - nameHeight : rest
      let splits = !isShort && rest - controlsHeight >= Self.minLinesHeight
      VStack(alignment: .leading, spacing: .zero) {
        if !isShort {
          SpeakerRosterList(count: count, limit: limit, shown: shown, request: request, asked: asked, rows: rows)
            .overlay(alignment: .bottom) { rule }
        }
        name().id(person)
          .onGeometryChange(for: CGFloat.self, of: \.size.height) { nameHeight = $0 }
          .overlay(alignment: .bottom) { if isShort { rule } }
          // 昵称框下面的名单盖在后面几块上面。
          .zIndex(1)
        ScrollViewReader { proxy in
          ScrollView {
            VStack(alignment: .leading, spacing: .zero) {
              if isShort {
                VStack(alignment: .leading, spacing: .zero) { rows() }
                  .padding(SpeakerRosterMetrics.pad)
                  .overlay(alignment: .bottom) { rule }
                  .padding(.bottom, Tokens.V1.Space.sm)
              }
              controls().id(person)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { controlsHeight = $0 }
              if !splits { lines.scrolling(proxy) }
            }
          }
          .scrollBounceBehavior(.basedOnSize)
          .scrollPosition($position)
          .onScrollGeometryChange(for: CGFloat.self, of: \.contentOffset.y) { offset = $1 }
        }
        .frame(height: max(splits ? controlsHeight : room, 0))
        .overlay(alignment: .bottom) { if isShort { rosterMore(room) } }
        if splits {
          ScrollViewReader { proxy in
            ScrollView { lines.scrolling(proxy) }
              .scrollBounceBehavior(.basedOnSize)
          }
          .id(person)
        }
      }
      .onChange(of: Follow(person: person, request: request, isShort: isShort), initial: true) { old, new in
        let isPick = old.isShort == new.isShort && old.request != new.request
        // 晚一拍再滚：和换人同一拍滚，新昵称框拿不到焦点。
        Task { @MainActor in
          withAnimation(isPick && !reduceMotion ? .easeOut(duration: Tokens.V1.Motion.base) : nil) {
            position.scrollTo(y: !new.isShort ? 0 : new.request != nil ? controlsTop : askedTop(room))
          }
        }
      }
    }
  }

  /// 矮窗打开时，要问的那一行露在最下面；本来就看得到时不滚。
  private func askedTop(_ room: CGFloat) -> CGFloat {
    guard let asked else { return 0 }
    return max(CGFloat(asked.row + 1) - SpeakerRosterMetrics.rows(in: room), 0) * SpeakerRosterMetrics.row
  }

  private var controlsTop: CGFloat { SpeakerRosterMetrics.full(count) }

  private var rule: some View {
    Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
  }

  /// 矮窗里名单还没露完时，同样按整行收，下面放箭头，点一下到操作。
  @ViewBuilder
  private func rosterMore(_ room: CGFloat) -> some View {
    let visible = SpeakerRosterMetrics.pad + SpeakerRosterMetrics.rows(in: room) * SpeakerRosterMetrics.row
    let isCut = SpeakerRosterMetrics.full(count) - SpeakerRosterMetrics.pad - offset > room
    if isCut, room > visible {
      SpeakerRosterMore {
        withAnimation(reduceMotion ? nil : .easeOut(duration: Tokens.V1.Motion.base)) {
          position.scrollTo(y: min(offset + visible - SpeakerRosterMetrics.pad, controlsTop))
        }
      }
      .frame(height: room - visible, alignment: .top)
      .background(Tokens.V1.Color.panel)
    }
  }
}
