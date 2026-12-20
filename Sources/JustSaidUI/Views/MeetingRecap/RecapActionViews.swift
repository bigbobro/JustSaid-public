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

/// 全场行动清单：会议记录的全部行动按时间排，含没归到议题的；可进入「处理待办候选」。
/// 加入、补全和核对沿用右栏原位表单（`MeetingCandidateRailSwitch`），这里不另做表单。
public struct RecapActionList: View {
  var input: RecapActionInput
  var todos: TodoPageModel?
  @Binding var isProcessing: Bool
  var onJump: (TimeInterval) -> Void
  /// 点题名跳到该议题；nil 表示「其他行动」。
  var onOpenTopic: (Int?) -> Void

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
      RecapActionListContent(
        input: input, board: input.board(snapshot), error: todos?.candidateActionError,
        todos: todos, selected: todos?.selectedCandidates ?? [:],
        isProcessing: $isProcessing, onJump: onJump, onOpenTopic: onOpenTopic)
    }
  }
}

/// 题内「行动 · N」。只显示处理状态，处理在全场清单里做；同一行动与全场清单是同一个候选。
public struct RecapTopicActions: View {
  var input: RecapActionInput
  var topicID: Int
  var todos: TodoPageModel?
  var onJump: (TimeInterval) -> Void

  public init(
    input: RecapActionInput, topicID: Int, todos: TodoPageModel?,
    onJump: @escaping (TimeInterval) -> Void
  ) {
    self.input = input
    self.topicID = topicID
    self.todos = todos
    self.onJump = onJump
  }

  public var body: some View {
    RecapCandidateReader(todos: todos) { snapshot in
      let entries = input.board(snapshot).entries(inTopic: topicID)
      if !entries.isEmpty {
        VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
          RecapLaneTitle(title: "行动")
          ForEach(entries) { entry in
            RecapActionRow(
              entry: entry, input: input, place: .topic(topicID), processing: false, todos: nil,
              onJump: onJump, onOpenTopic: { _ in })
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

  public init(input: RecapActionInput, todos: TodoPageModel?, onJump: @escaping (TimeInterval) -> Void) {
    self.input = input
    self.todos = todos
    self.onJump = onJump
  }

  public var body: some View {
    RecapCandidateReader(todos: todos) { snapshot in
      let entries = input.board(snapshot).unassigned
      if !entries.isEmpty {
        VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
          HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
            RecapLaneTitle(title: "其他行动")
            Text("纪要没写属于哪个议题")
              .font(Tokens.V1.Text.meta.font)
              .foregroundStyle(Tokens.V1.Color.ink3)
          }
          ForEach(entries) { entry in
            RecapActionRow(
              entry: entry, input: input, place: .other, processing: false, todos: nil,
              onJump: onJump, onOpenTopic: { _ in })
          }
        }
        .runtimeAccessibilityIdentifier("recap.other-actions")
      }
    }
  }
}

/// 概要里的一行：行动条数、按负责人分布、你已处理几项，和进入全场清单的入口。
public struct RecapActionSummary: View {
  var input: RecapActionInput
  var todos: TodoPageModel?
  var onOpenList: () -> Void

  public init(input: RecapActionInput, todos: TodoPageModel?, onOpenList: @escaping () -> Void) {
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
        HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.sm) {
          Text("行动清单 \(board.entries.count) 项")
            .font(Tokens.V1.Text.strong.font)
            .foregroundStyle(Tokens.V1.Color.ink)
          Text(
            board.owners.map { "\(input.render($0.owner ?? "负责人待确认")) \($0.count)" }
              .joined(separator: " · ")
          )
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.ink2)
          .lineLimit(1)
          .truncationMode(.tail)
          if handled > 0 {
            Text("你已处理 \(handled) 项")
              .font(Tokens.V1.Text.meta.font)
              .foregroundStyle(Tokens.V1.Color.ink3)
          }
          Button("看行动清单 ›", action: onOpenList)
            .buttonStyle(.plain)
            .font(Tokens.V1.Text.meta.font)
            .foregroundStyle(Tokens.V1.Color.accent)
            .runtimeAccessibilityIdentifier("recap.actions.summary.open")
        }
        .runtimeAccessibilityIdentifier("recap.actions.summary")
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

private struct RecapActionListContent: View {
  var input: RecapActionInput
  var board: RecapActionBoard
  var error: String?
  var todos: TodoPageModel?
  var selected: [UUID: MeetingCandidateBinding]
  @Binding var isProcessing: Bool
  var onJump: (TimeInterval) -> Void
  var onOpenTopic: (Int?) -> Void
  @State private var showsRecords = false

  var body: some View {
    if !board.entries.isEmpty || !board.records.isEmpty {
      let processing = isProcessing && board.interactive
      VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
          Text("行动清单")
            .font(Tokens.V1.Text.title.font)
            .foregroundStyle(Tokens.V1.Color.ink)
          Text("\(board.entries.count) 项")
            .font(Tokens.V1.Text.meta.font)
            .foregroundStyle(Tokens.V1.Color.ink3)
          Spacer(minLength: Tokens.V1.Space.xs)
          if board.interactive {
            if processing {
              // 只退出处理，不标记任何东西为完成。
              Button("返回清单") { isProcessing = false }
                .buttonStyle(.v1Primary)
                .runtimeAccessibilityIdentifier("recap.actions.process.back")
            } else {
              Button("处理待办候选") { isProcessing = true }
                .buttonStyle(.v1Outline)
                .runtimeAccessibilityIdentifier("recap.actions.process")
            }
          }
        }
        if board.aligned {
          let counts = board.counts
          Text("未处理 \(counts.pending) · 已加入 \(counts.added) · 已忽略 \(counts.ignored)")
            .font(Tokens.V1.Text.meta.font)
            .foregroundStyle(Tokens.V1.Color.ink3)
            .runtimeAccessibilityIdentifier("recap.actions.stat")
        }
        if processing {
          if let todos, selected.count >= 2 {
            Button("加入所选 \(selected.count) 条") { todos.beginSelectedCandidates(selected) }
              .buttonStyle(.v1Outline)
              .disabled(board.locked)
              .runtimeAccessibilityIdentifier("meeting.candidates.add-selected")
          }
          ForEach(board.notices) { notice in
            Text(notice.text)
              .font(Tokens.V1.Text.meta.font)
              .foregroundStyle(Tokens.V1.Color.ink)
              .runtimeAccessibilityIdentifier("recap.actions.notice.\(notice.id)")
          }
        }
        if processing, board.locked {
          Text("先在右栏完成或取消正在填写的表单。")
            .font(Tokens.V1.Text.meta.font)
            .foregroundStyle(Tokens.V1.Color.ink)
            .runtimeAccessibilityIdentifier("recap.actions.locked")
        }
        if processing || (board.aligned && !board.interactive), let error {
          Text(error)
            .font(Tokens.V1.Text.meta.font)
            .foregroundStyle(Tokens.V1.Color.ink)
            .fixedSize(horizontal: false, vertical: true)
            .runtimeAccessibilityIdentifier("recap.actions.error")
        }
        // 行与行只靠 space-xs 分开，同讨论段；不画行底线，免得题末和下一节顶线叠成双线（F-07）。
        VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
          // 右栏表单开着时，标出它正在处理的那几行；点一下右栏滚到那一条（C-22）。
          let editing = todos?.candidateEditorIDs ?? []
          ForEach(board.entries) { entry in
            let candidateID = entry.state.candidateID
            RecapActionRow(
              entry: entry, input: input, place: .list, processing: processing, todos: todos,
              onJump: onJump, onOpenTopic: onOpenTopic, locked: board.locked,
              onReveal: candidateID.flatMap { id in
                editing.contains(id) ? { todos?.revealInCandidateEditor(id) } : nil
              })
          }
        }
        if !board.records.isEmpty {
          records(processing: processing)
        }
      }
      .runtimeAccessibilityIdentifier("recap.actions")
      .onChange(of: board.interactive) { _, interactive in
        if !interactive { isProcessing = false }
      }
    }
  }

  private func records(processing: Bool) -> some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      Button {
        showsRecords.toggle()
      } label: {
        HStack(spacing: Tokens.V1.Space.xs) {
          Image(systemName: showsRecords ? "chevron.down" : "chevron.right")
            .font(Tokens.V1.Text.micro.font)
            .foregroundStyle(Tokens.V1.Color.ink3)
          Text("其他候选")
            .font(Tokens.V1.Text.body.font)
            .foregroundStyle(Tokens.V1.Color.ink)
          Text("\(board.records.count)")
            .font(Tokens.V1.Text.meta.font)
            .foregroundStyle(Tokens.V1.Color.ink3)
        }
        .frame(minHeight: Tokens.V1.Size.control, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .runtimeAccessibilityIdentifier("recap.actions.records")
      if showsRecords {
        ForEach(board.records) { stored in
          let record = stored.rendered(input.references)
          HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.sm) {
            VStack(alignment: .leading, spacing: Tokens.V1.Space.s3xs) {
              Text(record.title)
                .font(Tokens.V1.Text.body.font)
                .foregroundStyle(Tokens.V1.Color.ink2)
                .fixedSize(horizontal: false, vertical: true)
              HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.sm) {
                if let owner = record.owner { Text(owner) }
                if let deadline = record.deadline { Text(deadline) }
                TranscriptAnchorButton(anchor: record.anchor, onJump: onJump)
              }
              .font(Tokens.V1.Text.meta.font)
              .foregroundStyle(Tokens.V1.Color.ink3)
              if let note = record.note {
                Text(note)
                  .font(Tokens.V1.Text.meta.font)
                  .foregroundStyle(Tokens.V1.Color.ink2)
                  .runtimeAccessibilityIdentifier("recap.actions.record.\(record.id).note")
              }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            RecapCandidateSide(
              state: record.state, processing: processing, locked: board.locked, todos: todos,
              rowID: "recap.actions.record.\(record.id)")
          }
          .runtimeAccessibilityIdentifier("recap.actions.record.\(record.id)")
        }
      }
    }
  }
}

enum RecapActionPlace: Equatable {
  case list
  case topic(Int)
  case other

  var key: String {
    switch self {
    case .list: "list"
    case .topic(let id): "topic.\(id)"
    case .other: "other"
    }
  }
}

struct RecapLane: View {
  var title: String

  var body: some View {
    Text(title)
      .font(Tokens.V1.Text.micro.font)
      .foregroundStyle(Tokens.V1.Color.ink3)
  }
}

struct RecapActionRow: View {
  var entry: RecapActionEntry
  var input: RecapActionInput
  var place: RecapActionPlace
  var processing: Bool
  var todos: TodoPageModel?
  var onJump: (TimeInterval) -> Void
  var onOpenTopic: (Int?) -> Void
  var locked = false
  /// 右栏表单正在处理这一行：整行 paper-3，点了右栏滚到它（C-22）。
  var onReveal: (() -> Void)? = nil

  @Environment(\.recapActionQuote) private var quote
  @Environment(\.textScale) private var textScale
  private var item: SummaryActionItem { entry.item }
  private var rowID: String { "recap.actions.\(place.key).\(entry.id)" }

  @State private var showsUpdates = false

  var body: some View {
    RecapLine(
      reservesTagColumn: place != .list,
      text: Text(input.render(item.text))
        .font(.system(size: textScale.size(Tokens.V1.Text.body.size)))
        .foregroundStyle(place == .list ? Tokens.V1.Color.ink : Tokens.V1.Color.ink2),
      quote: quote.map { AnyView($0(item).runtimeAccessibilityIdentifier("\(rowID).quote")) },
      marks: marks,
      trailing: processing ? AnyView(side) : nil
    ) {
      if quote == nil {
        TranscriptAnchorButton(anchor: item.recordedAt, onJump: onJump)
          .font(Tokens.V1.Text.meta.font)
      }
      if showsUpdates {
        ForEach(item.updates) { update in
          RecapEvidenceLine(
            text: Text("更新：\(input.render(update.text))"),
            quote: quote == nil ? nil : update.anchor.map {
              AnyView(OriginalQuoteButton(sources: [OriginalQuoteSource(role: .update(input.render(update.text)), anchor: $0)]))
            })
          if quote == nil { TranscriptAnchorButton(anchor: update.anchor, onJump: onJump) }
        }
      }
      if processing, case .pending(let pending) = entry.state, let note = pending.note {
        Text(note)
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.warn)
          .runtimeAccessibilityIdentifier("\(rowID).note")
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .background {
      if onReveal != nil {
        // 底色往外让出一圈，字不动。页面底是 raised，paper-3 在深色下和它几乎分不开（约 1.08:1），
        // 借「这场会」高一档的底（深色约 1.35:1、浅色约 1.24:1），也比悬停的 recap-hover 深，
        // 悬停和「右栏正在处理」分得开。
        RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm)
          .fill(Tokens.V1.Color.recapHoverInConclusion)
          .padding(.horizontal, -Tokens.V1.Space.xs)
          .padding(.vertical, -Tokens.V1.Space.s2xs)
          .runtimeAccessibilityIdentifier("\(rowID).editing")
      }
    }
    .contentShape(Rectangle())
    .onTapGesture { onReveal?() }
    .runtimeAccessibilityIdentifier(rowID)
  }

  /// 内容下一行：先提醒（负责人、时限缺失、待核），再取值，再处理状态与更新，最后是题链。
  private var marks: [RecapMark] {
    var marks: [RecapMark] = []
    if let owner = RecapActionBoard.ownerText(item) {
      let rendered = input.render(owner)
      marks.append(.value(rendered, probe: "\(rowID).owner", probeLabel: rendered))
    } else {
      marks.append(.remind("负责人待确认", probe: "\(rowID).owner-pending"))
    }
    if let deadline = item.deadline {
      marks.append(.value("时限 \(input.render(deadline))"))
    } else {
      marks.append(.remind("时限未提及", probe: "\(rowID).deadline-missing"))
    }
    if entry.ambiguous {
      marks.append(.remind(
        "待核：同一编号对应几项不同内容", probe: "\(rowID).verify",
        help: "纪要里同一编号对应几项不同内容，这项不归题，候选到「其他候选」里处理"))
    } else if item.evidence == .toVerify {
      marks.append(.remind("待核", probe: "\(rowID).verify"))
    }
    if let state = RecapCandidateSide.stateText(entry.state) {
      marks.append(.status(state.text, probe: "\(rowID).state", help: state.help))
    }
    if !item.updates.isEmpty {
      marks.append(.toggle("更新 \(item.updates.count)", isOn: $showsUpdates, probe: "\(rowID).updates"))
    }
    if place == .list, !input.topicTitles.isEmpty {
      if entry.topicIDs.isEmpty {
        marks.append(.link("其他行动", probe: "\(rowID).topic.other") { onOpenTopic(nil) })
      } else {
        for id in entry.topicIDs {
          if let title = input.topicTitles[id] {
            marks.append(.link(input.render(title), probe: "\(rowID).topic.\(id)") { onOpenTopic(id) })
          }
        }
      }
    }
    return marks
  }

  private var side: some View {
    RecapCandidateSide(
      state: entry.state, processing: processing, locked: locked, todos: todos, rowID: rowID, showsState: false)
  }
}

/// 与正文使用同一版行动及候选快照。只给主操作，批量处理仍在正文。
struct RecapActionPreview: View {
  let input: RecapActionInput
  let todos: TodoPageModel?
  let scrollOffset: Binding<CGFloat>?
  let openList: () -> Void
  @State private var contentHeight: CGFloat?
  @Environment(\.textScale) private var textScale
  @Environment(\.recapActionQuote) private var quote

  var body: some View {
    RecapCandidateReader(todos: todos) { snapshot in
      let board = input.board(snapshot)
      VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
        Button(action: openList) {
          HStack(spacing: Tokens.V1.Space.xs) {
            Text("行动清单").font(Tokens.V1.Text.strong.font)
            Text("\(board.entries.count)").font(Tokens.V1.Text.meta.font)
              .padding(.horizontal, Tokens.V1.Space.s2xs)
              .background(Tokens.V1.Color.paper3, in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.xs))
            Spacer(minLength: .zero)
            Image(systemName: "arrow.down").font(Tokens.V1.Text.meta.font)
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("定位到正文行动清单")
        .runtimeAccessibilityIdentifier("recap.preview.open")
        ScrollView {
          VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
            ForEach(board.entries) { entry in
              if entry.id != board.entries.first?.id { Divider() }
              let item = entry.item
              VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
                HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
                  Text(RecapActionBoard.ownerText(item).map(input.render) ?? "负责人待确认")
                    .font(Tokens.V1.Text.strong.font)
                  Spacer(minLength: .zero)
                  Text(item.deadline.map(input.render) ?? "时限未提及")
                    .font(Tokens.V1.Text.meta.font)
                    .foregroundStyle(item.deadline == nil ? Tokens.V1.Color.warn : Tokens.V1.Color.ink3)
                }
                Text(input.render(item.text))
                  .readingText(Tokens.V1.Text.label, size: textScale.size(Tokens.V1.Text.label.size))
                  .fixedSize(horizontal: false, vertical: true)
                  .textSelection(.enabled)
                if entry.ambiguous || item.evidence == .toVerify {
                  Text("待核").font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.warn)
                }
                HStack(spacing: Tokens.V1.Space.s2xs) {
                  if let quote { quote(item) }
                  Spacer(minLength: .zero)
                  if board.interactive, let todos, case .pending(let pending) = entry.state, pending.addable {
                    CandidatePrimaryButton(pending: pending, todos: todos)
                      .buttonStyle(.v1Quiet)
                      .disabled(board.locked)
                      .runtimeAccessibilityIdentifier("recap.preview.add.\(entry.id)")
                  } else if let status = RecapCandidateSide.stateText(entry.state) {
                    Text(status.text).font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.ink3)
                  }
                }
              }
            }
          }
        }
        .rememberedScrollOffset(scrollOffset, versionedDocument: true)
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, height in
          contentHeight = height > 0 ? height : nil
        }
        .frame(maxHeight: contentHeight)
      }
      .padding(.horizontal, Tokens.V1.Space.sm)
      .padding(.vertical, Tokens.V1.Space.xs)
    }
  }
}

private struct CandidatePrimaryButton: View {
  let pending: RecapPendingCandidate
  let todos: TodoPageModel

  var body: some View {
    Button(pending.needsReview ? "核对" : (pending.quickAdd ? "加入待办" : "补全后加入")) {
      if pending.needsReview || pending.quickAdd {
        todos.beginCandidatePrimary(pending.id)
      } else if todos.candidateSurface == .meeting {
        todos.beginCandidateClean([pending.id])
      }
    }
  }
}

/// 一行右侧：处理状态，处理时再给对应按钮。按钮全部走候选会话已有的动作。
struct RecapCandidateSide: View {
  var state: RecapCandidateState
  var processing: Bool
  /// 右栏表单开着：按钮照常显示但全部停用，不换掉表单里的草稿。
  var locked: Bool
  var todos: TodoPageModel?
  var rowID: String
  /// 行动行把处理状态放进内容下一行（票 08）；其他候选行照旧在行尾。
  var showsState = true

  /// 处理状态的字（状态类），没有就不画。
  static func stateText(_ state: RecapCandidateState) -> (text: String, help: String?, isAdded: Bool)? {
    switch state {
    case .added(_, let deleted): (deleted ? "待办已永久删除" : "已加入我的待办", nil, true)
    case .ignored: ("已忽略", "只是不加入你的待办，会议里的这项行动还在", false)
    case .legacy: ("此前在会议中勾选过", nil, false)
    case .pending, .readOnly: nil
    }
  }

  var body: some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      if showsState { chip }
      if processing, let todos {
        buttons(todos)
          .disabled(locked)
          .help(locked ? "先在右栏完成或取消正在填写的表单" : "")
      }
    }
    .fixedSize()
  }

  @ViewBuilder
  private var chip: some View {
    if let state = Self.stateText(state) {
      stateText(state.text, tone: state.isAdded ? Tokens.V1.Color.ok : Tokens.V1.Color.ink3)
        .help(state.help ?? "")
    }
  }

  private func stateText(_ text: String, tone: Color) -> some View {
    Text(text)
      .font(Tokens.V1.Text.meta.font)
      .foregroundStyle(tone)
      .runtimeAccessibilityIdentifier("\(rowID).state")
  }

  @ViewBuilder
  private func buttons(_ todos: TodoPageModel) -> some View {
    switch state {
    case .pending(let pending):
      let id = pending.id
      if let line = todos.candidateBoard.pending.first(where: { $0.id == id }),
        line.selectable, let binding = line.selectionBinding {
        RecapSelection(todos: todos, id: id, binding: binding,
          title: MeetingTranscriptSnapshot.renderSpeakerReferences(line.title, names: [:]))
      }
      if !pending.needsReview || !pending.addable {
        Button("忽略") { todos.ignoreCandidate(id) }
          .buttonStyle(.v1Quiet)
          .runtimeAccessibilityIdentifier("recap.actions.ignore.\(id.uuidString)")
      }
      if pending.addable {
        if pending.quickAdd {
          Button("编辑") { todos.beginCandidateClean([id]) }
            .buttonStyle(.v1Quiet)
            .runtimeAccessibilityIdentifier("recap.actions.edit.\(id.uuidString)")
        }
        CandidatePrimaryButton(pending: pending, todos: todos)
        .buttonStyle(.v1Outline)
        .runtimeAccessibilityIdentifier(
          "recap.actions.\(pending.needsReview ? "review" : "add").\(id.uuidString)")
      }
    case .added(let id, let deleted):
      if deleted {
        if todos.candidateBlockReason(id) == nil {
          Button("重新加入") { todos.beginCandidateReadd(id) }
            .buttonStyle(.v1Quiet)
            .runtimeAccessibilityIdentifier("recap.actions.readd.\(id.uuidString)")
        }
      } else {
        let binding = todos.candidateUndoBinding(id)
        Button("撤销加入") {
          if let binding { todos.undoAddedCandidate(binding) }
        }
          .buttonStyle(.v1Quiet)
          .runtimeAccessibilityIdentifier("recap.actions.undo-add.\(id.uuidString)")
      }
    case .ignored(let id):
      Button("恢复") { todos.restoreIgnored(id) }
        .buttonStyle(.v1Quiet)
        .runtimeAccessibilityIdentifier("recap.actions.restore.\(id.uuidString)")
    case .legacy(let index, let canImport, let deleted):
      if canImport {
        Button(deleted ? "重新加入" : "带入待办") { todos.beginLegacyImport(index) }
          .buttonStyle(.v1Outline)
          .runtimeAccessibilityIdentifier("recap.actions.legacy-import.\(index)")
      }
    case .readOnly:
      EmptyView()
    }
  }
}

private struct RecapSelection: View {
  @ObservedObject var todos: TodoPageModel
  let id: UUID
  let binding: MeetingCandidateBinding
  let title: String

  var body: some View {
    let selected = todos.selectedCandidates[id] != nil
    Button { todos.toggleCandidateSelection(id, expected: binding) } label: {
      V1CheckboxMark(isOn: selected)
    }
    .buttonStyle(.plain)
    .accessibilityLabel("选择候选：\(title)")
    .accessibilityValue(selected ? "已选择" : "未选择")
    .runtimeAccessibilityIdentifier("meeting.candidates.select.\(id.uuidString)")
  }
}
