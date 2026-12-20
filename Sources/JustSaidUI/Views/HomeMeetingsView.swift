import AppKit
import JustSaidCore
import SwiftUI

struct HomeMeetingsView: View {
  @ObservedObject var model: MeetingLibraryModel
  @ObservedObject var coordinator: AppCoordinator
  @Environment(\.minutesUsesChatGPTPlan) private var minutesUsesChatGPTPlan
  @Environment(\.postMeetingTranscriptionSettings) private var transcriptionSettings
  @State private var filter = HomeMeetingFilter.all
  @State private var renameTarget: MeetingLibraryItem?
  @State private var renamedTitle = ""

  private var meetings: [MeetingLibraryItem] { model.meetings.filter { $0.status != .recording } }

  /// 首页是**待办面板**,回答「我最近在忙什么、有什么没收尾」;
  /// 会议库是**检索面板**,回答「我要找某一场会」。
  /// 2026-09-20 owner:两页原来都显示全部会议,底部那句「在会议库里看全部 N 场」
  /// 因此是假的——点进去看到的是同一批,只是多了筛选与分组。首页截断到最近若干场,
  /// 那句话才成立,两页的职责也才分得开。
  nonisolated static let recentLimit = 8

  // 首页在 onAppear 才开始首次读取，首帧还没有 isReloading 信号。
  private var waitingForMeetings: Bool {
    model.meetings.isEmpty && (model.reloadGeneration == 0 || model.isReloading)
  }

  private var hasQuery: Bool {
    !model.librarySearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
        step: nextStep(item, state: state, transcription: transcription))
    }
    let hasAction = visibleMeetings.contains { entry in
      if case .action = entry.step { return true }
      return false
    }
    let calendar = SystemTimeZone.calendar
    let groups = Dictionary(grouping: visibleMeetings) { calendar.startOfDay(for: $0.item.startedAt) }
    VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
      HStack(spacing: Tokens.V1.Space.lg) {
        Text("最近的会").font(Tokens.V1.Text.title.font)
        HStack(spacing: Tokens.V1.Space.s2xs) {
          ForEach(HomeMeetingFilter.allCases, id: \.self) { candidate in
            let selected = filter == candidate
            Button {
              HangSentinel.shared.note("home:filter:\(candidate.rawValue)")
              filter = candidate
            } label: {
              HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.s2xs) {
                Text(candidate.title)
                if candidate != .all {
                  if waitingForMeetings {
                    Text("0").font(Tokens.V1.Text.meta.font.monospacedDigit())
                      .hidden().accessibilityHidden(true)
                  } else {
                    let count = meetings.filter { candidate.matches(model.pipelineState(for: $0)) }.count
                    Text("\(count)")
                      .font(Tokens.V1.Text.meta.font.monospacedDigit())
                      .runtimeAccessibilityIdentifier("home.filter.\(candidate.rawValue).count-\(count)")
                  }
                }
              }
              .font(selected ? Tokens.V1.Text.strong.font : Tokens.V1.Text.label.font)
              .foregroundStyle(selected ? Tokens.V1.Color.ink : Tokens.V1.Color.ink3)
              .padding(.horizontal, Tokens.V1.Space.sm)
              .frame(height: Tokens.V1.Size.control)
              .background(
                selected ? Tokens.V1.Color.paper2 : .clear,
                in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.md))
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .runtimeAccessibilityIdentifier("home.filter.\(candidate.rawValue)")
          }
        }
        Spacer(minLength: 0)
        if model.isLibrarySearching && !visibleMeetings.isEmpty {
          ProgressView().controlSize(.small).accessibilityLabel("正在搜索原话")
        }
        if !meetings.isEmpty {
          Button { coordinator.openLibrary() } label: {
            HStack(spacing: Tokens.V1.Space.s3xs) {
              Text("全部 \(meetings.count) 场")
              Image(systemName: "chevron.right").imageScale(.small)
            }
            .font(Tokens.V1.Text.label.font)
            .foregroundStyle(Tokens.V1.Color.ink2)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .help("在会议库里看全部 \(meetings.count) 场")
          .accessibilityLabel("在会议库里看全部 \(meetings.count) 场")
        }
      }
      if let error = model.importError { homeError(error) }
      if let error = model.deletionError ?? model.titleError ?? model.exportError {
        homeError(error)
      }
      if let notice = model.exportNotice { Text(notice).font(Tokens.V1.Text.meta.font) }
      if model.isImporting { Text("正在导入录音…").font(Tokens.V1.Text.meta.font) }
      if visibleMeetings.isEmpty {
        listStatus.padding(.vertical, Tokens.V1.Space.lg)
      }
      LazyVStack(alignment: .leading, spacing: 0) {
        ForEach(groups.keys.sorted(by: >), id: \.self) { day in
          let entries = groups[day] ?? []
          Text(ChineseDateText.dayHeader(day))
            .font(Tokens.V1.Text.meta.font)
            .foregroundStyle(Tokens.V1.Color.ink3)
            .padding(.top, Tokens.V1.Space.md)
            .padding(.bottom, Tokens.V1.Space.s2xs)
            .accessibilityAddTraits(.isHeader)
          ForEach(entries) { item in
            row(item, reserveAction: hasAction)
              .overlay(alignment: .bottom) {
                if item.id != entries.last?.id {
                  Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
                }
              }
          }
        }
      }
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
    .confirmationDialog(
      "生成纪要",
      isPresented: Binding(
        get: { model.pendingMinutesGeneration != nil },
        set: { if !$0 { model.pendingMinutesGeneration = nil } }),
      titleVisibility: .visible, presenting: model.pendingMinutesGeneration
    ) { item in
      Button(MinutesGenerationScope.chineseOnly.actionTitle(usesChatGPTPlan: minutesUsesChatGPTPlan)) {
        model.generateMinutes(for: item, scope: .chineseOnly)
      }
      .disabled(!model.canGenerateMinutes(for: item))
      Button(MinutesGenerationScope.bilingual.actionTitle(usesChatGPTPlan: minutesUsesChatGPTPlan)) {
        model.generateMinutes(for: item, scope: .bilingual)
      }
      .disabled(!model.canGenerateMinutes(for: item))
      Button("取消", role: .cancel) {}
    } message: { _ in
      Text("一种语言一次模型调用。只按盘上的转写生成，不重新精转、不按录音时长计费。")
    }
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

  @ViewBuilder private var listStatus: some View {
    if waitingForMeetings || model.isLibrarySearching {
      HStack(spacing: Tokens.V1.Space.xs) {
        ProgressView().controlSize(.small)
        Text(waitingForMeetings ? "正在读取会议库…" : "正在搜索原话…")
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
      }
      .runtimeAccessibilityIdentifier("home.meetings.loading")
    } else if meetings.isEmpty {
      V1EmptyState(inline: "还没有会议记录")
    } else if !hasQuery {
      V1EmptyState(inline: "没有符合当前筛选条件的会议")
    } else if filter != .all && !searchMatches.isEmpty {
      HStack(spacing: Tokens.V1.Space.xs) {
        Text("其他会议中有匹配的原话")
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
        Button("清除筛选") { filter = .all }
          .buttonStyle(.v1Quiet)
          .runtimeAccessibilityIdentifier("home.search.clear-filter")
      }
    } else {
      V1EmptyState(inline: "没有找到匹配的原话")
    }
  }

  private func homeError(_ text: String) -> some View {
    Text(text).font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.warn)
  }

  /// 一行:整行是一个入口,点开这场会(ui-polish A-08)。「操作」列只在有一步现在就能做时出描边按钮;
  /// 做不了的行留空,原因写在会名下一行,不藏在悬停里。看详情、看进度都是点这一行,不再各挂一颗按钮。
  private func row(_ entry: HomeRow, reserveAction: Bool) -> some View {
    let item = entry.item
    return Button { open(item) } label: {
      rowLabel(entry, reserveAction: reserveAction)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .background(HomeRowHover())
    .accessibilityAction(named: "打开这场会") { open(item) }
    // 下一步有自己的点击区和键盘焦点，只盖住行尾预留的操作列。
    .overlay(alignment: .trailing) {
      if case .action(let title) = entry.step {
        Button(title) { next(item, state: entry.state, transcription: entry.transcription) }
          .buttonStyle(V1ButtonStyle.v1Outline.height(Tokens.V1.Size.controlSm))
          // 按钮名进标识:后台检查读不到文字,靠它核对缺口没有把真实下一步盖掉
          // (PR #381 评审:把「去确认」加回首页时没有检查变红)。只画可点的,所以总是 on。
          .runtimeAccessibilityIdentifier("home.meeting.\(item.id).next.\(title).on")
          .frame(width: Tokens.V1.Size.homeColAction, alignment: .trailing)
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

  private func rowLabel(_ entry: HomeRow, reserveAction: Bool) -> some View {
    let item = entry.item
    let step = entry.step
    return HStack(spacing: Tokens.V1.Space.sm) {
      Text(ChineseDateText.time(item.startedAt))
        .font(Tokens.V1.Text.timecode.font)
        .foregroundStyle(Tokens.V1.Color.ink3)
        .frame(width: Tokens.V1.Size.homeColTime, alignment: .leading)
      Image(systemName: item.isImportedRecording ? "square.and.arrow.up" : "waveform")
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.ink3)
        .frame(width: Tokens.V1.Space.md)
        .accessibilityLabel(item.isImportedRecording ? "导入录音" : "本机录制")
      VStack(alignment: .leading, spacing: Tokens.V1.Space.s3xs) {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
          Text(item.title).font(Tokens.V1.Text.body.font).lineLimit(1).help(item.title)
          if let client = item.client, !client.isEmpty {
            // 会名优先，但给客户留出最多四个字符的实际字宽，避免只剩省略号。
            ZStack(alignment: .leading) {
              Text(client.prefix(ClientMonogram.maxLength))
                .fixedSize(horizontal: true, vertical: false)
                .hidden()
                .accessibilityHidden(true)
              Text(client)
            }
            .font(Tokens.V1.Text.micro.font)
            .foregroundStyle(Tokens.V1.Color.ink2)
            .lineLimit(1)
            .help(client)
            .padding(.horizontal, Tokens.V1.Space.s2xs)
            .padding(.vertical, Tokens.V1.Size.controlRuleWidth)
            .overlay(
              RoundedRectangle(cornerRadius: Tokens.V1.Radius.xs)
                .strokeBorder(Tokens.V1.Color.rule, lineWidth: Tokens.V1.Size.controlRuleWidth)
            )
            .layoutPriority(-1)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if case .blocked(let reason?) = step {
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
      HStack(spacing: Tokens.V1.Space.xs) {
        if let project = item.project, !project.isEmpty {
          Image(systemName: "folder").accessibilityHidden(true)
          Text(project).lineLimit(1).help(project)
        }
      }
      .font(Tokens.V1.Text.meta.font)
      .foregroundStyle(Tokens.V1.Color.ink3)
      .frame(width: Tokens.V1.Size.homeColProject, alignment: .leading)
      Text(item.compactDurationLabel)
        .font(Tokens.V1.Text.meta.font.monospacedDigit())
        .foregroundStyle(Tokens.V1.Color.ink3)
        .lineLimit(1)
        .frame(width: Tokens.V1.Size.libraryColDuration, alignment: .trailing)
      Group {
        let outcome = MeetingOutcomePill.outcome(for: entry.state)
        if outcome.isDone {
          Text("已有纪要")
            .font(Tokens.V1.Text.meta.font)
            .foregroundStyle(outcome.foreground)
            .padding(.horizontal, Tokens.V1.Space.xs)
            .runtimeAccessibilityIdentifier("meeting.outcome.已有纪要")
        } else {
          MeetingOutcomePill(outcome)
        }
      }
      .frame(width: Tokens.V1.Size.homeColState, alignment: .trailing)
      if reserveAction {
        Color.clear.frame(width: Tokens.V1.Size.homeColAction, height: Tokens.V1.Size.controlSm)
      }
    }
    .padding(.vertical, Tokens.V1.Space.xs)
    .frame(minHeight: Tokens.V1.Size.rowHome)
  }

  /// 可见列表只算一遍可执行性，日期组之间不会因为某一组没有下一步而错列。
  private struct HomeRow: Identifiable {
    let item: MeetingLibraryItem
    let state: MeetingPipelineState
    let transcription: TranscriptionActionOption?
    let step: HomeRowStep
    var id: String { item.id }
  }

  private enum HomeRowStep: Equatable {
    /// 现在就能做的下一步,按钮名。
    case action(String)
    /// 有下一步但现在做不了;原因有就写在会名下一行。
    case blocked(String?)
    /// 没有要做的(或要做的就是打开这场会):操作列留空,点行。
    case none
  }

  /// 进行中、已有正式纪要时只是「看」,点行就到;转写这一步没完成时由单场投影给名字与可用态(票 07)。
  private func nextStep(
    _ item: MeetingLibraryItem, state: MeetingPipelineState, transcription: TranscriptionActionOption?
  ) -> HomeRowStep {
    if isViewing(state) { return .none }
    if let transcription {
      return model.canStart(transcription, for: item)
        ? .action(transcription.action.primaryTitle)
        : .blocked(transcription.block?.text ?? model.minutesBlockedReason(for: item))
    }
    switch state.nextAction {
    case .generateMinutes, .regenerateMinutes:
      return model.canGenerateMinutes(for: item)
        ? .action("生成纪要") : .blocked(model.minutesBlockedReason(for: item))
    case .retryTranscription, .none:
      return .none
    }
  }

  private func isViewing(_ state: MeetingPipelineState) -> Bool {
    state.transcription == .inProgress || state.minutes == .inProgress || state.hasFormalMinutes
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

  private func open(_ item: MeetingLibraryItem) {
    coordinator.openLibrary(focus: item.paths.directory)
    coordinator.librarySelectedTab = item.hasFormalMinutes ? .minutes : .onePage
  }

  private func export(_ item: MeetingLibraryItem) {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.canCreateDirectories = true
    panel.prompt = "导出"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    model.exportMeetingPackage(for: item, to: url)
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
    case .transcription: return state.transcription == .notStarted || state.transcription == .failed
    case .minutes: return LibraryQueueFilter.awaitingMinutes.matches(state)
    }
  }
}

private struct HomeRowHover: View {
  @State private var hovered = false
  var body: some View {
    RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm)
      .fill(hovered ? Tokens.V1.Color.paper2 : .clear)
      .onHover { hovered = $0 }
  }
}
