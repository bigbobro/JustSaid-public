import AppKit
import Combine
import CoreServices
import JustSaidCore
import SwiftUI

// 应用内更新里与 Sparkle 无关的部分:是否启用、忙碌来源、单次退出请求的来源判别和设置桥。
// Sparkle 只由 App target 导入;这里不引用它,验证程序可以直接覆盖这些判定。

/// 生产更新器是否启动。只有打包入口盖章的分发构建启用:debug 构建、未盖章的
/// `JustSaidUpdaterEnabled`、缺 feed 或公钥时一律不启动,不提供运行时环境覆盖。
public enum AppUpdatePolicy {
  public static let enabledInfoKey = "JustSaidUpdaterEnabled"

  public static func isEnabled(infoDictionary: [String: Any]?, isDebugBuild: Bool) -> Bool {
    guard !isDebugBuild, let info = infoDictionary,
      info[enabledInfoKey] as? Bool == true,
      let feed = info["SUFeedURL"] as? String, !feed.isEmpty,
      let key = info["SUPublicEDKey"] as? String, !key.isEmpty
    else { return false }
    return true
  }
}

/// 更新器检查与最终退出时读取的真实业务状态。只读既有所有者:录制会话、会后任务、
/// 模型准备、补充记录的未完成写入,以及「结束会议」收尾本身;不扫描会议目录、不另建登记。
/// 输入框草稿按原契约在提交(回车/失焦)时同步落盘,更新器退出前先结束编辑触发这些提交。
public struct AppUpdateBusyState: Equatable, Sendable {
  public var recording: Bool
  public var postMeetingTasks: Bool
  public var modelPreparation: Bool
  public var notesSaving: Bool
  public var finishingMeeting: Bool
  public var unsavedNoteImages: Bool

  public init(
    recording: Bool, postMeetingTasks: Bool, modelPreparation: Bool,
    notesSaving: Bool = false, finishingMeeting: Bool = false, unsavedNoteImages: Bool = false
  ) {
    self.recording = recording
    self.postMeetingTasks = postMeetingTasks
    self.modelPreparation = modelPreparation
    self.notesSaving = notesSaving
    self.finishingMeeting = finishingMeeting
    self.unsavedNoteImages = unsavedNoteImages
  }

  public var isBusy: Bool { blocksCheck || unsavedNoteImages }

  public var blocksCheck: Bool {
    recording || postMeetingTasks || modelPreparation || notesSaving || finishingMeeting
  }

  @MainActor
  public static func current(
    appCoordinator: AppCoordinator,
    recordingSession: RecordingSession,
    modelAssets: LocalModelAssetManager
  ) -> AppUpdateBusyState {
    let notes = appCoordinator.notesController
    return AppUpdateBusyState(
      recording: recordingSession.phase.isBusy,
      postMeetingTasks: appCoordinator.postMeetingTasks.hasActiveTasks,
      modelPreparation: modelAssets.isBusy,
      // 会后重试已计入待写，只拦安装。并行的普通写入仍按原策略拦检查。
      notesSaving: NotesController.pendingWriteTotal > notes.retryingImages.count,
      finishingMeeting: appCoordinator.finishingMeetingCount > 0,
      unsavedNoteImages: !notes.failedImages.isEmpty || !notes.retryingImages.isEmpty
    )
  }

  private var reason: String {
    var parts: [String] = []
    if recording { parts.append("正在录制") }
    if finishingMeeting || notesSaving { parts.append("会议记录还在保存") }
    if unsavedNoteImages { parts.append("有补充记录未保存") }
    if postMeetingTasks { parts.append("会后处理或录音导入还在进行") }
    if modelPreparation { parts.append("本地模型正在准备") }
    return parts.joined(separator: "、")
  }

  /// 忙碌时手动检查的说明(Sparkle 以错误窗口显示;后台定时检查静默跳过)。
  public var checkBlockedMessage: String {
    "\(reason)，稍后再更新"
  }

  /// 更新器请求退出被挡下时的说明。此前已选择「立即安装并重启」,Sparkle 保留这次安装
  /// 与重启意图,所以不能说成已取消或改为稍后。
  public var quitRejectedMessage: String {
    "\(reason)，JustSaid 这次不会退出安装。完成后选择「检查更新…」继续安装并重新打开；"
      + "如果在那之前退出 JustSaid，这个更新也会在退出时安装并重新打开。"
  }
}

/// 单次退出请求是否由当前已加载 Sparkle 框架内的 Updater.app 发出。只在
/// `applicationShouldTerminate` 内同步判定,不缓存 PID,也不看「是否有更新会话」。
public enum AppUpdateQuitOrigin {
  public static func isUpdaterQuit(
    event: NSAppleEventDescriptor?,
    updaterAppURL: URL?,
    bundleURLForProcess: (pid_t) -> URL? = {
      NSRunningApplication(processIdentifier: $0)?.bundleURL
    }
  ) -> Bool {
    guard let event,
      event.eventClass == AEEventClass(kCoreEventClass),
      event.eventID == AEEventID(kAEQuitApplication),
      let sender = event.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))
    else { return false }
    return isUpdater(
      senderPIDDescriptor: sender, updaterAppURL: updaterAppURL,
      bundleURLForProcess: bundleURLForProcess)
  }

  /// `spid` 属性的判定部分。实测 Updater 发来的 spid 是 typeUInt32('magn'),
  /// 交给 Apple Event Manager 转换成 typeSInt32 再读,不信任声明类型。
  public static func isUpdater(
    senderPIDDescriptor: NSAppleEventDescriptor,
    updaterAppURL: URL?,
    bundleURLForProcess: (pid_t) -> URL?
  ) -> Bool {
    guard
      let senderPID = senderPIDDescriptor.coerce(toDescriptorType: DescType(typeSInt32))?
        .int32Value,
      senderPID > 0,
      let updaterAppURL,
      let senderURL = bundleURLForProcess(senderPID)
    else { return false }
    return canonicalPath(senderURL) == canonicalPath(updaterAppURL)
  }

  static func canonicalPath(_ url: URL) -> String {
    url.resolvingSymlinksInPath().standardizedFileURL.path
  }
}

/// 更新器相关的提示与退出前的编辑收尾。
@MainActor
public enum AppUpdateInteraction {
  /// 在用户返回后展示已经发现的更新。取消任务会同时结束通知订阅。
  @discardableResult
  public static func whenActive(
    notifications: NotificationCenter = .default,
    _ present: @escaping @MainActor () -> Void
  ) -> Task<Void, Never> {
    Task { @MainActor in
      if !NSApp.isActive {
        for await _ in notifications.notifications(
          named: NSApplication.didBecomeActiveNotification, object: NSApp)
        {
          break
        }
      }
      guard !Task.isCancelled else { return }
      present()
    }
  }

  /// 用户点了安装(或重试),Updater.app 发来的退出被忙碌保护拦下:属于用户自己的操作,强制到前台(owner 2026-12-05)。
  public static func showInstallRejection(
    message: String,
    completion: @escaping @MainActor (NSApplication.ModalResponse) -> Void = { _ in }
  ) {
    runModalOffMainQueue(
      forceActivation: true,
      {
        let alert = NSAlert()
        alert.messageText = "暂时不能安装更新"
        alert.informativeText = message
        alert.addButton(withTitle: "知道了")
        return alert
      }, completion: completion)
  }

  /// 初次「准备好安装」的两个选择。第一颗装(回车),第二颗「稍后」(Esc)。
  public static func readyToInstallAlert() -> NSAlert {
    let alert = NSAlert()
    alert.messageText = "更新已准备好"
    alert.informativeText = "立即安装会退出并重新打开 JustSaid。选择稍后，会在你下次主动退出 JustSaid 时安装，不会自动重新打开。"
    alert.addButton(withTitle: "立即安装并重启")
    alert.addButton(withTitle: "稍后").keyEquivalent = "\u{1b}"
    return alert
  }

  /// 在 run loop 上(而不是主队列块里)运行模态提示:Sparkle 从主队列回调,若在其中
  /// 嵌套 `runModal()`,提示打开期间主队列与 MainActor 任务会被饿住。
  /// `forceActivation`:用户自己的操作引出的提示(退出确认、安装被拒)立即强制激活并弹出;
  /// 协作式 `activate()` 在 App 不在前台时会被 macOS 忽略(票 10 F2)。默认不激活,等 App 变活跃再弹。
  public static func runModalOffMainQueue(
    forceActivation: Bool = false,
    notifications: NotificationCenter = .default,
    _ makeAlert: @escaping @MainActor () -> NSAlert,
    completion: @escaping @MainActor (NSApplication.ModalResponse) -> Void
  ) {
    let alert = makeAlert()
    let present: @MainActor () -> Void = {
      RunLoop.main.perform(inModes: [.common]) {
        MainActor.assumeIsolated {
          if forceActivation { NSApp.activate(ignoringOtherApps: true) }
          completion(alert.runModal())
        }
      }
    }
    if forceActivation {
      present()
    } else {
      whenActive(notifications: notifications, present)
    }
  }

  /// 结束所有窗口里的编辑,让既有的回车/失焦提交在返回前跑完。任何窗口拒绝结束编辑时返回 false。
  ///
  /// SwiftUI 的 `@FocusState` 变化(失焦提交靠它)不在 `makeFirstResponder(nil)` 里同步送达,而是在之后
  /// 显示周期的窗口布局里(CA 提交 → `NSDisplayCycleFlush` → `NSWindow.layoutIfNeeded` → 宿主视图更新)。
  /// 调用方随后排的那一拍可能抢在显示周期前面,草稿就没提交(票 background-ui-checks/17)。
  /// 这里就地布局一次,失焦提交同步跑完,不靠时序。
  public static func endEditing(in windows: [NSWindow]) -> Bool {
    let ended = windows.allSatisfy { $0.makeFirstResponder(nil) }
    windows.forEach { $0.layoutIfNeeded() }
    return ended
  }
}

/// 设置页与菜单使用的更新入口。App 层用 Sparkle 更新器的真实持久化选择构造;
/// 更新器未启用(开发构建)时不存在,设置页不显示更新卡片。
@MainActor
public final class AppUpdatesModel: ObservableObject {
  @Published public private(set) var automaticallyChecksForUpdates: Bool

  private let readAutomaticChecks: () -> Bool
  private let writeAutomaticChecks: (Bool) -> Void
  private let performCheck: () -> Void
  private var defaultsObservation: AnyCancellable?

  /// Sparkle 把选择持久化在宿主的标准 UserDefaults(`SUEnableAutomaticChecks`);首次询问
  /// 等外部改写都会发出 `didChangeNotification`,设置页已打开时也随之刷新。
  public init(
    readAutomaticChecks: @escaping () -> Bool,
    writeAutomaticChecks: @escaping (Bool) -> Void,
    checkForUpdates: @escaping () -> Void,
    notificationCenter: NotificationCenter = .default
  ) {
    self.readAutomaticChecks = readAutomaticChecks
    self.writeAutomaticChecks = writeAutomaticChecks
    self.performCheck = checkForUpdates
    automaticallyChecksForUpdates = readAutomaticChecks()
    defaultsObservation = notificationCenter.publisher(for: UserDefaults.didChangeNotification)
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in self?.refresh() }
  }

  public func refresh() {
    let current = readAutomaticChecks()
    if automaticallyChecksForUpdates != current {
      automaticallyChecksForUpdates = current
    }
  }

  public func setAutomaticallyChecksForUpdates(_ enabled: Bool) {
    writeAutomaticChecks(enabled)
    refresh()
  }

  public func checkForUpdates() {
    performCheck()
  }
}

struct AppUpdateSettingsCard: View {
  @ObservedObject var model: AppUpdatesModel

  var body: some View {
    SettingsFormGroup("应用更新") {
      // 一行装下:开关是「以后自动查」,按钮是「现在就查」,同一件事的两个时态。
      // 原来拆两行,第二行的标签只能叫「现在」——这一页其余标签都在命名一个真东西
      // (界面/字号/当前时区/保留/回声消除),只有它什么都没命名,是为了填满标签列
      // 硬造出来的。需要造标签才能成行,通常说明它不该单独成行(owner 2026-09-21:
      // 「以美观优先」)。
      SettingsFormRow("自动检查", isFirst: true) {
        Toggle(
          "自动检查更新",
          isOn: Binding(
            get: { model.automaticallyChecksForUpdates },
            set: { model.setAutomaticallyChecksForUpdates($0) }
          )
        )
        .toggleStyle(.v1Switch)
        .labelsHidden()
        .runtimeAccessibilityIdentifier("settings.app-updates.automatic-checks")
        Button("检查更新…") { model.checkForUpdates() }
          .buttonStyle(.v1Outline)
          .runtimeAccessibilityIdentifier("settings.app-updates.check")
      }
    }
    .runtimeAccessibilityIdentifier("settings.app-updates")
  }
}
