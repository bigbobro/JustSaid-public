import AppKit
import JustSaidCore
import SwiftUI
import UniformTypeIdentifiers

// 2026-08-20 批3 拆分:自 MeetingLibraryView.swift 按 MARK 边界机械迁出,零行为变更。
extension MeetingLibraryView {
  // MARK: - 列表

  /// 列表净宽窄于这个数时，分组四档换成菜单，项目并到会名下面。
  private static let narrowNetWidth: CGFloat = 760
  /// 列表净宽到这个数，项目列按最长的项目名给宽。
  private static let wideNetWidth: CGFloat = 1_200

  func meetingList(netWidth: CGFloat) -> some View {
    VStack(alignment: .leading, spacing: .zero) {
      if isEmptyLibrary {
        // 没有可搜可排的就不画首行，动作跟在说明下面；顶带里的空白仍能拖窗口。
        WindowDragArea().frame(height: Tokens.V1.Space.md)
        listNotices
        emptyLibrary
      } else {
        libraryFirstRow(narrow: netWidth < Self.narrowNetWidth)
        listNotices
        libraryFilterChips
        if model.couldNotReadMeetings {
          libraryReadFailed
        } else if model.meetings.isEmpty {
          libraryLoading
        } else {
          libraryContent(netWidth: netWidth)
        }
      }
    }
    .surfaceBackground(Tokens.V1.Color.paper)
    .receipt(showsMeetingPage ? nil : model.exportNotice, identifier: "library.list.export.receipt")
    .confirmationDialog(
      "删除「\(model.pendingDeletion?.title ?? "")」?",
      isPresented: Binding(
        get: { model.pendingDeletion != nil },
        set: { if !$0 { model.pendingDeletion = nil } }
      ),
      titleVisibility: .visible,
      // 条目必须经 presenting 按值送进动作闭包:关框会同步清 pendingDeletion,
      // 而按钮动作的 Task 在其后才跑,回读 pendingDeletion 必得 nil → 删除静默空转。
      presenting: model.pendingDeletion
    ) { item in
      Button("删除", role: .destructive) {
        Task {
          await model.confirmDeletion(of: item) {
            suppressNextSelectionScroll = true
          }
        }
      }
      Button("取消", role: .cancel) {}
    } message: { _ in
      Text("这场会议的录音、转写、补充记录和纪要会一并永久删除，无法恢复。已加入的待办与来源摘录会保留。")
        .runtimeAccessibilityIdentifier("meeting.delete.keeps-todos")
    }
  }

  /// 首行：左边找和排，右缘是动作；筛选面板收起后，它的开关在最右端。
  private func libraryFirstRow(narrow: Bool) -> some View {
    WorkspaceFirstRow {
      // 先缩搜索框，按钮和分组不缩。
      librarySearchRow
        .frame(maxWidth: Tokens.V1.Size.librarySearchWidth)
        .layoutPriority(1)
      Group {
        if narrow { groupingMenu } else { groupingPicker }
      }
      .fixedSize()
      // 搜索结果本来就按场排。
      .disabled(!normalizedLibrarySearchQuery.isEmpty)
    } trailing: {
      listHeader
      if !showsFilterPanel { libraryFilterButton }
    }
    .runtimeAccessibilityIdentifier("library.toolbar")
  }

  // 四档:不分 / 按天 / 按客户 / 按项目(owner 2026-09-20)。
  private var groupingPicker: some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      Text("分组")
        .font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.quietInk)
        .allowsHitTesting(false)
      V1SegmentedPicker(
        "会议分组", selection: $model.grouping,
        options: LibraryGrouping.allCases.map { .init($0, $0.title) }
      )
      .runtimeAccessibilityIdentifier("library.group.toggle")
    }
  }

  private var groupingMenu: some View {
    Menu {
      ForEach(LibraryGrouping.allCases, id: \.self) { grouping in
        Toggle(
          grouping.title,
          isOn: Binding(get: { model.grouping == grouping }, set: { _ in model.grouping = grouping }))
      }
    } label: {
      HStack(spacing: Tokens.V1.Space.xs) {
        Text("分组").font(Tokens.V1.Text.meta.font).foregroundStyle(.control(Tokens.V1.Color.ink3))
        Text(model.grouping.title)
        Image(systemName: "chevron.down").imageScale(.small).foregroundStyle(.control(Tokens.V1.Color.ink3))
      }
    }
    .menuStyle(.button).buttonStyle(.v1Quiet).menuIndicator(.hidden)
    .accessibilityLabel("会议分组：\(model.grouping.title)")
    .runtimeAccessibilityIdentifier("library.group.toggle")
    .runtimeAccessibilityIdentifier("library.group.menu")
  }

  /// 会话级提示在前，会议库自己的失败和导入进度在后，都和列表同宽。
  private var listNotices: some View {
    VStack(spacing: 0) {
      // 会议页盖在上面时也留着：撤下再放回，列表高度会跟着推入动画一路变，停的位置越漂越远。
      notices(at: .list)
      NoticeStack {
        if let failure = model.deletionFailure {
          NoticeShell(level: .warn, systemImage: "exclamationmark.triangle.fill", text: failure.text) {
            if let folder = failure.mixedFolder { RevealInFinderButton(folder: folder).buttonStyle(.v1Outline) }
          }
          .runtimeAccessibilityIdentifier("library.list.delete.failure", probeLabel: failure.text)
        }
        if let importError = model.importError { DegradedBanner(text: importError) }
        if let tagError = model.tagError {
          DegradedBanner(text: tagError.listText)
            .runtimeAccessibilityIdentifier("library.list.tag.error", probeLabel: tagError.listText)
        }
        if let exportError = model.exportError {
          DegradedBanner(text: exportError.listText)
            .runtimeAccessibilityIdentifier("library.list.export.failure", probeLabel: exportError.listText)
        }
        if let tagRename { MeetingTagRenameNotice(session: tagRename) }
        if model.isImporting {
          HintBanner(systemImage: "square.and.arrow.down", text: "正在导入录音…") { EmptyView() }
        }
      }
    }
    .padding(.horizontal, Tokens.V1.Size.pagePad)
  }

  /// 还没读完时不知道是不是空库，照有会的样子先画首行。
  private var libraryLoading: some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      ProgressView().controlSize(.small)
      Text("正在读取会议库…")
        .font(Tokens.V1.Text.body.font)
        .foregroundStyle(Tokens.V1.Color.ink3)
    }
    .runtimeAccessibilityIdentifier("library.loading-list-content")
    .padding(.horizontal, Tokens.V1.Size.pagePad)
    .padding(.top, Tokens.V1.Space.lg)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  private var libraryReadFailed: some View {
    V1EmptyState(
      title: "无法读取会议", message: "检查磁盘是否连接",
      action: .init("重试", accessibilityIdentifier: "library.read-failed.retry") { model.reload() }
    )
    .padding(.horizontal, Tokens.V1.Size.pagePad)
    .padding(.top, Tokens.V1.Space.lg)
    .runtimeAccessibilityIdentifier("library.read-failed")
  }

  private var emptyLibrary: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.md) {
      V1EmptyState(title: "还没有会议")
        .fixedSize(horizontal: false, vertical: true)
        .runtimeAccessibilityIdentifier("library.empty-start-hint")
        .runtimeAccessibilityIdentifier("library.empty-list-content")
      emptyActions
      Spacer(minLength: 0)
    }
    .padding(.horizontal, Tokens.V1.Size.pagePad)
    .padding(.top, Tokens.V1.Space.lg)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  @ViewBuilder
  private func libraryContent(netWidth: CGFloat) -> some View {
    let items = model.queueFilteredMeetings
    if !normalizedLibrarySearchQuery.isEmpty {
      // 全库搜索态:结果组代替满库列表;清空 query 即回满库(呈现切换,零落盘)。
      librarySearchResultsList
    } else if items.isEmpty {
      V1EmptyState(
        title: "没有符合当前筛选条件的会议",
        action: .init("清除筛选", accessibilityIdentifier: "library.filtered-out.clear") {
          clearLibraryFilters()
        }
      )
      .padding(.horizontal, Tokens.V1.Size.pagePad)
      .padding(.top, Tokens.V1.Space.lg)
      .runtimeAccessibilityIdentifier("library.filtered-out")
    } else {
      let columns = LibraryColumns(
        grouping: model.grouping, items: items, netWidth: netWidth,
        project: netWidth < Self.narrowNetWidth
          ? nil
          : netWidth < Self.wideNetWidth
            ? Tokens.V1.Size.libraryColProject : LibraryColumns.projectWidth(items))
      libraryColumnHeader(columns, count: items.count)
      meetingRows(columns)
    }
  }

  private func meetingRows(_ columns: LibraryColumns) -> some View {
    // 容器用 List 而不是 ScrollView + LazyVStack(2026-09-20 实测)。
    // LazyVStack 的 lazy 只是延迟创建,创建过的行一直挂在视图图里不销毁——
    // 从头滚到尾,45 行全变成活的。List 背后是 NSTableView,做真复用,
    // 只有可视区那十几行活着(无障碍树元素数 200 → 53)。
    let clients = model.grouping.isSectioned ? model.clientSections : []
    let days = model.grouping == .day ? meetingDaySections : []
    let groups = clients.map(\.items) + days.map(\.items)
    let rowIDs: [String?] = model.grouping == .none
      ? model.queueFilteredMeetings.map(\.id)
      : groups.flatMap { [nil] + $0.map { Optional($0.id) } }
    return List {
      // 分组是纯呈现(08-17 R-b):同一份 rows、同一个容器,开了只是插节头;
      // 方向键遍历走 model.visibleOrderedMeetings,与这里的可视顺序同源。
      // 三种分组头同一写法(ui-polish B-02)。节头仍是普通行，吸顶单独叠画:试过 Section header,
      // 背后的表格对没画过的组行估高 25、画出来 50,滚下去再回会议库锚点会错一到两行
      // (`UIHierarchyVerification --library-entry-scroll` 腿 1、2 红)。
      if model.grouping.isSectioned {
        ForEach(clients) { section in
          libraryGroupHeader(section.title, count: section.items.count)
            .accessibilityLabel("客户「\(section.title)」\(section.items.count) 场会议")
            .v1LibraryListRow()
          ForEach(section.items) { item in
            meetingRow(item, columns).v1LibraryListRow()
          }
        }
      } else if model.grouping == .none {
        // 不分组:一条流水,没有任何节头。
        ForEach(model.queueFilteredMeetings) { item in
          meetingRow(item, columns).v1LibraryListRow()
        }
      } else {
        ForEach(days) { section in
          // `.formatted(date: .abbreviated)` 跟系统区域走,英文机器上会画成
          // 「Jul 28, 2026」——整个 app 是中文,这一行忽然变英文(2026-09-20
          // 从截图装置拍出的会议库列表里看出来的)。照设计稿写死中文:
          // 今天/昨天优先,其余「9月16日 周三」。
          libraryGroupHeader(Self.dayHeaderLabel(section.day), count: section.items.count)
            .v1LibraryListRow()
          ForEach(section.items) { item in
            meetingRow(item, columns).v1LibraryListRow()
          }
        }
      }
      ForEach(0..<LibraryListTail.rows, id: \.self) { _ in
        Color.clear.frame(height: Tokens.V1.Size.libraryRow).accessibilityHidden(true).v1LibraryListRow()
      }
    }
    .modifier(
      RememberedListScrollPositionModifier(
        $retainedListScrollPosition, rowIDs: rowIDs, grouping: model.grouping
      ) { index in
        if clients.indices.contains(index) {
          libraryGroupHeader(clients[index].title, count: clients[index].items.count)
        } else if days.indices.contains(index) {
          libraryGroupHeader(Self.dayHeaderLabel(days[index].day), count: days[index].items.count)
        }
      }
    )
    .listStyle(.plain)
    .scrollContentBackground(.hidden)
    .environment(\.defaultMinListRowHeight, Tokens.V1.Size.libraryRow)
    .focusable(true)
    .focused($focusedPane, equals: .list)
    .focusEffectDisabled()
    .onMoveCommand { direction in
      switch direction {
      case .up:
        moveSelection(by: -1)
      case .down:
        moveSelection(by: 1)
      default:
        break
      }
    }
    .onKeyPress(.return) {
      if let item = model.selectedItem { openMeetingPage(item) }
      return .handled
    }
    .accessibilityElement(children: .contain)
  }

  /// 上下键：选中的行看得见就只换选中，露不全才滚到刚好露全。
  private func moveSelection(by offset: Int) {
    let previous = model.selectedID
    model.selectAdjacent(offset: offset)
    guard let selected = model.selectedID, selected != previous else { return }
    suppressNextSelectionScroll = true
    retainedListScrollPosition = LibraryListAnchor.revealPrefix + selected
  }

  /// 按天分组走一遍列表就够。原来是「先求出所有日子,再为每一天把整份列表 filter 一遍」,
  /// 天数 × 会议数次 `Calendar.current` + `isDate`,每次 body 求值都重来一遍。
  private var meetingDaySections: [MeetingDaySection] {
    let calendar = Calendar.current
    var buckets: [Date: [MeetingLibraryItem]] = [:]
    for item in model.queueFilteredMeetings {
      buckets[calendar.startOfDay(for: item.startedAt), default: []].append(item)
    }
    return buckets.keys.sorted(by: >).map { MeetingDaySection(day: $0, items: buckets[$0] ?? []) }
  }

  /// 日期分组头。措辞、时区与缓存都在 `ChineseDateText` 一处收口——
  /// 这里原来自己建两个 DateFormatter(实测每次 156 µs),一屏几十个分组头就是几毫秒。
  static func dayHeaderLabel(_ day: Date) -> String {
    ChineseDateText.dayHeader(day)
  }

  private func libraryColumnHeader(_ columns: LibraryColumns, count: Int) -> some View {
    HStack(spacing: columns.spacing) {
      HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
        Text("会议")
        V1CountText("\(count) 场").runtimeAccessibilityIdentifier("library.columns.count")
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      Text("客户").frame(width: Tokens.V1.Size.libraryColClient, alignment: .leading)
      if let project = columns.project {
        Text("项目").frame(width: project, alignment: .leading)
      }
      Text("时间").frame(width: columns.time, alignment: .leading)
      Text("时长").frame(width: Tokens.V1.Size.libraryColDuration, alignment: .trailing)
      Text("状态").frame(width: Tokens.V1.Size.listColState, alignment: .leading)
    }
    .font(Tokens.V1.Text.meta.font.weight(.medium))
    .foregroundStyle(Tokens.V1.Color.quietInk)
    .padding(.horizontal, Tokens.V1.Space.sm)
    .frame(height: Tokens.V1.Size.chipsRowHeight)
    .overlay(alignment: .bottom) {
      Rectangle().fill(Tokens.V1.Color.matrix)
        .frame(height: Tokens.V1.Size.controlRuleWidth)
    }
    .padding(.horizontal, Tokens.V1.Size.pagePad)
    .runtimeAccessibilityIdentifier("library.columns")
  }

  /// 点行之后 `↑`/`↓` 不生效、要先按 Tab(#84):上面那句 `focusedPane = .list` 写在按钮
  /// 动作里,新启动后的第一次点击会被静默丢弃,所以这里隔一个 runloop 轮次再请求一次。
  ///
  /// 定位这条 bug 时加过一轮临时诊断日志,真机上钉死三件事(诊断已随本单移除):
  /// 1. 动作里写完当场回读 `focusedPane` 仍是 nil,`onChange` 一次都没触发——写入没落地,
  ///    而且失败是静默的,不回读根本看不出来;
  /// 2. 同一刻 AppKit 的 first responder,与「方向键能用」的那次完全相同(都是列表面板的
  ///    `NSHostingView`)。所以不是响应链缺位——窗口根是 `AppKitWindowHostingView`,
  ///    对它 `makeFirstResponder` 是修错了地方;方向键也不需要 `KeyViewProxy` 在场,
  ///    first responder 停在面板宿主视图时照样走 `onMoveCommand`;
  /// 3. 同一次点击的 +200ms 采样上,first responder 已经被收回窗口根宿主视图——点击这一轮
  ///    事务里 SwiftUI 自己也在动焦点,动作里的焦点请求跟这次收尾撞在一起,无处落地。
  ///
  /// 隔一轮之后再请求就被接住:验收日志里这一句写完时回读仍是 nil(焦点是异步结算的),
  /// 26ms 后 `focus-change` 报 `from=nil` 到 `.list`,方向键随即可用。判据是 `focus-change`
  /// 有没有来,不是回读当场的值。
  ///
  /// 已经是 `.list` 时重复赋同一个值对 SwiftUI 是空操作,不会打断进行中的键盘导航;
  /// 这条只碰焦点,不碰选中与滚动,#82 的邻近选中与滚动抑制不受影响。
  ///
  /// 覆盖面止于行点击这条路:右键→删除→确认/取消 不经过这里,它们靠点击已经建立的焦点。
  private func reassertListKeyboardFocus() {
    DispatchQueue.main.async {
      focusedPane = .list
    }
  }

  /// 一行会议:满库列表与分组态共用同一构造——分组只是插节头,不换行本体。
  /// 焦点/滚动抑制留在这里;选中绘制与 AX 由 `LibraryMeetingRowButton` 直接观察 model。
  private func meetingRow(_ item: MeetingLibraryItem, _ columns: LibraryColumns) -> some View {
    LibraryMeetingRowButton(
      model: model,
      item: item,
      columns: columns,
      // 单击只选中(owner 2026-09-20):原来一点就换页,想挑一行看看都做不到。
      // 打开走双击或回车,和 Finder 一致。选中不动滚动位置——点哪一行,列表就待在原处。
      onSelect: {
        focusedMeetingTitleID = nil
        focusedPane = .list
        // 点已选中行不会触发 onChange,置 false 防旗标滞留下一次程序性选中。
        suppressNextSelectionScroll = model.selectedID != item.id
        model.select(item.id)
      },
      onOpen: {
        focusedMeetingTitleID = nil
        suppressNextSelectionScroll = model.selectedID != item.id
        model.select(item.id)
        openMeetingPage(item)
      },
      onRename: {
        suppressNextSelectionScroll = model.selectedID != item.id
        model.select(item.id)
        openMeetingPage(item)
        focusNextTurn { focusedMeetingTitleID = item.id }
      },
      onExport: { requestPackageOutput(for: item, preselecting: nil) }
    )
  }

  /// 原生列表与吸顶覆盖层共用同一行，不垫灰底；吸顶时由覆盖层垫纸面底。
  private func libraryGroupHeader(_ title: String, count: Int) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.sm) {
      Text(title)
        .font(Tokens.V1.Text.title.font)
        .foregroundStyle(Tokens.V1.Color.readInk)
        .lineLimit(1)
        .truncationMode(.tail)
      Text("\(count) 场")
        .font(Tokens.V1.Text.meta.font.monospacedDigit())
        .foregroundStyle(Tokens.V1.Color.ink3)
        .fixedSize(horizontal: true, vertical: false)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, Tokens.V1.Space.sm)
    .padding(.top, Tokens.V1.Space.xs)
    .frame(height: Tokens.V1.Size.libraryRow)
    .libraryRowMargin()
    .accessibilityElement(children: .combine)
    .runtimeAccessibilityIdentifier("library.group.header")
  }
}

/// 一次渲染里各行共用的列。
private struct LibraryColumns {
  let time: CGFloat
  /// 没有日期组头时，时间列写出日期。
  let showsDate: Bool
  /// nil:净宽不够，项目写在会名下面。
  let project: CGFloat?
  /// 会名下面写不写项目：按项目分组时组头已经写了。
  let projectUnderTitle: Bool
  /// 宽窗把会名超过阅读宽的空间分给列距。表头和各行共用同一档。
  let spacing: CGFloat

  /// 放得下最长的项目名，太长的到两倍列宽为止。
  static func projectWidth(_ items: [MeetingLibraryItem]) -> CGFloat {
    let font = NSFont.systemFont(ofSize: Tokens.V1.Text.meta.size)
    let longest = Set(items.compactMap(\.project))
      .map { ceil(($0 as NSString).size(withAttributes: [.font: font]).width) }.max() ?? 0
    let base = Tokens.V1.Size.libraryColProjectWide
    return min(max(longest + Tokens.V1.Space.s2xs, base), base * 2)
  }

  init(grouping: LibraryGrouping, items: [MeetingLibraryItem], netWidth: CGFloat, project: CGFloat?) {
    self.project = project
    projectUnderTitle = project == nil && grouping != .project
    showsDate = grouping != .day
    let thisYear = SystemTimeZone.calendar.dateInterval(of: .year, for: .now)
    if !showsDate {
      time = Tokens.V1.Size.libraryColTime
    } else if items.allSatisfy({ thisYear?.contains($0.startedAt) == true }) {
      time = Tokens.V1.Size.libraryColDateTime
    } else {
      // 多出「2025-」五个等宽字，合 132。
      time = Tokens.V1.Size.libraryColDateTime + Tokens.V1.Space.xl + Tokens.V1.Space.xs
    }
    let gaps: CGFloat = project == nil ? 4 : 5
    let title =
      netWidth - Tokens.V1.Space.sm * (2 + gaps) - Tokens.V1.Size.libraryColClient - (project ?? 0)
      - time - Tokens.V1.Size.libraryColDuration - Tokens.V1.Size.listColState
    let available = Tokens.V1.Space.sm + (title - Tokens.V1.Size.readingMeasure) / gaps
    spacing = [Tokens.V1.Space.s2xl, Tokens.V1.Space.xl, Tokens.V1.Space.lg, Tokens.V1.Space.md]
      .first { $0 <= available } ?? Tokens.V1.Space.sm
  }
}

/// 分组嵌套 ForEach 可能复用旧行;行自身观察 model,让高亮与选中 AX 一起更新。
private struct LibraryMeetingRowButton: View {
  @ObservedObject var model: MeetingLibraryModel
  let item: MeetingLibraryItem
  let columns: LibraryColumns
  let onSelect: () -> Void
  let onOpen: () -> Void
  let onRename: () -> Void
  let onExport: () -> Void
  @State private var isHovering = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var activeStatus: LibraryStatusAnchor?
  @FocusState private var outcomeFocused: Bool
  @State private var lastTapAt: Date?

  private var isSelected: Bool { model.selectedID == item.id }
  /// 状态弹层只给来源行加浅底，侧线始终跟随列表选中项。
  private var isMarked: Bool { isSelected || activeStatus != nil }

  private var rowBackground: some View {
    let fill = isMarked ? Tokens.V1.Color.fieldTint : (isHovering ? Tokens.V1.Color.rowHover : .clear)
    return fill
      .overlay(alignment: .bottom) {
        Rectangle().fill(Tokens.V1.Color.matrix)
          .frame(height: Tokens.V1.Size.controlRuleWidth)
          .opacity(isMarked ? 0 : 1)
      }
      .animation(reduceMotion ? nil : .easeOut(duration: Tokens.V1.Motion.fast), value: isHovering)
      .animation(reduceMotion ? nil : .easeOut(duration: Tokens.V1.Motion.base), value: isMarked)
      .overlay(alignment: .leading) {
        if isSelected {
          Rectangle().fill(Tokens.V1.Color.accent)
            .frame(width: Tokens.V1.Size.selectionEdge)
        }
      }
      .allowsHitTesting(false)
  }

  /// 会名下一行:做不了的原因、来源，窄窗再加项目（按项目分组时不加）。放不下时先截后面的。
  private func secondLine(_ step: HomeRowStep) -> String {
    var parts: [String] = []
    if case .blocked(let reason?) = step { parts.append(reason) }
    if item.isImportedRecording { parts.append("导入录音") }
    if columns.projectUnderTitle, let project = item.project { parts.append(project) }
    return parts.joined(separator: " · ")
  }

  var body: some View {
    let state = model.pipelineState(for: item)
    let transcription = model.transcriptionActions(for: item).primary
    // 正在录的这一场还没有下一步，也不写做不了的原因。
    let step = item.status == .recording
      ? .none : model.nextStep(item, state: state, transcription: transcription)
    let secondLine = secondLine(step)
    ZStack {
      // 单击立刻选中,第二下才打开。不用 onTapGesture(count: 2):那样 SwiftUI 必须
      // 等满系统双击间隔确认没有第二下,单击才生效,换选中要等半秒(owner 实测)。
      // 自己按时间戳判断:第一下当场选中,间隔内再来一下就打开。
      Color.clear
        .contentShape(Rectangle())
        .onTapGesture {
          let now = Date()
          if let last = lastTapAt, now.timeIntervalSince(last) <= NSEvent.doubleClickInterval {
            lastTapAt = nil
            onOpen()
          } else {
            lastTapAt = now
            onSelect()
          }
        }
        .accessibilityElement()
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("选择「\(item.title)」")
        .accessibilityAction { onSelect() }
        .accessibilityAction(named: "打开") { onOpen() }
        .runtimeAccessibilityIdentifier("library.row.select")
      HStack(spacing: columns.spacing) {
        VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
          Text(item.title)
            .readingText(Tokens.V1.Text.action)
            .foregroundStyle(isMarked ? Tokens.V1.Color.readInk : Tokens.V1.Color.ink)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
          if !secondLine.isEmpty {
            Text(secondLine)
              .font(Tokens.V1.Text.meta.font)
              .lineLimit(1)
              .truncationMode(.tail)
              .runtimeAccessibilityIdentifier("library.row.second-line")
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .allowsHitTesting(false)
        // 客户列只写短记号(owner 2026-09-21):同一家客户在这一列上下对齐,扫一眼就认得出;
        // 跟在会名后面的标签做不到这一点。规则见 `ClientMonogram`。全名在右键菜单「客户：…」、
        // 筛选面板和会议页头部。这里不挂悬停提示:每行一个常驻 tooltip 是滚动卡顿的来源之一。
        Group {
          if let client = item.client {
            Text(ClientMonogram.make(client))
              .font(Tokens.V1.Text.meta.font.weight(.medium))
              .foregroundStyle(Tokens.V1.Color.ink2)
              .accessibilityLabel("客户：\(client)")
              .runtimeAccessibilityIdentifier("library.row.client-chip")
          } else { Text("") }
        }
        .lineLimit(1)
        .frame(width: Tokens.V1.Size.libraryColClient, alignment: .leading)
        .allowsHitTesting(false)
        // 项目列:与客户并列的第二个标签维度。筛选面板与分组都已经按它分,
        // 列表里却没有它,槽位空着(owner 2026-09-20 框出)。
        if let width = columns.project {
          Group {
            if let project = item.project {
              Text(project).runtimeAccessibilityIdentifier("library.row.project-chip")
            } else { Text("") }
          }
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.quietInk)
          .lineLimit(1)
          .truncationMode(.tail)
          .frame(width: width, alignment: .leading)
          .allowsHitTesting(false)
        }
        Text(columns.showsDate ? item.compactStartedLabel : ChineseDateText.time(item.startedAt))
          .font(Tokens.V1.Text.timecode.font)
          .lineLimit(1)
          .frame(width: columns.time, alignment: .leading)
          .allowsHitTesting(false)
        // 正在录的那场状态已经写着「录制中」，时长空着，列宽照留。
        if item.status == .recording {
          Color.clear.frame(width: Tokens.V1.Size.libraryColDuration, height: 0)
        } else {
          Text(item.compactDurationLabel)
            .font(Tokens.V1.Text.meta.font.monospacedDigit())
            .lineLimit(1)
            .frame(width: Tokens.V1.Size.libraryColDuration, alignment: .trailing)
            .allowsHitTesting(false)
            .runtimeAccessibilityIdentifier("library.row.duration")
        }
        // 三列过程收敛成一列结论(owner 2026-09-20)。点它仍然弹补做浮层,
        // 哪一步缺、要做什么在浮层里说;现在就能做的下一步接在后面，和首页同一份。
        outcomeAndStep(state, step: step, transcription: transcription)
      }
      .foregroundStyle(Tokens.V1.Color.quietInk)
      .padding(.horizontal, Tokens.V1.Space.sm)
      .padding(.vertical, Tokens.V1.Space.s2xs)
    }
    .frame(minHeight: Tokens.V1.Size.libraryRow)
    .background { rowBackground }
    .onHover { isHovering = $0 }
    // 行尾原来挂一颗「更多」按钮,每个可视行都要桥接一套 NSMenu,滚动时每帧都过一遍
    // (owner 2026-09-20 实测:摘掉它滑动明显变顺)。改成整行右键——右键菜单的内容
    // SwiftUI 按需构建,平时一个都不建,而且右键的命中区是整行,比那颗小按钮还好点。
    .contextMenu {
      // 客户与项目原来只能在会议详情头部贴,入口太深:45 场里 43 场没客户、40 场没项目,
      // 「按客户/按项目」两档分组因此几乎没用(owner 2026-09-20)。
      tagMenu("客户", kind: .client, current: item.client, item: item)
      tagMenu("项目", kind: .project, current: item.project, item: item)
      Divider()
      Button("打开会议", action: onOpen)
      Button("重命名", action: onRename)
      Button("导出会议包…", action: onExport)
        .disabled(model.isExporting || !item.hasAuthoritativeTranscript || !item.hasChineseMinutes)
      Button("删除这场会议…", role: .destructive) { model.pendingDeletion = item }
        .disabled(!model.isDeletable(item))
    }
    .libraryRowMargin()
    .id(item.id)
    .accessibilityElement(children: .contain)
    .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    .runtimeAccessibilityIdentifier("library.row")
  }

  /// 行尾菜单里的贴标签子菜单:列出库里已有的取值直接点,外加「清除」。
  /// 新值仍然去会议详情里输入(那里有输入框),这里只解决「已有的标签贴不上」这件事。
  @ViewBuilder
  private func tagMenu(
    _ title: String, kind: MeetingTagKind, current: String?, item: MeetingLibraryItem
  ) -> some View {
    let values: [String] = {
      let all = model.meetings.compactMap { kind == .client ? $0.client : $0.project }
      return Array(Set(all)).sorted()
    }()
    Menu(current.map { "\(title)：\($0)" } ?? "设置\(title)…") {
      ForEach(values, id: \.self) { value in
        MenuChoice(value, isCurrent: value == current) { model.updateTag(kind, to: value, of: item) }
      }
      if current != nil {
        Divider()
        Button("清除\(title)") { model.updateTag(kind, to: "", of: item) }
      }
    }
    .disabled(values.isEmpty && current == nil)
  }

  /// 状态和下一步合成一列，左对齐。已经能生成纪要的只写动作，不再写「待纪要」。
  private func outcomeAndStep(
    _ state: MeetingPipelineState, step: HomeRowStep, transcription: TranscriptionActionOption?
  ) -> some View {
    // 按钮或状态名较长时整项折到下一行，避免把动作挤成省略号。
    let actionFirst = state.transcription == .completed && state.minutes == .notStarted
    return V1FlowLayout(
      spacing: actionFirst ? 0 : Tokens.V1.Space.sm, lineSpacing: Tokens.V1.Space.s2xs
    ) {
      if case .action(let title) = step {
        if actionFirst {
          stepButton(title, transcription: transcription)
          outcomeButton(state, showsText: false)
        } else {
          outcomeButton(state, showsText: true)
          stepButton(title, transcription: transcription)
        }
      } else {
        outcomeButton(state, showsText: true)
      }
    }
    .frame(width: Tokens.V1.Size.listColState, alignment: .leading)
  }

  /// 点它只做这一步，不选中也不打开这一行。
  private func stepButton(_ title: String, transcription: TranscriptionActionOption?) -> some View {
    Button {
      HangSentinel.shared.note("library:next:\(transcription?.action.rawValue ?? "minutes")")
      if let transcription {
        model.request(transcription, for: item)
      } else {
        model.requestMinutes(for: item)
      }
    } label: {
      Text(title)
        .font(Tokens.V1.Text.meta.font.weight(.semibold))
        .foregroundStyle(Tokens.V1.Color.accent)
        .lineLimit(1)
        .frame(height: Tokens.V1.Size.controlSm)
        .contentShape(Rectangle())
    }
    .buttonStyle(.textAction)
    .runtimeAccessibilityIdentifier("library.row.next.\(title)")
  }

  /// 浮层列出转写和纪要两步，各自带补做动作。
  /// 浮层只挂在真打开的那一行。每行常驻一个 .popover,等于每行都搭一套 AppKit 桥接,
  /// 滚动时每帧都要过一遍(owner 2026-09-20 实测:摘掉浮层与菜单,滑动从「阻滞」变成
  /// 「能接受」)。按需挂载之后平时零成本,锚点与外观和以前一样。
  @ViewBuilder
  private func outcomeButton(_ state: MeetingPipelineState, showsText: Bool) -> some View {
    if let anchor = activeStatus {
      outcomeLabelButton(state, showsText: showsText)
        .background { if !reduceMotion { anchor.allowsHitTesting(false) } }
        .popover(isPresented: Binding(
          get: { activeStatus != nil }, set: { if !$0 { activeStatus = nil } }
        )) {
          outcomePopover.overlay {
            if !reduceMotion { LibraryStatusGlow(anchor: anchor) }
          }
        }
    } else {
      outcomeLabelButton(state, showsText: showsText)
    }
  }

  /// 下箭头贴着状态，和后面的下一步隔 12，看得出它属于状态。平时透明但占位。
  private func outcomeLabelButton(_ state: MeetingPipelineState, showsText: Bool) -> some View {
    let outcome = MeetingOutcomePill.outcome(for: state)
    let showsArrow = isHovering || isSelected || outcomeFocused || activeStatus != nil
    return Button {
      HangSentinel.shared.note("library:outcome")
      activeStatus = activeStatus == nil ? LibraryStatusAnchor() : nil
    } label: {
      HStack(spacing: showsText ? Tokens.V1.Space.s2xs : 0) {
        if showsText { MeetingOutcomePill(outcome) }
        Image(systemName: "chevron.down")
          .font(Tokens.V1.Text.micro.font)
          .imageScale(.small)
          .foregroundStyle(Tokens.V1.Color.ink3)
          .frame(width: showsText ? nil : Tokens.V1.Space.lg)
          .opacity(showsArrow ? 1 : 0)
          .accessibilityHidden(true)
      }
      .frame(height: Tokens.V1.Size.controlSm)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .focused($outcomeFocused)
    .accessibilityLabel(outcome.text)
    .runtimeAccessibilityIdentifier("library.row.outcome")
  }

  private var outcomePopover: some View {
    LibraryOutcomePopover(model: model, item: item) { activeStatus = nil }
  }
}

/// 仅开着状态弹层的那一行持有空锚点。按钮和系统弹层属于不同窗口，统一换到屏幕坐标后
/// 再决定高光起点，弹层翻到按钮上方时仍落在靠近按钮的一边。
private struct LibraryStatusAnchor: NSViewRepresentable {
  private final class Source {
    weak var view: NSView?
  }
  private let source = Source()

  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    view.setAccessibilityElement(false)
    source.view = view
    return view
  }

  func updateNSView(_ view: NSView, context: Context) {
    source.view = view
  }

  func contact(in popover: NSWindow) -> UnitPoint? {
    guard let view = source.view, let window = view.window, window !== popover,
      !view.bounds.isEmpty, !popover.frame.isEmpty
    else { return nil }
    let button = window.convertToScreen(view.convert(view.bounds, to: nil))
    let panel = popover.frame
    return UnitPoint(
      x: min(1, max(0, (button.midX - panel.minX) / panel.width)),
      y: min(1, max(0, (panel.maxY - button.midY) / panel.height)))
  }
}

/// 只在出现时淡出靠近触发点的边光。文字、焦点和原生弹层的进出都交给系统。
private struct LibraryStatusGlow: View {
  let anchor: LibraryStatusAnchor
  @State private var contact: UnitPoint?
  @State private var settled = false

  var body: some View {
    Color.clear
      .background {
        WindowAccessor { window in
          guard contact == nil, let window, let point = anchor.contact(in: window) else { return }
          contact = point
        }
      }
      .overlay {
        if let contact {
          Rectangle()
            .strokeBorder(
              RadialGradient(
                colors: [Tokens.V1.Color.glow, .clear], center: contact,
                startRadius: 0, endRadius: Tokens.V1.Size.popoverCompactWidth / 2),
              lineWidth: Tokens.V1.Size.focusWidth)
            .opacity(settled ? 0 : 1)
            .onAppear {
              withAnimation(.easeOut(duration: Tokens.V1.Motion.slow)) { settled = true }
            }
        }
      }
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }
}

/// 会议库状态浮层的内容:回答「还差什么」,转写一步的动作来自单场投影(票 07)。
/// 单独成型,验证程序可以不弹浮层直接渲染它。
struct LibraryOutcomePopover: View {
  @ObservedObject var model: MeetingLibraryModel
  let item: MeetingLibraryItem
  let dismiss: () -> Void
  @State private var billing: PendingTranscriptionConfirmation?
  @Environment(\.openStorageSettings) private var openStorageSettings
  @Environment(\.recheckCloudTranscription) private var recheckCloudTranscription
  @Environment(\.textScale) private var textScale

  var body: some View {
    let steps: [(name: String, key: String, state: StatusGlyph.State)] = [
      ("转写", "transcription", Self.glyph(model.transcriptionProgress(for: item))),
      ("纪要", "minutes", Self.glyph(model.minutesProgress(for: item))),
    ]
    let pending = steps.filter { $0.state != .done }
    let completed = steps.filter { $0.state == .done }
    let action = billableAction
    VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
      if pending.isEmpty {
        completedContent
      } else {
        ForEach(completed, id: \.key) { step in
          Label("\(step.name)：\(stateLabel(step.state))", systemImage: "checkmark")
            .font(Tokens.V1.Text.meta.font)
            .foregroundStyle(Tokens.V1.Color.ink2)
        }
        ForEach(pending, id: \.key) { step in
          if !completed.isEmpty || step.key != pending.first?.key { rule }
          pendingStep(name: step.name, key: step.key, state: step.state)
        }
      }
    }
    .padding(Tokens.V1.Space.md)
    .frame(width: Tokens.V1.Size.popoverCompactWidth, alignment: .leading)
    .fixedSize(horizontal: false, vertical: true)
    .task(id: action.map { item.meetingID.uuidString + $0.rawValue }) {
      billing = nil
      guard let action else { return }
      let result = try? await PendingTranscriptionConfirmation.cloud(for: item, action: action, store: model.meetingStore)
      if !Task.isCancelled { billing = result }
    }
  }

  /// 只在弹出说明、且能从这里启动收费操作时读这场的语种。
  private var billableAction: TranscriptionAction? {
    if let recovery = paidRecovery { return recovery.action }
    guard let option = model.transcriptionActions(for: item).primary,
      option.needsBillingConfirmation, option.action.isCloud, model.canStart(option, for: item),
      model.localOfflineNotice(for: item) == nil, model.postMeetingFailureAdvice(for: item) == nil
    else { return nil }
    return option.action
  }

  private var rule: some View {
    Rectangle().fill(Tokens.V1.Color.matrix)
      .frame(height: Tokens.V1.Size.controlRuleWidth)
      .allowsHitTesting(false)
  }

  private var paidRecovery: TranscriptionActionOption? {
    guard item.hasFormalMinutes else { return nil }
    return model.paidRecovery(
      for: item, state: model.pipelineState(for: item), option: model.transcriptionActions(for: item).primary)
  }

  private var completedContent: some View {
    let recovery = paidRecovery
    let options = recovery.map { [$0] } ?? model.transcriptionActions(for: item).menu
    let single = options.count == 1 ? options.first : nil
    return VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      statusLine {
        Label("已有纪要", systemImage: "checkmark")
          .font(Tokens.V1.Text.strong.font)
          .foregroundStyle(Tokens.V1.Color.ok)
          .runtimeAccessibilityIdentifier(recovery == nil ? "library.row.status.all-done" : "library.row.status.recovery")
      } action: {
        if let single { transcriptionAction(single) }
      }
      if recovery != nil {
        // 还有一单没做完，要重新收费才能继续：说明原因和这次的费用，不说转写换没换。
        if let notice = model.pendingRecoveryNotice(for: item) { explanation(notice) }
        if let fee = statusExplanation("transcription") {
          explanation(fee).runtimeAccessibilityIdentifier("library.row.status.transcription.explanation")
        }
      } else if model.isCleaningRemoteAudio(for: item) {
        explanation("正在清理云端临时录音，完成前暂不能重新精转。")
          .runtimeAccessibilityIdentifier("library.row.status.cleaning-remote-audio")
      } else if let notice = model.popoverFreshnessNotice(for: item) {
        explanation(notice)
      }
      if let block = single?.block {
        blockedReason(block)
      } else if options.count > 1 {
        transcriptionOptions(options)
      }
    }
  }

  /// 只有一个动作时与状态同行。原因和费用独立成行，恢复入口跟着置灰原因。
  private func pendingStep(name: String, key: String, state: StatusGlyph.State) -> some View {
    let options = key == "transcription" ? pendingTranscriptionOptions : []
    let single = options.count == 1 ? options.first : nil
    let value = isQueued(key) ? "排队中" : stateLabel(state)
    return VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      statusLine {
        Text("\(Text(name).fontWeight(.semibold))：\(value)")
          .font(Tokens.V1.Text.label.font)
          .foregroundStyle(Tokens.V1.Color.ink)
      } action: {
        if let single {
          transcriptionAction(single)
        } else if key == "minutes" {
          outcomeAction("生成纪要", key: key)
        }
      }
      if let text = statusExplanation(key) {
        explanation(text)
          .runtimeAccessibilityIdentifier("library.row.status.\(key).explanation")
      }
      if let single {
        if let block = single.block { blockedReason(block) }
      } else if !options.isEmpty {
        transcriptionOptions(options)
      }
    }
  }

  private var pendingTranscriptionOptions: [TranscriptionActionOption] {
    let actions = model.transcriptionActions(for: item)
    if let primary = actions.primary { return [primary] }
    return actions.menu
  }

  private func transcriptionOptions(_ options: [TranscriptionActionOption]) -> some View {
    ForEach(options, id: \.action) { option in
      VStack(alignment: .trailing, spacing: Tokens.V1.Space.s2xs) {
        transcriptionAction(option)
        if let block = option.block { blockedReason(block) }
      }
      .frame(maxWidth: .infinity, alignment: .trailing)
    }
  }

  /// 窄弹层使用独立的操作区时也保留同一个按钮，字体变化不丢焦点。
  private func statusLine<Label: View, Action: View>(
    @ViewBuilder label: () -> Label, @ViewBuilder action: () -> Action
  ) -> some View {
    let layout = textScale == .percent140
      ? AnyLayout(VStackLayout(alignment: .trailing, spacing: Tokens.V1.Space.s2xs))
      : AnyLayout(HStackLayout(alignment: .center, spacing: Tokens.V1.Space.xs))
    return layout {
      label()
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
      action()
    }
  }

  private func explanation(_ text: String) -> some View {
    Text(text)
      .readingText(Tokens.V1.Text.meta)
      .foregroundStyle(Tokens.V1.Color.ink2)
      .fixedSize(horizontal: false, vertical: true)
  }

  private func actionButton(_ title: String, perform: @escaping () -> Void) -> some View {
    Button(action: perform) {
      Text(title)
        .font(Tokens.V1.Text.meta.font.weight(.semibold))
        .foregroundStyle(.control(Tokens.V1.Color.accent))
        .padding(.leading, Tokens.V1.Space.md)
        .frame(minHeight: Tokens.V1.Size.controlSm)
        .contentShape(Rectangle())
    }
    .buttonStyle(.textAction)
    .fixedSize()
  }

  private func outcomeAction(_ title: String, key: String) -> some View {
    actionButton(title) {
      dismiss()
      model.select(item.id)
      model.requestMinutes(for: item)
    }
    .disabled(!model.canGenerateMinutes(for: item))
    .help(model.minutesBlockedReason(for: item) ?? "")
    .runtimeAccessibilityIdentifier("library.row.status.\(key)")
  }

  /// 转写一步的按钮：名字、可用态、置灰原因都出自单场投影。
  private func transcriptionAction(_ option: TranscriptionActionOption) -> some View {
    actionButton(option.action.primaryTitle) {
      dismiss()
      model.select(item.id)
      model.request(option, for: item)
    }
    .disabled(!model.canStart(option, for: item))
    .help(
      model.isCleaningRemoteAudio(for: item)
        ? "正在清理云端临时录音，完成后即可重新精转" : option.block?.text ?? ""
    )
    .runtimeAccessibilityIdentifier("library.row.status.transcription.\(option.probeKey)")
  }

  private func blockedReason(_ block: TranscriptionActionBlock) -> some View {
    statusLine {
      explanation(block.text)
    } action: {
      switch block.exit {
      case .openSettings?:
        actionButton("去设置") { openStorageSettings?() }
          .disabled(openStorageSettings == nil)
      case .recheck?:
        actionButton("重新检查") { recheckCloudTranscription?() }
          .disabled(recheckCloudTranscription == nil)
      case nil:
        EmptyView()
      }
    }
  }

  /// 每句只在对应动作此刻可执行(或明确不可执行的原因成立)时显示(M18、M20)。
  private func statusExplanation(_ key: String) -> String? {
    switch key {
    case "transcription":
      if model.isCleaningRemoteAudio(for: item) {
        return "正在清理云端临时录音，完成前暂不能重新精转。"
      }
      if paidRecovery == nil {
        if let notice = model.localOfflineNotice(for: item) { return notice }
        if let advice = model.postMeetingFailureAdvice(for: item) {
          return model.isCloudUpgradeFailureWithUsableTranscript(item)
            ? "云端精转失败，原转写仍可用。" : advice.message
        }
      }
      guard let primary = model.transcriptionActions(for: item).primary,
        model.canStart(primary, for: item)
      else { return nil }
      let twice = billing?.item.meetingID == item.meetingID && billing?.action == primary.action
        ? billing?.chargesTwice : nil
      switch primary.action {
      case .useLiveTranscript: return "可用会中速记生成转写。"
      case .continueQuery: return "只查原任务，不会重新提交。"
      case .continueCloud:
        guard let twice else { return nil }
        return twice ? "会重新上传，按全长计费两遍，下一步会再确认。" : "会重新上传，按全长计费，下一步会再确认。"
      case .verifyCloudTask:
        guard primary.needsBillingConfirmation else { return "没有录音，只查原任务。" }
        guard let twice else { return nil }
        return twice
          ? "先查原任务；查不到会重新上传，按全长计费两遍，下一步会再确认。"
          : "先查原任务；查不到会重新上传，按全长计费，下一步会再确认。"
      case .cloudTranscribe, .cloudUpgrade, .cloudRerun:
        let status = "\(model.transcriptionStatusLabel(for: item))。"
        guard let twice else { return status }
        if twice { return status + "确认后按录音全长计费两遍。" }
        return status + (primary.action == .cloudTranscribe ? "确认后按录音全长计费。" : "将按全长计费，下一步会再确认。")
      case .localTranscribe, .localRerun:
        return nil
      }
    default:
      if let blocked = model.minutesBlockedReason(for: item) { return blocked }
      if item.hasFormalMinutes { return "已有纪要，可重新生成；下一步选择语言与计费份数。" }
      if !item.hasAuthoritativeTranscript { return "先生成转写。" }
      return model.canGenerateMinutes(for: item) ? "可以生成纪要，下一步选语言。" : nil
    }
  }

  private func isQueued(_ key: String) -> Bool {
    key == "transcription" && model.isLocalOfflineQueued(item)
  }

  private func stateLabel(_ state: StatusGlyph.State) -> String {
    switch state {
    case .done: return "完成"
    case .running: return "处理中"
    case .attention: return "待处理"
    case .none: return "未做"
    }
  }

  static func glyph(_ progress: MeetingArtifactProgress) -> StatusGlyph.State {
    switch progress {
    case .completed: return .done
    case .inProgress: return .running
    case .failed: return .attention
    case .notStarted: return .none
    }
  }


}

/// 按天分组的一段:一天加这天的会。
private struct MeetingDaySection: Identifiable {
  let day: Date
  let items: [MeetingLibraryItem]
  var id: Date { day }
}


extension View {
  /// 列表占满正文列，滚动条贴右缘；行自己让出页边距。
  /// macOS plain List retains an 8pt native row inset even with zero listRowInsets，页边距要扣掉它。
  fileprivate func libraryRowMargin() -> some View {
    padding(.horizontal, Tokens.V1.Size.pagePad - Tokens.V1.Space.xs)
  }

  /// List 的行:内边距、分隔线、底色全部交还给行自己画,和 LazyVStack 时代一致。
  fileprivate func v1LibraryListRow() -> some View {
    // 让 List 不执行行的 body 就能确认每个元素只有一行，保留行内的身份和选中观察。
    VStack(spacing: 0) { self }
      .listRowInsets(EdgeInsets())
      .listRowSeparator(.hidden)
      .listRowBackground(Color.clear)
  }
}


/// 会议库客户列的短记号(owner 2026-09-21:「按拼音首字母或者首字」)。最多 4 个字符。
/// - 含汉字:每个汉字取拼音首字母,夹着的英文词取词首字母,大写。「三一重工」→ SYZG。
/// - 纯英文、多个词:取每个词的首字母,大写。「Trishul Engineering」→ TE。
/// - 纯英文、单个词:原样取前 4 个字母。「BEM」「ME」「Putz」不变,「Putzmeister」→ Putz。
/// 多音字按系统转写取一个读音,偶尔不准;全名始终在右键菜单与会议页里。
enum ClientMonogram {
  static let maxLength = 4

  static func make(_ name: String) -> String {
    var pieces: [String] = []
    var run = ""
    var hasHan = false
    for character in name {
      if character.unicodeScalars.contains(where: { $0.properties.isIdeographic }) {
        if !run.isEmpty { pieces.append(run); run = "" }
        pieces.append(String(character))
        hasHan = true
      } else if character.isLetter || character.isNumber {
        run.append(character)
      } else if !run.isEmpty {
        pieces.append(run)
        run = ""
      }
    }
    if !run.isEmpty { pieces.append(run) }
    guard let first = pieces.first else { return String(name.prefix(1)) }
    if !hasHan, pieces.count == 1 { return String(first.prefix(maxLength)) }
    let initials = pieces.compactMap { piece -> Character? in
      let latin = piece.applyingTransform(.toLatin, reverse: false)?
        .applyingTransform(.stripDiacritics, reverse: false) ?? piece
      return latin.first
    }
    return String(initials.prefix(maxLength)).uppercased()
  }
}
