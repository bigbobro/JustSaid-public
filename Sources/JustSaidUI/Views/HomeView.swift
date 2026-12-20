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
  @State private var dropTargeted = false
  @FocusState private var titleFocused: Bool
  @FocusState private var searchFocused: Bool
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
          meetingStore: coordinator.meetingStore, focus: nil, recordingSession: session,
          postMeetingTasks: coordinator.postMeetingTasks,
          dictionaryStore: dictionaryStore,
          initialMeetings: coordinator.libraryItemsCache)
        model.onSnapshotApplied = { [weak coordinator] items in
          coordinator?.libraryItemsCache = items
        }
        return model
      }())
  }

  var body: some View {
    VStack(spacing: 0) {
      WorkspaceTopBar("首页", detail: ChineseDateText.dayWithWeekday()) {
        findTools
      }
        .runtimeAccessibilityIdentifier("home.top-bar")
        .onAppear { coordinator.todoPage.reloadSynchronously() }
      notices
      ScrollView {
        VStack(alignment: .leading, spacing: Tokens.V1.Space.xl) {
          entryCard
          HomeMeetingsView(model: model, coordinator: coordinator)
        }
        .frame(maxWidth: Tokens.V1.Size.homeContentMax)
        .padding(.horizontal, Tokens.V1.Space.xl * 2)
        .padding(.vertical, Tokens.V1.Space.lg)
        .frame(maxWidth: .infinity)
      }
    }
    .foregroundStyle(Tokens.V1.Color.ink)
    .background(Tokens.V1.Color.paper)
    .contentShape(Rectangle())
    .dropDestination(for: URL.self, action: importRecording) { dropTargeted = $0 }
    .runtimeAccessibilityIdentifier("home")
    .onAppear { model.reload() }
    .onDisappear { model.cancelViewScopedWork() }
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

  private func importRecording(_ urls: [URL], at _: CGPoint) -> Bool {
    guard urls.count == 1, let url = urls.first, url.isFileURL else { return false }
    HangSentinel.shared.note("home:drop-import")
    model.beginImport(sourceFileURL: url)
    return true
  }

  @ViewBuilder
  private func dropHighlight(radius: CGFloat) -> some View {
    if dropTargeted {
      RoundedRectangle(cornerRadius: radius)
        .strokeBorder(Tokens.V1.Color.focus, lineWidth: Tokens.V1.Size.focusWidth)
        .allowsHitTesting(false)
    }
  }

  private var findTools: some View {
    HStack(spacing: Tokens.V1.Space.sm) {
      Button(action: pickImportFile) {
        HStack(spacing: Tokens.V1.Space.xs) {
          Label("导入录音", systemImage: "square.and.arrow.up")
            .labelStyle(.titleAndIcon)
          Text("或拖入录音")
            .font(Tokens.V1.Text.meta.font)
            .foregroundStyle(Tokens.V1.Color.ink2)
        }
      }
      .buttonStyle(.v1Quiet)
      .overlay { dropHighlight(radius: Tokens.V1.Radius.sm) }
      .help("选取录音，或直接拖入首页。支持 mp3、m4a、wav 等格式")
      .runtimeAccessibilityIdentifier("home.import")
      searchField
    }
    .contentShape(Rectangle())
    .runtimeAccessibilityIdentifier("home.find-card", tracksHitRegion: true)
  }

  private var entryCard: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.lg) {
      if isRecording {
        VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
          recordingHeadline
          liveNowBox
        }
        .frame(maxWidth: Tokens.V1.Size.meetingTitleMaxWidth, alignment: .leading)
      } else {
        VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
          Label("新会议", systemImage: "mic")
            .labelStyle(.titleAndIcon)
            .font(Tokens.V1.Text.label.font)
            .foregroundStyle(Tokens.V1.Color.ink2)
          titleField
          meetingTags
        }
      }
      HStack(spacing: Tokens.V1.Space.md) {
        if !preparationVisible {
          primaryAction.frame(width: Tokens.V1.Size.homeEntryWidth)
        }
        microphoneField
        if !isRecording {
          languagePicker
          nameAlertSwitch
        }
      }
      .runtimeAccessibilityIdentifier("home.language-row")
      if !isRecording && preferences.preferences.remindersEnabled {
        reminderOptions
      }
      if preparationVisible { primaryAction }
    }
    .padding(.horizontal, Tokens.V1.Space.xl)
    .padding(.vertical, Tokens.V1.Space.lg)
    .frame(maxWidth: .infinity, minHeight: Tokens.V1.Size.homeEntryMinHeight, alignment: .topLeading)
    .background { HomeEntryBackground(isRecording: isRecording) }
    .contentShape(RoundedRectangle(cornerRadius: Tokens.V1.Radius.panel))
    .overlay { dropHighlight(radius: Tokens.V1.Radius.panel) }
    .runtimeAccessibilityIdentifier("home.start-card", tracksHitRegion: true)
    .runtimeAccessibilityIdentifier("home.entry")
  }

  /// 两个选择器共用已有客户与项目的双向联动和新建入口。
  private var meetingTags: some View {
    HStack(spacing: Tokens.V1.Space.sm) {
      let directory = tagDirectory
      tagField(
        label: "客户", symbol: "person", text: $client,
        suggestions: directory.clients, identifier: "home.client"
      ) { chosen in
        let pair = directory.selectingClient(chosen, project: project)
        client = pair.client
        project = pair.project
      }
      tagField(
        label: "项目", symbol: "folder", text: $project,
        suggestions: directory.projects(for: client), identifier: "home.project"
      ) { chosen in
        let pair = directory.selectingProject(chosen, client: client)
        client = pair.client
        project = pair.project
      }
    }
    .frame(maxWidth: Tokens.V1.Size.homeTagsMax, alignment: .leading)
    .padding(.leading, -Tokens.V1.Space.s2xs)
  }

  private var languagePicker: some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      Text("语言")
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.ink2)
        .fixedSize()
        .runtimeAccessibilityIdentifier("home.language-label")
      V1SegmentedPicker(
        "说话语言", selection: $language,
        options: [.init(.auto, "Auto"), .init(.chinese, "中"), .init(.english, "英")],
        style: .accentOutline,
        segmentHeight: Tokens.V1.Size.homeField - Tokens.V1.Space.s2xs,
        optionIdentifier: { "home.language.\($0.rawValue)" }
      )
      .fixedSize()
      .disabled(isStartBlocked)
      .runtimeAccessibilityIdentifier("home.language")
    }
    .fixedSize()
  }

  /// 「此刻」:麦克风电平(和轨上录制块同一根电平条)加最近几句实时转写,只显示最新的那一截。
  private var liveNowBox: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      HStack(spacing: Tokens.V1.Space.xs) {
        // 麦克风没就绪时不画电平条:电平是「在收音」的证据,这时没有可证明的(ui-polish A-01)。
        if !isMicrophoneUnready {
          MicLevelBar(level: session.microphoneLevel, isPaused: session.isMicrophonePaused)
        }
        Text(liveNowStatus)
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(
            session.isMicrophonePaused || isManuallyPaused || isMicrophoneUnready
              ? Tokens.V1.Color.warn : Tokens.V1.Color.ink3)
          .runtimeAccessibilityIdentifier("home.recording.live.status")
      }
      Text(recentTranscript ?? "还没有转写到内容")
        .font(Tokens.V1.Text.body.font)
        .foregroundStyle(recentTranscript == nil ? Tokens.V1.Color.ink3 : Tokens.V1.Color.ink2)
        .lineLimit(4)
        .truncationMode(.head)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(Tokens.V1.Space.sm)
    .frame(maxWidth: .infinity, alignment: .topLeading)
    .v1Glass(cornerRadius: Tokens.V1.Radius.lg)
    .accessibilityElement(children: .combine)
    .runtimeAccessibilityIdentifier("home.recording.live")
  }

  /// 「此刻」那一行:主动暂停中写「录音已暂停」(设计系统「主动暂停」),否则说麦克风收没收音。
  /// 麦克风没就绪时和设备框、轨上同一个说法,不再说「在收音」(ui-polish A-01)。
  private var liveNowStatus: String {
    if isManuallyPaused { return "录音已暂停" }
    if session.isMicrophonePaused { return "麦克风已暂停" }
    return isMicrophoneUnready ? "麦克风未就绪" : "麦克风在收音"
  }

  private var isMicrophoneUnready: Bool {
    if case .unready = session.microphoneInputStatus { return true }
    return false
  }

  /// 主动暂停中会还没开完，开会入口照录制中画。合盖暂停按没有在记录画(Shaobo 2026-12-08)。
  private var isManuallyPaused: Bool {
    session.phase == .recording && session.sleepPause?.cause == .manual
  }

  /// 最近几句实时转写连成一段;还没有就返回 nil。
  private var recentTranscript: String? {
    let text = session.liveSegments.suffix(4).map(\.text).joined(separator: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? nil : text
  }

  /// 开会入口的主动作，模型准备时让出按钮位置。
  @ViewBuilder
  private var primaryAction: some View {
    if preparationVisible {
      HomeModelPreparationView(
        manager: modelManager, capabilityID: capabilityID, onStart: onStart,
        onOpenSettings: { coordinator.showSettings(section: .providers) })
    } else if isRecording {
      // 录制时主动作换成「返回会议」,而不是留一颗灰掉的「开始记录」。
      // 快捷键 ⌘L 由 app 菜单「会议 › 返回驾驶舱」持有,写进悬停提示,不画键帽。
      Button {
        coordinator.showCockpit()
      } label: {
        Label("返回会议", systemImage: "arrow.uturn.backward")
          .labelStyle(.titleAndIcon)
          .frame(maxWidth: .infinity)
      }
      .buttonStyle(V1ButtonStyle.v1Entry)
      .help("返回会议  ⌘L")
      .runtimeAccessibilityIdentifier("home.return-to-meeting")
    } else {
      // 这一页唯一的主动作。⌘R 由 app 菜单「会议 › 开始记录」持有,写进悬停提示。
      Button(action: onStart) {
        Label("开始记录", systemImage: "waveform")
          .labelStyle(.titleAndIcon)
          .frame(maxWidth: .infinity)
      }
      .buttonStyle(V1ButtonStyle.v1Entry)
      .help("开始记录  ⌘R")
      .disabled(isStartBlocked)
      .runtimeAccessibilityIdentifier("home.start-recording")
    }
  }

  /// 搜的是全部会议 transcript.md 里的原话——不搜会名、客户、项目,
  /// 所以占位字只说「原话」,不承诺它搜不到的东西。
  private var searchField: some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      Button { searchFocused = true } label: {
        Image(systemName: "magnifyingglass")
          .frame(width: Tokens.V1.Space.md, height: Tokens.V1.Size.control)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .keyboardShortcut("f", modifiers: [.command, .shift])
      .help("搜索全部会议的原话  ⇧⌘F")
      .accessibilityLabel("搜索全部会议的原话")
      TextField("搜索全部会议的原话", text: $model.librarySearchQuery)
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
  }

  private var titleField: some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      // 以实际会名测量输入宽度，编辑入口始终跟在标题末尾。
      Text(title.isEmpty ? "输入会议名称" : title)
        .lineLimit(1)
        .font(Tokens.V1.Text.hero.font)
        .foregroundStyle(Tokens.V1.Color.ink)
        .opacity(titleFocused ? 0 : 1)
        .accessibilityHidden(true)
        .padding(.trailing, Tokens.V1.Space.s2xs)
        .frame(maxWidth: titleFocused ? .infinity : nil, alignment: .leading)
        .overlay {
          TextField("不填就叫「会议」", text: $title)
            .textFieldStyle(.plain)
            .font(Tokens.V1.Text.hero.font)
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
            .foregroundStyle(Tokens.V1.Color.ink2)
        }
        .buttonStyle(.v1Icon)
        .accessibilityLabel("编辑会议名称")
      }
    }
    .frame(
      maxWidth: Tokens.V1.Size.meetingTitleMaxWidth, minHeight: Tokens.V1.Text.hero.lineHeight,
      alignment: .leading)
    .contentShape(Rectangle())
    .onTapGesture { titleFocused = true }
    .help(title.isEmpty ? "不填就叫「会议」" : title)
    .disabled(isStartBlocked)
  }

  private func tagField(
    label: String, symbol: String, text: Binding<String>, suggestions: [String],
    identifier: String, onSelect: @escaping (String) -> Void
  ) -> some View {
    V1ComboBox(
      label: label, value: text.wrappedValue, suggestions: suggestions, size: .home,
      homeSymbol: symbol, identifier: identifier
    ) {
      onSelect($0)
      tagDirectory.remember(client: client, project: project)
    }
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
      HStack(spacing: Tokens.V1.Space.xs) {
        Image(systemName: "mic").accessibilityHidden(true)
        Text(microphoneName).lineLimit(1).truncationMode(.tail)
        Image(systemName: "chevron.down")
          .font(Tokens.V1.Text.micro.font)
          .accessibilityHidden(true)
      }
      .font(Tokens.V1.Text.label.font)
      .foregroundStyle(Tokens.V1.Color.ink2)
      .frame(minHeight: Tokens.V1.Size.homeField)
      .contentShape(Rectangle())
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .help("录音设备，\(microphoneName)")
    .accessibilityLabel("录音设备，\(microphoneName)")
    .runtimeAccessibilityIdentifier("home.microphone")
  }

  private var nameAlertSwitch: some View {
    HStack(spacing: Tokens.V1.Space.xs) {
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
    .fixedSize()
    .help("有人叫到你的名字时提醒你")
  }

  private var reminderOptions: some View {
    HStack(spacing: Tokens.V1.Space.sm) {
      Text("有人叫到你的名字时提醒你")
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.ink2)
      V1SegmentedPicker(
        "提醒方式",
        selection: Binding(
          get: { preferences.preferences.reminderStyle },
          set: { preferences.setReminderStyle($0) }),
        options: [.init(.quiet, "静默高亮"), .init(.strong, "独立强提醒")],
        // 选中的那一格墨青实底白字(owner 2026-09-21:「用墨绿色来做选中的高亮」)。
        style: .accentFill,
        segmentHeight: Tokens.V1.Size.homeField - Tokens.V1.Space.s2xs
      )
      .fixedSize()
    }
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

  /// 录制中的标题与状态，暂停时记号同步变化。
  /// 副题的位置写「正在记录 · 几点开始 · 客户 · 项目」,有才写。
  private var recordingHeadline: some View {
    HStack(spacing: Tokens.V1.Space.sm) {
      Group {
        if isManuallyPaused {
          // 红点只表示在录(原则 4):主动暂停中换成同尺寸的琥珀暂停字形,不呼吸。
          Image(systemName: "pause.fill")
            .font(.system(size: Tokens.V1.Space.sm, weight: .bold))
            .foregroundStyle(Tokens.V1.Color.warn)
            .runtimeAccessibilityIdentifier("home.recording.paused")
        } else {
          PulsingDot(color: Tokens.V1.Color.rec, size: Tokens.V1.Space.sm)
        }
      }
        .frame(width: Tokens.V1.Size.homeEntryBadge, height: Tokens.V1.Size.homeEntryBadge)
        .background(
          isManuallyPaused ? Tokens.V1.Color.warnSoft : Tokens.V1.Color.recSoft,
          in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.lg)
        )
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: Tokens.V1.Space.s3xs) {
        Text(session.currentTitle ?? "会议")
          .font(Tokens.V1.Text.hero.font)
          .help(session.currentTitle ?? "会议")
          .lineLimit(1)
          .truncationMode(.tail)
        HStack(spacing: Tokens.V1.Space.xs) {
          // 主动暂停中不写「正在记录」(原则 4:红只表示在录),副题从「几点开始」起;
          // 徽章与「此刻」已经说了暂停,不再加字(PR #331 评审)。
          if !isManuallyPaused {
            Text("正在记录")
              .foregroundStyle(Tokens.V1.Color.ink)
              .runtimeAccessibilityIdentifier("home.recording.state")
          }
          ForEach(Array(recordingFacts.enumerated()), id: \.element) { index, fact in
            if index > 0 || !isManuallyPaused {
              Text("·").foregroundStyle(Tokens.V1.Color.ink4)
            }
            Text(fact).foregroundStyle(Tokens.V1.Color.ink2)
          }
        }
        .font(Tokens.V1.Text.meta.font)
        .lineLimit(1)
        .runtimeAccessibilityIdentifier("home.recording.subtitle")
      }
    }
    .runtimeAccessibilityIdentifier("home.recording")
  }

  /// 副题里「正在记录」后面的几件事:几点开始(不是跳动的秒数)、客户、项目。
  private var recordingFacts: [String] {
    var facts: [String] = []
    if let startedAt = session.startedAt {
      facts.append("\(ChineseDateText.time(startedAt)) 开始")
    }
    if let subtitle = recordingSubtitle { facts.append(subtitle) }
    return facts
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
