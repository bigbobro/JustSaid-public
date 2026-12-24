import JustSaidCore
import SwiftUI

/// 声纹管理用到的全部外部依赖。生产只在打开入口时用 `.shared` 构造；
/// 验证整份替换成隔离库与合成设备，不先碰 `.shared` 再覆盖。
struct VoiceprintTrialDependencies {
  var store: VoiceprintStore
  var meetings: MeetingStore? = nil
  var devices: @MainActor () -> AudioInputDeviceMonitor = { AudioInputDeviceMonitor() }
  var makeReading: (@MainActor () -> VoiceprintReading)? = nil
  var makeExtractor: (@Sendable () async throws -> VoiceprintExtractor)? = nil
  #if DEBUG
    var verificationMenu: ((@escaping @MainActor (MicrophoneInputPreference) -> Void) -> Void)? = nil
    /// 严格后台弹不出原生菜单和确认框：把同一组按钮平铺在行内，文字与 ID 不变。
    var inlineActions = false
    /// 覆盖声纹模型的安装状态，只影响提示与登记入口是否可用。
    var modelSnapshot: LocalModelCapabilitySnapshot? = nil
  #endif
}

/// 档案的状态与按需信息。本人行和熟人行共用一套说法。
enum VoiceprintProfileText {
  static func time(_ date: Date) -> String {
    date.formatted(.dateTime.month(.defaultDigits).day().hour().minute())
  }

  /// 来源与时间不常驻在行上，只在「⋯」菜单顶部按需看。
  static func detail(_ profile: VoiceprintProfile) -> String {
    let source =
      profile.meetings.contains { $0.track == .reading } ? "朗读登记" : "\(profile.meetings.count) 场会议"
    return "\(source) · 最后登记 \(time(profile.registered))"
  }

  /// 没有特别状态时返回 nil（启用中不写「已启用」）。
  static func state(_ profile: VoiceprintProfile) -> (text: String, warn: Bool)? {
    if profile.deletionPending { return ("删除未完成", true) }
    if !profile.sufficient { return ("需要补录", true) }
    if profile.manuallyPaused { return ("已暂停", false) }
    return nil
  }

  static func source(_ meeting: VoiceprintMeeting) -> String {
    meeting.track == .reading ? "朗读 \(time(meeting.date))" : time(meeting.date)
  }
}

/// 面板内的称呼：昵称唯一时就是昵称；重名时按建档先后加序号「陈晨 1」「陈晨 2」，
/// 同一分钟建的也分得开。加序号后若和别人的真实昵称撞上（如真有人叫「陈晨 1」），
/// 再按同样规则续加，直到所有最终称呼互不相同。旧库里昵称就是「我」的熟人显示为
/// 「我（熟人）」，不和本人混。只影响这个面板，档案、`displayNames` 与会议里的显示不变；
/// 操作一律按档案 ID。
struct VoiceprintPanelName {
  let title: String
  /// 只有重名且建档时间在组内唯一时才有：帮你认出是哪一位。
  let distinction: String?

  static let selfLabel = TranscriptSpeakerNaming.selfSpeakerLabel

  /// 熟人昵称不能用本人的保留称呼。
  static func isReserved(_ nickname: String) -> Bool {
    nickname.trimmingCharacters(in: .whitespacesAndNewlines) == selfLabel
  }

  static func make(_ profiles: [VoiceprintProfile]) -> [UUID: VoiceprintPanelName] {
    let others = profiles.filter { !$0.isSelf }
    func ordered(_ group: [VoiceprintProfile]) -> [VoiceprintProfile] {
      group.sorted {
        $0.created == $1.created ? $0.id.uuidString < $1.id.uuidString : $0.created < $1.created
      }
    }
    var titles = Dictionary(uniqueKeysWithValues: others.map {
      ($0.id, isReserved($0.nickname) ? "\(selfLabel)（熟人）" : $0.nickname)
    })
    // 本人永远占着「我」；熟人的称呼与它、与彼此都不能相同。
    for _ in 0..<8 {
      let groups = Dictionary(grouping: others, by: { titles[$0.id] ?? "" })
        .filter { $0.value.count > 1 || $0.key == selfLabel }
      if groups.isEmpty { break }
      for (title, group) in groups {
        for (index, profile) in ordered(group).enumerated() {
          titles[profile.id] = "\(title) \(index + 1)"
        }
      }
    }
    var result: [UUID: VoiceprintPanelName] = [:]
    for group in Dictionary(grouping: others, by: \.nickname).values {
      // 建档时间只在同昵称组内独一无二时才有区分作用；同分钟的不显示，靠序号分开，
      // 来源与时间仍在「⋯」菜单顶部。
      let times = group.map { VoiceprintProfileText.time($0.created) }
      for (index, profile) in group.enumerated() {
        let time = times[index]
        let distinct = group.count > 1 && times.filter { $0 == time }.count == 1
        result[profile.id] = Self(
          title: titles[profile.id] ?? profile.nickname,
          distinction: distinct ? "建于 \(time)" : nil)
      }
    }
    return result
  }
}

// MARK: - 两个浮层的唯一构造

/// 产品里的「管理…」与验证都从这里拿浮层，构造与尺寸一致。
enum TrialSettingsSheets {
  @MainActor static func voiceprint(
    manager: LocalModelAssetManager, isRecording: Bool,
    dependencies: VoiceprintTrialDependencies, onDone: @escaping () -> Void
  ) -> some View {
    VoiceprintTrialSheet(
      manager: manager, isRecording: isRecording, dependencies: dependencies, onDone: onDone)
  }

  @MainActor static func models(card: LocalModelsSettingsCard, onDone: @escaping () -> Void)
    -> some View
  {
    SettingsSheetShell("本机模型", done: .manage, onDone: onDone) { card }
  }
}

/// 正在录登记的声音时，「关闭」点不动，回车归登记的「完成」；要放弃点「取消」。
private struct VoiceprintTrialSheet: View {
  @ObservedObject var manager: LocalModelAssetManager
  let isRecording: Bool
  let dependencies: VoiceprintTrialDependencies
  let onDone: () -> Void
  @State private var isReading = false

  var body: some View {
    SettingsSheetShell("声纹管理", done: .manage, isHeld: isReading, onDone: onDone) {
      VoiceprintTrialManagementPanel(
        manager: manager, isRecording: isRecording, dependencies: dependencies, isReading: $isReading)
    }
  }
}

// MARK: - 设置入口

/// 设置 › 模型与服务 › 会中速记，「本机模型」下一行。
struct VoiceprintSettingsRow: View {
  @ObservedObject var manager: LocalModelAssetManager
  let isRecording: Bool
  #if DEBUG
    var verificationDependencies: VoiceprintTrialDependencies?
  #endif
  @State private var isManaging = false
  @State private var summary = "检查中"

  var body: some View {
    SettingsFormRow("声纹管理", labelDetail: summary) {
      Button("管理…") { isManaging = true }
        .buttonStyle(.v1Outline)
        .runtimeAccessibilityIdentifier("settings.voiceprint.manage")
    }
    .runtimeAccessibilityIdentifier("settings.voiceprint")
    .task {
      let store = dependencies.store
      let changes = NotificationCenter.default.notifications(named: VoiceprintStore.didChange)
      await refresh(store)
      for await _ in changes { await refresh(store) }
    }
    .sheet(isPresented: $isManaging) {
      TrialSettingsSheets.voiceprint(
        manager: manager, isRecording: isRecording, dependencies: dependencies,
        onDone: { isManaging = false })
    }
  }

  private var dependencies: VoiceprintTrialDependencies {
    #if DEBUG
      if let verificationDependencies { return verificationDependencies }
    #endif
    return VoiceprintTrialDependencies(store: .shared)
  }

  private func refresh(_ store: VoiceprintStore) async {
    guard let snapshot = try? await store.snapshot() else {
      summary = "需要修复"
      return
    }
    let me = snapshot.profiles.contains(where: \.isSelf) ? "我已登记" : "我未登记"
    let others = snapshot.profiles.count(where: { !$0.isSelf })
    summary = others == 0 ? me : "\(me) · 熟人 \(others) 位"
  }
}

// MARK: - 面板

/// 本人置顶，熟人按人一行。低频与破坏性操作在每行的「⋯」里；
/// 「全部清空」单独放在最底，作用于整个档案库，不受搜索影响。
struct VoiceprintTrialManagementPanel: View {
  @ObservedObject var manager: LocalModelAssetManager
  let isRecording: Bool
  let dependencies: VoiceprintTrialDependencies
  @Binding var isReading: Bool
  @State private var profiles = [VoiceprintProfile]()
  @State private var loaded = false
  @State private var damaged = false
  @State private var removal: VoiceprintProfile?
  @State private var clear = false
  @State private var busy = false
  @State private var notice: String?
  @State private var query = ""
  @State private var renaming: UUID?
  @State private var draft = ""
  @State private var hoveredRow: UUID?
  @FocusState private var focusedMenu: UUID?
  /// 查找期间面板不比开始查找时矮，结果变少也不跳高、不丢焦点。
  @State private var height: CGFloat = 0
  @State private var searchFloor: CGFloat?

  private var store: VoiceprintStore { dependencies.store }
  private var me: VoiceprintProfile? { profiles.first(where: \.isSelf) }
  private var others: [VoiceprintProfile] { profiles.filter { !$0.isSelf } }

  private var names: [UUID: VoiceprintPanelName] { VoiceprintPanelName.make(profiles) }

  private func label(_ profile: VoiceprintProfile) -> String {
    profile.isSelf ? "我" : (names[profile.id]?.title ?? profile.nickname)
  }

  private var matches: [VoiceprintProfile] {
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !needle.isEmpty else { return others }
    return others.filter { label($0).localizedCaseInsensitiveContains(needle) }
  }

  private var modelSnapshot: LocalModelCapabilitySnapshot? {
    #if DEBUG
      if let injected = dependencies.modelSnapshot { return injected }
    #endif
    return manager.snapshot(forCapabilityID: LocalModelKnownIDs.voiceprint)
  }

  private var modelReady: Bool { modelSnapshot?.isReady == true }

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.lg) {
      if !modelReady, modelSnapshot != nil, modelSnapshot?.status != .checking {
        SettingsFormNote(
          "声纹模型未就绪。到「本机模型 › 管理…」下载后才能登记和识别，\n已有档案仍可管理。",
          tone: .warn
        )
        .runtimeAccessibilityIdentifier("voiceprint.model-missing")
      }
      if !loaded {
        Text("正在读取…").font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.ink3)
      } else if damaged {
        VoiceprintRepairPrompt { clear = true }
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.warn)
      } else {
        SettingsFormGroup("本人") {
          enrollment
        }
        SettingsFormGroup("熟人") {
          acquaintanceList
        } accessory: {
          if others.count > 1 { searchField }
        }
      }
      inlineConfirmation
      if let notice {
        Text(notice).font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.warn)
          .runtimeAccessibilityIdentifier("voiceprint.management.notice")
      }
      // 库读不出时，修复提示里已有一个清空入口，不再重复。
      if !profiles.isEmpty, !damaged {
        HStack {
          Button("全部清空…") { clear = true }
            .buttonStyle(.v1DestructiveText)
            // 无框文字的字和名单左缘对齐。
            .padding(.leading, -Tokens.V1.Space.sm)
            .help("忘记所有已登记的声音，包括你自己")
            .runtimeAccessibilityIdentifier("voiceprint.clear")
          Spacer(minLength: .zero)
        }
      }
    }
    .disabled(busy)
    .frame(minHeight: searchFloor, alignment: .top)
    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
    .task {
      let changes = NotificationCenter.default.notifications(named: VoiceprintStore.didChange)
      await refresh()
      for await _ in changes { await refresh() }
    }
    .confirmationDialog(
      removalTitle,
      isPresented: isConfirmingRemoval,
      titleVisibility: .visible
    ) {
      removalButtons
    } message: {
      Text(removalMessage)
    }
    .escapeDismissesDialog(isConfirmingRemoval)
  }

  // MARK: 本人

  private var enrollment: some View {
    var view = VoiceprintTrialEnrollmentView(
      manager: manager, isRecording: isRecording, devices: dependencies.devices(),
      store: store, makeReading: dependencies.makeReading,
      makeExtractor: dependencies.makeExtractor)
    view.selfProfile = me
    view.modelReady = modelReady
    view.isReading = $isReading
    view.menu = me.map { AnyView(actions(for: $0)) }
    #if DEBUG
      view.verificationMenu = dependencies.verificationMenu
    #endif
    return view.runtimeAccessibilityIdentifier("voiceprint.self")
  }

  // MARK: 熟人

  @ViewBuilder private var acquaintanceList: some View {
    if others.isEmpty {
      Text("还没有熟人。在会议的人物核对里勾选「记住此人的声音」即可加入。")
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.ink3)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, Tokens.V1.Space.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .runtimeAccessibilityIdentifier("voiceprint.empty")
    } else if matches.isEmpty {
      Text("没有昵称包含「\(query)」的熟人。")
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.ink3)
        .padding(.vertical, Tokens.V1.Space.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .runtimeAccessibilityIdentifier("voiceprint.search.empty")
    } else {
      ForEach(Array(matches.enumerated()), id: \.element.id) { index, profile in
        personRow(profile, isFirst: index == 0)
      }
    }
  }

  /// 第一次输入时，在结果变少之前记下面板高度作为下限；清空才收回。
  /// 不靠 onChange 与几何回调的先后顺序。
  private var searchText: Binding<String> {
    Binding(
      get: { query },
      set: { next in
        if next.isEmpty {
          searchFloor = nil
        } else if query.isEmpty, searchFloor == nil {
          searchFloor = height
        }
        query = next
      })
  }

  private var searchField: some View {
    HStack(spacing: Tokens.V1.Space.s2xs) {
      V1TextField(placeholder: "查找昵称", text: searchText, size: .compact, identifier: "voiceprint.search")
        .frame(width: Tokens.V1.Size.settingsModelField)
      if !query.isEmpty {
        Button {
          searchText.wrappedValue = ""
        } label: {
          Image(systemName: "xmark.circle.fill").foregroundStyle(Tokens.V1.Color.ink3)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("清除查找")
        .runtimeAccessibilityIdentifier("voiceprint.search.clear")
      }
    }
  }

  private func personRow(_ profile: VoiceprintProfile, isFirst: Bool) -> some View {
    let name = label(profile)
    let distinction = names[profile.id]?.distinction
    let state = VoiceprintProfileText.state(profile)
    return SettingsSheetRow(isFirst: isFirst) {
      if renaming == profile.id {
        V1TextField(
          placeholder: "昵称", text: $draft, size: .compact, focusRequested: true,
          identifier: "voiceprint.rename.field", onCommit: { commitRename(profile) }
        )
        .onExitCommand { renaming = nil }
      } else {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
          Text(name)
            .font(Tokens.V1.Text.label.font)
            .foregroundStyle(profile.enabled ? Tokens.V1.Color.ink : Tokens.V1.Color.ink3)
            .lineLimit(1)
            .truncationMode(.middle)
          if let state {
            Text(state.text)
              .font(Tokens.V1.Text.meta.font)
              .foregroundStyle(state.warn ? Tokens.V1.Color.warn : Tokens.V1.Color.ink3)
              .fixedSize()
          }
        }
      }
      // 只有重名才多这一行，别的来源、时间在「⋯」里。
      if let distinction, renaming != profile.id {
        Text(distinction)
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
          .lineLimit(1)
      }
    } actions: {
      actions(for: profile)
    } below: {
      EmptyView()
    }
    .contentShape(Rectangle())
    .onHover { hovering in
      if hovering {
        hoveredRow = profile.id
      } else if hoveredRow == profile.id {
        hoveredRow = nil
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(name)
    .runtimeAccessibilityIdentifier("voiceprint.profile.\(profile.id)", probeLabel: name)
  }

  // MARK: 每人的次级操作

  /// 正式布局是「⋯」菜单；验证模式把同一组按钮平铺。
  @ViewBuilder private func actions(for profile: VoiceprintProfile) -> some View {
    #if DEBUG
      if dependencies.inlineActions {
        HStack(spacing: Tokens.V1.Space.xs) { menuItems(profile) }
          .buttonStyle(.v1Quiet).fixedSize()
      } else {
        actionMenu(profile)
      }
    #else
      actionMenu(profile)
    #endif
  }

  /// 熟人的「⋯」平时藏着，悬停、键盘走到或改名时出现；本人的和要处理的一直在。
  private func showsMenu(_ profile: VoiceprintProfile) -> Bool {
    profile.isSelf || VoiceprintProfileText.state(profile)?.warn == true
      || hoveredRow == profile.id || focusedMenu == profile.id || renaming == profile.id
  }

  /// 「⋯」不画外框，热区是一枚 `control-h` 见方，可 Tab 聚焦、空格打开。
  private func actionMenu(_ profile: VoiceprintProfile) -> some View {
    let name = label(profile)
    return Menu {
      Section(VoiceprintProfileText.detail(profile)) { menuItems(profile) }
    } label: {
      // 只把字形画成透明。整颗按钮透明度为 0 时 Tab 会跳过它，读屏也找不到。
      Image(systemName: "ellipsis")
        .foregroundStyle(showsMenu(profile) ? AnyShapeStyle(.control(Tokens.V1.Color.ink2)) : AnyShapeStyle(.clear))
        .frame(width: Tokens.V1.Size.control, height: Tokens.V1.Size.control)
        .contentShape(Rectangle())
    }
    .menuStyle(.button).menuIndicator(.hidden)
    .buttonStyle(.v1Icon)
    .fixedSize()
    .focused($focusedMenu, equals: profile.id)
    .accessibilityLabel("\(name)的声音选项")
    .runtimeAccessibilityIdentifier("voiceprint.menu.\(profile.id)")
  }

  @ViewBuilder private func menuItems(_ profile: VoiceprintProfile) -> some View {
    Button(profile.enabled ? "暂停识别" : "恢复识别") {
      perform { try await store.edit(profile.id, .enabled(!profile.enabled)) }
    }
    .disabled(profile.deletionPending)
    .runtimeAccessibilityIdentifier("voiceprint.enabled.\(profile.id)")
    if !profile.isSelf {
      Button("改昵称") {
        draft = profile.nickname
        renaming = profile.id
      }
      .disabled(profile.deletionPending)
      .runtimeAccessibilityIdentifier("voiceprint.rename.\(profile.id)")
    }
    if !profile.meetings.isEmpty {
      Menu("移除来源") {
        ForEach(profile.meetings, id: \.meetingID) { meeting in
          Button(VoiceprintProfileText.source(meeting)) {
            perform { try await store.edit(profile.id, .removeMeeting(meeting.meetingID)) }
          }
        }
      }
      .disabled(profile.deletionPending)
    }
    Divider()
    Button(profile.deletionPending ? "重试删除" : "忘记…", role: .destructive) { removal = profile }
      .runtimeAccessibilityIdentifier("voiceprint.forget.\(profile.id)")
  }

  private func commitRename(_ profile: VoiceprintProfile) {
    guard renaming == profile.id else { return }
    renaming = nil
    let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, name != profile.nickname else { return }
    guard !VoiceprintPanelName.isReserved(name) else {
      notice = "「\(VoiceprintPanelName.selfLabel)」留给你自己，换个昵称。"
      return
    }
    perform { try await store.edit(profile.id, .nickname(name)) }
  }

  // MARK: 忘记与清空

  private var isConfirmingRemoval: Binding<Bool> {
    Binding(get: { showDialog }, set: { if !$0 { dismissRemoval() } })
  }

  private var showDialog: Bool {
    #if DEBUG
      if dependencies.inlineActions { return false }
    #endif
    return clear || removal != nil
  }

  @ViewBuilder private var inlineConfirmation: some View {
    #if DEBUG
      if dependencies.inlineActions, clear || removal != nil {
        VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
          Text(removalTitle).font(Tokens.V1.Text.strong.font)
          Text(removalMessage).font(Tokens.V1.Text.meta.font)
          HStack { removalButtons }.buttonStyle(.v1Quiet)
        }
      }
    #endif
  }

  private var removalTitle: String {
    if let removal { return removal.isSelf ? "忘记你的声音？" : "忘记\(label(removal))的声音？" }
    return damaged ? "清空全部声纹？" : "忘记全部声音？"
  }

  private var removalMessage: String {
    let base = "自动识别的名字会改回编号，你填的名字不变。"
    if let removal {
      // 重名时把建档时间也写进确认，确认的就是这一位。
      return names[removal.id]?.distinction.map { "\($0)。" + base } ?? base
    }
    if damaged {
      // 读不出库就数不出人，不能写成 0 位。
      return "声纹档案读不出来，无法列出有多少人。清空会删除所有已登记的声音，以及由它们产生的本人绑定和自动识别的名字；你填的名字不变。"
    }
    let scope: String
    switch (me != nil, others.count) {
    case (true, 0): scope = "只有你自己的声音"
    case (true, let n): scope = "包括你自己和全部 \(n) 位熟人"
    case (false, let n): scope = "全部 \(n) 位熟人"
    }
    return "\(scope)，不受查找影响。" + base
  }

  private func dismissRemoval() {
    clear = false
    removal = nil
  }

  @ViewBuilder private var removalButtons: some View {
    Button("忘记", role: .destructive) {
      let id = removal?.id
      guard id != nil || clear else { return }
      let meetings = dependencies.meetings ?? MeetingStore()
      perform(deleting: true) { try await store.forget(id, meeting: meetings) }
      dismissRemoval()
    }
    .runtimeAccessibilityIdentifier("voiceprint.confirm")
    Button("取消", role: .cancel) { dismissRemoval() }
      .keyboardShortcut(.defaultAction)
      .runtimeAccessibilityIdentifier("voiceprint.cancel")
  }

  // MARK: 读写

  private func refresh() async {
    do {
      let snapshot = try await store.snapshot()
      profiles = snapshot.profiles.sorted {
        $0.isSelf == $1.isSelf ? $0.registered > $1.registered : $0.isSelf
      }
      damaged = false
      // 查找框只在两位以上熟人时出现；框没了就别留着看不见的过滤和锁高。
      if others.count <= 1, !query.isEmpty {
        query = ""
        searchFloor = nil
      }
    } catch {
      profiles = []
      damaged = true
    }
    loaded = true
  }

  private func perform(deleting: Bool = false, _ action: @escaping @MainActor () async throws -> Void) {
    guard !busy else { return }
    busy = true
    Task {
      defer { busy = false }
      notice = nil
      do { try await action() }
      catch VoiceprintStore.Error.insufficient { notice = "请先补录声音。" }
      catch { notice = deleting ? "删除未完成，重试" : "操作未完成，请重试。" }
      await refresh()
    }
  }
}
