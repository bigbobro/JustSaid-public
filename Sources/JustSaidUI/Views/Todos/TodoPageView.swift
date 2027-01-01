import JustSaidCore
import SwiftUI

public struct TodoPageView: View {
  @Environment(\.workspaceTopHeight) private var topHeight
  @ObservedObject var model: TodoPageModel
  @FocusState private var searchFocused: Bool
  @State private var showsFileLocation = false
  var meetingStore: MeetingStore
  var deletedMeetings: TodoDeletedMeetingLedger
  var onOpenLibrary: () -> Void
  var onOpenSource: (URL, TimeInterval?) -> Void
  var onReturnToFind: (() -> Void)?

  public init(
    model: TodoPageModel, meetingStore: MeetingStore, deletedMeetings: TodoDeletedMeetingLedger,
    onOpenLibrary: @escaping () -> Void = {},
    onOpenSource: @escaping (URL, TimeInterval?) -> Void = { _, _ in },
    onReturnToFind: (() -> Void)? = nil
  ) {
    self.model = model
    self.meetingStore = meetingStore
    self.deletedMeetings = deletedMeetings
    self.onOpenLibrary = onOpenLibrary
    self.onOpenSource = onOpenSource
    self.onReturnToFind = onReturnToFind
  }

  public var body: some View {
    GeometryReader { geometry in
      ZStack {
        if model.phase == .ready {
          workspace(width: geometry.size.width)
        } else {
          unavailable.receiptCorner { receipt }
        }
        panels
      }
      .frame(width: geometry.size.width, height: geometry.size.height)
    }
    .surfaceBackground(Tokens.V1.Color.paper)
    .background {
      // 各待办按自己的时区到期。可见时在整分钟检查，跨日才刷新分组和相对日期。
      TimelineView(.everyMinute) { _ in
        Color.clear.onChange(of: calendarDays) { _, _ in model.objectWillChange.send() }
      }
    }
    .background(alignment: .topLeading) { marker("todos.live.scope.\(model.scope.rawValue)") }
    .background(alignment: .topTrailing) { marker("todos.live.layout.\(model.layout.rawValue)") }
    .background(alignment: .bottomLeading) {
      marker("todos.live.selected.\(model.selectedID?.uuidString ?? "none")")
    }
    .onAppear {
      model.reloadSynchronously()
      refreshMeetingIndex()
    }
    .onDisappear { model.pageDidDisappear() }
    .onChange(of: model.visibleItems.map(\.id)) { _, _ in model.dismissHiddenPopover() }
    .onExitCommand(perform: handleExit)
    // 页名由图标轨表达，画面上不写；读屏仍读得到。
    .accessibilityElement(children: .contain)
    .accessibilityLabel("我的待办")
    .runtimeAccessibilityIdentifier("todos.page")
  }

  private func handleExit() {
    if model.trashConfirmation != nil {
      model.trashConfirmation = nil
    } else if model.popoverID != nil {
      model.closePopover()
    } else if model.isSearching {
      model.clearSearch()
    } else if let onReturnToFind {
      onReturnToFind()
    } else {
      model.closeLayer()
    }
  }

  @ViewBuilder private var findBackButton: some View {
    if let onReturnToFind {
      let title = MeetingReturn.localFind.actionTitle
      Button(action: onReturnToFind) {
        Image(systemName: "chevron.left")
      }
      .buttonStyle(.v1Icon)
      .help("\(title) ⌘[")
      .accessibilityLabel(title)
      .keyboardShortcut("[", modifiers: .command)
      .frame(width: Tokens.V1.Size.pagePad, height: topHeight)
      .runtimeAccessibilityIdentifier("todos.back-to-find", probeLabel: title)
      // 刚从查找进来，详情没有输入框拿着焦点，Esc 也能直接回去。
      .exitsPage(perform: handleExit)
    }
  }

  private var calendarDays: [TimeZone: Date] {
    let zones = Set(model.activeItems.map(TodoClock.zone)).union([SystemTimeZone.current])
    let now = model.now
    return Dictionary(uniqueKeysWithValues: zones.map { zone in
      var calendar = Calendar(identifier: .gregorian)
      calendar.timeZone = zone
      return (zone, calendar.startOfDay(for: now))
    })
  }

  private func marker(_ identifier: String) -> some View {
    Color.clear.frame(
      width: Tokens.V1.Size.controlRuleWidth, height: Tokens.V1.Size.controlRuleWidth
    )
    .accessibilityHidden(true).runtimeAccessibilityIdentifier(identifier)
  }

  private var addButton: some View {
    Button {
      model.beginCreate()
    } label: {
      Label("新增待办", systemImage: "plus")
    }
    // 新增表单打开时降成描边，一屏只留表单里那颗主按钮（ui-polish C-11）。
    .buttonStyle((model.isCreating ? V1ButtonStyle.v1Outline : .v1Primary).height(Tokens.V1.Size.controlLg))
    .disabled(!model.canMutate)
    .runtimeAccessibilityIdentifier(model.canMutate ? "todos.add" : "todos.add.disabled")
  }

  private var searchField: some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      Image(systemName: "magnifyingglass").foregroundStyle(Tokens.V1.Color.ink3)
      TextField("搜索待办", text: $model.searchText)
        .textFieldStyle(.plain).font(Tokens.V1.Text.label.font)
        .foregroundStyle(Tokens.V1.Color.ink)
        .focused($searchFocused)
        .runtimeAccessibilityIdentifier("todos.search.field")
      if !model.searchText.isEmpty {
        Button {
          model.clearSearch()
        } label: {
          Image(systemName: "xmark")
        }
        .buttonStyle(.v1Icon.height(Tokens.V1.Size.controlSm))
        .help("清除搜索").accessibilityLabel("清除搜索")
        .runtimeAccessibilityIdentifier("todos.search.clear")
      }
    }
    .modifier(WorkspaceSearchField(focused: searchFocused))
    .runtimeAccessibilityIdentifier("todos.search")
  }

  private func workspace(width: CGFloat) -> some View {
    let sidebarVisible = model.sidebarIsVisible(contentWidth: width)
    return HStack(spacing: 0) {
      if sidebarVisible { TodoSidebarView(model: model) }
      // 列表和四象限的详情都推开中间栏，不浮出盖住内容（ui-polish C-09）。
      HStack(spacing: 0) {
        VStack(spacing: 0) {
          middleHeader(sidebarVisible: sidebarVisible, width: width)
          if let actionError = model.actionError {
            NoticeShell(level: .warn, systemImage: "exclamationmark.triangle", text: actionError)
            {
              Button("关闭") { model.actionError = nil }.buttonStyle(.v1Quiet)
            }
            .padding(.horizontal, Tokens.V1.Size.pagePad)
            .padding(.bottom, Tokens.V1.Space.sm)
            .runtimeAccessibilityIdentifier("todos.action-error")
          }
          browse
            .padding(
              .trailing,
              model.popoverID == nil ? 0 : Tokens.V1.Size.todoPopoverWidth + Tokens.V1.Space.lg)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // 挂在中栏上，不压右侧的详情和新增表单。
        .receiptCorner { receipt }
        if model.inspectorShown {
          inspector.runtimeAccessibilityIdentifier("todos.inspector.docked")
        }
      }
    }
  }

  /// 中栏第一行：左边视图名和计数，右边找、排、新增。放不下时搜索框先缩到 120，再把分段收成
  /// 只有图标，最后「智能视图」也只留图标；视图名和「新增待办」一直完整。
  /// 搜索框不放进 `ViewThatFits`：边输入边换排法会丢掉焦点。
  private func middleHeader(sidebarVisible: Bool, width: CGFloat) -> some View {
    let compact = topHeight == Tokens.V1.Size.barHeight || model.inspectorShown
    let heading = compact ? Tokens.V1.Text.title : Tokens.V1.Text.hero
    return HStack(spacing: Tokens.V1.Space.sm) {
      HStack(spacing: Tokens.V1.Space.xs) {
        if let filter = model.summaryFilter {
          Text(filter)
            .font(heading.font)
            .foregroundStyle(Tokens.V1.Color.readInk)
            .lineLimit(1)
            .help(filter)
          Text("·").font(heading.font)
        }
        Text(model.summaryText).font(heading.font).foregroundStyle(Tokens.V1.Color.readInk)
          .fixedSize().allowsHitTesting(false)
          .accessibilityAddTraits(.isHeader)
          .runtimeAccessibilityIdentifier("todos.heading")
        V1CountText(model.visibleItems.count).fixedSize().runtimeAccessibilityIdentifier("todos.count")
      }
      .layoutPriority(model.summaryFilter == nil ? 1 : 0)
      searchField
        .frame(minWidth: Self.searchMinWidth, maxWidth: Tokens.V1.Size.searchFieldWidth)
        .frame(maxWidth: .infinity, alignment: .trailing)
      ViewThatFits(in: .horizontal) {
        headerTools(sidebarVisible: sidebarVisible, width: width)
        headerTools(sidebarVisible: sidebarVisible, width: width, iconPicker: true)
        headerTools(sidebarVisible: sidebarVisible, width: width, iconPicker: true, entry: .title)
        headerTools(sidebarVisible: sidebarVisible, width: width, iconPicker: true, entry: .icon)
      }
      .layoutPriority(1)
    }
    .padding(.horizontal, Tokens.V1.Size.pagePad)
    .modifier(WorkspaceFirstRowSurface())
    .overlay(alignment: .leading) { findBackButton }
    .runtimeAccessibilityIdentifier("todos.middle-header")
  }

  /// 最小窗口开着详情、计数到三位数时仍放得下。
  private static let searchMinWidth: CGFloat = 120

  /// 左栏入口画多少。放不下先省图标、留字，再才只剩图标，和会议页分页右端的工具一样。
  private enum SidebarEntryFit { case full, title, icon }

  private func headerTools(
    sidebarVisible: Bool, width: CGFloat, iconPicker: Bool = false, entry: SidebarEntryFit = .full
  ) -> some View {
    HStack(spacing: model.inspectorShown ? Tokens.V1.Space.xs : Tokens.V1.Space.sm) {
      if model.isShowingRecycleBin {
        Button("清空回收箱…") { model.requestEmptyRecycleBin() }
          .buttonStyle(.v1DestructiveText).disabled(model.removedItems.isEmpty)
          .runtimeAccessibilityIdentifier("todos.trash.empty")
      } else {
        layoutPicker(iconOnly: iconPicker)
      }
      addButton
      if !sidebarVisible {
        sidebarEntry(entry) { model.toggleSidebar(contentWidth: width) }
      }
    }
    .fixedSize()
  }

  /// 左栏收起后的入口。带名字，免得和图标轨底部同一个图形的「展开侧栏」混淆。
  private func sidebarEntry(_ fit: SidebarEntryFit, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      switch fit {
      case .full: Label("智能视图", systemImage: "sidebar.left")
      case .title: Text("智能视图")
      case .icon: Image(systemName: "sidebar.left")
      }
    }
    .buttonStyle(fit == .icon ? V1ButtonStyle.v1Icon : .v1Quiet)
    // 没有框，让出自带的内距，字的右缘和列表对齐。
    .padding(.trailing, fit == .icon ? -Tokens.V1.Space.xs : -Tokens.V1.Space.sm)
    .help("展开智能视图").accessibilityLabel("展开智能视图")
    .runtimeAccessibilityIdentifier("todos.sidebar.toggle")
  }

  private func layoutPicker(iconOnly: Bool) -> some View {
    V1SegmentedPicker(
      "待办布局",
      selection: Binding(get: { model.displayedLayout }, set: { model.chooseLayout($0) }),
      options: TodoLayout.allCases.map {
        .init($0, $0.title, systemImage: $0 == .list ? "list.bullet" : "square.grid.2x2")
      },
      iconOnly: iconOnly,
      segmentHeight: Tokens.V1.Size.controlSm,
      optionIdentifier: { "todos.layout.\($0.rawValue)" },
      optionEnabled: { $0 == .list || (model.scope != .done && !model.isSearching) },
      optionHelp: { layout in
        if layout == .matrix && model.scope == .done { return TodoText.matrixDisabledReason }
        return model.isSearching ? "搜索结果按未完成、已完成分组" : layout.title
      }
    )
    .fixedSize()
  }

  private var inspector: some View {
    VStack(spacing: 0) {
      if model.editor != nil {
        TodoEditorView(model: model, onOpenSource: onOpenSource)
      } else if let id = model.selectedID {
        TodoDetailView(model: model, itemID: id, onOpenSource: onOpenSource)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .surfaceBackground(Tokens.V1.Color.panel)
    .overlay(alignment: .leading) {
      Rectangle().fill(Tokens.V1.Color.rule).frame(width: Tokens.V1.Size.controlRuleWidth)
        .allowsHitTesting(false)
    }
    .frame(width: Tokens.V1.Size.detailPanelWidth)
    .runtimeAccessibilityIdentifier("todos.inspector")
  }

  @ViewBuilder private var browse: some View {
    if model.isShowingRecycleBin {
      removedList
    } else if let kind = model.emptyKind {
      empty(kind)
    } else if model.displayedLayout == .matrix {
      TodoMatrixView(model: model, onOpenSource: onOpenSource)
    } else {
      TodoListView(model: model, onOpenSource: onOpenSource)
    }
  }

  /// 还没读出待办：没有能用的工具，不画第一行，顶带留给拖动窗口。
  private var unavailable: some View {
    Group {
      if model.failure != nil { failureContent } else { loadingState }
    }
    .padding(.horizontal, Tokens.V1.Size.pagePad)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(alignment: .top) { WindowDragArea().frame(height: topHeight) }
    .overlay(alignment: .topLeading) { findBackButton }
  }

  /// 空态都用设计系统的主区档，不放字形（README「空态」，ui-polish E-09）。搜索无结果不放
  /// 「清除搜索」：第一行的搜索框里已经有同一个 ✕。
  @ViewBuilder private func empty(_ kind: TodoEmptyKind) -> some View {
    switch kind {
    case .noneYet:
      emptyState(
        TodoText.emptyTitle,
        action: (TodoText.emptyAction, onOpenLibrary), identifier: "todos.state.none")
    case .noOpen:
      emptyState(
        TodoText.noOpenTitle,
        action: (TodoText.noOpenAction, { model.showCompleted() }),
        identifier: "todos.state.no-open")
    case .noMatch:
      emptyState(
        TodoText.noMatchTitle,
        action: model.isSearching ? nil : ("查看全部客户", { model.chooseClient(nil) }),
        identifier: "todos.state.no-match")
    case .noItemsInScope:
      emptyState(
        model.scope == .today ? "今天没有要做的事" : "这里还没有待办",
        action: ("查看全部未完成", { model.chooseScope(.open) }), identifier: "todos.state.scope-empty")
    }
  }

  private func emptyState(
    _ title: String, action: (String, () -> Void)?, identifier: String
  ) -> some View {
    V1EmptyState(
      title: title,
      action: action.map {
        V1EmptyState.Action($0.0, accessibilityIdentifier: "\(identifier).action", perform: $0.1)
      }
    )
    .padding(.horizontal, Tokens.V1.Size.pagePad)
    .padding(.top, Tokens.V1.Space.lg)
    .runtimeAccessibilityIdentifier(identifier)
  }

  private var loadingState: some View {
    V1EmptyState(title: TodoText.loading)
      .padding(.top, Tokens.V1.Size.pagePad)
      .runtimeAccessibilityIdentifier("todos.state.loading")
  }

  /// 提示条已经写了读不出来，下面只补原因和文件位置。
  private var failureContent: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.md) {
      NoticeShell(
        level: .warn, systemImage: "exclamationmark.triangle", text: TodoText.readFailureBanner
      ) {
        Button("重试") {
          showsFileLocation = false
          model.usesDisk = true
          model.reloadSynchronously()
          refreshMeetingIndex()
        }
        .buttonStyle(.v1Outline).runtimeAccessibilityIdentifier("todos.failure.retry")
      }
      .runtimeAccessibilityIdentifier("todos.failure.banner")
      VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
        Text(TodoText.readFailureDetail)
          .font(Tokens.V1.Text.body.font).foregroundStyle(Tokens.V1.Color.ink)
        Button {
          showsFileLocation.toggle()
        } label: {
          Label(showsFileLocation ? "收起文件位置" : "查看文件位置",
            systemImage: showsFileLocation ? "chevron.down" : "chevron.right")
        }
        .buttonStyle(.v1Quiet)
        .runtimeAccessibilityIdentifier("todos.failure.location")
        if showsFileLocation {
          TextField("待办文件", text: .constant(model.store.fileURL.path), axis: .vertical)
            .textFieldStyle(.plain).font(Tokens.V1.Text.meta.font)
            .foregroundStyle(Tokens.V1.Color.ink3).disabled(true)
            .fixedSize(horizontal: false, vertical: true)
            .help(model.store.fileURL.path)
            .runtimeAccessibilityIdentifier("todos.failure.path")
        }
      }
      .runtimeAccessibilityIdentifier("todos.state.failed")
      .onDisappear { showsFileLocation = false }
    }
    .padding(.top, Tokens.V1.Space.md)
  }

  @ViewBuilder private var receipt: some View {
    if let undo = model.undo, model.phase == .ready {
      V1Receipt(message: undo.message) {
        Button("撤销") { model.performUndo() }
          .runtimeAccessibilityIdentifier("todos.undo.action")
      }
      .runtimeAccessibilityIdentifier("todos.undo")
    } else if let message = model.transientMessage {
      V1Receipt(message: message) {}
        .runtimeAccessibilityIdentifier("todos.receipt")
    }
  }

  /// 回收箱的行就是清单行（第二行提醒、内容、出处会名），行尾换成「恢复」（ui-polish C-18）。
  private var removedList: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
        if model.removedItems.isEmpty {
          Text("回收箱是空的").font(Tokens.V1.Text.body.font).foregroundStyle(Tokens.V1.Color.ink3)
        }
        TodoListRows(model: model, items: model.removedItems, onOpenSource: onOpenSource)
      }
      .padding(.horizontal, Tokens.V1.Size.pagePad)
      .padding(.top, Tokens.V1.Space.md)
      .padding(.bottom, V1ReceiptMetrics.listBottomRoom)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .runtimeAccessibilityIdentifier("todos.removed.list")
  }

  @ViewBuilder private var panels: some View {
    if model.sourceChoice != nil { sourceChoicePanel }
    if let confirmation = model.trashConfirmation {
      panel("永久删除回收箱中的 \(confirmation.count) 条待办？", identifier: "todos.trash.confirm") {
        Text("只删除回收箱里的待办，无法撤销。会议原文和候选记录会保留。")
          .font(Tokens.V1.Text.body.font).foregroundStyle(Tokens.V1.Color.ink3)
        if let error = confirmation.error {
          Text(error).font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.warn)
            .runtimeAccessibilityIdentifier("todos.trash.confirm.error")
        }
        // 按钮靠右成组，危险动作在最右；Esc 取消（ui-polish C-18）。
        HStack(spacing: Tokens.V1.Space.sm) {
          Spacer()
          Button("取消") { model.trashConfirmation = nil }.buttonStyle(.v1Quiet)
            .keyboardShortcut(.cancelAction)
            .runtimeAccessibilityIdentifier("todos.trash.confirm.cancel")
          Button("永久删除 \(confirmation.count) 条") { _ = model.emptyRecycleBin() }
            .buttonStyle(.v1DestructiveText).runtimeAccessibilityIdentifier(
              "todos.trash.confirm.delete")
        }
      }
    }
  }

  private var sourceChoicePanel: some View {
    panel("同一场会议出现在多个目录，选择要打开的那一个", identifier: "todos.source.choose") {
      if let choice = model.sourceChoice {
        ForEach(choice.directories, id: \.path) { url in
          Button(url.lastPathComponent) {
            model.chooseSourceDirectory(url, navigate: onOpenSource)
          }
          .buttonStyle(.v1Outline)
          .runtimeAccessibilityIdentifier("todos.source.choose.\(url.lastPathComponent)")
        }
        Button("取消") { model.sourceChoice = nil }
          .buttonStyle(.v1Quiet)
      }
    }
  }

  private func panel<Content: View>(
    _ title: String, identifier: String, @ViewBuilder content: () -> Content
  ) -> some View {
    VStack {
      Spacer()
      VStack(alignment: .leading, spacing: Tokens.V1.Space.md) {
        Text(title)
          .font(Tokens.V1.Text.heading.font)
          .foregroundStyle(Tokens.V1.Color.ink)
          .fixedSize(horizontal: false, vertical: true)
        content()
      }
      .padding(Tokens.V1.Space.lg)
      .frame(maxWidth: Tokens.V1.Size.overlayWidth)
      .background(Tokens.V1.Color.raised, in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.lg))
      .overlay(
        RoundedRectangle(cornerRadius: Tokens.V1.Radius.lg)
          .strokeBorder(Tokens.V1.Color.rule, lineWidth: Tokens.V1.Size.controlRuleWidth)
      )
      .padding(Tokens.V1.Space.lg)
      Spacer()
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Tokens.V1.Color.scrim)
    .runtimeAccessibilityIdentifier(identifier)
  }

  private func refreshMeetingIndex() {
    let records = meetingStore.listMeetings()
    let directories = records.map(\.paths.directory)
    Task { await model.refreshSpeakerReferences(records: records, store: meetingStore) }
    model.replaceMeetingIndex(directories: directories, deletedMeetingIDs: deletedMeetings.load())
  }
}

/// 待办页，或从待办打开的来源会议。轨仍由外层停在「待办」。
public struct TodoDestinationView: View {
  @ObservedObject var coordinator: AppCoordinator
  var recordingSession: RecordingSession?
  var dictionaryStore: DictionaryStore

  public init(
    coordinator: AppCoordinator,
    recordingSession: RecordingSession? = nil,
    dictionaryStore: DictionaryStore = DictionaryStore()
  ) {
    self.coordinator = coordinator
    self.recordingSession = recordingSession
    self.dictionaryStore = dictionaryStore
  }

  public var body: some View {
    if let session = coordinator.todoSourceSession {
      let reading = coordinator.todoSourceReading
      MeetingLibraryView(
        meetingStore: coordinator.meetingStore,
        focus: coordinator.todoOpenedMeeting ?? session.directory,
        recordingSession: recordingSession,
        postMeetingTasks: coordinator.postMeetingTasks,
        dictionaryStore: dictionaryStore,
        selectedMeetingID: Binding(get: { reading.selectedID }, set: { reading.selectedID = $0 }),
        selectedTab: Binding(get: { reading.tab }, set: { reading.tab = $0 }),
        tabScrollOffsets: Binding(get: { reading.tabOffsets }, set: { reading.tabOffsets = $0 }),
        onMeetingPageChange: { directory in
          // 还是待办那场就不记：从设置回来照旧停在出处那句。
          guard let directory, coordinator.todoOpenedMeeting != nil || directory != session.directory else { return }
          coordinator.todoOpenedMeeting = directory
        },
        transcriptJumpSeconds: coordinator.todoOpenedMeeting == nil && !reading.jumpSettled ? session.seconds : nil,
        onTranscriptJumpSettled: { reading.jumpSettled = true },
        returnTarget: .todos,
        onReturn: { coordinator.returnFromMeeting(to: $0) },
        deletedMeetingLedger: coordinator.deletedMeetings,
        todoPage: coordinator.todoPage,
        onShowTodos: { coordinator.showTodos() }
      )
      .savesNotes(with: coordinator.notesController)
      .meetingTrail(
        Binding(get: { coordinator.meetingTrail }, set: { [coordinator] in coordinator.meetingTrail = $0 }))
      .environment(reading.page)
      .environment(coordinator.tagRename)
      .environment(coordinator.tagInbox)
      .id(session.directory.path)
    } else {
      todoPage
    }
  }

  private var todoPage: TodoPageView {
    TodoPageView(
      model: coordinator.todoPage,
      meetingStore: coordinator.meetingStore,
      deletedMeetings: coordinator.deletedMeetings,
      onOpenLibrary: { coordinator.openLibrary() },
      onOpenSource: { directory, seconds in
        coordinator.openTodoSource(directory: directory, seconds: seconds)
      },
      onReturnToFind: findReturnAction)
  }

  private var findReturnAction: (() -> Void)? {
    guard coordinator.canReturnFromTodoToFind else { return nil }
    return { coordinator.returnToLocalFind() }
  }
}
