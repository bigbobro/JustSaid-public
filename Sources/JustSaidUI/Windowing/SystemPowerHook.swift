import AppKit
import IOKit
import IOKit.pwr_mgt
import JustSaidCore
import os

/// 系统电源的薄适配层(录音中电脑睡眠,`docs/features/sleep-pause/prd.md`「睡前」「醒来」)。
///
/// 只做转发,判断全在 `AppCoordinator.systemWillSleep()` / `systemDidWake()`(验证从那里注入):
/// - `kIOMessageSystemWillSleep`:等协调者把整场暂停、睡前收尾做完或满 5 秒,再 `IOAllowPowerChange`。
///   `NSWorkspace.willSleepNotification` 只通知不等人,处理函数一返回系统就可能睡下去(Apple QA1340:
///   收到这条后不放行,系统会把睡眠推迟到 30 秒;强制睡眠只能推迟、不能阻止)。
/// - `kIOMessageCanSystemSleep`:直接放行,不否决空闲睡眠(防空闲睡眠另外定,见 mic-stall prd 第 3 条)。
/// - 唤醒走 `NSWorkspace.didWakeNotification`(完全唤醒才发),另在 `kIOMessageSystemHasPoweredOn` 上也转一次:
///   睡眠在「即将睡眠」之后被中止时可能收不到 didWake,会议就一直停在暂停、没有提问。协调者那头幂等,谁先到用谁。
/// - App 退出时注销回调(`IODeregisterForSystemPower`、`IONotificationPortDestroy`、`IOServiceClose`)。
///
/// 这一层只能真机合盖验(票 05),源码锚:`IORegisterForSystemPower`、`IOAllowPowerChange`、
/// `kIOMessageSystemWillSleep`、`kIOMessageCanSystemSleep`、`kIOMessageSystemHasPoweredOn`。
@MainActor
public final class SystemPowerHook {
  private static var installed: SystemPowerHook?
  private static let logger = Logger(subsystem: "com.justsaid.app", category: "SystemPowerHook")

  // IOKit/IOMessage.h 的 iokit_common_msg 宏 Swift 不导入,按头文件的值写出来。
  private static let messageCanSystemSleep: natural_t = 0xE000_0270  // kIOMessageCanSystemSleep
  private static let messageSystemWillSleep: natural_t = 0xE000_0280  // kIOMessageSystemWillSleep
  private static let messageSystemHasPoweredOn: natural_t = 0xE000_0300  // kIOMessageSystemHasPoweredOn

  private weak var appCoordinator: AppCoordinator?
  private var rootPort: io_connect_t = 0
  private var notifyPort: IONotificationPortRef?
  private var notifier: io_object_t = 0
  private var wakeObserver: NSObjectProtocol?
  private var terminateObserver: NSObjectProtocol?

  private init(appCoordinator: AppCoordinator) {
    self.appCoordinator = appCoordinator
  }

  /// App 层在启动时装一次,用界面用的同一个录制会话(`JustSaidApp.init` 可能不止跑一次,只认第一次)。
  public static func install(appCoordinator: AppCoordinator, recordingSession: RecordingSession) {
    guard installed == nil else { return }
    appCoordinator.registerRecordingSession(recordingSession)
    let hook = SystemPowerHook(appCoordinator: appCoordinator)
    hook.register()
    installed = hook
  }

  private func register() {
    let refcon = Unmanaged.passUnretained(self).toOpaque()
    rootPort = IORegisterForSystemPower(
      refcon, &notifyPort,
      { refcon, _, messageType, messageArgument in
        guard let refcon else { return }
        // 通知端口挂在主线程 run loop 上,回调就在主线程。
        let hook = Unmanaged<SystemPowerHook>.fromOpaque(refcon).takeUnretainedValue()
        let token = Int(bitPattern: messageArgument)
        MainActor.assumeIsolated { hook.handle(messageType: messageType, token: token) }
      }, &notifier)
    if rootPort == 0 || notifyPort == nil {
      Self.logger.error("IORegisterForSystemPower 失败：录音中电脑睡眠不会暂停")
    } else if let notifyPort {
      CFRunLoopAddSource(
        CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(notifyPort).takeUnretainedValue(),
        .commonModes)
    }
    wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.appCoordinator?.systemDidWake() }
    }
    terminateObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.willTerminateNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.deregister() }
    }
  }

  private func deregister() {
    if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
    wakeObserver = nil
    guard rootPort != 0 else { return }
    if let notifyPort {
      CFRunLoopRemoveSource(
        CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(notifyPort).takeUnretainedValue(),
        .commonModes)
    }
    IODeregisterForSystemPower(&notifier)
    if let notifyPort { IONotificationPortDestroy(notifyPort) }
    IOServiceClose(rootPort)
    notifyPort = nil
    rootPort = 0
  }

  private func handle(messageType: natural_t, token: Int) {
    switch messageType {
    case Self.messageCanSystemSleep:
      IOAllowPowerChange(rootPort, token)
    case Self.messageSystemWillSleep:
      let port = rootPort
      Task { @MainActor [weak self] in
        let outcome = await self?.appCoordinator?.systemWillSleep() ?? .notPaused
        IOAllowPowerChange(port, token)
        Self.logger.notice("放行睡眠 outcome=\(outcome.rawValue, privacy: .public)")
      }
    case Self.messageSystemHasPoweredOn:
      appCoordinator?.systemDidWake()
    default:
      break
    }
  }
}
