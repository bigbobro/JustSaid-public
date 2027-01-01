import AppKit
import JustSaidCore
import SwiftUI
import UniformTypeIdentifiers

struct HomeView<Notices: View>: View {
  @ObservedObject var coordinator: AppCoordinator
  @ObservedObject var tagDirectory: ClientProjectDirectory
  @ObservedObject var session: RecordingSession
  @ObservedObject var preferences: NameAlertPreferencesStore
  @StateObject var model: MeetingLibraryModel
  @Binding var title: String
  @Binding var client: String
  @Binding var project: String
  @Binding var language: MeetingLanguage
  @ObservedObject var modelManager: LocalModelAssetManager
  let preparationVisible: Bool
  let capabilityID: String?
  @State private var hasNotice = false
  @State private var homePosition = ScrollPosition()
  @State private var pendingFindOffset: CGFloat?
  @State private var microphoneHovered = false
  @FocusState private var titleFocused: Bool
  /// 进首页那一刻会是不是已经在录。只有「开着会、专门回来看一眼首页」才画录制态;
  /// 在首页上点开始记录的那一下,相位变成录制、驾驶舱马上接管,中间不该闪一下录制卡。
  /// 在 init 里取值而不是 onAppear:onAppear 在第一帧之后才跑,会先闪一帧闲时表单。
  @State private var arrivedDuringMeeting: Bool
  /// 正在废弃这一场:会已经不存在了,卡上不该再画它(废弃是先回首页、后台再删)。
  let discarding: Bool
  let notices: Notices
  let onStart: () -> Void

  init(
    coordinator: AppCoordinator, session: RecordingSession,
    dictionaryStore: DictionaryStore,
    title: Binding<String>, client: Binding<String>, project: Binding<String>,
    language: Binding<MeetingLanguage>,
    modelManager: LocalModelAssetManager, preparationVisible: Bool, capabilityID: String?,
    discarding: Bool = false,
    onStart: @escaping () -> Void,
    @ViewBuilder notices: () -> Notices
  ) {
    self.coordinator = coordinator
    tagDirectory = coordinator.todoPage.tagDirectory
    self.session = session
    preferences = coordinator.nameAlertPreferences
    _title = title
    _client = client
    _project = project
    _language = language
    self.notices = notices()
    self.onStart = onStart
    self.discarding = discarding
    _arrivedDuringMeeting = State(initialValue: session.phase == .recording)
    self.modelManager = modelManager
    self.preparationVisible = preparationVisible
    self.capabilityID = capabilityID
    // 首页的「最近的会」和会议库共用上一次扫盘的列表:先画出来,后台照常重扫。
    _model = StateObject(
      wrappedValue: {
        let model = MeetingLibraryModel(
          meetingStore: coordinator.meetingStore, focus: nil,
          restoredSearchQuery: coordinator.homeSearchQuery, recordingSession: session,
          postMeetingTasks: coordinator.postMeetingTasks,
          dictionaryStore: dictionaryStore,
          initialMeetings: coordinator.libraryItemsCache)
        model.noteDrafts = coordinator.notesController
        model.onSnapshotApplied = { [weak coordinator] items in
          coordinator?.libraryItemsCache = items
        }
        return model
      }())
  }

  var body: some View {
    GeometryReader { proxy in
      let layout = HomeLayout(size: proxy.size, hasNotice: hasNotice)
      VStack(spacing: 0) {
        // 继续记录只在提示条里，保持在滚动区外。
        notices
          .onGeometryChange(for: Bool.self) { $0.size.height > 0 } action: { hasNotice = $0 }
          .runtimeAccessibilityIdentifier("home.notices")
          .padding(.top, hasNotice ? (layout.short ? Tokens.V1.Space.xs : Tokens.V1.Space.md) : 0)
          .padding(.horizontal, layout.inset)
          .background { WindowDragArea() }
        ScrollView {
          VStack(alignment: .leading, spacing: 0) {
            if hasNotice {
              WindowDragArea().frame(height: Tokens.V1.Space.xs)
            }
            entryCard(layout)
            HomeMeetingsView(model: model, coordinator: coordinator, layout: layout)
              .padding(.horizontal, layout.inset)
              .padding(.top, layout.short ? Tokens.V1.Space.xs : layout.blockGap)
              .padding(.bottom, layout.pagePadY)
              .blocksWindowDrag()
          }
        }
        .rememberedScrollOffset(
          Binding(get: { coordinator.homeFindScrollOffset }, set: { coordinator.homeFindScrollOffset = $0 }),
          restoresOnAppear: coordinator.isLocalFindPresented && model.librarySearchQuery.isEmpty,
          position: $homePosition)
      }
    }
    .foregroundStyle(Tokens.V1.Color.ink)
    .surfaceBackground(Tokens.V1.Color.paper)
    .contentShape(Rectangle())
    .receipt(model.exportNotice, identifier: "home.receipt")
    .recordingDropTarget { url in
      HangSentinel.shared.note("home:drop-import")
      model.beginImport(sourceFileURL: url)
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("首页")
    .runtimeAccessibilityIdentifier("home")
    .onAppear {
      if !coordinator.isLocalFindPresented {
        coordinator.homeFindScrollOffset = 0
      } else if !model.librarySearchQuery.isEmpty {
        // 带词的首页先重扫再画列表，提前滚动会被空列表夹回页首。
        pendingFindOffset = coordinator.homeFindScrollOffset
      }
      // 客户、项目的候选含待办里的，进首页时重读。
      coordinator.todoPage.reloadSynchronously()
      model.reload()
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      model.reloadIfMixedMeetings()
    }
    .onDisappear { model.cancelViewScopedWork() }
    .onReceive(coordinator.tagRename.swaps) { model.follow($0) }
    .onReceive(coordinator.tagInbox.fills) { model.apply($0) }
    .onChange(of: model.librarySearchQuery) { _, query in
      pendingFindOffset = nil
      coordinator.homeSearchQuery = query
    }
    .onChange(of: model.isLibrarySearching) { _, searching in
      guard !searching, let offset = pendingFindOffset else { return }
      pendingFindOffset = nil
      homePosition.scrollTo(y: offset)
    }
    .onChange(of: model.importLandings) { _, _ in
      guard let item = model.selectedItem else { return }
      coordinator.openImportedMeeting(directory: item.paths.directory)
    }
    // 等导入时已经在写下一场会，落地后不把人拉走。
    .onChange(of: [title, client, project]) { _, _ in model.stayAfterImport() }
    .sheet(item: $model.pendingImportSheet) { sheet in
      ImportRecordingForm(
        suggestedTitle: sheet.suggestedTitle, probe: sheet.probe,
        transcriptionSettings: model.transcriptionSettings,
        onCancel: { model.pendingImportSheet = nil },
        onConfirm: { title, date, language, transcription in
          model.confirmImport(
            title: title, startedAt: date, language: language, transcription: transcription,
            acceptVolumeRisk: false)
        })
    }
    .confirmationDialog(
      "这份录音较大，本机无法压缩",
      isPresented: Binding(
        get: { model.importVolumeRiskMessage != nil },
        set: { if !$0 { model.cancelVolumeRisk() } }), titleVisibility: .visible
    ) {
      Button("仍然导入（失败也计费）", role: .destructive) { model.acceptVolumeRiskAndImport() }
      Button("取消", role: .cancel) { model.cancelVolumeRisk() }
    } message: {
      Text(model.importVolumeRiskMessage ?? "")
    }
  }

  // MARK: - 入口

  private func entryCard(_ layout: HomeLayout) -> some View {
    Group {
      if isRecording {
        HStack(spacing: layout.columnGap) {
          recordingSummary(layout)
            .frame(maxWidth: .infinity, alignment: .leading)
          returnButton.frame(width: layout.actionWidth)
        }
      } else {
        HomeEntryLayout(layout: layout) {
          meetingFields(layout)
          captureOptions(layout)
          startActions
        }
      }
    }
    .fixedSize(horizontal: false, vertical: true)
    .padding(.horizontal, layout.inset)
    .padding(.vertical, layout.cardPadY)
    .background { WindowDragArea() }
    .background { HomeCardBackdrop() }
    .runtimeAccessibilityIdentifier("home.start-card", tracksHitRegion: true)
    .runtimeAccessibilityIdentifier("home.entry")
  }

  private func meetingFields(_ layout: HomeLayout) -> some View {
    let fields = layout.compact
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: Tokens.V1.Space.s2xs))
      : AnyLayout(HStackLayout(spacing: Tokens.V1.Space.md))
    return VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      Text(ChineseDateText.dayWithWeekday())
        .font(Tokens.V1.Text.label.font)
        .foregroundStyle(Tokens.V1.Color.quietInk)
        .allowsHitTesting(false)
      fields {
        titleField(layout)
          .frame(maxWidth: .infinity, alignment: .leading)
        HStack(spacing: layout.compact ? Tokens.V1.Space.sm : Tokens.V1.Space.md) {
          clientField.frame(maxWidth: Tokens.V1.Size.homeSettingMaxWidth)
          projectField.frame(maxWidth: Tokens.V1.Size.homeSettingMaxWidth)
        }
        .frame(width: layout.compact ? nil : 2 * Tokens.V1.Size.homeInlineField + Tokens.V1.Space.md)
      }
    }
  }

  private func captureOptions(_ layout: HomeLayout) -> some View {
    VStack(alignment: .leading, spacing: layout.short ? Tokens.V1.Space.xs : Tokens.V1.Space.sm) {
      Rectangle()
        .fill(Tokens.V1.Color.matrix)
        .frame(height: Tokens.V1.Size.controlRuleWidth)
        .allowsHitTesting(false)
      HStack(spacing: Tokens.V1.Space.md) {
        microphoneField
          .frame(maxWidth: Tokens.V1.Size.homeSettingMaxWidth, alignment: .leading)
        HStack(spacing: Tokens.V1.Space.md) {
          languagePicker
          nameAlertOptions
        }
        .fixedSize()
        .runtimeAccessibilityIdentifier("home.language-row")
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  /// 保持模型准备、开始记录和导入各自的可用条件。
  private var startActions: some View {
    VStack(spacing: Tokens.V1.Size.homeActionGap) {
      if preparationVisible {
        HomeModelPreparationView(
          manager: modelManager, capabilityID: capabilityID, onStart: onStart,
          onOpenSettings: { coordinator.showSettings(section: .providers) })
      } else {
        HomeEntryButton(title: "开始记录", systemImage: "mic.fill", action: onStart)
          .help("开始记录  ⌘R")
          .disabled(isStartBlocked)
          .runtimeAccessibilityIdentifier("home.start-recording")
      }
      Button(action: pickImportFile) {
        Label("导入录音", systemImage: "tray.and.arrow.down")
          .frame(maxWidth: .infinity)
      }
      .buttonStyle(V1ButtonStyle.v1Quiet.height(Tokens.V1.Size.homeField).tint(Tokens.V1.Color.readInk))
      .help("支持 mp3、m4a、wav")
      .runtimeAccessibilityIdentifier("home.import")
    }
  }

  private var returnButton: some View {
    HomeEntryButton(title: "返回会议", systemImage: "arrow.uturn.backward") { coordinator.showCockpit() }
      .help("返回会议  ⌘L")
      .runtimeAccessibilityIdentifier("home.return-to-meeting")
  }

  // 两个选择器共用已有客户与项目的双向联动和新建入口。
  private var clientField: some View {
    tagField(
      label: "客户", symbol: "person", text: $client,
      suggestions: tagDirectory.clients, aliases: tagDirectory.clientAliases, identifier: "home.client"
    ) { chosen in
      let pair = tagDirectory.selectingClient(chosen, project: project)
      client = pair.client
      project = pair.project
    }
  }

  private var projectField: some View {
    tagField(
      label: "项目", symbol: "folder", emptyTitle: "+ 项目", text: $project,
      suggestions: tagDirectory.projects(for: client), aliases: tagDirectory.projectAliases(for: client), identifier: "home.project"
    ) { chosen in
      let pair = tagDirectory.selectingProject(chosen, client: client)
      client = pair.client
      project = pair.project
    }
  }

  private var languagePicker: some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      Text("语言")
        .font(Tokens.V1.Text.label.font)
        .foregroundStyle(Tokens.V1.Color.ink2)
        .allowsHitTesting(false)
        .runtimeAccessibilityIdentifier("home.language-label")
      V1SegmentedPicker(
        "说话语言", selection: $language,
        options: MeetingLanguage.allCases.map { .init($0, $0.displayName) },
        style: .accentOutline,
        optionIdentifier: { "home.language.\($0.rawValue)" }
      )
      .disabled(isStartBlocked)
      .runtimeAccessibilityIdentifier("home.language")
    }
    .fixedSize()
  }

  /// 主动暂停中会还没开完，开会入口照录制中画。合盖暂停按没有在记录画(Shaobo 2026-12-08)。
  private var isManuallyPaused: Bool {
    session.phase == .recording && session.sleepPause?.cause == .manual
  }

  /// 最近两句实时转写。
  private var recentTranscript: [String] {
    Array(
      session.liveSegments.lazy
        .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
        .suffix(2))
  }

  private func titleField(_ layout: HomeLayout) -> some View {
    let style = layout.compact || title.isEmpty ? Tokens.V1.Text.hero : Tokens.V1.Text.homeName
    let font = title.isEmpty ? style.font.weight(.medium) : style.font
    return HStack(spacing: Tokens.V1.Space.xs) {
      // 以实际会名测量输入宽度，编辑入口始终跟在标题末尾。
      Text(title.isEmpty ? "输入会议名称" : title)
        .lineLimit(1)
        .font(font)
        .foregroundStyle(title.isEmpty ? Tokens.V1.Color.quietInk : Tokens.V1.Color.readInk)
        .opacity(titleFocused ? 0 : 1)
        .accessibilityHidden(true)
        .padding(.trailing, Tokens.V1.Space.s2xs)
        .frame(maxWidth: titleFocused ? .infinity : nil, alignment: .leading)
        .overlay {
          TextField("不填就叫「会议」", text: $title)
            .textFieldStyle(.plain)
            .font(font)
            // 失焦用上面的 Text 省略长会名。文本框保留键盘焦点入口与无障碍节点。
            .foregroundStyle(titleFocused ? Tokens.V1.Color.ink : .clear)
            .opacity(title.isEmpty && !titleFocused ? 0 : 1)
            .focused($titleFocused)
            .onSubmit { titleFocused = false }
            .onExitCommand { titleFocused = false }
            .background(TitleEditingBoundary(isEditing: titleFocused, onEndEditing: {}))
            .accessibilityLabel("会议名称")
            .runtimeAccessibilityIdentifier("home.meeting-title")
        }
      if !titleFocused {
        Button { titleFocused = true } label: {
          Image(systemName: "square.and.pencil")
            .foregroundStyle(Tokens.V1.Color.accent)
        }
        .buttonStyle(.v1Icon)
        .accessibilityLabel("编辑会议名称")
      }
    }
    .frame(height: layout.compact ? Tokens.V1.Text.hero.lineHeight : Tokens.V1.Text.homeName.lineHeight)
    // 只有会名和铅笔点了进编辑，右边的空白留给拖动窗口。
    .contentShape(Rectangle())
    .onTapGesture { titleFocused = true }
    .help(title.isEmpty ? "不填就叫「会议」" : title)
    .disabled(isStartBlocked)
  }

  private func tagField(
    label: String, symbol: String, emptyTitle: String? = nil, text: Binding<String>, suggestions: [String],
    aliases: [String: [String]], identifier: String, onSelect: @escaping (String) -> Void
  ) -> some View {
    V1ComboBox(
      label: label, value: text.wrappedValue, suggestions: suggestions, aliases: aliases, size: .home,
      homeSymbol: symbol, homeEmptyTitle: emptyTitle, identifier: identifier
    ) {
      onSelect($0)
      tagDirectory.remember(client: client, project: project)
    }
    .help(text.wrappedValue)
    .disabled(isStartBlocked)
  }

  /// 整个框都是热区(控制轨麦克风格的教训:只有图标能点,高亮区点了没反应)。
  /// 用 `.button` + `.plain`,不用 `.borderlessButton`——后者会把 label 摊平、撑破给定的框。
  private var microphoneField: some View {
    Menu {
      Button("自动跟随系统") { session.selectMicrophoneInput(.automatic) }
      ForEach(session.microphoneInputDevices) { device in
        Button(device.name) {
          session.selectMicrophoneInput(.device(uid: device.uid, name: device.name))
        }
      }
    } label: {
      V1HomeFieldLabel(symbol: "mic", title: microphoneName, highlighted: microphoneHovered)
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .onHover { microphoneHovered = $0 }
    .help("录音设备，\(microphoneName)")
    .accessibilityLabel("录音设备，\(microphoneName)")
    .runtimeAccessibilityIdentifier("home.microphone")
  }

  /// 开关打开时，提醒方式直接接在它右边。
  private var nameAlertOptions: some View {
    HStack(spacing: Tokens.V1.Space.sm) {
      HStack(spacing: Tokens.V1.Space.sm) {
        Text("点名提醒")
          .font(Tokens.V1.Text.label.font)
          .foregroundStyle(Tokens.V1.Color.ink2)
        Toggle(
          "点名提醒",
          isOn: Binding(
            get: { preferences.preferences.remindersEnabled },
            set: { preferences.setRemindersEnabled($0) })
        )
        .labelsHidden()
        .toggleStyle(.v1Switch)
      }
      .help("有人叫到你的名字时提醒你")
      if preferences.preferences.remindersEnabled {
        V1SegmentedPicker(
          "提醒方式",
          selection: Binding(
            get: { preferences.preferences.reminderStyle },
            set: { preferences.setReminderStyle($0) }),
          options: [.init(.quiet, "静默高亮"), .init(.strong, "独立强提醒")],
          // 选中的那一格墨青实底白字(owner 2026-09-21:「用墨绿色来做选中的高亮」)。
          style: .accentFill
        )
      }
    }
    .frame(height: Tokens.V1.Size.controlLg)
    .fixedSize()
  }

  private var microphoneName: String {
    switch session.microphoneInputStatus {
    case .idle(let target), .pending(let target): return target.device.name
    case .active(let binding, _): return binding.device.name
    case .unready: return "麦克风未就绪"
    }
  }

  /// 入口卡画「正在录的这一场」的条件。只认 `.recording`,不认 `.stopping`:结束或废弃的
  /// 收尾阶段这一场已经在退场,卡上接着画它就是那「一瞬间」的残影(owner 2026-09-21)。
  private var isRecording: Bool {
    arrivedDuringMeeting && session.phase == .recording && !discarding
      && session.sleepPause?.cause != .sleep
  }

  /// 开会表单与「开始记录」何时不可用:录制链路忙时。录音中电脑睡眠、整场暂停着时照常可用,
  /// 点了先结束暂停的那一场再开新的(设计系统「电脑睡眠暂停」)。主动暂停中入口照录制中画,不从首页开新会议。
  private var isStartBlocked: Bool {
    session.phase.isBusy && !(session.phase == .recording && session.sleepPause?.cause == .sleep)
  }

  /// 录制中的卡：会名、「正在记录 · 几点开始 · 客户 · 项目」、最近两句转写。
  /// 暂停和麦克风的状态由上方提示条说，时长和电平在图标轨上。
  private func recordingSummary(_ layout: HomeLayout) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: Tokens.V1.Space.s2xs) {
        // 主动暂停中不写「正在记录」，从「几点开始」起。
        if !isManuallyPaused {
          Text("正在记录")
            .fixedSize()
            .runtimeAccessibilityIdentifier("home.recording.state")
          if !recordingFacts.isEmpty { Text("·") }
        }
        Text(recordingFacts).help(recordingFacts)
      }
      .font(Tokens.V1.Text.meta.font)
      .foregroundStyle(Tokens.V1.Color.ink2)
      .lineLimit(1)
      .runtimeAccessibilityIdentifier("home.recording.subtitle")
      Text(session.currentTitle ?? "会议")
        .font(Tokens.V1.Text.hero.font)
        .foregroundStyle(Tokens.V1.Color.readInk)
        .padding(.top, Tokens.V1.Space.s2xs)
        .lineLimit(1)
        .frame(height: Tokens.V1.Text.hero.lineHeight)
        .help(session.currentTitle ?? "会议")
      VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
        let lines = recentTranscript
        if lines.isEmpty {
          Text("还没有转写到内容").foregroundStyle(Tokens.V1.Color.ink3)
        }
        ForEach(lines.indices, id: \.self) { index in
          // 最后一句还在变长，放不下时留住最新的字。
          Text(lines[index]).truncationMode(index == lines.count - 1 ? .head : .tail)
        }
      }
      .font(Tokens.V1.Text.body.font)
      .foregroundStyle(Tokens.V1.Color.ink2)
      .lineLimit(1)
      .accessibilityElement(children: .combine)
      .runtimeAccessibilityIdentifier("home.recording.live")
      .padding(.top, layout.cardGap)
    }
    .runtimeAccessibilityIdentifier("home.recording")
  }

  /// 副题里「正在记录」后面的几件事:几点开始(不是跳动的秒数)、客户、项目。
  private var recordingFacts: String {
    [session.startedAt.map { "\(ChineseDateText.time($0)) 开始" }, recordingSubtitle]
      .compactMap { $0 }.joined(separator: " · ")
  }

  private var recordingSubtitle: String? {
    guard
      let item = model.meetings.first(where: {
        $0.paths.directory == session.currentMeetingDirectory
      })
    else { return nil }
    let parts = [item.client, item.project].compactMap { $0 }.filter { !$0.isEmpty }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  func pickImportFile() {
    HangSentinel.shared.note("home:import")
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
}
