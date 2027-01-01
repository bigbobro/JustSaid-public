import AppKit
import JustSaidCore
import SwiftUI
import UniformTypeIdentifiers

/// 会话级提示画在会议库的哪里：列表，或某一场的会议页（那场读不出来时没有 id）。
enum LibraryNoticePlace {
  case list
  case meeting(UUID?)
}

/// 会议库:左侧历史会议列表,右侧单场会议详情(一页纸 / 纪要 / 完整转写 / 会中记录)。
///
/// 2026-07-29 实测反馈:结束会议后没有任何产品入口能看到产物,菜单栏那两项只是打开
/// Finder 目录和一个 .md 文件——那是文件系统,不是产品。会中记录页内两段承接
/// 总结留痕与补充记录,不把四种产物压成一份大文档。
public struct MeetingLibraryView: View {
  // 主工作台提供的首行右缘动作。独立展示会议库时没有。
  var listHeader: AnyView?

  func listHeader<Header: View>(@ViewBuilder _ header: () -> Header) -> Self {
    var page = self
    page.listHeader = AnyView(
      HStack(spacing: Tokens.V1.Space.xs, content: header)
        .environment(\.v1ControlHeight, Tokens.V1.Size.controlLg))
    return page
  }

  // 空库时说明下面的动作，同样由主工作台提供：会议库自己不能开录。
  var emptyActions: AnyView?

  func emptyActions<Actions: View>(@ViewBuilder _ actions: () -> Actions) -> Self {
    var page = self
    page.emptyActions = AnyView(HStack(spacing: Tokens.V1.Space.xs, content: actions))
    return page
  }

  // 主工作台提供的会话级提示。列表和会议页谁在前面就画在谁那里，左右边距由画它的地方给。
  private var makeNotices: ((LibraryNoticePlace) -> AnyView)?

  func notices<Notices: View>(@ViewBuilder _ notices: @escaping (LibraryNoticePlace) -> Notices) -> Self {
    var page = self
    page.makeNotices = { AnyView(notices($0)) }
    return page
  }

  func notices(at place: LibraryNoticePlace) -> AnyView? { makeNotices?(place) }

  func meetingTrail(_ trail: Binding<[MeetingTrailStop]>) -> Self {
    var page = self
    page.trail = trail
    return page
  }

  /// 会后能把回答和判断存进补充记录。
  func savesNotes(with controller: NotesController) -> Self {
    var page = self
    page.notesController = controller
    return page
  }

  @StateObject var model: MeetingLibraryModel
  @Binding private var retainedSelectedMeetingID: String?
  @Binding private var retainedSelectedTab: MeetingDetailTab
  @Binding var retainedListScrollPosition: String?
  @Binding var retainedTabScrollOffsets: [MeetingDetailTab: Double]
  @Binding private var retainedGlobalSearchQuery: String
  @Binding private var retainedGrouping: LibraryGrouping
  private let activeMeetingTitle: String?
  /// 列表 reload 后回写场数。滚动基准用它判断列表读完。
  let onMeetingsCountChange: ((Int) -> Void)?
  /// 首行「导入录音」和「文件」菜单的导入、重扫都走这里登记的动作。
  let onChromeActionsReady: ((@escaping () -> Void, @escaping () -> Void) -> Void)?
  @Environment(\.workspaceTopHeight) var topHeight
  @Environment(\.isCoveredByRail) private var isCovered
  @Environment(\.textScale) var textScale
  @Environment(\.accessibilityReduceMotion) var reduceMotion
  @Environment(\.openStorageSettings) var openStorageSettings
  @Environment(\.recheckCloudTranscription) var recheckCloudTranscription
  @Environment(\.postMeetingTranscriptionSettings) var transcriptionSettings
  @FocusState var focusedMeetingTitleID: String?
  @FocusState var isTranscriptSearchFocused: Bool
  @FocusState var isLibrarySearchFocused: Bool
  @FocusState var focusedPane: LibraryKeyboardPane?
  /// 筛选面板展开时开关在面板标题行，收起后换到首行最右端。
  @Binding var showsFilterPanel: Bool
  @State var searchMeetingFilter: String?
  @Binding var retainedFilters: LibraryFilterSelection
  @State var showsMeetingPage: Bool
  @State var focusArchive: MeetingFocusArchive?
  @State var unreadableFocusMeeting: UUID?
  @Environment(\.llmRecoveryServices) var qaServices
  @AppStorage(MeetingQASettings.defaultsKey) var questionsEnabled = MeetingQASettings.enabledByDefault
  @State var questionController: MeetingQAController?
  @State var qaRevision = 0
  @State var archivedQA: ArchivedMeetingQA?
  /// 眼前这场的「存为补充记录」。写入都经 `notesController`，它知道哪场正在录；没给就不出入口。
  @State var savedNotes: SavedNotes?
  private(set) var notesController: NotesController?
  /// 从问答来源一场接一场点开的。放在协调者那边，去设置、词典回来整页重建也还在。
  private(set) var trail: Binding<[MeetingTrailStop]> = .constant([])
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
  /// 客户、项目的改名和合并。独立展示会议库时没有，左栏就没有这两项菜单。
  @Environment(MeetingTagRenameSession.self) var tagRename: MeetingTagRenameSession?
  @Environment(MeetingTagInbox.self) private var tagInbox: MeetingTagInbox?
  /// 全库搜索:点开「还有 N 条」的会议组(呈现态,换 query 即收)。
  @State var expandedSearchGroups: Set<String> = []
  /// 全库搜索结果的说话人 chip 过滤(R4,纯呈现;换 query 即清)。
  @State var librarySearchSpeakerFilter: String?
  /// 鼠标点选与删除邻近选中保留列表位置;键盘 / 回程仍同步滚动。
  @State var suppressNextSelectionScroll = false
  @State private var positionBeforeFiltering: String?
  /// 完整转写的右栏正在看核对还是行动清单。
  @State var transcriptRail = TranscriptRailState()
  @State var processingInfoMeeting: MeetingLibraryItem?
  /// 会后处理失败行展开了「处理建议」的那场会议;换一场会就收起。
  @State var expandedFailureAdviceID: String?
  @Binding var retainedQueueFilter: LibraryQueueFilter
  /// 返回去哪。`.library` 由这里自己退到列表，其余交给 `onReturn`。
  let returnTarget: MeetingReturn
  let onReturn: ((MeetingReturn) -> Void)?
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
    grouping: Binding<LibraryGrouping> = .constant(.day),
    queueFilter: Binding<LibraryQueueFilter> = .constant(.all),
    filters: Binding<LibraryFilterSelection> = .constant(.init()),
    showsFilterPanel: Binding<Bool> = .constant(true),
    onMeetingPageChange: ((URL?) -> Void)? = nil,
    onMeetingsCountChange: ((Int) -> Void)? = nil,
    onChromeActionsReady: ((@escaping () -> Void, @escaping () -> Void) -> Void)? = nil,
    initialMeetings: [MeetingLibraryItem] = [],
    onSnapshot: (([MeetingLibraryItem]) -> Void)? = nil,
    transcriptJumpSeconds: TimeInterval? = nil,
    opensSourceTranscript: Bool = false,
    transcriptJumpLineKey: String? = nil,
    onTranscriptJumpSettled: (() -> Void)? = nil,
    returnTarget: MeetingReturn = .library,
    onReturn: ((MeetingReturn) -> Void)? = nil,
    deletedMeetingLedger: TodoDeletedMeetingLedger? = nil,
    todoPage: TodoPageModel? = nil,
    onShowTodos: (() -> Void)? = nil,
    onLibraryModel: ((MeetingLibraryModel) -> Void)? = nil
  ) {
    _retainedFilters = filters
    _showsFilterPanel = showsFilterPanel
    _showsMeetingPage = State(initialValue: focus != nil)
    self.onMeetingPageChange = onMeetingPageChange
    activeMeetingTitle = recordingSession?.currentTitle
    self.onMeetingsCountChange = onMeetingsCountChange
    self.onChromeActionsReady = onChromeActionsReady
    _retainedSelectedMeetingID = selectedMeetingID
    _retainedSelectedTab = selectedTab
    // 查找直达不挂列表，不该让选场回写顶掉原列表卸载时最后提交的视口锚点。
    _retainedListScrollPosition = returnTarget == .localFind ? .constant(nil) : listScrollPosition
    _retainedTabScrollOffsets = tabScrollOffsets
    _retainedGlobalSearchQuery = globalSearchQuery
    _retainedGrouping = grouping
    _retainedQueueFilter = queueFilter
    self.returnTarget = returnTarget
    self.onReturn = onReturn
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
          restoredSearchQuery: returnTarget == .localFind ? "" : globalSearchQuery.wrappedValue,
          restoredGrouping: grouping.wrappedValue,
          restoredQueueFilter: queueFilter.wrappedValue,
          recordingSession: recordingSession,
          destinationHistory: exportDestinationHistory,
          diagnosticsDestinationHistory: diagnosticsDestinationHistory,
          postMeetingTasks: postMeetingTasks,
          dictionaryStore: dictionaryStore,
          initialMeetings: initialMeetings,
          transcriptJumpSeconds: transcriptJumpSeconds,
          transcriptJumpLineKey: transcriptJumpLineKey,
          opensSourceTranscript: opensSourceTranscript,
          deletedMeetingLedger: deletedMeetingLedger
        )
        model.onSnapshotApplied = { items in
          todoPage?.tagDirectory.replaceMeetings(items)
          onSnapshot?(items)
        }
        model.onTranscriptJumpSettled = onTranscriptJumpSettled
        onLibraryModel?(model)
        return model
      }()
    )
  }

  public var body: some View {
    meetingActionDialogs(
      libraryBody.modifier(LibraryTags(model: model, tagRename: tagRename, tagInbox: tagInbox))
    )
      .onReceive(NotificationCenter.default.publisher(for: .voiceprintDisplayChanged)) { _ in
        if let id = model.selectedID { model.invalidateTranscriptPresentation(forMeetingID: id) }
        model.reload()
      }
      .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
        model.reloadIfMixedMeetings()
      }
      .onChange(of: transcriptionSettings, initial: true) { _, settings in
        model.transcriptionSettings = settings
      }
  }

  private struct LibraryTags: ViewModifier {
    let model: MeetingLibraryModel
    let tagRename: MeetingTagRenameSession?
    let tagInbox: MeetingTagInbox?

    func body(content: Content) -> some View {
      let renamed = tagRenameDialogs(content)
      if let tagInbox {
        renamed.onReceive(tagInbox.fills) { model.apply($0) }
      } else {
        renamed
      }
    }

    @ViewBuilder
    private func tagRenameDialogs(_ content: Content) -> some View {
      if let tagRename {
        content
          .modifier(MeetingTagRenameDialogs(session: tagRename))
          .onReceive(tagRename.swaps) { model.follow($0) }
      } else {
        content
      }
    }
  }

  // 修饰链按原顺序拆成几段，各段分别类型检查：托管 macOS runner 的工具链对整条约 30 个
  // 修饰符的单一表达式类型检查超时（MeetingLibraryView.swift:207，2026-10-08）。
  // 基视图与修饰符的种类、参数、顺序都与拆分前一致；顺序即行为，勿重排、勿合并。
  private var libraryBody: some View {
    librarySheets(libraryDetailSync(librarySelectionSync(libraryLifecycle(libraryLayout))))
  }

  /// 列表还没读出来。首帧在 onAppear 发起读取之前，那时也算。
  /// 目录本来就是空的，或上一遍读完一场都没有时不算：直接画空库，不先闪一下首行和筛选栏。
  var isAwaitingMeetings: Bool {
    model.meetings.isEmpty && !model.expectsNoMeetings
      && (model.reloadGeneration == 0 || model.isReloading)
  }

  /// 读完了，确认一场都没有。
  var isEmptyLibrary: Bool {
    model.meetings.isEmpty && !isAwaitingMeetings && !model.couldNotReadMeetings
  }

  /// 列表与详情叠放、背景与拖入导入。
  private var libraryLayout: some View {
    GeometryReader { geometry in
      // 列表一直挂着,进会议只是把详情盖在上面(owner 2026-09-20)。
      // 原来是 if/else 换视图:列表被拆掉,滚动位置只能事后靠锚点恢复,于是返回时
      // 先画在顶上再跳一下,被锚住的那一行上面还留着半截日期节头(「空栏间隔」)。
      // 不拆它,ScrollView 自己的偏移就在那儿,返回即原位,不需要任何恢复动作。
      ZStack {
        // 首页和查找直达的会议页不经过底下这份列表。
        // 从库里点进去仍让列表留在原位，避免返回时重建并跳到顶部。
        if !showsMeetingPage || (returnTarget != .home && returnTarget != .localFind) {
          // 空库时整栏不画(ui-polish B-06):一列全是 0 的灰复选框什么都做不了。
          // 还没读完、没读出来时先画标题行占位，读完首行不会横着跳。
          let showsPanel = showsFilterPanel && !isEmptyLibrary
          HStack(spacing: .zero) {
            if showsPanel { libraryFilterPanel }
            meetingList(
              netWidth: geometry.size.width - (showsPanel ? Tokens.V1.Size.panelWidth : 0)
                - Tokens.V1.Size.pagePad * 2)
          }
          // 页名不写在页面里，读屏仍读得到。
          .accessibilityElement(children: .contain)
          .accessibilityLabel("会议库")
          // 推入时保留底下的列表，整页不透明的详情负责遮挡。
          .disabled(showsMeetingPage)
          .allowsHitTesting(!showsMeetingPage)
          .accessibilityHidden(showsMeetingPage)
          // 进出会议时只让上层移动，列表及搜索命中的位置不参与推入过渡。
          .transaction(value: showsMeetingPage) { $0.animation = nil }
        }
        if showsMeetingPage {
          // 从右推入、返回时推出。原来是瞬间硬切,人不知道自己往哪走了
          // (owner 2026-09-20「感觉跟整个 app 不自然」)。
          // 见 docs/design-system/README.md「往里走一层」。
          detail
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .surfaceBackground(Tokens.V1.Color.paper)
            .zIndex(1)
            .transition(reduceMotion ? .identity : .move(edge: .trailing))
            .onExitCommand(perform: leaveMeetingPage)
        }
      }
      .frame(width: geometry.size.width, height: geometry.size.height)
    }
    .surfaceBackground(Tokens.V1.Color.paper)
    .recordingDropTarget { url in
      HangSentinel.shared.note("library:drop-import")
      model.beginImport(sourceFileURL: url)
    }
  }

  /// 出现、消失与筛选/场数回写。
  private func libraryLifecycle<Content: View>(_ content: Content) -> some View {
    content
      .onAppear {
        model.noteDrafts = notesController
        model.readingMemory = meetingPageMemory
        meetingPageMemory.select(model.selectedID)
        model.filterSelection = retainedFilters
        model.reload()
      }
      .onChange(of: model.filterSelection) { _, filters in retainedFilters = filters }
      .onAppear {
        onMeetingsCountChange?(model.meetings.count)
        onChromeActionsReady?({ pickImportFile() }, { model.reload() })
      }
      .onChange(of: model.meetings.count) { _, count in
        onMeetingsCountChange?(count)
      }
      .onChange(of: isCovered, initial: true) { wasCovered, covered in
        // 初次进库和遮挡解除后都要让列表接住方向键。详情页只在初次出现时设焦点。
        guard !covered, !wasCovered || !showsMeetingPage else { return }
        focusNextTurn {
          guard focusedPane == nil, !isLibrarySearchFocused, focusedMeetingTitleID == nil else { return }
          focusedPane = showsMeetingPage ? .detail : .list
        }
      }
      .onDisappear {
        // 父视图可能先于昵称框离开。清掉转写缓存后，失焦保存就拿不到编辑时的指纹了。
        if let item = model.selectedItem {
          commitSpeakerDraft(model.speakerReviewLabel ?? transcriptRail.defaultLabel, of: item)
        }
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
        if showsMeetingPage {
          model.clearActionFeedback()
          // 会议页里导入、删除会换成另一场：去设置再回来要回到眼前这场。
          if let item = model.selectedItem { onMeetingPageChange?(item.paths.directory) }
        }
        // 换场后正文长度全变,上一场的四页签滚动不得带到下一场。
        retainedTabScrollOffsets = [:]
        closeTranscriptSearch()
        isShowingChapterDirectory = false
      }
      .onChange(of: model.missingSelectionID) { _, missing in
        guard showsMeetingPage, let missing else { return }
        leaveMeetingPage(from: missing)
      }
      .onChange(of: model.importLandings) { _, _ in
        if !showsMeetingPage { showSelectedMeetingPage() }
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
      .onChange(of: model.grouping) { _, grouping in
        // 回写 AppCoordinator(G3):分组随 remount 存活。
        retainedGrouping = grouping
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
      .onChange(of: hasPanelFilters) { _, filtered in
        if filtered {
          positionBeforeFiltering = retainedListScrollPosition
        } else if let positionBeforeFiltering {
          retainedListScrollPosition = positionBeforeFiltering
          self.positionBeforeFiltering = nil
        }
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
        Button("仍然导入（失败也计费）", role: .destructive) {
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
    model.clearActionFeedback()
    // 不改锚点(owner 2026-09-20):原来进会议时把锚点改成这一场,返回时它就被顶到
    // 列表第一行,整份列表看着像重新排了序。列表自己在滚动停下和卸载时记住真实位置。
    withAnimation(reduceMotion ? nil : .easeOut(duration: Tokens.V1.Motion.base)) {
      showsMeetingPage = true
    }
    onMeetingPageChange?(item.paths.directory)
    focusNextTurn { focusedPane = .detail }
  }

  /// 从哪来，回哪去。返回按钮、⌘[ 和 Esc 都走这里。
  func leaveMeetingPage() { leaveMeetingPage(from: model.selectedID) }

  private func leaveMeetingPage(from current: String?) {
    if let stop = previousStop(from: current) {
      returnToPreviousMeeting(stop)
    } else if returnTarget == .library { returnToMeetingLibrary() } else { onReturn?(returnTarget) }
  }

  /// 点了问答来源里的往期会议，在这一页换成那场，记下从哪场来、当时滚到哪。
  func openMeetingFromSource(_ item: MeetingLibraryItem) {
    guard let current = model.selectedItem, current.id != item.id else { return }
    var stops = trail.wrappedValue.last?.to == current.id ? trail.wrappedValue : []
    stops.append(
      MeetingTrailStop(
        from: current.id, to: item.id,
        bodyOffset: meetingPageMemory.offset(for: .inMeetingBody(current.id))?.wrappedValue ?? 0,
        railOffset: meetingPageMemory.offset(for: .inMeetingRail(current.id))?.wrappedValue ?? 0,
        headerAmount: meetingPageMemory.header.value))
    openMeetingPage(item)
    trail.wrappedValue = stops
  }

  /// 该退回哪一场。那场已经删了就往前找；都没有就去这场会原来的来处。
  var previousStop: MeetingTrailStop? { previousStop(from: model.selectedID) }

  private func previousStop(from current: String?) -> MeetingTrailStop? {
    let stops = trail.wrappedValue
    guard let last = stops.last, last.to == current else { return nil }
    return stops.last { stop in model.meetings.contains { $0.id == stop.from } }
  }

  private func returnToPreviousMeeting(_ stop: MeetingTrailStop) {
    guard let item = model.meetings.first(where: { $0.id == stop.from }) else { return }
    let stops = trail.wrappedValue
    guard let index = stops.lastIndex(of: stop) else { return }
    openMeetingPage(item)
    model.tab = .inMeeting
    // 选场时各处的滚动位置刚清掉，新的那页还没画，现在放进去它一出现就停在那里。
    meetingPageMemory.offset(for: .inMeetingBody(item.id))?.wrappedValue = stop.bodyOffset
    meetingPageMemory.offset(for: .inMeetingRail(item.id))?.wrappedValue = stop.railOffset
    meetingPageMemory.header.resume(stop.headerAmount)
    trail.wrappedValue = Array(stops.prefix(index))
  }

  func returnToMeetingLibrary() {
    HangSentinel.shared.note("library:return-to-list")
    model.clearActionFeedback()
    // 同上:返回沿用列表自己记住的位置,不把选中那一场顶到第一行。
    withAnimation(reduceMotion ? nil : .easeIn(duration: Tokens.V1.Motion.base)) {
      showsMeetingPage = false
    }
    onMeetingPageChange?(nil)
    focusedPane = .list
  }

  /// 确认框的「去认名」:打开那场会的完整转写和发言人核对。从列表行点来时，那场不一定选中，会议页也没打开。
  func goNaming(from target: MeetingLibraryItem) {
    if model.selectedID != target.id { model.select(target.id) }
    model.tab = .transcript
    meetingPageMemory.opensSpeakerReview = true
    if !showsMeetingPage { showSelectedMeetingPage() }
  }

  func pickImportFile() {
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    panel.allowsOtherFileTypes = true
    panel.allowedContentTypes = [.audio, .movie]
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
