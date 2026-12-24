import JustSaidCore
import SwiftUI

/// 本机试用的本人朗读：可选麦克风、先测试看电平，再录一句。
/// 只在点「测试麦克风」或「开始录音」时开麦；同一时刻最多一个采集，换下一个前等上一个关完。
struct VoiceprintTrialEnrollmentView: View {
  private enum Phase { case idle, ready, testing, preparing, recording, saving }

  @ObservedObject var manager: LocalModelAssetManager
  let isRecording: Bool
  private let store: VoiceprintStore
  private let makeReading: @MainActor () -> VoiceprintReading
  private let makeExtractor: (@Sendable () async throws -> VoiceprintExtractor)?
  @StateObject private var devices: AudioInputDeviceMonitor
  @State private var phase = Phase.idle
  @State private var replacing = false
  @State private var choice = MicrophoneInputPreference.automatic
  @State private var reading: VoiceprintReading?
  @State private var target: MicrophoneInputTarget?
  @State private var boundDevice: MicrophoneInputDevice?
  #if DEBUG
    // 严格后台不能弹原生菜单。让合成设备走菜单同一个选择动作。
    var verificationMenu: ((@escaping @MainActor (MicrophoneInputPreference) -> Void) -> Void)?
  #endif
  @State private var engine: VoiceprintExtractor?
  @State private var job: Task<Void, Never>?
  @State private var meterTask: Task<Void, Never>?
  @State private var teardown: Task<Void, Never>?
  @State private var level: Float = 0
  @State private var seconds: Double = 0
  @State private var notice: String?

  /// 默认值即产品行为。验证可注入合成设备目录、采集器、档案库和提取器；
  /// 注入提取器时不走本机模型准备。
  init(
    manager: LocalModelAssetManager, isRecording: Bool,
    devices: @autoclosure @escaping () -> AudioInputDeviceMonitor = AudioInputDeviceMonitor(),
    store: VoiceprintStore = .shared,
    makeReading: (@MainActor () -> VoiceprintReading)? = nil,
    makeExtractor: (@Sendable () async throws -> VoiceprintExtractor)? = nil
  ) {
    self.manager = manager
    self.isRecording = isRecording
    self.store = store
    self.makeReading = makeReading ?? { VoiceprintReading(store: store) }
    self.makeExtractor = makeExtractor
    _devices = StateObject(wrappedValue: devices())
  }

  private static let prompt = "今天上午，我们一起确认了项目进度。"
  private static let minimumSeconds = 3.0
  private static let silentDeviceTimeout = Duration.seconds(5)

  /// 声纹管理把本人档案、模型是否就绪和本人的「⋯」菜单交进来。单独挂载时按未登记显示。
  var selfProfile: VoiceprintProfile?
  var modelReady = true
  var menu: AnyView?
  /// 正在录或正在登记，告诉外面的弹层：这时收起会丢掉这段录音。
  var isReading: Binding<Bool> = .constant(false)

  var body: some View {
    SettingsSheetRow(isFirst: true) {
      selfStatus
    } actions: {
      selfActions
    } below: {
      if phase != .idle {
        VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
          // 隐私与试用风险在开麦前看得到，不靠悬停；重录时说明会替换。
          Text(
            (replacing ? "成功后替换原来的声音。" : "")
              + "只在本机识别，不保存录音，不上传。试用期识别可能出错。"
          )
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
          .fixedSize(horizontal: false, vertical: true)
          inputRow
          if phase == .testing || phase == .recording {
            MicLevelBar(level: level, width: nil)
            Text(meterCaption).font(Tokens.V1.Text.meta.font)
              .foregroundStyle(Tokens.V1.Color.ink2)
              .runtimeAccessibilityIdentifier("voiceprint.meter")
          }
          if phase != .saving {
            Text(phase == .testing
              ? "试音不会登记。"
              : "计时开始就读这一句，约 4 秒。读完点「完成」。")
              .font(Tokens.V1.Text.meta.font)
              .foregroundStyle(Tokens.V1.Color.ink2)
              .fixedSize(horizontal: false, vertical: true)
            Text(Self.prompt).font(Tokens.V1.Text.body.font)
              .foregroundStyle(Tokens.V1.Color.ink)
              .fixedSize(horizontal: false, vertical: true)
          }
          actions
        }
      }
      if let notice {
        Text(notice).font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.ink2)
          .fixedSize(horizontal: false, vertical: true)
          .runtimeAccessibilityIdentifier("voiceprint.notice")
      }
    }
    .onAppear {
      devices.start()
      #if DEBUG
        verificationMenu?(select)
      #endif
    }
    .onDisappear {
      reset()
      isReading.wrappedValue = false
      devices.stop()
    }
    .onChange(of: phase == .recording || phase == .saving) { _, reading in isReading.wrappedValue = reading }
    .onChange(of: isRecording) { _, busy in
      if busy, phase != .idle { reset("会议开始，已取消。") }
    }
    .onChange(of: devices.snapshot) { _, snapshot in deviceListChanged(snapshot) }
    .onChange(of: manager.isBusy) { _, busy in
      // 模型下载、修复或删除时停掉试音；正式录音前的模型准备也会置忙，不在此打断。
      if busy, phase == .testing { back("本机模型正在处理，试音已停止。") }
    }
  }

  // MARK: - 本人一行

  /// 一行说清本人登记了没有；来源与时间在「⋯」里。
  private var selfStatus: some View {
    let state = selfProfile.flatMap(VoiceprintProfileText.state)
    return HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
      Text(selfProfile == nil ? "未登记" : (state?.text ?? "已登记"))
        .font(Tokens.V1.Text.label.font)
        .foregroundStyle(
          state?.warn == true
            ? Tokens.V1.Color.warn
            : (selfProfile?.manuallyPaused == true ? Tokens.V1.Color.ink3 : Tokens.V1.Color.ink))
      if isRecording {
        Text(ProModeSwitchState.recordingDetail)
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
          .runtimeAccessibilityIdentifier("voiceprint.recording")
      }
    }
  }

  @ViewBuilder private var selfActions: some View {
    if phase == .idle {
      Button(selfProfile == nil ? "记住我的声音" : "重新登记", action: open)
        .buttonStyle(.v1Outline)
        .fixedSize()
        .disabled(isRecording || manager.isBusy || !modelReady)
        .help(modelReady ? "" : "先在「本机模型」里下载声纹模型")
        .runtimeAccessibilityIdentifier("voiceprint.open")
    }
    if let menu { menu }
  }

  // MARK: - 麦克风

  private var inputRow: some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      Menu {
        // 菜单里 Label 的勾不渲染，沿用控制轨的文字 ✓。
        Button(mark(.automatic) + automaticLabel) { select(.automatic) }
        Divider()
        ForEach(devices.snapshot.devices) { device in
          Button(mark(.device(uid: device.uid, name: nil)) + device.name) {
            select(.device(uid: device.uid, name: device.name))
          }
        }
        if case .device(let uid, let name) = choice,
          !devices.snapshot.devices.contains(where: { $0.uid == uid }) {
          Text("✓ \(name ?? "所选麦克风")（未连接）")
        }
      } label: {
        HStack(spacing: Tokens.V1.Space.xs) {
          Text("麦克风").foregroundStyle(Tokens.V1.Color.ink2).fixedSize()
          Text(choiceLabel).lineLimit(1).truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
          Image(systemName: "chevron.down").foregroundStyle(Tokens.V1.Color.ink3)
            .accessibilityHidden(true)
        }
        .font(Tokens.V1.Text.body.font)
        .foregroundStyle(Tokens.V1.Color.ink)
        .padding(.horizontal, Tokens.V1.Space.sm)
        .frame(maxWidth: .infinity)
        .frame(height: Tokens.V1.Size.control)
        .overlay(RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm)
          .strokeBorder(Tokens.V1.Color.controlRule, lineWidth: Tokens.V1.Size.controlRuleWidth))
        .contentShape(Rectangle())
      }
      .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
      .disabled(phase == .preparing || phase == .recording || phase == .saving)
      .accessibilityLabel("麦克风，\(choiceLabel)")
      .runtimeAccessibilityIdentifier("voiceprint.microphone")
      .layoutPriority(-1)
      Button(phase == .testing ? "停止测试" : "测试麦克风", action: toggleTest)
        .buttonStyle(.v1Quiet).fixedSize()
        .disabled(phase != .ready && phase != .testing || resolvedTarget == nil
          || phase == .ready && (isRecording || manager.isBusy))
        .runtimeAccessibilityIdentifier("voiceprint.test")
    }
  }

  private func mark(_ option: MicrophoneInputPreference) -> String {
    switch (option, choice) {
    case (.automatic, .automatic): return "✓ "
    case (.device(let a, _), .device(let b, _)) where a == b: return "✓ "
    default: return ""
    }
  }

  private var defaultDevice: MicrophoneInputDevice? {
    let snapshot = devices.snapshot
    return snapshot.devices.first { $0.uid == snapshot.defaultInputUID }
  }

  private var automaticLabel: String {
    defaultDevice.map { "系统默认（\($0.name)）" } ?? "系统默认（没有可用的麦克风）"
  }

  /// 采集中显示实际绑定的那支；所选设备未连接时照实写，不悄悄换成自动。
  private var choiceLabel: String {
    if phase == .testing || phase == .recording || phase == .saving {
      guard let bound = boundDevice else { return "正在连接…" }
      return choice == .automatic ? "系统默认（\(bound.name)）" : bound.name
    }
    switch choice {
    case .automatic: return automaticLabel
    case .device(let uid, let name):
      if let device = devices.snapshot.devices.first(where: { $0.uid == uid }) { return device.name }
      return "\(name ?? "所选麦克风")（未连接）"
    }
  }

  private var resolvedTarget: MicrophoneInputTarget? {
    switch choice {
    case .automatic: return defaultDevice.map { MicrophoneInputTarget(device: $0) }
    case .device(let uid, _):
      return devices.snapshot.devices.first { $0.uid == uid }.map { MicrophoneInputTarget(device: $0) }
    }
  }

  private func select(_ next: MicrophoneInputPreference) {
    guard next != choice else { return }
    choice = next
    if phase == .testing {
      stopCapture()
      phase = .ready
    }
    notice = nil
  }

  /// 采集绑定的设备从目录里消失就取消，不让系统换到别的麦克风继续录。
  private func deviceListChanged(_ snapshot: MicrophoneInputDirectorySnapshot) {
    guard snapshot.queryFailure == nil, phase == .testing || phase == .recording,
      let bound = reading?.inputDevice ?? target?.device else { return }
    let present = snapshot.devices.contains {
      $0.isSameEndpoint(as: bound) && $0.objectID == bound.objectID
    }
    if !present { abort("麦克风已断开，请重新选择。") }
  }

  // MARK: - 电平

  private var meterCaption: String {
    guard seconds > 0 else { return "正在等麦克风…" }
    if phase == .testing { return "试音中，说几个字，音量条会跳动。" }
    let text = seconds.formatted(.number.precision(.fractionLength(1)))
    return seconds < Self.minimumSeconds ? "已录 \(text) 秒，至少 3 秒" : "已录 \(text) 秒"
  }

  @ViewBuilder private var actions: some View {
    HStack {
      switch phase {
      case .ready, .testing:
        Button("开始录音", action: startRecording).buttonStyle(.v1Primary)
          .disabled(isRecording || manager.isBusy || resolvedTarget == nil)
          .runtimeAccessibilityIdentifier("voiceprint.start")
      case .recording:
        Button("完成", action: finish).buttonStyle(.v1Primary)
          .keyboardShortcut(.defaultAction)
          .disabled(seconds < Self.minimumSeconds)
          .runtimeAccessibilityIdentifier("voiceprint.finish")
      case .preparing: Text("正在准备…")
      case .saving: Text("正在登记…")
      case .idle: EmptyView()
      }
      if phase != .saving {
        Button("取消") { reset() }.buttonStyle(.v1Quiet)
          .runtimeAccessibilityIdentifier("voiceprint.reading.cancel")
      }
    }
  }

  // MARK: - 流程

  private func open() {
    guard !isRecording else { return }
    notice = nil
    phase = .preparing
    job = Task {
      do {
        let state = try await store.snapshot()
        try Task.checkCancellation()
        replacing = state.profiles.contains(where: \.isSelf)
        phase = .ready
      } catch {
        if !Task.isCancelled { reset("本机声纹档案需要修复。") }
      }
    }
  }

  private func toggleTest() {
    if phase == .testing {
      stopCapture()
      phase = .ready
      return
    }
    guard phase == .ready, !isRecording, !manager.isBusy, let fixed = resolvedTarget else { return }
    notice = nil
    let capture = makeReading()
    launch(capture, target: fixed, as: .testing) {
      try await capture.startTest(target: fixed)
    } timeout: {
      stopCapture()
      phase = .ready
      notice = "测试已结束。"
    }
  }

  private func startRecording() {
    guard phase == .ready || phase == .testing, !isRecording, !manager.isBusy,
      let fixed = resolvedTarget else { return }
    stopCapture()
    notice = nil
    phase = .preparing
    let capture = makeReading()
    job = Task {
      let extractor: VoiceprintExtractor
      do {
        if let makeExtractor {
          extractor = try await makeExtractor()
        } else {
          let capability = LocalModelKnownIDs.voiceprint
          if manager.snapshot(forCapabilityID: capability)?.isReady != true {
            await manager.prepare(capabilityID: capability)
          }
          try Task.checkCancellation()
          guard let catalog = manager.catalog else { throw VoiceprintFailure.unavailable }
          extractor = try await Self.makeEngine(root: manager.modelsRoot, catalog: catalog)
        }
      } catch {
        if !Task.isCancelled { back("本机声纹模型不可用，请先下载或修复。") }
        return
      }
      guard !Task.isCancelled else { return }
      engine = extractor
      launch(capture, target: fixed, as: .recording) {
        try await capture.start(target: fixed)
      } timeout: {
        abort("录音超时，请重试。")
      }
    }
  }

  /// 等上一个采集关完再开，开好后每 100ms 读电平并查采集异常，到 30 秒自动收尾。
  private func launch(
    _ capture: VoiceprintReading, target fixed: MicrophoneInputTarget, as next: Phase,
    start: @escaping @MainActor () async throws -> Void, timeout: @escaping @MainActor () -> Void
  ) {
    let previous = teardown
    reading = capture
    target = fixed
    level = 0
    seconds = 0
    phase = next
    meterTask = Task {
      await previous?.value
      do {
        try Task.checkCancellation()
        try await start()
        try Task.checkCancellation()
        guard let bound = capture.inputDevice, bound.isSameEndpoint(as: fixed.device),
          bound.objectID == fixed.device.objectID else { throw VoiceprintReading.InputError.capture }
        boundDevice = bound
      } catch {
        if !Task.isCancelled, reading === capture { abort(Self.failure(error)) }
        return
      }
      let begun = ContinuousClock.now
      let deadline = begun + .seconds(VoiceprintReading.limitSeconds)
      while !Task.isCancelled, reading === capture {
        do { try capture.checkInput() } catch {
          abort(Self.failure(error))
          return
        }
        let meter = capture.meter
        level = meter.level
        seconds = meter.seconds
        // 开麦后一直没有帧：「完成」不可点，直接提示换麦，不等 30 秒。
        if seconds == 0, ContinuousClock.now - begun >= Self.silentDeviceTimeout {
          abort(Self.failure(VoiceprintReading.InputError.noInput))
          return
        }
        if ContinuousClock.now >= deadline {
          timeout()
          return
        }
        try? await Task.sleep(for: .milliseconds(100))
      }
    }
  }

  private func finish() {
    guard phase == .recording, seconds >= Self.minimumSeconds, let reading, let engine else { return }
    meterTask?.cancel()
    meterTask = nil
    phase = .saving
    job = Task {
      do {
        try await reading.finish(engine: engine)
        if !Task.isCancelled { reset(replacing ? "已换成新录的声音。" : "登记完成。") }
      } catch {
        if !Task.isCancelled { back(Self.failure(error)) }
      }
    }
  }

  /// 关掉当前采集，但留在准备页，方便换麦克风或重读。
  private func back(_ message: String) {
    stopCapture()
    phase = .ready
    notice = message
  }

  private func abort(_ message: String) { back(message) }

  /// 先同步取消，再在后台等它真正关完；下一次开麦会先等这一步。
  private func stopCapture() {
    job?.cancel()
    job = nil
    meterTask?.cancel()
    meterTask = nil
    if let reading {
      reading.cancel()
      let previous = teardown
      teardown = Task {
        await previous?.value
        await reading.stopAndWait()
      }
    }
    reading = nil
    target = nil
    boundDevice = nil
    engine = nil
    level = 0
    seconds = 0
  }

  private func reset(_ message: String? = nil) {
    stopCapture()
    choice = .automatic
    phase = .idle
    notice = message
  }

  private static func failure(_ error: Error) -> String {
    if let error = error as? AudioCaptureError {
      switch error {
      case .microphonePermissionDenied: return "请在系统设置里允许 JustSaid 使用麦克风。"
      case .microphonePermissionRestricted: return "麦克风被系统限制，无法录音。"
      case .microphoneUnavailable: return "这支麦克风用不了，请换一支再试。"
      default: return "无法打开麦克风，请重试。"
      }
    }
    if let error = error as? VoiceprintReading.InputError {
      switch error {
      case .noInput: return "没收到这支麦克风的声音，请换一支再试。"
      case .conversion: return "这支麦克风的格式不支持，请换一支。"
      case .capture: return "录音中断，请重试。"
      case .timeout: return "录音太长，请只读这一句。"
      }
    }
    if let error = error as? VoiceprintFailure {
      switch error {
      case .tooShort: return "读得太短，请完整读完这一句。"
      case .noSpeech: return "没听到说话声，请靠近麦克风再读。"
      case .clipped: return "声音太大，请离麦克风远一点或调低输入音量。"
      case .excessSilence: return "停顿太多。计时一开始就读，不用等音量条，读完马上点「完成」。"
      case .inconsistent: return "前后声音差异较大，请保持距离，匀速再读一次。"
      case .referenceOverlap: return "这次录音没通过检查，请再读一次。"
      case .modelIntegrityFailed: return "本机声纹模型需要修复。"
      case .unavailable: return "这次没能登记，请再读一次。"
      }
    }
    if let error = error as? VoiceprintStore.Error {
      switch error {
      case .invalid: return "没有保存：本机声纹档案需要修复。"
      case .stale: return "没有保存：声音档案刚有变化，请重试。"
      case .insufficient: return "没有录到足够的声音，请重读一次。"
      }
    }
    return "没有保存，请重试。"
  }

  @concurrent private static func makeEngine(root: URL, catalog: LocalModelAssetCatalog) async throws
    -> VoiceprintExtractor
  {
    try VoiceprintExtractor(modelsRoot: root, catalog: catalog)
  }
}
