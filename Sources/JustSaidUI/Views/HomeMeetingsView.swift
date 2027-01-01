import AppKit
import JustSaidCore
import SwiftUI

struct HomeMeetingsView: View {
  @ObservedObject var model: MeetingLibraryModel
  @ObservedObject var coordinator: AppCoordinator
  let layout: HomeLayout
  @Environment(\.postMeetingTranscriptionSettings) private var transcriptionSettings
  @State private var renameTarget: MeetingLibraryItem?
  @State private var renamedTitle = ""
  @State private var packageRequest: RecapOutputRequest?
  @Environment(\.exportDirectoryChooser) private var exportDirectoryChooser
  @FocusState private var searchFocused: Bool

  private var filter: HomeMeetingFilter { coordinator.homeMeetingFilter }

  private var meetings: [MeetingLibraryItem] { model.meetings.filter { $0.status != .recording } }

  /// 首页是**待办面板**,回答「我最近在忙什么、有什么没收尾」;
  /// 会议库是**检索面板**,回答「我要找某一场会」。
  /// 2026-09-20 owner:两页原来都显示全部会议,底部那句「在会议库里看全部 N 场」
  /// 因此是假的——点进去看到的是同一批,只是多了筛选与分组。首页截断到最近若干场,
  /// 那句话才成立,两页的职责也才分得开。
  nonisolated static let recentLimit = 8

  // 首页在 onAppear 才开始首次读取，首帧还没有 isReloading 信号。已知是空库时直接写「还没有会议记录」。
  private var waitingForMeetings: Bool {
    model.meetings.isEmpty && !model.expectsNoMeetings
      && (model.reloadGeneration == 0 || model.isReloading)
  }

  /// 确认一场会都没有：没东西可搜可筛，首行不画。还没读完、没读出来时照旧画。
  /// 只有正在录的那一场时，列表里也还没有会。
  private var isEmptyLibrary: Bool {
    meetings.isEmpty && (model.expectsNoMeetings || !model.meetings.isEmpty)
  }

  /// 唯一的一场正在录：上面的卡在说它，下面不写「还没有会议记录」。
  private var isRecordingFirstMeeting: Bool {
    meetings.isEmpty && !model.meetings.isEmpty
  }

  private var hasQuery: Bool {
    !model.librarySearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  /// 带着搜索词回到首页，列表读完才开始搜。这时还不知道有没有，不写「没有找到」。
  private var isRestoringSearch: Bool {
    hasQuery && model.librarySearchResults.isEmpty && (model.reloadGeneration == 0 || model.isReloading)
  }

  private var searchMatches: [MeetingLibraryItem] {
    guard hasQuery else { return meetings }
    let hits = Set(model.librarySearchResults.map(\.meetingID))
    return meetings.filter { hits.contains($0.id) }
  }

  private var matching: [MeetingLibraryItem] {
    searchMatches.filter { filter.matches(model.pipelineState(for: $0)) }
  }

  /// 只有「近 8 场」这一档截断。其余筛选不截断(owner 2026-09-20):
  /// 「没做纪要 1」若那一场在三个月前,截断会把它藏起来——而那正是最需要看见的。
  /// 这样每个页签的数字都等于你能看到的行数。
  private var items: [MeetingLibraryItem] {
    filter == .all ? Array(matching.prefix(Self.recentLimit)) : matching
  }

  var body: some View {
    let visibleMeetings = items.map { item in
      let state = model.pipelineState(for: item)
      let transcription = model.transcriptionActions(for: item).primary
      return HomeRow(
        item: item, state: state, transcription: transcription,
        step: model.nextStep(item, state: state, transcription: transcription))
    }
    let calendar = SystemTimeZone.calendar
    let groups = Dictionary(grouping: visibleMeetings) { calendar.startOfDay(for: $0.item.startedAt) }
    VStack(alignment: .leading, spacing: 0) {
      let hasMessages = !messages.isEmpty || model.isImporting
      if !isEmptyLibrary {
        toolRow(searchingInPlace: model.isLibrarySearching && !visibleMeetings.isEmpty)
      }
      if hasMessages {
        VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
          ForEach(messages, id: \.self, content: messageRow)
          if model.isImporting { Text("正在导入录音…") }
        }
        .font(Tokens.V1.Text.meta.font)
        .padding(.top, Tokens.V1.Space.sm)
      }
      if visibleMeetings.isEmpty, !isRecordingFirstMeeting {
        // 上面没有首行也没有提示时，它就是第一行，不再隔开。
        listStatus.padding(.top, isEmptyLibrary && !hasMessages ? 0 : layout.blockGap)
      }
      LazyVStack(alignment: .leading, spacing: 0) {
        ForEach(groups.keys.sorted(by: >), id: \.self) { day in
          let rows = groups[day] ?? []
          ForEach(rows) { entry in
            row(entry, day: rows.first?.id == entry.id ? day : nil)
              .overlay(alignment: .bottom) {
                Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
              }
          }
        }
      }
      .padding(.top, layout.listGap)
    }
    .runtimeAccessibilityIdentifier("home.meetings")
    .confirmationDialog(
      "删除会议？",
      isPresented: Binding(
        get: { model.pendingDeletion != nil }, set: { if !$0 { model.pendingDeletion = nil } }),
      titleVisibility: .visible, presenting: model.pendingDeletion
    ) { item in
      Button("删除「\(item.title)」", role: .destructive) {
        Task { await model.confirmDeletion(of: item) {} }
      }
      Button("取消", role: .cancel) {}
    } message: { _ in
      Text("这场会议的录音、转写、补充记录和纪要会一并永久删除，无法恢复。已加入的待办与来源摘录会保留。")
        .runtimeAccessibilityIdentifier("meeting.delete.keeps-todos")
    }
    .modifier(TranscriptionConfirmationDialog(model: model, detailed: false))
    .onChange(of: transcriptionSettings, initial: true) { _, settings in
      model.transcriptionSettings = settings
    }
    .modifier(MinutesConfirmationDialog(model: model) { item in
      coordinator.openSpeakerReview(directory: item.paths.directory)
    })
    .sheet(item: $packageRequest) { request in
      MeetingRecapOutputSheet(
        output: request.output, onCopied: { _ in }, onExport: request.onExport,
        closePreview: { packageRequest = nil })
    }
    // 等导入时开了改名或导出，落地后不翻页，免得把它关掉。
    .onChange(of: renameTarget != nil || packageRequest != nil) { _, _ in model.stayAfterImport() }
    .alert(
      "重命名会议",
      isPresented: Binding(
        get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } }),
      presenting: renameTarget
    ) { item in
      TextField("会议名称", text: $renamedTitle)
      Button("保存") { _ = model.rename(item, to: renamedTitle) }
      Button("取消", role: .cancel) {}
    }
  }

  private func messageRow(_ text: String) -> some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      Text(text).foregroundStyle(Tokens.V1.Color.warn)
        .runtimeAccessibilityIdentifier("home.message", probeLabel: text)
      if let failure = model.deletionFailure, failure.text == text, let folder = failure.mixedFolder {
        RevealInFinderButton(folder: folder).buttonStyle(.v1Outline.height(Tokens.V1.Size.controlSm)).fixedSize()
          .runtimeAccessibilityIdentifier("home.message.reveal")
      }
    }
  }

  /// 导入、删除、改名、导出没成的原因。
  private var messages: [String] {
    [model.importError, model.deletionError ?? model.titleError ?? model.exportError?.listText].compactMap { $0 }
  }

  /// 搜索、筛选和「全部 N 场」同一行，搜索挨着它搜的列表。
  private func toolRow(searchingInPlace: Bool) -> some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      searchField
      HStack(spacing: Tokens.V1.Space.s2xs) {
        ForEach(HomeMeetingFilter.allCases, id: \.self, content: filterButton)
      }
      .fixedSize()
      Spacer(minLength: 0)
      if searchingInPlace {
        ProgressView().controlSize(.small).accessibilityLabel("正在搜索原话")
      }
      if !meetings.isEmpty {
        Button { coordinator.openLibrary() } label: {
          HStack(spacing: Tokens.V1.Space.s2xs) {
            Text("全部 \(meetings.count) 场")
            Image(systemName: "chevron.right").imageScale(.small)
          }
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.accent)
          .padding(.horizontal, Tokens.V1.Space.sm)
          .frame(height: Tokens.V1.Size.controlSm)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help("在会议库里看全部 \(meetings.count) 场")
        .accessibilityLabel("在会议库里看全部 \(meetings.count) 场")
      }
    }
    .background(alignment: .bottom) {
      Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
    }
  }

  private func filterButton(_ candidate: HomeMeetingFilter) -> some View {
    let selected = filter == candidate
    return Button {
      HangSentinel.shared.note("home:filter:\(candidate.rawValue)")
      coordinator.homeMeetingFilter = candidate
    } label: {
      HStack(spacing: Tokens.V1.Space.s2xs) {
        Text(candidate.title)
        if candidate != .all {
          // 还没读完时留着位置，读完不跳；没读出来时场数不知道，不写也不留位置。
          if waitingForMeetings {
            Text("0").hidden().accessibilityHidden(true)
          } else if !model.couldNotReadMeetings {
            let count = meetings.filter { candidate.matches(model.pipelineState(for: $0)) }.count
            Text("\(count)")
              .runtimeAccessibilityIdentifier("home.filter.\(candidate.rawValue).count-\(count)")
          }
        }
      }
      .monospacedDigit()
      .font(selected ? Tokens.V1.Text.strong.font : Tokens.V1.Text.label.font)
      .foregroundStyle(selected ? Tokens.V1.Color.accent : Tokens.V1.Color.ink2)
      .padding(.horizontal, Tokens.V1.Space.sm)
      .frame(height: layout.short ? Tokens.V1.Size.tabRowHeight : Tokens.V1.Size.barHeight)
      .overlay(alignment: .bottom) {
        if selected {
          Rectangle().fill(Tokens.V1.Color.accent)
            .frame(height: Tokens.V1.Size.tabUnderline)
            .padding(.horizontal, Tokens.V1.Space.sm)
        }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(selected ? .isSelected : [])
    .runtimeAccessibilityIdentifier("home.filter.\(candidate.rawValue)")
  }

  /// 搜的是全部会议 transcript.md 里的原话——不搜会名、客户、项目,
  /// 所以占位字只说「原话」,不承诺它搜不到的东西。
  private var searchField: some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      Image(systemName: "magnifyingglass").accessibilityHidden(true)
      TextField(
        "搜索全部会议的原话", text: $model.librarySearchQuery,
        prompt: Text("搜索全部会议的原话").foregroundColor(Tokens.V1.Color.ink3)
      )
        .textFieldStyle(.plain)
        .font(Tokens.V1.Text.label.font)
        .foregroundStyle(Tokens.V1.Color.ink)
        .focused($searchFocused)
        .runtimeAccessibilityIdentifier("home.search")
      if !model.librarySearchQuery.isEmpty {
        Button { model.librarySearchQuery = "" } label: {
          Image(systemName: "xmark.circle.fill")
        }
        .buttonStyle(.plain)
        .accessibilityLabel("清空搜索")
      }
    }
    .modifier(WorkspaceSearchField(focused: searchFocused))
    .contentShape(Rectangle())
    .onTapGesture { searchFocused = true }
    // 输入框自己不接快捷键，⇧⌘F 由垫在后面、看不见的按钮接。
    .background {
      Button("") { searchFocused = true }
        .keyboardShortcut("f", modifiers: [.command, .shift])
        .buttonStyle(.plain)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
    .help("搜索全部会议的原话  ⇧⌘F")
  }

  @ViewBuilder private var listStatus: some View {
    if waitingForMeetings || model.isLibrarySearching || isRestoringSearch {
      HStack(spacing: Tokens.V1.Space.xs) {
        ProgressView().controlSize(.small)
        Text(waitingForMeetings ? "正在读取会议库…" : "正在搜索原话…")
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
      }
      .runtimeAccessibilityIdentifier("home.meetings.loading")
    } else if model.couldNotReadMeetings {
      HStack(spacing: Tokens.V1.Space.xs) {
        V1EmptyState(inline: "无法读取会议，请确认存放会议的磁盘已连接。").fixedSize()
        Button("重试") { model.reload() }
          .buttonStyle(.v1Outline)
          .runtimeAccessibilityIdentifier("home.meetings.read-failed")
      }
    } else if meetings.isEmpty {
      V1EmptyState(inline: "还没有会议记录")
        .runtimeAccessibilityIdentifier("home.meetings.empty")
    } else if !hasQuery {
      V1EmptyState(inline: "没有符合当前筛选条件的会议")
    } else if filter != .all && !searchMatches.isEmpty {
      HStack(spacing: Tokens.V1.Space.xs) {
        Text("其他会议中有匹配的原话")
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
        Button("清除筛选") { coordinator.homeMeetingFilter = .all }
          .buttonStyle(.v1Quiet)
          .runtimeAccessibilityIdentifier("home.search.clear-filter")
      }
    } else {
      V1EmptyState(inline: "没有找到匹配的原话")
    }
  }

  /// 一行:整行是一个入口,点开这场会(ui-polish A-08)。现在就能做的下一步写成墨青文字,跟在状态后面;
  /// 做不了的不出动作,原因写在会名下一行,不藏在悬停里。看详情、看进度都是点这一行。
  private func row(_ entry: HomeRow, day: Date?) -> some View {
    let item = entry.item
    return Button { open(item) } label: {
      rowLabel(entry, day: day)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .background(HomeRowHover())
    .help(item.isImportedRecording ? "导入录音" : "本机录制")
    .accessibilityAction(named: "打开这场会") { open(item) }
    // 下一步有自己的点击区和键盘焦点，盖在状态列里给它留的那一格上，和会名第一行同一基线。
    .overlay(alignment: Alignment(horizontal: .trailing, vertical: .firstTextBaseline)) {
      if case .action(let title) = entry.step {
        let width =
          entry.showsOutcome
          ? Tokens.V1.Size.listColState - Self.outcomeWidth - Tokens.V1.Space.sm
          : Tokens.V1.Size.listColState
        let button = Button { next(item, state: entry.state, transcription: entry.transcription) } label: {
          nextLabel(title)
        }
        .buttonStyle(.plain)
        // 按钮名进标识:后台检查读不到文字,靠它核对缺口没有把真实下一步盖掉
        // (PR #381 评审:把「去确认」加回首页时没有检查变红)。只画可点的,所以总是 on。
        .runtimeAccessibilityIdentifier("home.meeting.\(item.id).next.\(title).on")
        if entry.state.hasFormalMinutes {
          // 让出状态图标和字间距。按钮与整行各自响应，图标和「已有纪要」仍打开会议。
          VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
            MeetingOutcomePill(MeetingOutcomePill.outcome(for: entry.state)).hidden()
            button.padding(.leading, Tokens.V1.Size.statusIcon + Tokens.V1.Space.s2xs)
          }
          .frame(width: Tokens.V1.Size.listColState, alignment: .leading)
        } else {
          button.frame(width: width, alignment: .leading)
        }
      }
    }
    // 行尾原来常驻一枚「⋯」(owner 2026-09-21:「这个点有啥用呢?也没啥用啊」)。
    // 里面的重命名 / 删除 / 导出不是没用,是不该占一整列常驻:收进右键菜单——Mac 上
    // 对某一行的次要操作本来就在右键里,需要时在,不需要时不占地方。
    .contextMenu {
      Button("重命名") {
        renamedTitle = item.title
        renameTarget = item
      }
      Button("导出") { export(item) }.disabled(!model.canExport(item))
      Divider()
      Button("删除", role: .destructive) { model.pendingDeletion = item }
        .disabled(!model.isDeletable(item))
    }
    .runtimeAccessibilityIdentifier("home.meeting.\(item.id)")
  }

  /// 「转写失败」这样四个字的状态占的宽，后面隔 12 接动作。
  private static let outcomeWidth =
    Tokens.V1.Size.statusIcon + Tokens.V1.Space.s2xs + 4 * Tokens.V1.Text.meta.size

  private func nextLabel(_ title: String) -> some View {
    Text(title)
      .font(Tokens.V1.Text.meta.font.weight(.semibold))
      .foregroundStyle(Tokens.V1.Color.accent)
      .lineLimit(1)
      .fixedSize()
      .padding(.vertical, Tokens.V1.Space.s2xs)
      .contentShape(Rectangle())
  }

  private func rowLabel(_ entry: HomeRow, day: Date?) -> some View {
    let item = entry.item
    return HStack(
      alignment: .firstTextBaseline, spacing: layout.compact ? Tokens.V1.Space.sm : Tokens.V1.Space.md
    ) {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
        if let day {
          Text(ChineseDateText.dayHeader(day))
            .font(Tokens.V1.Text.meta.font.weight(.semibold))
            .foregroundStyle(Tokens.V1.Color.readInk)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
        }
        Text(ChineseDateText.time(item.startedAt))
          .font(Tokens.V1.Text.label.font.monospacedDigit())
          .foregroundStyle(Tokens.V1.Color.quietInk)
      }
      .frame(width: layout.timeWidth, alignment: .leading)
      VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
        titleAndTags(item)
        if case .blocked(let reason?) = entry.step {
          Text(reason)
            .font(Tokens.V1.Text.meta.font)
            .foregroundStyle(Tokens.V1.Color.ink3)
            .lineLimit(1)
            .truncationMode(.tail)
            .help(reason)
            .runtimeAccessibilityIdentifier("home.meeting.\(item.id).blocked")
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      Text(item.compactDurationLabel)
        .font(Tokens.V1.Text.meta.font.monospacedDigit())
        .foregroundStyle(Tokens.V1.Color.ink3)
        .lineLimit(1)
        .frame(width: Tokens.V1.Size.libraryColDuration, alignment: .trailing)
      Group {
        if entry.state.hasFormalMinutes, case .action(let title) = entry.step {
          VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
            MeetingOutcomePill(MeetingOutcomePill.outcome(for: entry.state))
            nextLabel(title).hidden()
          }
        } else if entry.showsOutcome {
          MeetingOutcomePill(MeetingOutcomePill.outcome(for: entry.state))
        } else {
          Color.clear.frame(height: 0)
        }
      }
      .frame(width: Tokens.V1.Size.listColState, alignment: .leading)
    }
    .padding(.vertical, layout.short ? Tokens.V1.Space.s2xs : Tokens.V1.Space.xs)
    .frame(minHeight: layout.rowHeight)
    .padding(.top, day != nil && !layout.short ? Tokens.V1.Space.sm : 0)
  }

  /// 宽窗把短标签放在会名后，其余在下一行。会名最多两行。
  private func titleAndTags(_ item: MeetingLibraryItem) -> some View {
    let tags = [item.client, item.project].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    let title = Text(item.title).font(Tokens.V1.Text.stageBody.font.weight(.medium))
      .accessibilityLabel("\(item.title)，\(item.isImportedRecording ? "导入录音" : "本机录制")")
    let tagText = Text(tags)
      .font(Tokens.V1.Text.meta.font)
      .foregroundStyle(Tokens.V1.Color.ink3)
      .lineLimit(1)
    return ViewThatFits(in: .horizontal) {
      if layout.inlineTags {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.md) {
          title.lineLimit(1)
          if !tags.isEmpty { tagText }
        }
      }
      VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
        title.lineLimit(2).multilineTextAlignment(.leading).help(item.title)
        if !tags.isEmpty { tagText.help(tags) }
      }
    }
  }

  /// 可见列表只算一遍可执行性，日期组之间不会因为某一组没有下一步而错列。
  private struct HomeRow: Identifiable {
    let item: MeetingLibraryItem
    let state: MeetingPipelineState
    let transcription: TranscriptionActionOption?
    let step: HomeRowStep
    var id: String { item.id }

    /// 现在就能生成纪要的只写动作，不再写「待纪要」。
    @MainActor var showsOutcome: Bool {
      if case .action = step, case .pending = MeetingOutcomePill.outcome(for: state),
        state.transcription == .completed
      { return false }
      return true
    }
  }

  private func next(
    _ item: MeetingLibraryItem, state: MeetingPipelineState, transcription: TranscriptionActionOption?
  ) {
    HangSentinel.shared.note("home:next:\(transcription?.action.rawValue ?? state.nextAction.rawValue)")
    if let transcription {
      model.request(transcription, for: item)
    } else {
      model.requestMinutes(for: item)
    }
  }

  /// 搜着原话点开的，停在完整转写里第一处命中的那句。
  private func open(_ item: MeetingLibraryItem) {
    let directory = item.paths.directory
    if hasQuery, let hit = model.librarySearchResults.first(where: { $0.meetingID == item.id })?.hits.first {
      coordinator.openLibrary(
        focus: directory, from: .home, transcriptSeconds: TranscriptAnchor(timecode: hit.timestamp).seconds,
        transcriptLineKey: TranscriptSpeakerNaming.overrideKey(timestamp: hit.timestamp, index: hit.lineIndex),
        opensTranscript: true)
      return
    }
    coordinator.openLibrary(focus: directory, from: .home)
    coordinator.librarySelectedTab = item.hasFormalMinutes ? .minutes : .onePage
  }

  /// 和会议页、会议库同一个框：先说清包里有什么，再选文件夹。
  private func export(_ item: MeetingLibraryItem) {
    packageRequest = RecapOutputRequest(
      output: .package(hasImages: item.hasNoteImages),
      onExport: {
        MeetingPackageExportFlow.run(
          item: item, preselecting: nil, chooser: exportDirectoryChooser, model: model)
      })
  }
}

enum HomeMeetingFilter: String, CaseIterable {
  // 「完备度缺」(票 04 第一轮改名「有缺口」)2026-12-09 去掉:缺口不露在外层(capture-source-exit 票 04 第二轮)。
  case all, transcription, minutes
  var title: String {
    switch self {
    case .all: return "近 \(HomeMeetingsView.recentLimit) 场"
    // 措辞与会议库的 LibraryQueueFilter 对齐。后两档谓词完全相同,直接用同一个词;
    // 第一档在首页是「待转写 + 转写失败」的并集(没做过的也该出现在待办里),
    // 所以叫「转写未完成」(M4),而不是会议库那档只管失败的「转写失败」。
    case .transcription: return "转写未完成"
    case .minutes: return "待纪要"
    }
  }
  func matches(_ state: MeetingPipelineState) -> Bool {
    switch self {
    case .all: return true
    // 没有转写可做的不算没做完。
    case .transcription:
      return state.transcription == .failed || (state.transcription == .notStarted && !state.cannotTranscribe)
    case .minutes: return LibraryQueueFilter.awaitingMinutes.matches(state)
    }
  }
}

private struct HomeRowHover: View {
  @State private var hovered = false
  var body: some View {
    RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm)
      .fill(hovered ? Tokens.V1.Color.rowHover : .clear)
      .onHover { hovered = $0 }
  }
}
