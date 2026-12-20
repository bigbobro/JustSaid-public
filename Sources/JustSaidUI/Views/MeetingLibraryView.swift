import AppKit
import JustSaidCore
import SwiftUI
import UniformTypeIdentifiers

/// 会议库:左侧历史会议列表,右侧单场会议详情(一页纸 / 纪要 / 完整转写 / 会中记录)。
///
/// 2026-07-29 实测反馈:结束会议后没有任何产品入口能看到产物,菜单栏那两项只是打开
/// Finder 目录和一个 .md 文件——那是文件系统,不是产品。会中记录页内两段承接
/// 总结留痕与补充记录,不把四种产物压成一份大文档。
public struct MeetingLibraryView: View {
  // 主工作台提供的列表顶栏随列表留在详情下方。独立展示会议时不预留这行。
  private var listHeader: AnyView?

  func listHeader<Header: View>(@ViewBuilder _ header: () -> Header) -> Self {
    var page = self
    page.listHeader = AnyView(VStack(spacing: 0, content: header))
    return page
  }

  @StateObject var model: MeetingLibraryModel
  @Binding private var retainedSelectedMeetingID: String?
  @Binding private var retainedSelectedTab: MeetingDetailTab
  @Binding var retainedListScrollPosition: String?
  @Binding var retainedTabScrollOffsets: [MeetingDetailTab: Double]
  @Binding private var retainedGlobalSearchQuery: String
  @Binding private var retainedGroupByClient: Bool
  private let activeMeetingTitle: String?
  /// 顶栏「会议库 · N 场」的 N;列表 reload 后回写,避免顶栏自己扫盘。
  let onMeetingsCountChange: ((Int) -> Void)?
  /// 顶栏 ⋯ popover 的导入/重扫入口;列表头不再放这两颗按钮。
  let onChromeActionsReady: ((@escaping () -> Void, @escaping () -> Void) -> Void)?
  @Environment(\.textScale) var textScale
  @Environment(\.minutesUsesChatGPTPlan) var minutesUsesChatGPTPlan
  @Environment(\.accessibilityReduceMotion) var reduceMotion
  @Environment(\.openStorageSettings) var openStorageSettings
  @Environment(\.recheckCloudTranscription) var recheckCloudTranscription
  @Environment(\.postMeetingTranscriptionSettings) var transcriptionSettings
  @FocusState var focusedMeetingTitleID: String?
  @FocusState var isTranscriptSearchFocused: Bool
  @FocusState var isLibrarySearchFocused: Bool
  @FocusState var focusedPane: LibraryKeyboardPane?
  /// 筛选面板默认展开:设计稿里它是常驻的第二面板,顶栏那颗只做收起/展开。
  /// 默认收起会让「筛选」按钮成为唯一入口,而胶囊行与面板本该同时可见。
  @State var showsFilterPanel = true
  @State var searchMeetingFilter: String?
  @Binding var retainedFilters: LibraryFilterSelection
  let onFilterActionReady: ((@escaping () -> Void) -> Void)?
  /// 面板展开状态回传,供顶栏那颗开关显示按下态。
  let onFilterPanelVisibilityChange: ((Bool) -> Void)?
  @State var showsMeetingPage: Bool
  @State var focusArchive: MeetingFocusArchive?
  @State var focusJump: UUID?
  @State var unreadableFocusMeeting: UUID?
  let onMeetingPageChange: ((URL?) -> Void)?
  @State var isTranscriptSearchPresented = false
  @State var transcriptSearchQuery = ""
  @State var isShowingChapterDirectory = false
  @State var returnTrailTask: Task<Void, Never>?
  /// 复制与导出先给范围预览(05 出口);页内、右栏与顶栏 ⋯ 都只写这一个状态。
  @State var recapOutputRequest: RecapOutputRequest?
  /// 「这场会」同一场里按语言与实际版本记的阅读位置和展开态;换会清空(票 02 规则表 3)。
  @Environment(MeetingPageMemory.self) private var retainedReading: MeetingPageMemory?
  @State private var localReading = MeetingPageMemory()
  var meetingPageMemory: MeetingPageMemory { retainedReading ?? localReading }
  @Environment(\.exportDirectoryChooser) var exportDirectoryChooser
  /// 全库搜索:点开「还有 N 条」的会议组(呈现态,换 query 即收)。
  @State var expandedSearchGroups: Set<String> = []
  /// 全库搜索结果的说话人 chip 过滤(R4,纯呈现;换 query 即清)。
  @State var librarySearchSpeakerFilter: String?
  /// 鼠标点选与删除邻近选中保留列表位置;键盘 / 回程仍同步滚动。
  @State var suppressNextSelectionScroll = false
  @State var showsSpeakerNaming = false
  @State var processingInfoMeeting: MeetingLibraryItem?
  /// 会后处理失败行展开了「处理建议」的那场会议;换一场会就收起。
  @State var expandedFailureAdviceID: String?
  @Binding var retainedQueueFilter: LibraryQueueFilter
  let returnsToTodos: Bool
  let onReturnToTodos: (() -> Void)?
  let todoPage: TodoPageModel?
  let onShowTodos: (() -> Void)?
  let onLibraryModel: ((MeetingLibraryModel) -> Void)?

  public init(
    meetingStore: MeetingStore = MeetingStore(),
    focus: URL? = nil,
    recordingSession: RecordingSession? = nil,
    exportDestinationHistory: MeetingPackageDestinationHistory = .init(),
    diagnosticsDestinationHistory: MeetingDiagnosticsDestinationHistory = .init(),
    postMeetingTasks: PostMeetingTaskCoordinator,
    dictionaryStore: DictionaryStore = DictionaryStore(),
    selectedMeetingID: Binding<String?> = .constant(nil),
    selectedTab: Binding<MeetingDetailTab> = .constant(.onePage),
    listScrollPosition: Binding<String?> = .constant(nil),
    tabScrollOffsets: Binding<[MeetingDetailTab: Double]> = .constant([:]),
    globalSearchQuery: Binding<String> = .constant(""),
    groupByClient: Binding<Bool> = .constant(false),
    queueFilter: Binding<LibraryQueueFilter> = .constant(.all),
    filters: Binding<LibraryFilterSelection> = .constant(.init()),
    onFilterActionReady: ((@escaping () -> Void) -> Void)? = nil,
    onFilterPanelVisibilityChange: ((Bool) -> Void)? = nil,
    onMeetingPageChange: ((URL?) -> Void)? = nil,
    onMeetingsCountChange: ((Int) -> Void)? = nil,
    onChromeActionsReady: ((@escaping () -> Void, @escaping () -> Void) -> Void)? = nil,
    initialMeetings: [MeetingLibraryItem] = [],
    onSnapshot: (([MeetingLibraryItem]) -> Void)? = nil,
    transcriptJumpSeconds: TimeInterval? = nil,
    opensSourceTranscript: Bool = false,
    returnsToTodos: Bool = false,
    onReturnToTodos: (() -> Void)? = nil,
    deletedMeetingLedger: TodoDeletedMeetingLedger? = nil,
    todoPage: TodoPageModel? = nil,
    onShowTodos: (() -> Void)? = nil,
    onLibraryModel: ((MeetingLibraryModel) -> Void)? = nil
  ) {
    _retainedFilters = filters
    self.onFilterActionReady = onFilterActionReady
    self.onFilterPanelVisibilityChange = onFilterPanelVisibilityChange
    _showsMeetingPage = State(initialValue: focus != nil)
    self.onMeetingPageChange = onMeetingPageChange
    activeMeetingTitle = recordingSession?.currentTitle
    self.onMeetingsCountChange = onMeetingsCountChange
    self.onChromeActionsReady = onChromeActionsReady
    _retainedSelectedMeetingID = selectedMeetingID
    _retainedSelectedTab = selectedTab
    _retainedListScrollPosition = listScrollPosition
    _retainedTabScrollOffsets = tabScrollOffsets
    _retainedGlobalSearchQuery = globalSearchQuery
    _retainedGroupByClient = groupByClient
    _retainedQueueFilter = queueFilter
    self.returnsToTodos = returnsToTodos
    self.onReturnToTodos = onReturnToTodos
    self.todoPage = todoPage
    self.onShowTodos = onShowTodos
    self.onLibraryModel = onLibraryModel
    _model = StateObject(
      wrappedValue: {
        let model = MeetingLibraryModel(
          meetingStore: meetingStore,
          focus: focus,
          restoredSelectedID: selectedMeetingID.wrappedValue,
          restoredTab: selectedTab.wrappedValue,
          restoredSearchQuery: globalSearchQuery.wrappedValue,
          restoredGroupByClient: groupByClient.wrappedValue,
          restoredQueueFilter: queueFilter.wrappedValue,
          recordingSession: recordingSession,
          destinationHistory: exportDestinationHistory,
          diagnosticsDestinationHistory: diagnosticsDestinationHistory,
          postMeetingTasks: postMeetingTasks,
          dictionaryStore: dictionaryStore,
          initialMeetings: initialMeetings,
          transcriptJumpSeconds: transcriptJumpSeconds,
          opensSourceTranscript: opensSourceTranscript,
          deletedMeetingLedger: deletedMeetingLedger
        )
        model.onSnapshotApplied = { items in
          todoPage?.tagDirectory.replaceMeetings(items)
          onSnapshot?(items)
        }
        onLibraryModel?(model)
        return model
      }()
    )
  }

  public var body: some View {
    meetingActionDialogs(libraryBody)
      .onReceive(NotificationCenter.default.publisher(for: .voiceprintDisplayChanged)) { _ in
        if let id = model.selectedID { model.invalidateTranscriptPresentation(forMeetingID: id) }
        model.reload()
      }
      .onChange(of: transcriptionSettings, initial: true) { _, settings in
        model.transcriptionSettings = settings
      }
  }

  // 修饰链按原顺序拆成几段，各段分别类型检查：托管 macOS runner 的工具链对整条约 30 个
  // 修饰符的单一表达式类型检查超时（MeetingLibraryView.swift:207，2026-10-08）。
  // 基视图与修饰符的种类、参数、顺序都与拆分前一致；顺序即行为，勿重排、勿合并。
  private var libraryBody: some View {
    librarySheets(libraryDetailSync(librarySelectionSync(libraryLifecycle(libraryLayout))))
  }

  /// 列表与详情叠放、背景与拖入导入。
  private var libraryLayout: some View {
    GeometryReader { geometry in
      // 列表一直挂着,进会议只是把详情盖在上面(owner 2026-09-20)。
      // 原来是 if/else 换视图:列表被拆掉,滚动位置只能事后靠锚点恢复,于是返回时
      // 先画在顶上再跳一下,被锚住的那一行上面还留着半截日期节头(「空栏间隔」)。
      // 不拆它,ScrollView 自己的偏移就在那儿,返回即原位,不需要任何恢复动作。
      ZStack {
        VStack(spacing: 0) {
          listHeader
          HStack(spacing: .zero) {
            if showsFilterPanel { libraryFilterPanel }
            meetingList
          }
        }
        // 推入时保留底下的列表，整页不透明的详情负责遮挡。
        .disabled(showsMeetingPage)
        .allowsHitTesting(!showsMeetingPage)
        .accessibilityHidden(showsMeetingPage)
        if showsMeetingPage {
          // 从右推入、返回时推出。原来是瞬间硬切,人不知道自己往哪走了
          // (owner 2026-09-20「感觉跟整个 app 不自然」)。
          // 见 docs/design-system/README.md「往里走一层」。
          detail
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Tokens.V1.Color.paper)
            .zIndex(1)
            .transition(reduceMotion ? .identity : .move(edge: .trailing))
            .onExitCommand {
              if returnsToTodos {
                onReturnToTodos?()
              } else {
                returnToMeetingLibrary()
              }
            }
        }
      }
      .frame(width: geometry.size.width, height: geometry.size.height)
    }
    .background(Tokens.V1.Color.paper)
    .dropDestination(for: URL.self) { urls, _ in
      guard let url = urls.first, urls.count == 1 else { return false }
      HangSentinel.shared.note("library:drop-import")
      model.beginImport(sourceFileURL: url)
      return true
    }
  }

  /// 出现、消失与筛选/场数回写。
  private func libraryLifecycle<Content: View>(_ content: Content) -> some View {
    content
      .onAppear {
        model.readingMemory = meetingPageMemory
        meetingPageMemory.select(model.selectedID)
        model.filterSelection = retainedFilters
        model.reload()
        onFilterActionReady?({
          showsFilterPanel.toggle()
          onFilterPanelVisibilityChange?(showsFilterPanel)
        })
        onFilterPanelVisibilityChange?(showsFilterPanel)
      }
      .onChange(of: model.filterSelection) { _, filters in retainedFilters = filters }
      .onAppear {
        onMeetingsCountChange?(model.meetings.count)
        onChromeActionsReady?({ pickImportFile() }, { model.reload() })
      }
      .onChange(of: model.meetings.count) { _, count in
        onMeetingsCountChange?(count)
      }
      .onAppear {
        if focusedPane == nil {
          focusedPane = showsMeetingPage ? .detail : .list
        }
      }
      .onDisappear {
        model.readingMemory = nil
        returnTrailTask?.cancel()
        model.cancelViewScopedWork()
      }
  }

  /// 选中、回程、全库搜索、分组与滤镜的回写。
  private func librarySelectionSync<Content: View>(_ content: Content) -> some View {
    content
      .onChange(of: model.selectedID) { _, selectedID in
        retainedSelectedMeetingID = selectedID
        // 消费点击/成功删除的单次抑制;其余选中仍把目标带进视口。
        if suppressNextSelectionScroll {
          suppressNextSelectionScroll = false
        } else {
          retainedListScrollPosition = selectedID
        }
        // 换场后正文长度全变,上一场的四页签滚动不得带到下一场。
        retainedTabScrollOffsets = [:]
        closeTranscriptSearch()
        isShowingChapterDirectory = false
      }
      .onChange(of: model.returnTrail) { _, trail in
        scheduleReturnTrailDismissal(trail)
      }
      .onChange(of: model.librarySearchQuery) { _, query in
        // 回写 AppCoordinator(G3):⌘L 往返后新 model 用它恢复并重扫。
        retainedGlobalSearchQuery = query
        // 展开态与说话人 chip 是对某一次结果集的呈现选择,换词即清。
        searchMeetingFilter = nil
        expandedSearchGroups = []
        librarySearchSpeakerFilter = nil
      }
      .onChange(of: model.groupsByClient) { _, groups in
        // 回写 AppCoordinator(G3):分组开关随 remount 存活。
        retainedGroupByClient = groups
      }
      .onChange(of: model.queueFilter) { _, filter in
        // 回写 AppCoordinator(G3):指挥台滤镜随 remount 存活。
        retainedQueueFilter = filter
      }
  }

  /// 转写搜索、页签、列表锚点与会中标题。
  private func libraryDetailSync<Content: View>(_ content: Content) -> some View {
    content
      .onChange(of: transcriptSearchQuery) { _, _ in
        model.cancelTranscriptBatch()
      }
      .onChange(of: model.transcriptContextRevision) { _, _ in
        closeTranscriptSearch()
      }
      .onChange(of: model.tab) { _, tab in
        retainedSelectedTab = tab
        if tab != .transcript {
          closeTranscriptSearch()
        }
        isShowingChapterDirectory = false
      }
      .onChange(of: model.visibleOrderedMeetings.map(\.id)) { oldIDs, meetingIDs in
        guard
          let retainedListScrollPosition,
          !meetingIDs.contains(LibraryListAnchor.meetingID(retainedListScrollPosition))
        else {
          return
        }
        self.retainedListScrollPosition = libraryScrollAnchor(
          retainedListScrollPosition, oldIDs: oldIDs, newIDs: meetingIDs)
      }
      .onChange(of: activeMeetingTitle) { _, title in
        model.syncActiveMeetingTitle(title)
      }
  }

  // 复制请求已由模型同步撤销，延迟到达的切版通知不能再关掉用户新开的复制预览。
  private func closePackagePreview() {
    if recapOutputRequest?.output.text == nil { recapOutputRequest = nil }
  }

  /// 处理信息、导入表单与大文件导入确认。
  private func librarySheets<Content: View>(_ content: Content) -> some View {
    content
      // 复制与导出的范围预览(05 出口):会议页内外、列表行的导出都走这一处。
      .sheet(item: $recapOutputRequest) { request in
        MeetingRecapOutputSheet(
          output: request.output,
          onCopied: { model.reportCopySuccess($0) },
          onExport: request.onExport,
          isCurrent: request.isCurrent,
          verifySource: request.verifySource,
          cancel: request.cancel,
          closePreview: {
            if recapOutputRequest?.id == request.id { recapOutputRequest = nil }
          })
          .id(request.id)
      }
      // 换会、换语言或版本就关;重读后来源那一版没了或被改写也关,不留可复制的旧文。
      .onChange(of: model.selectedID) { _, _ in closePackagePreview() }
      .onChange(of: model.minutesVariant) { _, _ in closePackagePreview() }
      .onChange(of: model.minutesRevisionID) { _, _ in closePackagePreview() }
      .onChange(of: model.activeCopy?.id) { _, _ in
        if let request = recapOutputRequest, request.output.text != nil, request.id != model.activeCopy?.id {
          recapOutputRequest = nil
        }
      }
      .onChange(of: model.artifactLoadRevision) { _, _ in
        if let request = recapOutputRequest, !request.isCurrent() { recapOutputRequest = nil }
      }
      .sheet(item: $model.pendingImportSheet) { sheet in
        ImportRecordingForm(
          suggestedTitle: sheet.suggestedTitle,
          probe: sheet.probe,
          transcriptionSettings: model.transcriptionSettings,
          onCancel: { model.pendingImportSheet = nil },
          onConfirm: { title, startedAt, language, transcription in
            model.confirmImport(
              title: title,
              startedAt: startedAt,
              language: language,
              transcription: transcription,
              acceptVolumeRisk: false
            )
          }
        )
      }
      .confirmationDialog(
        "这份录音较大，本机无法压缩",
        isPresented: Binding(
          get: { model.importVolumeRiskMessage != nil },
          set: { if !$0 { model.cancelVolumeRisk() } }
        ),
        titleVisibility: .visible
      ) {
        Button("仍然导入(失败也计费)", role: .destructive) {
          model.acceptVolumeRiskAndImport()
        }
        Button("取消", role: .cancel) {
          model.cancelVolumeRisk()
        }
      } message: {
        Text(model.importVolumeRiskMessage ?? "")
      }
  }

  func openMeetingPage(_ item: MeetingLibraryItem) {
    model.select(item.id)
    model.tab = .onePage
    showSelectedMeetingPage()
  }

  /// 搜索命中已经选场并设置了定位，再选一次会清掉跳转请求。
  func showSelectedMeetingPage() {
    guard let item = model.selectedItem else { return }
    HangSentinel.shared.note("library:open-meeting")
    // 不改锚点(owner 2026-09-20):原来进会议时把锚点改成这一场,返回时它就被顶到
    // 列表第一行,整份列表看着像重新排了序。列表自己在滚动停下和卸载时记住真实位置。
    withAnimation(reduceMotion ? nil : .easeOut(duration: Tokens.V1.Motion.base)) {
      showsMeetingPage = true
    }
    onMeetingPageChange?(item.paths.directory)
    focusedPane = .detail
  }

  func returnToMeetingLibrary() {
    HangSentinel.shared.note("library:return-to-list")
    // 同上:返回沿用列表自己记住的位置,不把选中那一场顶到第一行。
    withAnimation(reduceMotion ? nil : .easeIn(duration: Tokens.V1.Motion.base)) {
      showsMeetingPage = false
    }
    onMeetingPageChange?(nil)
    focusedPane = .list
  }

  /// F5:确认弹窗里选定份数后开跑。取 pending 与清 pending 只在这一处,
  /// 避免两个按钮各写一遍、漏清 pending 导致弹窗关不掉。
  func startMinutesGeneration(for target: MeetingLibraryItem, scope: MinutesGenerationScope) {
    model.pendingMinutesGeneration = nil
    model.generateMinutes(for: target, scope: scope)
  }

  /// 「生成纪要」弹窗提示的未决预填条数(08-20 naming-first R4 拍板②):
  /// 与建议横幅同一份规则口径——`namingSuggestionRows` 的 `.prefill` 行数,不另起数据源。
  var minutesDialogPendingNamingCount: Int {
    guard let target = model.pendingMinutesGeneration else { return 0 }
    return model.namingSuggestionRows(for: target).pendingPrefillCount
  }

  /// 弹窗〔去认名〕:收掉弹窗并复用页签切换通道跳到「完整转写」
  /// (与 tabBar 按钮同一条 `model.tab` 通道;命名行与建议横幅就在该页签顶部)。
  func goNamingFromMinutesDialog() {
    model.pendingMinutesGeneration = nil
    model.tab = .transcript
    showsSpeakerNaming = true
  }

  func pickImportFile() {
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    panel.allowsOtherFileTypes = true
    panel.allowedContentTypes = [.audio, .movie]
    panel.message = "选择要导入的录音(将作为一场新会议补做精转)"
    panel.prompt = "导入"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    model.beginImport(sourceFileURL: url)
  }

  // 列表/全库搜索/详情/转写页签各区块见同名 +扩展文件(批3 拆分)。
}

enum LibraryKeyboardPane: Hashable {
  case list
  case detail
}

func libraryScrollAnchor(_ anchor: String, oldIDs: [String], newIDs: [String]) -> String? {
  if let prefix = LibraryListAnchor.prefix(anchor) {
    return libraryScrollAnchor(LibraryListAnchor.meetingID(anchor), oldIDs: oldIDs, newIDs: newIDs)
      .map { prefix + $0 }
  }
  let surviving = Set(newIDs)
  if surviving.contains(anchor) { return anchor }
  guard let index = oldIDs.firstIndex(of: anchor) else { return newIDs.first }
  return oldIDs.dropFirst(index + 1).first(where: surviving.contains)
    ?? oldIDs.prefix(index).reversed().first(where: surviving.contains)
    ?? newIDs.first
}
