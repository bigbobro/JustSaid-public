import JustSaidCore
import SwiftUI

/// 页面交给行动组件的东西。全部来自同一份原始纪要和它的投影；姓名只在显示时结算。
public struct RecapActionInput: Equatable {
  public var meetingID: UUID
  /// 要列的有效行动，原始纪要顺序（同一 ID 内容相同只一行，内容不同各一行）。
  public var rows: [SummaryActionItem]
  /// 一个 ID 对应几项不同内容的 ID。
  public var conflicting: Set<UUID>
  /// 同一份原始纪要的全部 `actionItems`（姓名结算前），只用来确认候选会话读的是这一版。
  public var documentActions: [SummaryActionItem]
  /// 行动 ID → 议题下标（原 topicTrail 下标）。
  public var topicIDs: [UUID: [Int]]
  /// 议题下标 → 题名，用于全场清单里的「在哪个议题」。空表示这份纪要没有可靠分题。
  public var topicTitles: [Int: String]
  /// 页面正在看最新中文版。历史和英文传 false：只列行动，不碰最新候选。
  public var editable: Bool
  /// 本机编号 → 显示名，只作用在显示上。
  public var references: [String: String]

  public init(
    meetingID: UUID, rows: [SummaryActionItem], conflicting: Set<UUID> = [],
    documentActions: [SummaryActionItem], topicIDs: [UUID: [Int]] = [:],
    topicTitles: [Int: String] = [:], editable: Bool, references: [String: String] = [:]
  ) {
    self.meetingID = meetingID
    self.rows = rows
    self.conflicting = conflicting
    self.documentActions = documentActions
    self.topicIDs = topicIDs
    self.topicTitles = topicTitles
    self.editable = editable
    self.references = references
  }

  /// 从同一版投影取：有效行动、冲突 ID、题内行动引用和题名。`recap` 必须建在姓名结算前的原始纪要上。
  public init(
    recap: MeetingRecap, meetingID: UUID, editable: Bool, references: [String: String] = [:]
  ) {
    var topicIDs: [UUID: [Int]] = [:]
    var titles: [Int: String] = [:]
    for topic in recap.topics {
      titles[topic.id] = topic.title
      for case .action(let id) in topic.items { topicIDs[id, default: []].append(topic.id) }
    }
    self.init(
      meetingID: meetingID, rows: recap.outputActions, conflicting: recap.conflictingActionIDs,
      documentActions: recap.document.actionItems, topicIDs: topicIDs, topicTitles: titles,
      editable: editable, references: references)
  }

  public func board(_ candidates: RecapCandidateSnapshot?) -> RecapActionBoard {
    RecapActionBoard(
      meetingID: meetingID, rows: rows, conflicting: conflicting, documentActions: documentActions,
      topicIDs: topicIDs, candidates: candidates, editable: editable)
  }

  func render(_ text: String) -> String {
    MeetingTranscriptSnapshot.renderSpeakerReferences(text, names: references)
  }

  private var displayedTopicTitles: [Int: String] {
    MeetingTopicTitles.resolve(topicTitles.mapValues(render))
  }

  /// 这一行所在的议题；没归到议题的是「其他行动」。这份纪要没有可靠分题时为空。
  func topics(of entry: RecapActionEntry) -> [(section: RecapSectionID, title: String)] {
    if topicTitles.isEmpty { return [] }
    if entry.topicIDs.isEmpty { return [(.other, "其他行动")] }
    let titles = displayedTopicTitles
    return entry.topicIDs.compactMap { id in titles[id].map { (.topic(id), $0) } }
  }

  /// 候选对应的那条行动属于哪个议题，给补全表单写在原句下面。对不上行动或没归题时为 nil。
  func topicTitle(ofCandidate id: UUID, in snapshot: RecapCandidateSnapshot) -> String? {
    guard let entry = board(snapshot).entries.first(where: { $0.state.candidateID == id }) else { return nil }
    let resolved = displayedTopicTitles
    let titles = entry.topicIDs.compactMap { resolved[$0] }
    return titles.isEmpty ? nil : titles.joined(separator: "、")
  }
}

/// 行动行的「原话」入口。02 用 03 的组件注入，按具体这一行取来源（不是按 UUID 或单个时间）：
/// `.environment(\.recapActionQuote) { row in AnyView(OriginalQuoteButton(sources: OriginalQuote.sources(for: row), …)) }`。
/// 不注入时退回原有的时间锚点回跳。
public struct RecapActionQuoteKey: EnvironmentKey {
  public static let defaultValue: (@MainActor @Sendable (SummaryActionItem) -> AnyView)? = nil
}

extension EnvironmentValues {
  public var recapActionQuote: (@MainActor @Sendable (SummaryActionItem) -> AnyView)? {
    get { self[RecapActionQuoteKey.self] }
    set { self[RecapActionQuoteKey.self] = newValue }
  }
}

/// 行动清单和正文之间的一点共用状态：要滚到哪一行、哪一行选中、要回到哪个议题。
@MainActor @Observable
final class RecapActionFocus {
  enum Target: Equatable {
    case top
    case row(String)
  }

  /// 清单滚到位就清掉。
  var target: Target?
  /// 从议题里的行动跳过来的那一行，点了别处就清。
  var selected: String?
  /// 从右栏点了题名，正文要滚到的那一节。
  var section: RecapSectionID?
  /// 右栏此刻画着处理面。只给 Esc 判断，不触发重画。
  @ObservationIgnored var railShowsProcessing = false
  /// 正文清单里每一行的中线离视口顶边多远。滚动时一直在变，不触发重画。
  @ObservationIgnored var rowMiddles: [String: CGFloat] = [:]

  func open(_ id: String) {
    selected = id
    target = .row(id)
  }

  func clear() {
    target = nil
    selected = nil
    section = nil
  }
}

/// 排在正文里的全场行动清单：会议记录的全部行动按时间排，含没归到议题的；可进入「处理待办候选」。
/// 只在右栏收起或放不下时用。加入、补全和核对沿用右栏的表单，这里不另做。
public struct RecapActionList: View {
  /// 处理状态记在页面的展开态里，用这个键。
  static let processingKey = "actions.processing"

  var input: RecapActionInput
  var todos: TodoPageModel?
  @Binding var isProcessing: Bool
  var onJump: (TimeInterval) -> Void
  /// 点题名跳到该议题；nil 表示「其他行动」。
  var onOpenTopic: (Int?) -> Void
  /// 标题右边的「复制行动清单…」。
  var outputs: AnyView?
  var focus = RecapActionFocus()

  @Environment(\.textScale) private var textScale

  /// 一行在滚动区里的标识。
  static func anchor(_ id: String) -> String { "recap.actions.row.\(id)" }

  public init(
    input: RecapActionInput, todos: TodoPageModel?, isProcessing: Binding<Bool>,
    onJump: @escaping (TimeInterval) -> Void, onOpenTopic: @escaping (Int?) -> Void
  ) {
    self.input = input
    self.todos = todos
    _isProcessing = isProcessing
    self.onJump = onJump
    self.onOpenTopic = onOpenTopic
  }

  public var body: some View {
    RecapCandidateReader(todos: todos) { snapshot in
      let board = input.board(snapshot)
      if !board.entries.isEmpty || !board.records.isEmpty {
        let processing = isProcessing && board.interactive
        VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
          if processing {
            // 只退出处理，不标记任何东西为完成。
            Button { isProcessing = false } label: {
              Label("返回清单", systemImage: "arrow.left").labelStyle(.titleAndIcon).contentShape(Rectangle())
            }
            .buttonStyle(.textAction)
            .font(Tokens.V1.Text.label.font)
            .foregroundStyle(Tokens.V1.Color.accent)
            .runtimeAccessibilityIdentifier("recap.actions.process.back")
          }
          // 放不下时「复制行动清单…」只剩图标，不截字。
          ViewThatFits(in: .horizontal) {
            titleRow(board, processing: processing, outputs: outputs.map { AnyView($0.labelStyle(.titleAndIcon)) })
            titleRow(board, processing: processing, outputs: outputs.map { AnyView($0.labelStyle(.iconOnly)) })
          }
          if let stat = board.statText {
            Text(stat)
              .font(Tokens.V1.Text.meta.font)
              .foregroundStyle(Tokens.V1.Color.ink3)
              .runtimeAccessibilityIdentifier("recap.actions.stat")
          }
          if processing, board.locked {
            Text("先在右栏完成或取消正在填写的表单。")
              .font(Tokens.V1.Text.meta.font)
              .foregroundStyle(Tokens.V1.Color.ink)
              .runtimeAccessibilityIdentifier("recap.actions.locked")
          }
          RecapActionRows(
            input: input, todos: todos, style: .page, processing: processing, focus: focus, onJump: onJump,
            onOpenSection: { section in
              if case .topic(let id) = section { onOpenTopic(id) } else { onOpenTopic(nil) }
            })
        }
        .frame(maxWidth: Tokens.V1.Size.readingMeasure(at: textScale), alignment: .leading)
        .runtimeAccessibilityIdentifier("recap.actions")
        .onChange(of: board.interactive) { _, interactive in
          if !interactive { isProcessing = false }
        }
      }
    }
  }

  private func titleRow(_ board: RecapActionBoard, processing: Bool, outputs: AnyView?) -> some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      RecapSectionHeader(
        title: processing ? "处理待办候选" : "行动清单", textStyle: Tokens.V1.Text.chapter, fillsWidth: false)
      if !processing {
        if !board.entries.isEmpty { V1CountText(board.entries.count) }
        outputs
      }
      Spacer(minLength: Tokens.V1.Space.xs)
      if processing {
        if let todos { RecapAddSelectedButton(todos: todos, locked: board.locked) }
      } else if board.interactive {
        Button("处理待办候选") { isProcessing = true }
          .buttonStyle(.v1Outline)
          .runtimeAccessibilityIdentifier("recap.actions.process")
      }
    }
  }
}

/// 右栏里的行动清单，连标题行。点「处理待办候选」原地换成处理面，正文照常读。
/// 和正文清单用同一版行动、同一份候选快照。
struct RecapActionRail: View {
  let input: RecapActionInput
  let todos: TodoPageModel?
  let width: CGFloat
  @Binding var isProcessing: Bool
  /// 平时和处理中各记各的滚动位置。
  let listOffset: Binding<CGFloat>?
  let processingOffset: Binding<CGFloat>?
  let focus: RecapActionFocus
  let onJump: (TimeInterval) -> Void
  let onOpenSection: (RecapSectionID) -> Void
  let onCollapse: () -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private static let topAnchor = "recap.actions.top"

  var body: some View {
    RecapCandidateReader(todos: todos) { snapshot in
      let board = input.board(snapshot)
      let processing = isProcessing && board.interactive
      // 处理中行尾要放按钮，事项占不到六成，一律两行式。
      let style: RecapActionRowStyle = !processing && RecapActionColumns.fitTable(in: width) ? .table : .rail
      // 在面板外面取：写在内容闭包里才读的话，面板看不出它变了，有时不重画，没写成的原因就不出来。
      let error = board.aligned ? todos?.candidateActionError : nil
      V1DetailPanel(
        title: processing ? "处理待办候选" : "行动清单",
        count: processing || board.entries.isEmpty ? nil : board.entries.count,
        subheader: board.statText, width: width, onCollapse: processing ? nil : onCollapse,
        collapseIdentifier: "recap.preview.collapse"
      ) {
        if processing {
          if let todos { RecapAddSelectedButton(todos: todos, locked: board.locked) }
          Button("完成") { isProcessing = false }
            .buttonStyle(.v1Outline.height(Tokens.V1.Size.controlSm))
            .runtimeAccessibilityIdentifier("recap.actions.process.back")
        } else if board.interactive {
          Button("处理待办候选") { isProcessing = true }
            .buttonStyle(.v1Outline.height(Tokens.V1.Size.controlSm))
            .runtimeAccessibilityIdentifier("recap.actions.process")
        }
      } content: {
        VStack(alignment: .leading, spacing: .zero) {
          // 固定在清单上面：处理的那一行可能已经滚下去了，失败要看得到。
          if let error {
            RecapActionError(text: error)
              .padding(.horizontal, Tokens.V1.Space.md)
          }
          if style == .table, !board.entries.isEmpty {
            RecapActionTableHeader()
          }
          ScrollViewReader { proxy in
            ScrollView {
              RecapActionRows(
                input: input, todos: todos, style: style, processing: processing, focus: focus, onJump: onJump,
                onOpenSection: onOpenSection
              )
              .padding(.horizontal, Tokens.V1.Space.md)
              .padding(.bottom, Tokens.V1.Space.md)
              .id(Self.topAnchor)
            }
            .scrollBounceBehavior(.basedOnSize)
            .rememberedScrollOffset(processing ? processingOffset : listOffset, versionedDocument: true)
            .onChange(of: focus.target, initial: true) { _, target in reveal(target, with: proxy) }
          }
          // 换了面就是另一个滚动区，各回各的位置。
          .id(processing)
        }
      }
      .onChange(of: board.interactive) { _, interactive in
        if !interactive { isProcessing = false }
      }
      .onChange(of: processing, initial: true) { _, shown in focus.railShowsProcessing = shown }
    }
    .onDisappear { focus.railShowsProcessing = false }
    .runtimeAccessibilityIdentifier("recap.actions")
  }

  private func reveal(_ target: RecapActionFocus.Target?, with proxy: ScrollViewProxy) {
    guard let target else { return }
    focus.target = nil
    withAnimation(reduceMotion ? nil : .easeOut(duration: Tokens.V1.Motion.base)) {
      switch target {
      case .top: proxy.scrollTo(Self.topAnchor, anchor: .top)
      case .row(let id): proxy.scrollTo(RecapActionList.anchor(id), anchor: .center)
      }
    }
  }
}

/// 题内「行动」。只显示处理状态，处理在全场清单里做；同一行动与全场清单是同一个候选。
public struct RecapTopicActions: View {
  var input: RecapActionInput
  var topicID: Int
  var todos: TodoPageModel?
  var onJump: (TimeInterval) -> Void
  /// 点一条，在全场清单里定位它。nil 时不能点。
  var onOpen: ((String) -> Void)?

  public init(
    input: RecapActionInput, topicID: Int, todos: TodoPageModel?,
    onJump: @escaping (TimeInterval) -> Void, onOpen: ((String) -> Void)? = nil
  ) {
    self.input = input
    self.topicID = topicID
    self.todos = todos
    self.onJump = onJump
    self.onOpen = onOpen
  }

  public var body: some View {
    RecapCandidateReader(todos: todos) { snapshot in
      let board = input.board(snapshot)
      let entries = board.entries(inTopic: topicID)
      if !entries.isEmpty {
        VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
          RecapLaneTitle(title: "行动")
          ForEach(entries) { entry in
            RecapActionRow(
              entry: entry, number: board.number(of: entry), input: input, place: "topic.\(topicID)",
              onJump: onJump, onOpen: onOpen)
          }
        }
        .runtimeAccessibilityIdentifier("recap.topic-actions.\(topicID)")
      }
    }
  }
}

/// 「其他行动」：纪要没写属于哪个议题的行动。不往最后一题里塞。
public struct RecapOtherActions: View {
  var input: RecapActionInput
  var todos: TodoPageModel?
  var onJump: (TimeInterval) -> Void
  var onOpen: ((String) -> Void)?

  public init(
    input: RecapActionInput, todos: TodoPageModel?, onJump: @escaping (TimeInterval) -> Void,
    onOpen: ((String) -> Void)? = nil
  ) {
    self.input = input
    self.todos = todos
    self.onJump = onJump
    self.onOpen = onOpen
  }

  public var body: some View {
    RecapCandidateReader(todos: todos) { snapshot in
      let board = input.board(snapshot)
      let entries = board.unassigned
      if !entries.isEmpty {
        VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
          RecapLaneTitle(title: "其他行动")
          ForEach(entries) { entry in
            RecapActionRow(
              entry: entry, number: board.number(of: entry), input: input, place: "other", onJump: onJump,
              onOpen: onOpen)
          }
        }
        .runtimeAccessibilityIdentifier("recap.other-actions")
      }
    }
  }
}

/// 概要里的一行：行动条数、几项负责人待确认、你已处理几项。清单不在旁边时接「看行动清单 ›」。
public struct RecapActionSummary: View {
  var input: RecapActionInput
  var todos: TodoPageModel?
  /// nil：清单就在右栏，不写入口。
  var onOpenList: (() -> Void)?

  @Environment(\.textScale) private var textScale

  public init(input: RecapActionInput, todos: TodoPageModel?, onOpenList: (() -> Void)?) {
    self.input = input
    self.todos = todos
    self.onOpenList = onOpenList
  }

  public var body: some View {
    RecapCandidateReader(todos: todos) { snapshot in
      let board = input.board(snapshot)
      if board.entries.isEmpty {
        Text("纪要中暂无行动项")
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
          .runtimeAccessibilityIdentifier("recap.actions.summary.empty")
      } else {
        let counts = board.counts
        let handled = counts.added + counts.ignored
        let unowned = board.unownedCount
        if onOpenList != nil || unowned > 0 || handled > 0 {
          V1FlowLayout(spacing: Tokens.V1.Space.sm, lineSpacing: Tokens.V1.Space.s2xs) {
            if onOpenList != nil {
              Text("\(board.entries.count) 项行动").foregroundStyle(Tokens.V1.Color.ink)
            }
            if unowned > 0 {
              Text("\(unowned) 项负责人待确认").foregroundStyle(Tokens.V1.Color.warn)
            }
            if handled > 0 {
              Text("你已处理 \(handled) 项").foregroundStyle(Tokens.V1.Color.ink3)
            }
            if let onOpenList {
              Button("看行动清单 ›", action: onOpenList)
                .buttonStyle(.textAction)
                .foregroundStyle(Tokens.V1.Color.accent)
                .runtimeAccessibilityIdentifier("recap.actions.summary.open")
            }
          }
          .font(Tokens.V1.Text.meta.font(at: textScale.size(Tokens.V1.Text.meta.size)))
          .padding(.top, Tokens.V1.Space.md)
          .runtimeAccessibilityIdentifier("recap.actions.summary")
        }
      }
    }
  }
}

// MARK: - 内部

/// 候选会话可选：有就跟着它刷新，没有就只读行动。
private struct RecapCandidateReader<Content: View>: View {
  var todos: TodoPageModel?
  @ViewBuilder var content: (RecapCandidateSnapshot?) -> Content

  var body: some View {
    if let todos {
      Observed(todos: todos, content: content)
    } else {
      content(nil)
    }
  }

  private struct Observed: View {
    @ObservedObject var todos: TodoPageModel
    var content: (RecapCandidateSnapshot?) -> Content
    var body: some View { content(todos.recapCandidateSnapshot) }
  }
}

/// 勾了两条起才出，这时是这一屏唯一的实底按钮。
private struct RecapAddSelectedButton: View {
  @ObservedObject var todos: TodoPageModel
  let locked: Bool

  var body: some View {
    let selected = todos.selectedCandidates
    if selected.count >= 2 {
      Button("加入所选 \(selected.count) 条") { todos.beginSelectedCandidates(selected) }
        .buttonStyle(.v1Primary.height(Tokens.V1.Size.controlSm))
        .disabled(locked)
        .runtimeAccessibilityIdentifier("meeting.candidates.add-selected")
    }
  }
}

enum RecapActionRowStyle {
  /// 正文里，一行元信息带题名和「原话」。
  case page
  /// 右栏，事项在上，其他信息在下一行。
  case rail
  /// 够宽的右栏，事项、负责人、时限各一列。
  case table
}

/// 各列的宽。行、表头用同一份。
enum RecapActionColumns {
  static let owner = Tokens.V1.Size.actionOwnerWidth
  static let deadline = Tokens.V1.Size.actionDeadlineWidth
  static let actions = Tokens.V1.Size.actionToolsWidth
  static let reveal = Tokens.V1.Size.actionRevealWidth
  static let titleMinWidth = Tokens.V1.Size.actionTitleMinWidth

  /// 事项是主内容，要占到六成，不然退回两行式。
  static func fitTable(in panelWidth: CGFloat) -> Bool {
    let content = panelWidth - 2 * Tokens.V1.Space.md
    return content - owner - deadline - actions - 3 * Tokens.V1.Space.xs >= content * 0.6
  }
}

/// 处理提示、逐条行动和「其他候选」。正文和右栏共用。
/// 自己跟着候选会话刷新：隔着滚动区由外层传进来的值，外层重画了里面也不一定跟上。
private struct RecapActionRows: View {
  let input: RecapActionInput
  let todos: TodoPageModel?
  let style: RecapActionRowStyle
  let processing: Bool
  let focus: RecapActionFocus
  let onJump: (TimeInterval) -> Void
  let onOpenSection: (RecapSectionID) -> Void
  @State private var showsRecords = false

  var body: some View {
    RecapCandidateReader(todos: todos) { snapshot in rows(input.board(snapshot)) }
  }

  private func rows(_ board: RecapActionBoard) -> some View {
    let editing = todos?.candidateEditorIDs ?? []
    return VStack(alignment: .leading, spacing: .zero) {
      // 右栏里写在滚动区上面，这里只管正文。
      let error = style == .page && board.aligned ? todos?.candidateActionError : nil
      let notices = processing ? board.notices : []
      if !notices.isEmpty {
        VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
          ForEach(notices) { notice in
            Text(notice.text).runtimeAccessibilityIdentifier("recap.actions.notice.\(notice.id)")
          }
        }
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.ink)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, Tokens.V1.Space.xs)
      }
      if let error { RecapActionError(text: error) }
      // 右栏表单开着时，标出它正在处理的那几行；点一下右栏滚到那一条（C-22）。
      ForEach(board.entries) { entry in
        let candidateID = entry.state.candidateID
        RecapActionListRow(
          entry: entry, number: board.number(of: entry), input: input, style: style,
          drawsRule: style != .page || !board.records.isEmpty || entry.id != board.entries.last?.id,
          processing: processing, interactive: board.interactive, locked: board.locked, todos: todos, focus: focus, onJump: onJump,
          onOpenSection: onOpenSection,
          onReveal: candidateID.flatMap { id in
            editing.contains(id) ? { todos?.revealInCandidateEditor(id) } : nil
          }
        )
        .id(RecapActionList.anchor(entry.id))
        .onGeometryChange(for: CGFloat.self) {
          style == .page ? $0.frame(in: .named(MeetingRecapPage.coordinateSpace)).midY : 0
        } action: { middle in
          if style == .page { focus.rowMiddles[entry.id] = middle }
        }
      }
      if !board.records.isEmpty { records(board) }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func records(_ board: RecapActionBoard) -> some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      Button {
        showsRecords.toggle()
      } label: {
        HStack(spacing: Tokens.V1.Space.xs) {
          Image(systemName: showsRecords ? "chevron.down" : "chevron.right")
            .font(Tokens.V1.Text.micro.font)
            .foregroundStyle(Tokens.V1.Color.ink3)
          Text("其他候选")
            .font(Tokens.V1.Text.label.font)
            .foregroundStyle(Tokens.V1.Color.ink)
          V1CountText(board.records.count)
        }
        .frame(minHeight: Tokens.V1.Size.control, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityValue(showsRecords ? "已展开" : "已收起")
      .runtimeAccessibilityIdentifier("recap.actions.records")
      if showsRecords {
        ForEach(board.records) { stored in
          RecapRecordRow(
            record: stored.rendered(input.references),
            drawsRule: style != .page || stored.id != board.records.last?.id, processing: processing, locked: board.locked, todos: todos,
            onJump: onJump)
        }
      }
    }
    .padding(.top, Tokens.V1.Space.xs)
  }
}

/// 加入、忽略、撤销没写成的原因。
private struct RecapActionError: View {
  let text: String

  var body: some View {
    Text(text)
      .font(Tokens.V1.Text.meta.font)
      .foregroundStyle(Tokens.V1.Color.ink)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.vertical, Tokens.V1.Space.xs)
      .frame(maxWidth: .infinity, alignment: .leading)
      .runtimeAccessibilityIdentifier("recap.actions.error")
  }
}

/// 三列表的负责人：只在「、」处换行，名字不从中间断；一个名字放不下就截断，悬停看全。
private struct RecapActionOwnerCell: View {
  let fact: RecapActionFact

  var body: some View {
    let names = fact.text.split(separator: "、")
    V1FlowLayout(spacing: .zero, lineSpacing: .zero) {
      ForEach(names.indices, id: \.self) { index in
        Text(index < names.count - 1 ? "\(names[index])、" : "\(names[index])").lineLimit(1)
      }
    }
    .font(Tokens.V1.Text.meta.font)
    .foregroundStyle(fact.color)
    .help(fact.text)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(fact.text)
    .recapProbe(fact.probe, label: fact.probeLabel)
  }
}

private struct RecapActionTableHeader: View {
  var body: some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      Text("事项")
        .frame(maxWidth: .infinity, alignment: .leading)
      Text("负责人").frame(width: RecapActionColumns.owner, alignment: .leading)
      Text("时限").frame(width: RecapActionColumns.deadline, alignment: .leading)
      Color.clear.frame(width: RecapActionColumns.actions, height: 1)
    }
    .font(Tokens.V1.Text.micro.font)
    .foregroundStyle(Tokens.V1.Color.ink3)
    .padding(.horizontal, Tokens.V1.Space.md)
    .padding(.vertical, Tokens.V1.Space.xs)
    .overlay(alignment: .bottom) {
      Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
        .padding(.horizontal, Tokens.V1.Space.md)
    }
    .runtimeAccessibilityIdentifier("recap.actions.table-header")
  }
}

/// 元信息里的一项。
private struct RecapActionFact {
  enum Role {
    case text(Color)
    case toggle(Binding<Bool>)
    case link(() -> Void)
  }

  var text: String
  var role: Role
  var probe: String
  var probeLabel: String? = nil
  var help: String? = nil

  var color: Color { if case .text(let color) = role { color } else { Tokens.V1.Color.ink3 } }
}

/// 元信息一行：各项之间「·」，放不下就折行；「原话」跟在最后。
/// 每项前面都有放「·」的一格，整行往左让出这一格再盖住，折到行首的就不带「·」。
private struct RecapActionFacts: View {
  let facts: [RecapActionFact]
  var quote: AnyView? = nil

  private static let separatorWidth = Tokens.V1.Space.sm

  var body: some View {
    if !facts.isEmpty || quote != nil {
      V1FlowLayout(spacing: .zero, lineSpacing: Tokens.V1.Space.s2xs) {
        ForEach(facts, id: \.probe) { fact in
          HStack(spacing: .zero) {
            Text("·")
              .foregroundStyle(Tokens.V1.Color.ink3)
              .frame(width: Self.separatorWidth)
              .accessibilityHidden(true)
            view(fact)
              .help(fact.help ?? "")
              .recapProbe(fact.probe, label: fact.probeLabel)
          }
        }
        if let quote { quote.padding(.leading, Self.separatorWidth) }
      }
      .font(Tokens.V1.Text.meta.font)
      .mask {
        Rectangle()
          .padding(.leading, Self.separatorWidth - Tokens.V1.Space.s2xs)
          .padding([.vertical, .trailing], -Tokens.V1.Space.xs)
      }
      .padding(.leading, -Self.separatorWidth)
    }
  }

  @ViewBuilder
  private func view(_ fact: RecapActionFact) -> some View {
    switch fact.role {
    case .text(let color):
      Text(fact.text).foregroundStyle(color)
    case .toggle(let isOn):
      Button { isOn.wrappedValue.toggle() } label: {
        HStack(spacing: Tokens.V1.Space.s2xs) {
          Text(fact.text)
          Image(systemName: isOn.wrappedValue ? "chevron.down" : "chevron.right").imageScale(.small)
            .accessibilityHidden(true)
        }
        .foregroundStyle(Tokens.V1.Color.ink3)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityValue(isOn.wrappedValue ? "已展开" : "已收起")
    case .link(let action):
      RecapTopicLink(title: fact.text, action: action)
    }
  }
}

/// 一条行动的元信息。先后：负责人、时限、待核、处理状态、「更新 N」。只有要你处理的才上色。
private struct RecapActionFactSource {
  let entry: RecapActionEntry
  let input: RecapActionInput
  let rowID: String

  func index(_ number: Int) -> RecapActionFact {
    .init(text: "#\(number)", role: .text(Tokens.V1.Color.quietInk), probe: "\(rowID).index")
  }

  var owner: RecapActionFact {
    guard let owner = RecapActionBoard.ownerText(entry.item) else {
      return .init(text: "负责人待确认", role: .text(Tokens.V1.Color.warn), probe: "\(rowID).owner-pending")
    }
    let rendered = input.render(owner)
    return .init(text: rendered, role: .text(Tokens.V1.Color.ink2), probe: "\(rowID).owner", probeLabel: rendered)
  }

  var deadline: RecapActionFact? {
    guard let text = entry.item.deadline.map(input.render), !text.isEmpty else { return nil }
    return .init(text: text, role: .text(Tokens.V1.Color.ink3), probe: "\(rowID).deadline")
  }

  func rest(showsUpdates: Binding<Bool>) -> [RecapActionFact] {
    var facts: [RecapActionFact] = []
    if entry.ambiguous {
      facts.append(
        .init(
          text: "待核：同一编号对应几项不同内容", role: .text(Tokens.V1.Color.warn), probe: "\(rowID).verify",
          help: "纪要里同一编号对应几项不同内容，这项不归题，候选到「其他候选」里处理"))
    } else if entry.item.evidence == .toVerify {
      let text = RecapMark.toVerifyText(hasQuote: !OriginalQuote.sources(for: entry.item).isEmpty)
      facts.append(
        .init(text: text, role: .text(Tokens.V1.Color.warn), probe: "\(rowID).verify", probeLabel: text))
    }
    if let state = entry.state.text {
      facts.append(
        .init(text: state.text, role: .text(Tokens.V1.Color.ink3), probe: "\(rowID).state", help: state.help))
    }
    if !entry.item.updates.isEmpty {
      facts.append(
        .init(
          text: "更新 \(entry.item.updates.count)", role: .toggle(showsUpdates), probe: "\(rowID).updates"))
    }
    return facts
  }

  func topics(_ open: @escaping (RecapSectionID) -> Void) -> [RecapActionFact] {
    input.topics(of: entry).map { topic in
      let key = if case .topic(let id) = topic.section { "\(id)" } else { "other" }
      return .init(
        text: topic.title, role: .link { open(topic.section) }, probe: "\(rowID).topic.\(key)", help: topic.title)
    }
  }
}

/// 展开的更新记录，每次更新各有自己的「原话」。
private struct RecapActionUpdates: View {
  let item: SummaryActionItem
  let input: RecapActionInput
  let onJump: (TimeInterval) -> Void
  @Environment(\.recapActionQuote) private var quote

  var body: some View {
    ForEach(item.updates) { update in
      let text = input.render(update.text)
      RecapEvidenceLine(
        text: Text("更新：\(text)"),
        quote: quote == nil ? nil : update.anchor.map {
          AnyView(OriginalQuoteButton(sources: [OriginalQuoteSource(role: .update(text), anchor: $0)]))
        })
      if quote == nil { TranscriptAnchorButton(anchor: update.anchor, onJump: onJump) }
    }
  }
}

/// 议题里的一条行动。点一下在全场清单里定位同一条。
private struct RecapActionRow: View {
  let entry: RecapActionEntry
  /// 全场清单里的序号，两处逐条对得上。
  let number: Int
  let input: RecapActionInput
  let place: String
  let onJump: (TimeInterval) -> Void
  let onOpen: ((String) -> Void)?

  @Environment(\.recapActionQuote) private var quote
  @Environment(\.textScale) private var textScale
  @State private var showsUpdates = false

  var body: some View {
    let rowID = "recap.actions.\(place).\(entry.id)"
    let source = RecapActionFactSource(entry: entry, input: input, rowID: rowID)
    let row = RecapLine(
      text: Text(input.render(entry.item.text))
        .font(.system(size: textScale.size(Tokens.V1.Text.body.size)))
        .foregroundStyle(Tokens.V1.Color.ink2),
      quote: quote.map { AnyView($0(entry.item).runtimeAccessibilityIdentifier("\(rowID).quote")) },
      isToVerify: entry.isToVerify
    ) {
      RecapActionFacts(facts: [source.index(number), source.owner, source.deadline].compactMap { $0 } + source.rest(showsUpdates: $showsUpdates))
      if quote == nil {
        TranscriptAnchorButton(anchor: entry.item.recordedAt, onJump: onJump).font(Tokens.V1.Text.meta.font)
      }
      if showsUpdates { RecapActionUpdates(item: entry.item, input: input, onJump: onJump) }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(Rectangle())
    Group {
      if let onOpen {
        row.onTapGesture { onOpen(entry.id) }.accessibilityAction { onOpen(entry.id) }
      } else {
        row
      }
    }
    .runtimeAccessibilityIdentifier(rowID)
  }
}

/// 全场清单里的一条。
private struct RecapActionListRow: View {
  private enum Part: Hashable { case row, quote, menu }

  let entry: RecapActionEntry
  let number: Int
  let input: RecapActionInput
  let style: RecapActionRowStyle
  /// 正文清单的末行不画底线：下一节自己带一条。
  let drawsRule: Bool
  let processing: Bool
  let interactive: Bool
  let locked: Bool
  let todos: TodoPageModel?
  let focus: RecapActionFocus
  let onJump: (TimeInterval) -> Void
  let onOpenSection: (RecapSectionID) -> Void
  /// 右栏表单正在处理这一行：点了右栏滚到它（C-22）。
  let onReveal: (() -> Void)?

  @Environment(\.recapActionQuote) private var quote
  @Environment(\.textScale) private var textScale
  @FocusState private var part: Part?
  /// 单击也会带来焦点，但单击是为了选字，不算选中。
  @State private var focusedByClick = false
  @State private var isHovering = false
  @State private var showsUpdates = false
  @State private var quoteRequest = 0
  @State private var rowWidth: CGFloat = 0
  @State private var sideWidth: CGFloat = 0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var item: SummaryActionItem { entry.item }
  private var rowID: String { "recap.actions.list.\(entry.id)" }
  private var isSelected: Bool { focus.selected == entry.id }
  /// 露出「原话」和「⋯」。处理中、正文里和待核的行「原话」一直在。
  private var isRevealed: Bool { isHovering || isSelected || isFocusedByKeyboard || (part != nil && part != .row) }
  private var isFocusedByKeyboard: Bool { part == .row && !focusedByClick }
  private var isLarge: Bool { textScale.percentage >= TextScale.percent130.percentage }

  private var lead: CGFloat {
    processing ? Tokens.V1.Size.checkBox + Tokens.V1.Space.sm : 0
  }

  private var sideBelow: Bool {
    isLarge
      || (rowWidth > 0 && rowWidth - lead - sideWidth - Tokens.V1.Space.sm < RecapActionColumns.titleMinWidth)
  }

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: .zero) {
      if processing { selection }
      if style == .table { tableContent } else { stackedContent }
    }
    .padding(.vertical, style == .table ? Tokens.V1.Space.xs : Tokens.V1.Space.sm)
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rowWidth = $0 }
    .background { highlight }
    .overlay(alignment: .bottom) {
      if drawsRule {
        Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
      }
    }
    .contentShape(Rectangle())
    .onHover { isHovering = $0 }
    .onTapGesture { onReveal?() }
    .focusable()
    .focused($part, equals: .row)
    .revealRecapFocus(isFocusedByKeyboard)
    .focusEffectDisabled()
    .onChange(of: part) { _, part in
      let event = NSApplication.shared.currentEvent?.type
      focusedByClick = part == .row && (event == .leftMouseDown || event == .leftMouseUp)
    }
    .onKeyPress(.return) {
      guard part == .row, quote != nil, !OriginalQuote.sources(for: item).isEmpty else { return .ignored }
      quoteRequest += 1
      return .handled
    }
    .runtimeAccessibilityIdentifier(rowID, probeLabel: isSelected ? "selected" : isFocusedByKeyboard ? "focused" : nil)
  }

  private var highlight: some View {
    let isActive = isSelected || isFocusedByKeyboard || onReveal != nil
    return RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm)
      .fill(
        isActive ? Tokens.V1.Color.accentSoft
          : isHovering ? (style == .page ? Tokens.V1.Color.rowHover : Tokens.V1.Color.scrim) : .clear)
      .overlay(alignment: .leading) {
        Capsule().fill(Tokens.V1.Color.accent)
          .frame(width: Tokens.V1.Size.selectionEdge)
          .padding(.vertical, Tokens.V1.Space.s2xs)
          .scaleEffect(x: 1, y: isSelected ? 1 : 0, anchor: .bottom)
          .animation(reduceMotion ? nil : .easeOut(duration: Tokens.V1.Motion.base), value: isSelected)
          .allowsHitTesting(false)
      }
      .padding(.horizontal, -Tokens.V1.Space.xs)
      .background {
        if isSelected { OutsideClickReader { focus.selected = nil } }
      }
      .recapProbe(onReveal == nil ? nil : "\(rowID).editing")
  }

  private var title: some View {
    let isIgnored = if case .ignored = entry.state { true } else { false }
    return Text(input.render(item.text))
      .readingText(Tokens.V1.Text.body, size: textScale.size(Tokens.V1.Text.body.size))
      .foregroundStyle(isIgnored ? Tokens.V1.Color.ink3 : Tokens.V1.Color.ink)
      .fixedSize(horizontal: false, vertical: true)
      .modifier(SelectableText(isOn: onReveal == nil))
      .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var source: RecapActionFactSource { .init(entry: entry, input: input, rowID: rowID) }

  private var stackedContent: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.sm) {
        title
        if processing, !sideBelow { side }
      }
      let facts = [source.index(number), source.owner, source.deadline].compactMap { $0 } + source.rest(showsUpdates: $showsUpdates)
      if style == .page || processing {
        RecapActionFacts(facts: facts + source.topics(onOpenSection), quote: quoteButton(revealed: true))
      } else {
        HStack(alignment: .top, spacing: .zero) {
          RecapActionFacts(facts: facts).frame(maxWidth: .infinity, alignment: .leading)
          revealedControls.frame(width: RecapActionColumns.reveal, alignment: .trailing)
        }
      }
      details
      if processing, sideBelow {
        side
          .frame(maxWidth: .infinity, alignment: .trailing)
          .padding(.top, Tokens.V1.Space.s2xs)
      }
    }
  }

  private var tableContent: some View {
    HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
        title
        RecapActionFacts(facts: [source.index(number)] + source.rest(showsUpdates: $showsUpdates))
        details
      }
      RecapActionOwnerCell(fact: source.owner).frame(width: RecapActionColumns.owner, alignment: .leading)
      if let deadline = source.deadline {
        Text(deadline.text)
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(deadline.color)
          .lineLimit(2)
          .help(deadline.text)
          .recapProbe(deadline.probe)
          .frame(width: RecapActionColumns.deadline, alignment: .leading)
      } else {
        Spacer(minLength: 0).frame(width: RecapActionColumns.deadline)
      }
      revealedControls.frame(width: RecapActionColumns.actions, alignment: .trailing)
    }
  }

  @ViewBuilder
  private var details: some View {
    if quote == nil {
      TranscriptAnchorButton(anchor: item.recordedAt, onJump: onJump).font(Tokens.V1.Text.meta.font)
    }
    if showsUpdates { RecapActionUpdates(item: item, input: input, onJump: onJump) }
    if processing, case .pending(let pending) = entry.state, let note = pending.note {
      Text(note)
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.warn)
        .fixedSize(horizontal: false, vertical: true)
        .runtimeAccessibilityIdentifier("\(rowID).note")
    }
  }

  private func quoteButton(revealed: Bool) -> AnyView? {
    quote.map {
      AnyView(
        $0(item)
          .environment(\.originalQuoteInlineReveal, revealed)
          .environment(\.originalQuoteOpenRequest, quoteRequest)
          .focused($part, equals: .quote)
          .runtimeAccessibilityIdentifier("\(rowID).quote"))
    }
  }

  /// 平时占着位子、看不见（待核的行露出「原话」）；不撑高这一行。
  private var revealedControls: some View {
    HStack(spacing: Tokens.V1.Space.s2xs) {
      quoteButton(revealed: isRevealed || entry.isToVerify)
      menu
    }
    .frame(height: Tokens.V1.Text.meta.lineHeight)
  }

  private var menu: some View {
    RecapCandidateReader(todos: todos) { _ in
      let actions = interactive ? todos.map { entry.state.actions($0) } ?? [] : []
      let topics = input.topics(of: entry)
      if !actions.isEmpty || !topics.isEmpty {
        Menu {
          ForEach(actions) { action in
            Button(action.title, action: action.perform).disabled(locked)
          }
          if !actions.isEmpty, !topics.isEmpty { Divider() }
          ForEach(topics, id: \.section) { topic in
            Button(topic.title) { onOpenSection(topic.section) }
          }
        } label: {
          Image(systemName: "ellipsis")
        }
        .menuStyle(.button)
        .buttonStyle(.v1Icon.height(Tokens.V1.Size.controlSm))
        .menuIndicator(.hidden)
        .fixedSize()
        .opacity(isRevealed ? 1 : 0)
        .focused($part, equals: .menu)
        .help("更多")
        .accessibilityLabel("更多")
        .runtimeAccessibilityIdentifier("\(rowID).more")
      }
    }
  }

  @ViewBuilder
  private var selection: some View {
    Group {
      if let todos, case .pending(let pending) = entry.state {
        RecapSelection(todos: todos, id: pending.id, title: input.render(item.text))
      } else {
        Color.clear.frame(height: 1)
      }
    }
    .frame(width: Tokens.V1.Size.checkBox)
    .padding(.trailing, Tokens.V1.Space.sm)
  }

  @ViewBuilder
  private var side: some View {
    if let todos {
      RecapCandidateSide(state: entry.state, locked: locked, todos: todos)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { sideWidth = $0 }
    }
  }
}

/// 「其他候选」里的一条。
private struct RecapRecordRow: View {
  let record: RecapActionRecord
  let drawsRule: Bool
  let processing: Bool
  let locked: Bool
  let todos: TodoPageModel?
  let onJump: (TimeInterval) -> Void

  var body: some View {
    let rowID = "recap.actions.record.\(record.id)"
    HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.sm) {
      if processing, let todos, case .pending(let pending) = record.state {
        RecapSelection(todos: todos, id: pending.id, title: record.title)
      }
      VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
        Text(record.title)
          .font(Tokens.V1.Text.action.font)
          .foregroundStyle(Tokens.V1.Color.ink2)
          .fixedSize(horizontal: false, vertical: true)
        V1FlowLayout(spacing: Tokens.V1.Space.sm, lineSpacing: Tokens.V1.Space.s2xs) {
          if let owner = record.owner { Text(owner) }
          if let deadline = record.deadline { Text(deadline) }
          if let state = record.state.text {
            Text(state.text).help(state.help ?? "").runtimeAccessibilityIdentifier("\(rowID).state")
          }
          TranscriptAnchorButton(anchor: record.anchor, onJump: onJump)
        }
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.ink3)
        if let note = record.note {
          Text(note)
            .font(Tokens.V1.Text.meta.font)
            .foregroundStyle(Tokens.V1.Color.ink2)
            .fixedSize(horizontal: false, vertical: true)
            .runtimeAccessibilityIdentifier("\(rowID).note")
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if processing, let todos { RecapCandidateSide(state: record.state, locked: locked, todos: todos) }
    }
    .padding(.vertical, Tokens.V1.Space.xs)
    .overlay(alignment: .bottom) {
      if drawsRule {
        Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
      }
    }
    .runtimeAccessibilityIdentifier(rowID)
  }
}

/// 对一个候选能做的一件事。行尾按钮和右栏的「⋯」列的是同一份，全部走候选会话已有的动作。
private struct RecapCandidateAction: Identifiable {
  let id: String
  let title: String
  var isPrimary = false
  let perform: @MainActor () -> Void
}

extension RecapCandidateState {
  /// 处理状态的字，没有就不画。
  fileprivate var text: (text: String, help: String?)? {
    switch self {
    case .added(_, let deleted): (deleted ? "待办已永久删除" : "已加入我的待办", nil)
    case .ignored: ("已忽略", "只是不加入你的待办，会议里的这项行动还在")
    case .legacy: ("此前在会议中勾选过", nil)
    case .pending, .readOnly: nil
    }
  }

  @MainActor
  fileprivate func actions(_ todos: TodoPageModel) -> [RecapCandidateAction] {
    var actions: [RecapCandidateAction] = []
    func add(_ key: String, _ title: String, isPrimary: Bool = false, _ perform: @escaping @MainActor () -> Void) {
      actions.append(.init(id: "recap.actions.\(key)", title: title, isPrimary: isPrimary, perform: perform))
    }
    switch self {
    case .pending(let pending):
      let id = pending.id
      if pending.addable {
        add(
          "\(pending.needsReview ? "review" : "add").\(id.uuidString)",
          pending.needsReview ? "核对" : pending.quickAdd ? "加入待办" : "补全后加入", isPrimary: true
        ) {
          if pending.needsReview || pending.quickAdd {
            todos.beginCandidatePrimary(id)
          } else if todos.candidateSurface == .meeting {
            todos.beginCandidateClean([id])
          }
        }
        if pending.quickAdd { add("edit.\(id.uuidString)", "编辑") { todos.beginCandidateClean([id]) } }
      }
      if !pending.needsReview || !pending.addable {
        add("ignore.\(id.uuidString)", "忽略") { todos.ignoreCandidate(id) }
      }
    case .added(let id, let deleted):
      if !deleted {
        let binding = todos.candidateUndoBinding(id)
        add("undo-add.\(id.uuidString)", "撤销加入") {
          if let binding { todos.undoAddedCandidate(binding) }
        }
      } else if todos.candidateBlockReason(id) == nil {
        add("readd.\(id.uuidString)", "重新加入") { todos.beginCandidateReadd(id) }
      }
    case .ignored(let id):
      add("restore.\(id.uuidString)", "恢复") { todos.restoreIgnored(id) }
    case .legacy(let index, let canImport, let deleted):
      if canImport {
        add("legacy-import.\(index)", deleted ? "重新加入" : "带入待办", isPrimary: true) {
          todos.beginLegacyImport(index)
        }
      }
    case .readOnly:
      break
    }
    return actions
  }
}

/// 处理中一行的按钮：主操作墨青，其余灰字。
private struct RecapCandidateSide: View {
  let state: RecapCandidateState
  /// 右栏表单开着：按钮照常显示但全部停用，不换掉表单里的草稿。
  let locked: Bool
  /// 撤销要绑着眼前这一代，跟着候选会话刷新。
  @ObservedObject var todos: TodoPageModel

  var body: some View {
    HStack(spacing: Tokens.V1.Space.sm) {
      ForEach(state.actions(todos)) { action in
        Button(action: action.perform) {
          Text(action.title)
            .font(Tokens.V1.Text.meta.font.weight(action.isPrimary ? .semibold : .regular))
            .foregroundStyle(.control(action.isPrimary ? Tokens.V1.Color.accent : Tokens.V1.Color.ink2))
            .padding(.vertical, Tokens.V1.Space.s2xs)
            .contentShape(Rectangle())
        }
        .buttonStyle(.textAction)
        .disabled(locked)
        .runtimeAccessibilityIdentifier(action.id)
      }
    }
    .fixedSize()
    .help(locked ? "先在右栏完成或取消正在填写的表单" : "")
    // 上下各多一截点击区，不撑高这一行。
    .padding(.vertical, -Tokens.V1.Space.s2xs)
  }
}

/// 批量加入的勾选框；不能进批量的行不画，留着位子。
private struct RecapSelection: View {
  @ObservedObject var todos: TodoPageModel
  let id: UUID
  let title: String

  var body: some View {
    if let line = todos.candidateBoard.pending.first(where: { $0.id == id }), line.selectable,
      let binding = line.selectionBinding
    {
      let selected = todos.selectedCandidates[id] != nil
      Button { todos.toggleCandidateSelection(id, expected: binding) } label: {
        V1CheckboxMark(isOn: selected)
          .padding(Tokens.V1.Space.s2xs)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .padding(-Tokens.V1.Space.s2xs)
      // 和第一行字的中线对齐。
      .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + Tokens.V1.Text.action.size * 0.35 }
      .accessibilityLabel("选择候选：\(title)")
      .accessibilityValue(selected ? "已选择" : "未选择")
      .runtimeAccessibilityIdentifier("meeting.candidates.select.\(id.uuidString)")
    } else {
      Color.clear.frame(width: Tokens.V1.Size.checkBox, height: 1)
    }
  }
}

/// 整行能点时不让选字，不然点在字上不算点这一行。
private struct SelectableText: ViewModifier {
  let isOn: Bool

  func body(content: Content) -> some View {
    if isOn { content.textSelection(.enabled) } else { content.textSelection(.disabled) }
  }
}

/// 点在这一行外面时说一声。只看本窗口的按下，不拦点击；弹层和菜单里的不算。
private struct OutsideClickReader: NSViewRepresentable {
  let onClick: () -> Void

  final class ReaderView: NSView {
    var onClick: () -> Void = {}
    private var monitor: Any?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      stop()
      guard window != nil else { return }
      monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
        if let self, event.window === window, !bounds.contains(convert(event.locationInWindow, from: nil)) {
          onClick()
        }
        return event
      }
    }

    func stop() {
      monitor.map(NSEvent.removeMonitor)
      monitor = nil
    }
  }

  func makeNSView(context: Context) -> ReaderView {
    let view = ReaderView()
    view.onClick = onClick
    return view
  }

  func updateNSView(_ view: ReaderView, context: Context) { view.onClick = onClick }

  static func dismantleNSView(_ view: ReaderView, coordinator: ()) { view.stop() }
}
