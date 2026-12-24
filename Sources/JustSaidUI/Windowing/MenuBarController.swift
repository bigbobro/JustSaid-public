import AppKit
import Carbon
import Combine
import JustSaidCore
import SwiftUI

/// 菜单栏常驻入口(拍板 T11):
/// - 左键点击 = 回到/唤起主窗口(录制中亦然);
/// - 右键 / Control 点击 = 菜单:开始记录(录制中变为状态行 +「标记重点」+「暂停记录」+「结束会议」)、
///   打开 JustSaid、会议库、设置…、退出(项序见 design-system README「菜单栏图标」);
/// - 未在录制时可直接从菜单栏开录,不必先打开主窗;
/// - 图标为单色模板图(纯黑 + 透明),由系统按浅/深色自动反转;录制中叠加一枚同色实心点表示状态,
///   整场暂停中这枚点换成同尺寸的暂停字形(模板图只能单色,不画琥珀)。
///
/// 2026-07-29 实测后去掉了「查看笔记」:笔记是会中在右栏写的东西,菜单栏直接甩一个
/// .md 文件出来既不是产品形态、也不该作为独立入口;它现在是会议详情页的一个页签。
/// 「查看历史会议」也不再打开 Finder,改为唤起应用内会议库;2026-12-16 改名「会议库」,跟图标轨同名。
@MainActor
public final class MenuBarController: NSObject {
  private var statusItem: NSStatusItem?
  private var cancellables: Set<AnyCancellable> = []
  private var markFlashTask: Task<Void, Never>?

  private let recordingSession: RecordingSession
  private let onStartMeeting: @MainActor () -> Void
  private let onEndMeeting: @MainActor () -> Void
  /// 录制中菜单的「标记重点」(G9/F-C7,08-15):与右栏补充记录区同一入口
  /// (`NotesController.beginMark`),由 AppCoordinator 路由到主窗注册来的 handler。
  private let onMarkNote: @MainActor () -> Void
  private let onActivateMainWindow: @MainActor () -> Void
  private let onOpenLibrary: @MainActor (URL?) -> Void
  /// 右键「暂停记录」/「继续记录」(manual-pause 方案 C),排在「结束会议」之前。
  private let onToggleRecordingPause: @MainActor () -> Void
  private let onOpenSettings: @MainActor () -> Void
  /// 「标记重点」右侧显示的全局热键;停用或注册失败时为 nil,不显示(见 `shownHotkey`)。
  private let markHotkey: @MainActor () -> MarkHotkeyChord?

  public init(
    recordingSession: RecordingSession,
    onStartMeeting: @escaping @MainActor () -> Void,
    onEndMeeting: @escaping @MainActor () -> Void,
    onMarkNote: @escaping @MainActor () -> Void,
    onActivateMainWindow: @escaping @MainActor () -> Void,
    onOpenLibrary: @escaping @MainActor (URL?) -> Void,
    onToggleRecordingPause: @escaping @MainActor () -> Void = {},
    onOpenSettings: @escaping @MainActor () -> Void = {},
    markHotkey: @escaping @MainActor () -> MarkHotkeyChord? = { nil }
  ) {
    self.recordingSession = recordingSession
    self.onStartMeeting = onStartMeeting
    self.onEndMeeting = onEndMeeting
    self.onMarkNote = onMarkNote
    self.onActivateMainWindow = onActivateMainWindow
    self.onOpenLibrary = onOpenLibrary
    self.onToggleRecordingPause = onToggleRecordingPause
    self.onOpenSettings = onOpenSettings
    self.markHotkey = markHotkey
    super.init()
  }

  public func install() {
    guard statusItem == nil else { return }
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    item.button?.target = self
    item.button?.action = #selector(handleClick(_:))
    item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
    statusItem = item
    observeRecordingSession()
  }

  /// 相位、整场暂停、录音有没有存上一变就重画图标。验证程序不装状态栏项,直接调它再读 `iconState`。
  func observeRecordingSession() {
    cancellables.removeAll()
    refreshIcon()
    recordingSession.$phase
      .combineLatest(recordingSession.$sleepPause, recordingSession.$saveFailure)
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in
        self?.refreshIcon()
      }
      .store(in: &cancellables)
  }

  // MARK: - 图标

  /// 图标此刻画的状态:空闲、在录、整场暂停、两路都没存上。
  enum IconState: Equatable {
    case idle
    case recording
    case paused(tooltip: String)
    case stopped(tooltip: String)
  }

  private(set) var iconState: IconState = .idle

  private var isRecording: Bool {
    recordingSession.phase == .recording || recordingSession.phase == .starting
  }

  private var currentIconState: IconState {
    if recordingSession.phase == .recording, let pause = recordingSession.sleepPause {
      return .paused(tooltip: "JustSaid · \(pause.surfaceTitle)")
    }
    if recordingSession.phase == .recording, let failure = recordingSession.saveFailure,
      failure.stoppedAt != nil
    {
      return .stopped(tooltip: "JustSaid · \(failure.noticeText)")
    }
    return isRecording ? .recording : .idle
  }

  private func refreshIcon() {
    let state = currentIconState
    iconState = state
    guard let button = statusItem?.button else { return }
    button.image = Self.makeTemplateImage(state: state, marked: false)
    button.image?.isTemplate = true
    switch state {
    case .idle: button.toolTip = "JustSaid"
    case .recording: button.toolTip = "JustSaid · 录制中"
    case .paused(let tooltip), .stopped(let tooltip): button.toolTip = tooltip
    }
  }

  /// 主窗不在前台、悬浮窗也不在场时的标记回执:只改菜单栏图标,不激活任何窗口。
  func flashMarkConfirmation() {
    flashActionConfirmation(tooltip: "JustSaid · 已标记")
  }

  /// 闲聊/暂停全局热键的开/关回执:同款打勾闪,不激活任何窗口。
  func flashActionConfirmation(tooltip: String) {
    guard let button = statusItem?.button else { return }
    markFlashTask?.cancel()
    button.image = Self.makeTemplateImage(state: currentIconState, marked: true)
    button.image?.isTemplate = true
    button.toolTip = tooltip
    markFlashTask = Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(1_200))
      guard !Task.isCancelled else { return }
      self.refreshIcon()
    }
  }

  /// 声波 + 结论线的单色剪影(与应用图标同一形状语言);录制中在右上叠一枚实心点,
  /// 整场暂停中同一位置、同一尺寸画两道竖杠的暂停字形,两路都没存上时画感叹号。
  static func makeTemplateImage(state: IconState, marked: Bool) -> NSImage {
    let size = NSSize(width: 20, height: 18)
    // AppKit 头文件写明 drawingHandler 可能在任何线程、任何时候调用(NSImage.h)。显式 @Sendable,
    // 不继承本类的主 actor 隔离，否则 Swift 6 会在入口插主线程检查；闭包只用捕获的值画图。
    let image = NSImage(size: size, flipped: false) { @Sendable _ in
      NSColor.black.setFill()
      if marked {
        let check = NSBezierPath()
        check.lineWidth = 2.4
        check.lineCapStyle = .round
        check.lineJoinStyle = .round
        check.move(to: NSPoint(x: 3, y: 9))
        check.line(to: NSPoint(x: 8, y: 4))
        check.line(to: NSPoint(x: 17, y: 15))
        NSColor.black.setStroke()
        check.stroke()
        return true
      }
      let bars: [(CGFloat, CGFloat, CGFloat)] = [
        (1.5, 5.5, 5.0),
        (5.0, 3.5, 9.0),
        (8.5, 2.0, 12.0),
        (12.0, 4.0, 8.0),
        (15.5, 6.0, 4.5),
      ]
      NSColor.black.setFill()
      for (x, y, height) in bars {
        NSBezierPath(
          roundedRect: NSRect(x: x, y: y, width: 2.0, height: height),
          xRadius: 1.0,
          yRadius: 1.0
        ).fill()
      }
      NSBezierPath(
        roundedRect: NSRect(x: 1.5, y: 1.0, width: 16.0, height: 2.0),
        xRadius: 1.0,
        yRadius: 1.0
      ).fill()
      switch state {
      case .idle:
        break
      case .recording:
        NSBezierPath(ovalIn: NSRect(x: 15.0, y: 13.0, width: 4.5, height: 4.5)).fill()
      case .paused:
        for x in [15.0, 17.9] {
          NSBezierPath(
            roundedRect: NSRect(x: x, y: 13.0, width: 1.6, height: 4.5), xRadius: 0.5, yRadius: 0.5
          ).fill()
        }
      case .stopped:
        NSBezierPath(
          roundedRect: NSRect(x: 16.45, y: 14.7, width: 1.6, height: 3.1), xRadius: 0.5, yRadius: 0.5
        ).fill()
        NSBezierPath(ovalIn: NSRect(x: 16.35, y: 12.6, width: 1.8, height: 1.8)).fill()
      }
      return true
    }
    image.isTemplate = true
    return image
  }

  // MARK: - 点击

  @objc private func handleClick(_ sender: NSStatusBarButton) {
    let event = NSApp.currentEvent
    let isSecondary =
      event?.type == .rightMouseUp
      || (event?.modifierFlags.contains(.control) ?? false)
    if isSecondary {
      presentMenu()
    } else {
      onActivateMainWindow()
    }
  }

  private func presentMenu() {
    statusItem?.menu = makeMenu()
    statusItem?.button?.performClick(nil)
    statusItem?.menu = nil
  }

  func makeMenu() -> NSMenu {
    let menu = NSMenu()

    if isRecording {
      let isPaused = recordingSession.phase == .recording && recordingSession.sleepPause != nil
      // 状态行(D-21):录制中第一眼知道在录哪场、是否暂停。没有动作,不可点。
      let status = NSMenuItem(title: statusLine(isPaused: isPaused), action: nil, keyEquivalent: "")
      status.isEnabled = false
      menu.addItem(status)
      menu.addItem(.separator())

      // 「标记重点」(G9):会中最高频动作进菜单栏——主窗被共享屏幕盖住时
      // 不再需要先把主窗翻出来。放在「结束会议」之前,与右栏同一入口语义。
      let mark = NSMenuItem(
        title: "标记重点",
        action: #selector(markNote),
        keyEquivalent: ""
      )
      mark.target = self
      showHotkey(markHotkey(), on: mark)
      menu.addItem(mark)
      menu.addItem(.separator())

      // 暂停整场(不设快捷键);暂停中读「继续记录」。只在录音相位可用,开会、收尾那几秒不可点。
      let pause = NSMenuItem(
        title: isPaused ? "继续记录" : "暂停记录",
        action: recordingSession.phase == .recording ? #selector(toggleRecordingPause) : nil,
        keyEquivalent: ""
      )
      pause.target = self
      menu.addItem(pause)

      let end = NSMenuItem(
        title: "结束会议",
        action: #selector(endMeeting),
        keyEquivalent: ""
      )
      end.target = self
      menu.addItem(end)
    } else {
      let start = NSMenuItem(
        title: "开始记录",
        action: #selector(startMeeting),
        keyEquivalent: ""
      )
      start.target = self
      menu.addItem(start)
    }

    menu.addItem(.separator())

    for (title, action) in [
      ("打开 JustSaid", #selector(openMainWindow)),
      ("会议库", #selector(openHistory)),
      ("设置…", #selector(openSettings)),
    ] {
      let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
      item.target = self
      menu.addItem(item)
    }
    menu.addItem(.separator())

    let quit = NSMenuItem(title: "退出 JustSaid", action: #selector(quit), keyEquivalent: "")
    quit.target = self
    menu.addItem(quit)

    return menu
  }

  /// 「正在记录 · 〈会名〉 · 14:05 开始」;整场暂停中「已暂停 · 〈会名〉」。开会那几秒会名或开始时间
  /// 还没有,缺哪段就不写哪段。
  private func statusLine(isPaused: Bool) -> String {
    let title = recordingSession.currentTitle.flatMap { $0.isEmpty ? nil : $0 }
    let started = isPaused ? nil : recordingSession.startedAt.map { "\(ChineseDateText.time($0)) 开始" }
    return ([isPaused ? "已暂停" : "正在记录", title, started] as [String?])
      .compactMap { $0 }
      .joined(separator: " · ")
  }

  /// 菜单里只显示按了真能用的热键:停用的不显示;注册失败的(被别的应用占用等,设置里写着未生效)
  /// 也不显示,免得照着菜单按下去什么都不发生。
  static func shownHotkey(_ chord: MarkHotkeyChord, registrationFailed: Bool) -> MarkHotkeyChord? {
    chord.isEnabled && !registrationFailed ? chord : nil
  }

  /// 在系统菜单自带的快捷键位置显示全局热键。菜单只在弹出那一下挂在状态栏项上,
  /// 这个 keyEquivalent 不会变成常驻快捷键;按下时 Carbon 热键先吞键,走的仍是同一个入口。
  /// 热键标签自己也认不出的键(标签写成 KeyNN 的)不显示。
  private func showHotkey(_ chord: MarkHotkeyChord?, on item: NSMenuItem) {
    guard let chord, let key = Self.keyEquivalent(keyCode: chord.keyCode) else {
      return
    }
    var modifiers: NSEvent.ModifierFlags = []
    if chord.carbonModifiers & UInt32(cmdKey) != 0 { modifiers.insert(.command) }
    if chord.carbonModifiers & UInt32(optionKey) != 0 { modifiers.insert(.option) }
    if chord.carbonModifiers & UInt32(controlKey) != 0 { modifiers.insert(.control) }
    if chord.carbonModifiers & UInt32(shiftKey) != 0 { modifiers.insert(.shift) }
    item.keyEquivalent = key
    item.keyEquivalentModifierMask = modifiers
  }

  private static func keyEquivalent(keyCode: UInt32) -> String? {
    if let special = specialKeys[keyCode] { return special }
    // 字母、数字、标点:热键标签只写一个字符,小写才不会被菜单读成多按一个 Shift。
    let name = MarkHotkeyChord.label(keyCode: keyCode, modifiers: 0)
    return name.count == 1 ? name.lowercased() : nil
  }

  private static let specialKeys: [UInt32: String] = {
    var keys: [UInt32: String] = [
      UInt32(kVK_Space): " ",
      UInt32(kVK_Return): "\r",
      UInt32(kVK_ANSI_KeypadEnter): "\u{3}",
      UInt32(kVK_Tab): "\t",
      UInt32(kVK_Delete): "\u{8}",
      UInt32(kVK_ForwardDelete): "\u{7f}",
      UInt32(kVK_Escape): "\u{1b}",
    ]
    let functionKeys: [(Int, Int)] = [
      (kVK_LeftArrow, NSLeftArrowFunctionKey), (kVK_RightArrow, NSRightArrowFunctionKey),
      (kVK_DownArrow, NSDownArrowFunctionKey), (kVK_UpArrow, NSUpArrowFunctionKey),
      (kVK_Home, NSHomeFunctionKey), (kVK_End, NSEndFunctionKey),
      (kVK_PageUp, NSPageUpFunctionKey), (kVK_PageDown, NSPageDownFunctionKey),
      (kVK_F1, NSF1FunctionKey), (kVK_F2, NSF2FunctionKey), (kVK_F3, NSF3FunctionKey),
      (kVK_F4, NSF4FunctionKey), (kVK_F5, NSF5FunctionKey), (kVK_F6, NSF6FunctionKey),
      (kVK_F7, NSF7FunctionKey), (kVK_F8, NSF8FunctionKey), (kVK_F9, NSF9FunctionKey),
      (kVK_F10, NSF10FunctionKey), (kVK_F11, NSF11FunctionKey), (kVK_F12, NSF12FunctionKey),
    ]
    for (keyCode, function) in functionKeys {
      keys[UInt32(keyCode)] = UnicodeScalar(function).map { String(Character($0)) }
    }
    return keys
  }()

  // MARK: - 菜单动作

  @objc private func startMeeting() {
    onStartMeeting()
  }

  @objc private func endMeeting() {
    onEndMeeting()
  }

  @objc private func toggleRecordingPause() {
    onToggleRecordingPause()
  }

  @objc private func markNote() {
    onMarkNote()
  }

  @objc private func openMainWindow() {
    onActivateMainWindow()
  }

  @objc private func openSettings() {
    onOpenSettings()
  }

  @objc private func openHistory() {
    onOpenLibrary(recordingSession.currentMeetingDirectory)
  }

  @objc private func quit() {
    NSApp.terminate(nil)
  }
}
