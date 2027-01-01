import AppKit
import JustSaidCore
import SwiftUI

/// 左侧栏「名册」。第一行左端切「人」「客户」「项目」「术语」；「术语」就是原来的词典页，它有自己的第一行和右栏，
/// 分段交给它放。样子和文字照 docs/features/product-skeleton/roster-ui.md。
struct RosterPageView: View {
  @Bindable var model: RosterPageModel
  @ObservedObject var manager: LocalModelAssetManager
  let isRecording: Bool
  let harvestCount: Int
  let dictionary: DictionaryStore
  let meetingStore: MeetingStore
  let harvestIgnoreStore: HarvestIgnoreStore
  let onHarvestCountChange: (Int) -> Void
  let onOpenRecent: (URL, TimeInterval?) -> Void
  let onDone: () -> Void

  var body: some View {
    Group {
      switch model.tab {
      case .people, .clients, .projects:
        RosterListPage(
          model: model, manager: manager, isRecording: isRecording, tabs: { AnyView(tabs) }, onLeave: leave)
      case .terms:
        DictionarySettingsView(
          store: dictionary, meetingStore: meetingStore, harvestIgnoreStore: harvestIgnoreStore,
          leading: AnyView(tabs), onHarvestCountChange: onHarvestCountChange, onOpenRecent: onOpenRecent
        )
        .environment(\.termRosterStore, model.dependencies.store.roster)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("术语")
        .runtimeAccessibilityIdentifier("dictionary.page")
      }
    }
    .surfaceBackground(Tokens.V1.Color.paper)
    .exitsPage(perform: leave)
    .task { await model.observe(dictionary: dictionary) }
    .onChange(of: model.tab) { old, _ in
      if old == .terms { Task { await model.reload() } }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      if model.tab != .terms { Task { await model.reload() } }
    }
    // 页名由图标轨的选中项表达，画面上不写，只留给读屏。
    .accessibilityElement(children: .contain)
    .accessibilityLabel("名册")
    .runtimeAccessibilityIdentifier("roster.page")
  }

  /// Esc 一次退一层：先收详情，再离开。正在录登记的声音时不动，要放弃点「取消」。
  private func leave() { if !model.dismissDetail(), !model.isReading { onDone() } }

  private var tabs: some View {
    V1SegmentedPicker(
      "名册", selection: $model.tab,
      options: [
        .init(.people, "人"), .init(.clients, "客户"), .init(.projects, "项目"), .init(.terms, "术语", badge: harvestCount),
      ],
      optionIdentifier: { "roster.tab.\($0)" }
    )
    .fixedSize()
    .disabled(model.isReading)
  }
}

/// 名册各页第一行放得下全文的最窄宽。再窄，新增只留加号，搜索只写「搜索」，框还能缩到 170。
enum RosterFirstRow {
  static let fullWidth: CGFloat = 660
  static let narrowSearchWidth: CGFloat = 170
}

/// 三页共用表里的一行：谁、五列写什么、窄时第二行写什么。
private struct RosterLine: Identifiable {
  typealias ID = TermOwner

  let id: ID
  let identifier: String
  let name: String
  var isMe = false
  var joined: String?
  let aliases: [String]
  let third: String
  let fourth: String
  var fourthColor = Tokens.V1.Color.ink2
  var voiceWarning = false
  /// 窄时第二行，各段之间用「 · 」接；没有的不写。
  let summary: [(text: String, warns: Bool)]

  init(_ row: RosterRow) {
    id = .person(row.id)
    identifier = "roster.row.\(row.id)"
    (name, isMe, joined, aliases) = (row.name, row.isMe, row.joined, row.aliases)
    (third, fourth) = (row.client ?? "", row.voiceText)
    voiceWarning = row.voice.warns
    fourthColor = voiceWarning ? Tokens.V1.Color.warn : row.voice == .none ? Tokens.V1.Color.quietInk : Tokens.V1.Color.ink2
    summary = [row.client.map { ($0, false) }, row.voiceSummary.map { ($0, row.voice.warns) }].compactMap { $0 }
  }

  init(_ row: RosterTagRow) {
    id = .tag(row.tag)
    (name, aliases, fourth) = (row.tag.name, row.aliases, row.usageText)
    if row.tag.isClient {
      identifier = "roster.client.\(row.tag.name)"
      // 会议读不到时数不全，空着。
      third = row.projects.isEmpty || !row.isCounted ? "" : "\(row.projects.count) 个"
    } else {
      identifier = "roster.project.\(row.tag.owner ?? "").\(row.tag.name)"
      third = row.tag.owner ?? ""
    }
    if !row.isUsed { fourthColor = Tokens.V1.Color.quietInk }
    let owns = row.tag.isClient && !third.isEmpty ? "\(row.projects.count) 个项目" : third
    summary = [owns, fourth].filter { !$0.isEmpty }.map { ($0, false) }
  }

  var spoken: String {
    let identity = [name.isEmpty ? "还没填你的名字" : name, isMe ? "我" : nil, joined].compactMap { $0 }
    var parts = identity + aliases
    if !summary.isEmpty { parts.append(summary.map(\.text).joined(separator: " · ")) }
    return parts.joined(separator: "，")
  }
}

extension RosterPageModel {
  fileprivate var lines: [RosterLine] { tab == .people ? rows.map(RosterLine.init) : tagRows.map(RosterLine.init) }

  fileprivate var openLine: RosterLine.ID? { tab == .people ? selectedID.map { .person($0) } : selectedTag.map { .tag($0) } }

  fileprivate func open(_ id: RosterLine.ID) {
    switch id {
    case .person(let id): select(id)
    case .tag(let tag): selectTag(tag)
    }
  }

  fileprivate var isLoadingList: Bool { phase == .loading || tab != .people && survey == nil && surveyFailure == nil }
}

extension RosterTab {
  /// 「人」「客户」「项目」。
  var noun: String {
    switch self {
    case .people: "人"
    case .clients: "客户"
    case .projects: "项目"
    case .terms: "术语"
    }
  }
}

/// 「人」「客户」「项目」：一张表，点一行右边开详情。
private struct RosterListPage: View {
  @Bindable var model: RosterPageModel
  let manager: LocalModelAssetManager
  let isRecording: Bool
  let tabs: () -> AnyView
  let onLeave: () -> Void
  @FocusState private var searchFocused: Bool
  @FocusState private var listFocused: Bool
  /// 键盘停在哪一行。
  @State private var cursor: RosterLine.ID?
  /// 用键盘走到这里才画焦点框，点出来的不画。
  @State private var showsCursor = false

  var body: some View {
    let person = model.tab == .people ? model.selected : nil, tag = model.selectedTagRow
    GeometryReader { geometry in
      let listWidth = geometry.size.width - (person == nil && tag == nil ? 0 : Tokens.V1.Size.detailPanelWidth)
      HStack(spacing: 0) {
        VStack(alignment: .leading, spacing: 0) {
          firstRow(width: listWidth)
          notices
          let tableWidth = model.tab == .people
            ? Tokens.V1.Size.rosterPeopleTableMinWidth : Tokens.V1.Size.rosterTableMinWidth
          list(isWide: listWidth - 2 * Tokens.V1.Size.pagePad >= tableWidth)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .receiptCorner { PersonMergeNotice(model: model) }
        if let person {
          RosterPersonDetail(model: model, manager: manager, isRecording: isRecording, row: person).id(person.id)
        } else if let tag {
          RosterTagDetail(model: model, row: tag).id(tag.id)
        }
      }
    }
    // 三页用同一个视图，换页时表的滚动和光标各从头来。
    .id(model.tab)
    .modifier(RosterPersonDialogs(model: model))
    .modifier(RosterTagDialogs(model: model))
    .task { await model.observeTags() }
  }

  // MARK: 第一行

  private func firstRow(width: CGFloat) -> some View {
    let isNarrow = width < RosterFirstRow.fullWidth
    return WorkspaceFirstRow {
      tabs()
      search(isNarrow: isNarrow).layoutPriority(1)
    } trailing: {
      Button { model.isAdding = true } label: {
        if isNarrow { Image(systemName: "plus") } else { Text("新增\(model.tab.noun)") }
      }
      .buttonStyle(.v1Primary)
      .fixedSize()
      .disabled(!model.canEdit)
      .help("新增\(model.tab.noun)")
      .accessibilityLabel("新增\(model.tab.noun)")
      .runtimeAccessibilityIdentifier("roster.add")
    }
  }

  private func search(isNarrow: Bool) -> some View {
    let prompt = isNarrow ? "搜索" : "搜索名字或叫法"
    return HStack(spacing: Tokens.V1.Space.xs) {
      Image(systemName: "magnifyingglass").accessibilityHidden(true)
      TextField(prompt, text: $model.query, prompt: Text(prompt).foregroundColor(Tokens.V1.Color.ink3))
        .textFieldStyle(.plain)
        .font(V1FormSize.regular.font)
        .foregroundStyle(Tokens.V1.Color.ink)
        .focused($searchFocused)
        .onKeyPress(.downArrow) {
          listFocused = true
          return move(1)
        }
        .onFieldEscape { if model.query.isEmpty { onLeave() } else { model.query = "" } }
        .accessibilityLabel("搜索名字或叫法")
        .runtimeAccessibilityIdentifier("roster.search")
      if !model.query.isEmpty {
        Button { model.query = "" } label: { Image(systemName: "xmark.circle.fill").font(Tokens.V1.Text.meta.font) }
          .buttonStyle(IconHoverButtonStyle(base: Tokens.V1.Color.ink4, hover: Tokens.V1.Color.ink2))
          .accessibilityLabel("清空搜索")
          .runtimeAccessibilityIdentifier("roster.search.clear")
      }
    }
    .modifier(WorkspaceSearchField(focused: searchFocused))
    .frame(minWidth: isNarrow ? RosterFirstRow.narrowSearchWidth : Tokens.V1.Size.dictionarySearchMinWidth)
    .contentShape(Rectangle())
    .onTapGesture { searchFocused = true }
    .allowsWindowActivationEvents()
  }

  // MARK: 提示

  @ViewBuilder private var notices: some View {
    if model.pendingRecovery {
      if model.tab == .people {
        MergeRecoveryNotice(identifier: "roster.pending", header: true, retrying: model.retrying,
          failed: model.retryFailed, retry: model.retryRecovery)
          .modifier(RosterNotice())
      }
    } else if case .failed(let failure) = model.phase {
      let text = failure.text(model.tab)
      NoticeShell(level: .warn, systemImage: "exclamationmark.triangle.fill", text: text) {
        switch failure {
        case .broken where model.tab != .people:
          Button("去「人」页看怎么恢复") { model.tab = .people }
            .buttonStyle(.v1Outline)
            .runtimeAccessibilityIdentifier("roster.how-to-recover")
        case .broken(let file):
          Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
            .buttonStyle(.v1Outline)
            .runtimeAccessibilityIdentifier("roster.show-file")
        case .newerVersion: EmptyView()
        case .other:
          Button("重试", action: model.retry)
            .buttonStyle(.v1Outline)
            .runtimeAccessibilityIdentifier("roster.retry")
        }
      }
      .modifier(RosterNotice())
      .runtimeAccessibilityIdentifier("roster.unreadable", probeLabel: text)
    }
    if model.tab != .people {
      if let failure = model.surveyFailure {
        NoticeShell(level: .warn, systemImage: "exclamationmark.triangle.fill", text: failure) {
          Button("重试", action: model.retryTags)
            .buttonStyle(.v1Outline)
            .runtimeAccessibilityIdentifier("roster.tags.retry")
        }
        .modifier(RosterNotice())
        .runtimeAccessibilityIdentifier("roster.tags.unreadable", probeLabel: failure)
      }
      if let session = model.tagRename, session.batch != nil || session.refusal != nil {
        VStack(spacing: Tokens.V1.Space.xs) { MeetingTagRenameNotice(session: session) }.modifier(RosterNotice())
      }
    }
    if model.tab == .people, model.voicesDamaged {
      NoticeShell(
        level: .warn, systemImage: "exclamationmark.triangle.fill", text: "声音档案坏了，暂时认不出人。名字和叫法都在。"
      ) {
        Button("全部清空后重新登记") { model.isClearingVoices = true }
          .buttonStyle(.v1Outline)
          .runtimeAccessibilityIdentifier("voiceprint.repair")
      }
      .modifier(RosterNotice())
    }
    if let intro = model.intro {
      NoticeShell(level: .hint, systemImage: "info.circle", text: intro, onClose: model.dismissIntro) { EmptyView() }
        .modifier(RosterNotice())
        .runtimeAccessibilityIdentifier("roster.intro", probeLabel: intro)
    }
  }

  // MARK: 表

  @ViewBuilder private func list(isWide: Bool) -> some View {
    let rows = model.lines, tab = model.tab
    if model.isLoadingList {
      V1EmptyState(inline: "正在读取…").padding(.horizontal, Tokens.V1.Size.pagePad).padding(.top, Tokens.V1.Space.xs)
        .runtimeAccessibilityIdentifier("roster.loading")
    } else if rows.isEmpty, model.query.isEmpty {
      V1EmptyState(title: "还没有\(tab.noun)")
        .padding(.horizontal, Tokens.V1.Size.pagePad).padding(.top, Tokens.V1.Space.xs)
        .runtimeAccessibilityIdentifier("roster.empty")
    } else if rows.isEmpty {
      V1EmptyState(title: "没有匹配「\(model.query)」的\(tab.noun)")
        .padding(.horizontal, Tokens.V1.Size.pagePad).padding(.top, Tokens.V1.Space.xs)
        .runtimeAccessibilityIdentifier("roster.no-match")
    } else {
      let isEmpty = tab == .people && model.roster.people.isEmpty && model.query.isEmpty
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0) {
            // 只有「我」时没有可比的列，不画表头。
            if isWide, !isEmpty { RosterTableHeader(tab: tab) }
            ForEach(rows) { row in
              RosterTableRow(
                row: row, tab: tab, isWide: isWide, isSelected: row.id == model.openLine,
                isAtCursor: showsCursor && listFocused && row.id == cursor, canEdit: model.canEdit,
                onOpen: { open(row.id) }, onFillName: { if let me = model.rows.first(where: \.isMe) { model.beginRename(me) } })
              .id(row.id)
            }
            if isEmpty {
              V1EmptyState(title: "还没有认识的人")
                .padding(.top, Tokens.V1.Space.lg)
                .runtimeAccessibilityIdentifier("roster.empty")
            }
          }
          .padding(.horizontal, Tokens.V1.Size.pagePad)
          .padding(.bottom, Tokens.V1.Space.md)
        }
        .focusable()
        .focusEffectDisabled()
        .focused($listFocused)
        .onKeyPress(.downArrow) { move(1) }
        .onKeyPress(.upArrow) { move(-1) }
        .onKeyPress(.return) {
          guard let cursor else { return .ignored }
          open(cursor)
          return .handled
        }
        .onChange(of: cursor) { _, id in if let id { proxy.scrollTo(id) } }
        // 从别处带着人过来时，把他露出来。
        .onAppear { cursor = model.openLine }
        .onChange(of: model.openLine) { _, id in if let id { cursor = id } }
        .onChange(of: listFocused) { _, focused in
          guard focused else { return }
          if cursor == nil { cursor = model.openLine ?? rows.first?.id }
          showsCursor = NSApp.currentEvent.map { $0.type == .keyDown && $0.movesKeyFocus } ?? false
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(tab == .people ? "认识的人" : tab.noun)
        .runtimeAccessibilityIdentifier("roster.list")
      }
    }
  }

  private func open(_ id: RosterLine.ID) {
    showsCursor = NSApp.currentEvent?.type == .keyDown
    cursor = id
    model.open(id)
  }

  /// 详情开着时跟着换人。
  private func move(_ step: Int) -> KeyPress.Result {
    let ids = model.lines.map(\.id)
    guard !ids.isEmpty else { return .ignored }
    let next = cursor.flatMap { ids.firstIndex(of: $0) }.map { min(max($0 + step, 0), ids.count - 1) } ?? 0
    cursor = ids[next]
    showsCursor = true
    if model.openLine != nil { model.open(ids[next]) }
    return .handled
  }
}

private struct RosterNotice: ViewModifier {
  func body(content: Content) -> some View {
    content.padding(.horizontal, Tokens.V1.Size.pagePad).padding(.bottom, Tokens.V1.Space.xs)
  }
}

/// 四列一行，表头和每一行用同一份。
private struct RosterColumns<Name: View, Aliases: View, Third: View, Fourth: View>: View {
  let tab: RosterTab
  @ViewBuilder let name: () -> Name
  @ViewBuilder let aliases: () -> Aliases
  @ViewBuilder let third: () -> Third
  @ViewBuilder let fourth: () -> Fourth

  var body: some View {
    RosterColumnsLayout(
      people: tab == .people,
      third: tab == .clients ? Tokens.V1.Size.rosterColProjects : nil,
      fourth: tab == .people ? Tokens.V1.Size.rosterColVoice : Tokens.V1.Size.rosterColUsage
    ) {
      name()
      aliases()
      third()
      fourth()
    }
    .padding(.horizontal, Tokens.V1.Space.sm)
  }
}

/// 声音和使用情况定宽。窄窗优先显示姓名和同名区分信息。
private struct RosterColumnsLayout: Layout {
  let people: Bool
  let third: CGFloat?
  let fourth: CGFloat

  private func widths(_ total: CGFloat) -> [CGFloat] {
    let free = max(0, total - fourth - 3 * Tokens.V1.Space.md)
    if let third {
      let half = max(0, free - third) / 2
      return [half, half, third, fourth]
    }
    let narrow = people && total + 2 * Tokens.V1.Space.sm < Tokens.V1.Size.rosterTableMinWidth
    let share = narrow ? free / 4 : free / 3
    return [free - 2 * share, share, share, fourth]
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.width ?? Tokens.V1.Size.rosterTableMinWidth
    let heights = zip(subviews, widths(width)).map { $0.sizeThatFits(.init(width: $1, height: proposal.height)).height }
    return CGSize(width: width, height: heights.max() ?? 0)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    var x = bounds.minX
    for (subview, width) in zip(subviews, widths(bounds.width)) {
      subview.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: .init(width: width, height: bounds.height))
      x += width + Tokens.V1.Space.md
    }
  }
}

private struct RosterTableHeader: View {
  let tab: RosterTab

  var body: some View {
    RosterColumns(tab: tab) {
      Text("名字")
    } aliases: {
      Text("别的叫法")
    } third: {
      Text(tab == .clients ? "项目" : "客户")
    } fourth: {
      Text(tab == .people ? "声音" : "用在")
    }
    .font(Tokens.V1.Text.meta.font.weight(.medium))
    .foregroundStyle(Tokens.V1.Color.quietInk)
    .frame(height: Tokens.V1.Size.chipsRowHeight)
    .surfaceBackground(Tokens.V1.Color.fieldTint)
    .accessibilityHidden(true)
  }
}

private struct RosterRule: View {
  var body: some View {
    Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth).allowsHitTesting(false)
  }
}

private struct RosterTableRow: View {
  let row: RosterLine
  let tab: RosterTab
  let isWide: Bool
  let isSelected: Bool
  let isAtCursor: Bool
  let canEdit: Bool
  let onOpen: () -> Void
  let onFillName: () -> Void
  @State private var isHovering = false

  private var isUnnamed: Bool { row.isMe && row.name.isEmpty }

  var body: some View {
    HStack(spacing: 0) {
      Button(action: onOpen) {
        Group { if isWide, !isUnnamed { columns } else { twoLines } }
          .frame(maxWidth: .infinity, minHeight: Tokens.V1.Size.rosterRow, alignment: .leading)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      // 整张表在 Tab 里只停一次，上下键换行。
      .focusable(false)
      if isUnnamed {
        Button("填名字", action: onFillName)
          .buttonStyle(.v1Quiet.tint(Tokens.V1.Color.accent))
          .disabled(!canEdit)
          .runtimeAccessibilityIdentifier("roster.fill-name")
      }
    }
    .surfaceBackground(isSelected ? Tokens.V1.Color.fieldTint : isHovering || isAtCursor ? Tokens.V1.Color.rowHover : .clear)
    .overlay(alignment: .leading) {
      if isSelected {
        Rectangle().fill(Tokens.V1.Color.accent).frame(width: Tokens.V1.Size.selectionEdge)
          .allowsHitTesting(false)
      }
    }
    .overlay {
      if isAtCursor {
        RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm)
          .strokeBorder(Tokens.V1.Color.focus, lineWidth: Tokens.V1.Size.focusWidth)
      }
    }
    .overlay(alignment: .bottom) { if !isSelected { RosterRule() } }
    .onHover { isHovering = $0 }
    .accessibilityElement(children: .combine)
    .accessibilityLabel(row.spoken)
    .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    .accessibilityAction(.default, onOpen)
    .runtimeAccessibilityIdentifier(row.identifier, probeLabel: row.spoken)
  }

  private var columns: some View {
    RosterColumns(tab: tab) {
      name
    } aliases: {
      secondary(row.aliases.joined(separator: "、"))
    } third: {
      secondary(row.third)
    } fourth: {
      HStack(spacing: Tokens.V1.Space.s2xs) {
        if row.voiceWarning {
          Image(systemName: "exclamationmark.circle").font(Tokens.V1.Text.micro.font)
            .accessibilityHidden(true)
        }
        Text(row.fourth)
          .font(Tokens.V1.Text.label.font.weight(row.voiceWarning ? .medium : .regular))
          .lineLimit(1).truncationMode(.tail).help(row.fourth)
      }
      .foregroundStyle(row.fourthColor)
    }
  }

  @ViewBuilder private var name: some View {
    if let joined = row.joined {
      let date = Text(joined).font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.quietInk)
        .lineLimit(1).truncationMode(.tail).help(joined)
      ViewThatFits(in: .horizontal) {
        HStack(spacing: Tokens.V1.Space.xs) {
          identity
          date
        }
        .fixedSize()
        VStack(alignment: .leading, spacing: 0) {
          identity
          date
        }
      }
    } else {
      identity
    }
  }

  private var identity: some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      if !row.name.isEmpty {
        Text(row.name)
          .font(Tokens.V1.Text.action.font.weight(isSelected ? .semibold : .medium))
          .foregroundStyle(isSelected ? Tokens.V1.Color.accent : Tokens.V1.Color.readInk)
          .lineLimit(1).truncationMode(.tail).help(row.name)
      }
      if row.isMe { RecapTypeTag(label: "我") }
      if isUnnamed {
        Text("还没填你的名字").font(Tokens.V1.Text.body.font).foregroundStyle(Tokens.V1.Color.quietInk).lineLimit(1)
      }
    }
  }

  private func secondary(_ text: String) -> some View {
    Text(text)
      .font(Tokens.V1.Text.label.font.weight(.regular)).foregroundStyle(Tokens.V1.Color.ink2)
      .lineLimit(1).truncationMode(.tail).help(text)
  }

  private var twoLines: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.sm) {
        name.layoutPriority(1)
        if !row.aliases.isEmpty { secondary(row.aliases.joined(separator: "、")) }
      }
      let summary = row.summary
      if !summary.isEmpty {
        HStack(spacing: 0) {
          ForEach(summary.indices, id: \.self) { index in
            let part = summary[index], isLast = index == summary.count - 1
            if part.warns {
              Image(systemName: "exclamationmark.circle").accessibilityHidden(true)
                .foregroundStyle(Tokens.V1.Color.warn).padding(.trailing, Tokens.V1.Space.s2xs)
            }
            Text(isLast ? part.text : part.text + " · ")
              .foregroundStyle(part.warns ? Tokens.V1.Color.warn : Tokens.V1.Color.quietInk)
              .layoutPriority(isLast ? 1 : 0)
          }
        }
        .font(Tokens.V1.Text.meta.font)
        .lineLimit(1).truncationMode(.tail).help(summary.map(\.text).joined(separator: " · "))
      }
    }
    .padding(.horizontal, Tokens.V1.Space.sm)
    .padding(.vertical, Tokens.V1.Space.xs)
  }
}

extension RosterRow {
  /// 表里「声音」一列。
  var voiceText: String {
    switch voice {
    case .none: isMe ? "未登记" : "没有"
    case .enrolled: isMe ? "已登记" : "记住了"
    case .paused: "已暂停"
    case .insufficient, .outdated: isMe ? "需要重新登记" : "需要重新记住"
    case .deleting: "没删完"
    case .unknown: ""
    }
  }

  var voiceSummary: String? {
    switch voice {
    case .none, .unknown: nil
    case .enrolled where !isMe: "记住了声音"
    default: "声音\(voiceText)"
    }
  }
}

extension RosterPageModel.Unreadable {
  func text(_ tab: RosterTab) -> String {
    switch self {
    case .broken:
      tab == .people
        ? "名册读不出来：名单文件坏了。下面只列出记住声音的人，叫法和客户没有显示。\n要重新用，先把这个文件移到别处，再打开 App：你的名字、开着提醒的叫法、记住声音的人，还有会议和待办上的客户和项目会回来；没记过声音的人、其他叫法、每个人属于哪个客户、手动新增的客户和项目要重新填。"
        : "名册读不出来：名单文件坏了。下面只列出会议和待办上写着的，叫法和手动新增的没有显示。"
    case .newerVersion: "名册读不出来：先更新 App。"
    case .other(let reason): "名册读不出来：\(reason)。"
    }
  }
}

extension RosterRow.Voice {
  var warns: Bool { self == .insufficient || self == .outdated || self == .deleting }
}

/// 重试只收尾上次的合成或撤销，不重复触发刚才的动作。
struct MergeRecoveryNotice: View {
  let identifier: String
  var header = false
  let retrying: Bool
  let failed: Bool
  let retry: () -> Void

  var body: some View {
    let text = failed ? "还是没存完。可以退出 App，重新打开再试。"
      : header ? "上次合成两个人没存完。存完之前，不能合成、删除，也不能忘记或清空声音。"
      : RosterStore.RecoveryRequired().localizedDescription
    NoticeShell(level: .warn, systemImage: "exclamationmark.triangle.fill", text: text) {
      Button(retrying ? "重试中…" : "重试", action: retry)
        .buttonStyle(.v1Outline)
        .disabled(retrying)
        .runtimeAccessibilityIdentifier(identifier + ".retry")
    }
    .runtimeAccessibilityIdentifier(identifier + (failed ? ".failed" : ".warning"), probeLabel: text)
  }
}
