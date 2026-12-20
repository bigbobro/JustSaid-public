import AppKit
import JustSaidCore
import JustSaidUI
import SwiftUI

@main
struct JustSaidApp: App {
  /// 卡死哨兵引导(08-16 加固)。static let 保证进程内只执行一次;
  /// 不放 app delegate——adaptor 的 `applicationDidFinishLaunching` 不会被调用,
  /// 接在那里是无声的死代码(2026-08-16 实证,详见 JustSaidAppDelegate 注释)。
  /// 前后台面包屑让事故报告能区分「操作中卡死」与「后台自转」。
  private static let sentinelBootstrap: Void = {
    HangSentinel.shared.start(
      processStartedAt: NSRunningApplication.current.launchDate ?? Date()
    )
    AudioRetentionScheduler.shared.start()
    // queue 为 nil，回调跟随发通知的线程，只写 HangSentinel 加锁保护的面包屑。
    NotificationCenter.default.addObserver(
      forName: NSApplication.didBecomeActiveNotification, object: nil, queue: nil
    ) { @Sendable _ in
      HangSentinel.shared.note("app:active")
    }
    NotificationCenter.default.addObserver(
      forName: NSApplication.didResignActiveNotification, object: nil, queue: nil
    ) { @Sendable _ in
      HangSentinel.shared.note("app:inactive")
    }
  }()
  private let registry: ProviderRegistry
  @StateObject private var providerSettings: ProviderSettingsStore
  @StateObject private var recordingSession: RecordingSession
  @StateObject private var summaryFeed: LiveSummaryFeed
  @StateObject private var modelAssetManager: LocalModelAssetManager
  @State private var startupStorageFailure: String?
  @StateObject private var appCoordinator: AppCoordinator
  /// 应用更新器(进程内唯一,与主窗无关);开发构建与未盖章的包为 nil。
  private let appUpdater: AppUpdater?
  /// Pro 模型下载失败就关掉 Pro 模式(跟进程同寿:失败时设置页可能已经关了)。
  private let proModeFailureWatcher: LiveProModeFailureWatcher
  @AppStorage(AppAppearance.defaultsKey) private var appearanceRawValue =
    AppAppearance.system.rawValue
  // 关主窗不退出(T11)必须经由 SwiftUI 的 delegate 适配器安装,不能直接赋值 NSApp.delegate。
  @NSApplicationDelegateAdaptor(JustSaidAppDelegate.self) private var appDelegate

  init() {
    // transcribe.cpp 的日志钩子进程内只装一次,且要早于任何设备查询或模型加载(transcribe.h 线程约定)。
    // 只登记回调,不碰 Metal;设备在 Pro 第一次加载模型时才初始化。
    TranscribeRuntimeLog.install()
    _ = Self.sentinelBootstrap
    // 转写抽屉每次启动都从收起开始(2026-08-19 实机改判)。
    //
    // 07-31 的「展开偏好跨会话记住」是给**左侧定宽栏**定的:那时展开只是并排多一列,
    // 记住它没有代价。08-19 把转写改成盖住两列下沿的 overlay 抽屉之后,同一个 true
    // 变成了「一进驾驶舱就有 240pt 压在整理区和右栏上」——旧偏好的语义被换掉了,
    // 键名却没换,于是老用户开机第一眼看到的是被遮住的驾驶舱。
    // 复位放在 App 启动这一层而不是视图里:视图里改会和验证夹具打架
    // (UIHierarchy / UIScreenshots 正是靠写这个 key 驱动细条/抽屉两态),
    // 而夹具直接构造 MainWorkspaceView、根本不经过这里。
    UserDefaults.standard.set(false, forKey: "justsaid.transcriptExpanded")
    let registry = ProviderRegistry()
    let providerSettings = ProviderSettingsStore(registry: registry)
    let meetingStore = MeetingStore()
    let transport = URLSessionHTTPTransport()
    // ChatGPT 计划用量账户的唯一所有者:独立钥匙串项,登录走系统默认浏览器。
    providerSettings.chatGPTPlan = ChatGPTPlanService(
      store: KeychainChatGPTCredentialStore(),
      defaults: .standard,
      transport: transport,
      openBrowser: { url in
        let opened = await MainActor.run { NSWorkspace.shared.open(url) }
        if !opened { throw ChatGPTAuthorizationError.browserUnavailable }
      }
    )
    let postMeetingPipelineResolver: LiveSummaryFeed.PostMeetingPipelineResolver = {
      try await providerSettings.makeCloudTranscriptionPipeline(
        transport: transport,
        meetingStore: meetingStore
      )
    }
    // 会后长任务的唯一所有者。**必须是同一个实例**同时交给会中总结与应用协调者:
    // 两份就是两个去重源,启动续查会和手动精转对同一目录各跑一遍。
    let postMeetingTasks = PostMeetingTaskCoordinator(
      meetingStore: meetingStore,
      pipelineResolver: postMeetingPipelineResolver,
      recoveryPipelineResolver: {
        try await providerSettings.makeDefaultPostMeetingPipeline(
          transport: transport,
          meetingStore: meetingStore
        )
      },
      minutesPipelineResolver: {
        try await providerSettings.makeMinutesOnlyPipeline(
          transport: transport,
          meetingStore: meetingStore
        )
      },
      liveNamingClientResolver: {
        await providerSettings.postMeetingNamingClient(transport: transport)
      },
      providerVersion: providerSettings.postMeetingVersion,
      postMeetingMode: { providerSettings.postMeetingTranscriptionMode },
      failureContextResolver: {
        providerSettings.failureContext(feature: .minutes, lane: .minutes)
      },
      remoteCleanupStorageResolver: {
        providerSettings.remoteCleanupStorageRequest(transport: transport)
      }
    )
    // 云端临时录音还没删掉的会议:存储设置保存并连通后再删一次(启动时那次挂在续查入口旁边)。
    postMeetingTasks.retryPendingRemoteAudioCleanups(on: providerSettings.storageConnectionVerified)
    self.registry = registry
    _providerSettings = StateObject(
      wrappedValue: providerSettings
    )
    // 录制会话、协调者(含会后任务)与模型管理器同时交给更新器的最终退出守卫与退出确认,必须是界面用的同一实例。
    let modelAssetManager = LocalModelAssetManager(
      catalogResult: LocalModelAssetCatalogLoader.loadFromBundle(.main),
      modelsRoot: LocalModelAssetManager.defaultModelsRoot(),
      transport: URLSessionModelAssetDownloadTransport()
    )
    let recordingSession = RecordingSession(
      store: meetingStore,
      configuration: RecordingSessionConfiguration(speakerDiarization: {
        modelAssetManager.speakerDiarizationPlan(enabled: providerSettings.speakerDiarizationEnabled)
      }))
    postMeetingTasks.configureLocalOffline(recordingSession: recordingSession) {
      LocalOfflinePlan(
        assets: modelAssetManager, proEnabled: providerSettings.liveProModeEnabled,
        speakersEnabled: providerSettings.speakerDiarizationEnabled)
    }
    _recordingSession = StateObject(
      wrappedValue: recordingSession
    )
    _summaryFeed = StateObject(
      wrappedValue: LiveSummaryFeed(
        // 快、慢两路每轮各自解析当时的选择;标记提炼由 feed 明确走快路。
        laneClientResolver: { lane in
          try await providerSettings.liveClient(for: lane, transport: transport)
        },
        laneFailureContextResolver: { lane in
          providerSettings.failureContext(feature: .liveSummary, lane: lane)
        },
        meetingStore: meetingStore,
        postMeetingTasks: postMeetingTasks
      )
    )
    let appCoordinator = AppCoordinator(
      meetingStore: meetingStore,
      postMeetingPipelineResolver: postMeetingPipelineResolver,
      postMeetingTasks: postMeetingTasks
    )
    // 运行期云端临时录音过期检查(票 06):计时器只在 App 入口带起,随 App 存活。
    appCoordinator.startRemoteAudioExpiryChecks()
    _appCoordinator = StateObject(
      wrappedValue: appCoordinator
    )
    _modelAssetManager = StateObject(
      wrappedValue: modelAssetManager
    )
    proModeFailureWatcher = LiveProModeFailureWatcher(
      modelAssets: modelAssetManager, settings: providerSettings)
    appUpdater = AppUpdater.installIfEnabled(
      appCoordinator: appCoordinator,
      recordingSession: recordingSession,
      modelAssets: modelAssetManager
    )
    appCoordinator.appUpdates = appUpdater?.model
    // 长会议性能票 07:启动 1 分钟、每场散会 5 分钟各记一次本进程内存,只进诊断账本,不上界面。
    // 退出时没到点的不记。接线在 `install` 里,由 RecordingSessionVerification 覆盖。
    ProcessMemorySampler.install(recordingSession: recordingSession, postMeetingTasks: postMeetingTasks)
    QuitConfirmation.install(recordingSession: recordingSession, appCoordinator: appCoordinator)
    SystemPowerHook.install(appCoordinator: appCoordinator, recordingSession: recordingSession)
  }

  var body: some Scene {
    WindowGroup(id: Self.mainSceneID) {
      MainWorkspaceView(
        registry: registry,
        providerSettings: providerSettings,
        recordingSession: recordingSession,
        summaryFeed: summaryFeed,
        appCoordinator: appCoordinator,
        modelAssetManager: modelAssetManager
      )
      .preferredColorScheme(
        AppAppearance.persisted(appearanceRawValue).preferredColorScheme
      )
      .background(MainWindowOpenerRegistrar(appCoordinator: appCoordinator))
      .background(FullSizeContentWindowConfigurator())
      .task {
        // 菜单栏常驻入口(T11):关主窗不退出、录音继续,菜单栏是唯一入口。
        appCoordinator.installMenuBarIfNeeded(
          recordingSession: recordingSession,
          summaryFeed: summaryFeed,
          providerSettings: providerSettings
        )
        // 会议检测提醒：只在真实 App 里安装（验证宿主不装，不读真实 Core Audio）。
        appCoordinator.installMeetingDetection(
          recordingSession: recordingSession,
          providerSettings: providerSettings,
          modelAssetManager: modelAssetManager
        )
        // ChatGPT 渠道的账户状态在钥匙串里;保管者 actor 上读取,不在主线程等待。
        await providerSettings.chatGPTPlan?.loadSnapshots(
          accounts: providerSettings.configuration.channels
            .filter { $0.providerID == ChatGPTPlanContract.providerID }.map(\.id))
        await modelAssetManager.refresh()
        appCoordinator.postMeetingTasks.resumePendingLocalOffline()
        providerSettings.refreshCloudTranscriptionReadiness()
        await providerSettings.refreshStorageHealthForStartup()
        startupStorageFailure = providerSettings.storageHealthFailureMessage
      }
      // 窗最小 1040×640（ui-spec §2）：低于此转写区自动折叠让位。
      .modifier(WorkspaceMinimumSize())
      .alert(
        "对象存储不可用",
        isPresented: Binding(
          get: { startupStorageFailure != nil },
          set: { isPresented in
            if !isPresented {
              startupStorageFailure = nil
            }
          }
        )
      ) {
        Button("知道了", role: .cancel) {
          startupStorageFailure = nil
        }
      } message: {
        Text(startupStorageFailure ?? "")
      }
    }
    .defaultSize(width: 1320, height: 780)
    // 顶栏和系统窗口按钮共享首行，页名与侧栏一起让位。
    .windowStyle(.hiddenTitleBar)
    // 设置的唯一入口路径(2026-08-20 批4 容器收敛):此前 Settings scene 固定
    // frame 760×680 会裁长词表,且与 gear/轨按钮凑成 ⌘, 三注册。现在 ⌘, 唯一
    // owner 是这条菜单命令(无主窗也生效),真身始终是主窗上那张可拉伸 sheet。
    // 真机实测(批4-E):没有 Settings scene 时 `.appSettings` 占位不渲染,
    // replacing 会把菜单项连同 ⌘, 一起吞成死键——改挂在「关于」之后,不依赖占位。
    .commands {
      CommandGroup(after: .appInfo) {
        if let appUpdater {
          Button("检查更新…") { appUpdater.checkForUpdates() }
        }
        Divider()
        OpenSettingsCommand(appCoordinator: appCoordinator)
      }
      MeetingSessionCommands(
        appCoordinator: appCoordinator,
        recordingSession: recordingSession
      )
    }
  }
}

extension JustSaidApp {
  /// 主窗 Scene id:openWindow(id:) 重开已关闭的主窗用(批4-E 真机修正)。
  static let mainSceneID = "JustSaid.MainScene"
}

/// 把 SwiftUI 的 `openWindow(id:)` 登记给 AppCoordinator:悬浮内容「回主窗」在主窗
/// 已关闭时走这条与菜单命令相同的重开路由(`newWindowForTab` 对本 App 空转)。
/// 让内容真的顶到 y=0。`.windowStyle(.hiddenTitleBar)` 只把标题栏做成透明并藏掉标题,
/// 内容仍旧从标题栏底下开始,顶上因此留了一条约 28 点的白带,图标轨的底色进不去,
/// 红绿灯浮在白带上而不是浮在轨上(2026-09-20 真机放大实测)。真正管用的开关是
/// `.fullSizeContentView`,SwiftUI 不暴露它,所以到 NSWindow 上直接加。
private struct FullSizeContentWindowConfigurator: NSViewRepresentable {
  func makeNSView(context: Context) -> NSView { ConfiguratorView() }

  func updateNSView(_ nsView: NSView, context: Context) {}

  private final class ConfiguratorView: NSView {
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard let window else { return }
      // 宿主可能在 AppKit 的首次 setFrame 中挂载。等这次布局结束再设置，
      // 否则 AppKit 会用旧的内容区高度覆盖整窗布局。
      DispatchQueue.main.async { [weak self, weak window] in
        guard let self, let window, self.window === window else { return }
        let frame = window.frame
        window.styleMask.insert(.fullSizeContentView)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.toolbarStyle = .unified
        // 让系统排布窗口按钮。图文工具栏会另占一行，遮住自绘页头。
        let toolbar = window.toolbar ?? NSToolbar(identifier: "JustSaid.Workspace")
        toolbar.displayMode = .iconOnly
        toolbar.showsBaselineSeparator = false
        if window.toolbar == nil { window.toolbar = toolbar }
        if !window.styleMask.contains(.fullScreen), frame != window.frame {
          window.setFrame(frame, display: false)
        }
      }
    }
  }
}

/// AppKit 把安全区加在 SwiftUI 的最小内容高度之外。只读系统顶边，
/// 确保工具栏可见、隐藏及系统高度变化时，约束的都是整个窗口。
private struct WorkspaceMinimumSize: ViewModifier {
  // 首次接入时 AppKit 还在把原生标题栏换成统一工具栏。此时先不锁定高度，
  // 避免恢复最小窗口时把旧标题栏也算进去。
  @State private var titlebarHeight: CGFloat?

  func body(content: Content) -> some View {
    content
      .frame(minWidth: 1_040, minHeight: titlebarHeight.map { max(0, 640 - $0) })
      .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: {
        if $0 > 0 || titlebarHeight != nil { titlebarHeight = $0 }
      }
  }
}

private struct MainWindowOpenerRegistrar: View {
  @Environment(\.openWindow) private var openWindow
  let appCoordinator: AppCoordinator

  var body: some View {
    Color.clear
      .onAppear {
        let openWindow = openWindow
        appCoordinator.registerMainWindowOpener {
          openWindow(id: JustSaidApp.mainSceneID)
        }
      }
  }
}

/// 「设置…」菜单命令(⌘, 唯一 owner)。有可见主窗走前置+挂起请求;
/// 无主窗时 `newWindowForTab` 空转(真机实测),必须走 SwiftUI openWindow 重开,
/// 新窗 onAppear 消费挂起请求补弹设置 sheet。
private struct OpenSettingsCommand: View {
  @Environment(\.openWindow) private var openWindow
  let appCoordinator: AppCoordinator

  var body: some View {
    Button("设置…") {
      appCoordinator.pendingSettingsRequest = true
      if appCoordinator.hasVisibleMainWindow {
        appCoordinator.activateMainWindow()
      } else {
        openWindow(id: JustSaidApp.mainSceneID)
      }
    }
    .keyboardShortcut(",", modifiers: .command)
  }
}

/// 会中四键的唯一注册点(批1):⌘L/⌘K/⌥⌘X/⌥⌘P 从顶栏与驾驶舱轨拆出,
/// 挂在 App 层 `.commands`,两套 chrome 的按钮只管展示与点击。
/// 无主窗时与 ⌘, 同款:openWindow 重开,主窗 onAppear 消费挂起请求。
private struct MeetingSessionCommands: Commands {
  @Environment(\.openWindow) private var openWindow
  @ObservedObject var appCoordinator: AppCoordinator
  @ObservedObject var recordingSession: RecordingSession

  private var isRecording: Bool { recordingSession.phase == .recording }
  private var isSessionActive: Bool {
    recordingSession.phase == .recording || recordingSession.phase == .stopping
  }

  private var workspaceToggleTitle: String {
    if appCoordinator.workspaceMode != .cockpit {
      return isSessionActive ? "返回会中" : "切换到会中"
    }
    return "切换到会议库"
  }

  var body: some Commands {
    CommandGroup(replacing: .newItem) {
      // ⌘R 只在文件菜单注册,其他开始入口沿用协调者同一动作。
      Button("开始记录") {
        ensureMainWindow()
        appCoordinator.requestStartMeeting()
      }
      .keyboardShortcut("r", modifiers: .command)
      .disabled(isSessionActive)
      Button("导入录音…") {
        appCoordinator.requestImportRecording()
      }
      Button("重新扫描录音文件夹") {
        appCoordinator.requestRescanRecordings()
      }
      Divider()
      Button("在 Finder 中显示录音") { appCoordinator.revealRecordingsInFinder() }
    }

    CommandMenu("会议") {
      Button("标记重点") { appCoordinator.requestMark() }
        .disabled(!isRecording)
      Button(appCoordinator.isChatExclusionOpen ? "结束闲聊" : "闲聊") {
        ensureMainWindow()
        appCoordinator.requestToggleChat()
      }
      .keyboardShortcut("x", modifiers: [.command, .option])
      .disabled(
        recordingSession.startedAt == nil || !isRecording || recordingSession.sleepPause != nil)
      Button(recordingSession.isMicrophonePaused ? "恢复麦克风" : "暂停麦克风") {
        appCoordinator.requestToggleMicrophonePause()
      }
      .keyboardShortcut("p", modifiers: [.command, .option])
      .disabled(!isRecording || recordingSession.sleepPause != nil)
      RecordingPauseMenuItem(appCoordinator: appCoordinator, recordingSession: recordingSession)
      Divider()
      Button("结束会议") { appCoordinator.requestEndMeeting() }
        .disabled(!isRecording)
      Divider()
      Button("查看历史会议") {
        ensureMainWindow()
        appCoordinator.openLibrary()
      }
      Divider()
      Button(workspaceToggleTitle) {
        ensureMainWindow()
        appCoordinator.toggleWorkspaceMode()
      }
      .keyboardShortcut("l", modifiers: .command)

      Button("章节目录") {
        ensureMainWindow()
        appCoordinator.requestChapterDirectory()
      }
      .keyboardShortcut("k", modifiers: .command)
      .disabled(!isSessionActive)

      // 会中问答(实验性):开关关着时这一项不出现。
      MeetingQAMenuItem(isSessionActive: isSessionActive) {
        ensureMainWindow()
        appCoordinator.selectCockpit()
      }

    }
  }

  private func ensureMainWindow() {
    if appCoordinator.hasVisibleMainWindow {
      appCoordinator.activateMainWindow()
    } else {
      openWindow(id: JustSaidApp.mainSceneID)
    }
  }
}
