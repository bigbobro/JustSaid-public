import JustSaidCore
import SwiftUI

/// 名册里声音那一块用到的外部依赖。生产用 `.shared` 构造；
/// 验证整份替换成隔离库与合成设备，不先碰 `.shared` 再覆盖。
struct VoiceprintTrialDependencies {
  var store: VoiceprintStore
  var meetings: MeetingStore? = nil
  var devices: @MainActor () -> AudioInputDeviceMonitor = { AudioInputDeviceMonitor() }
  var makeReading: (@MainActor () -> VoiceprintReading)? = nil
  var makeExtractor: (@Sendable () async throws -> VoiceprintExtractor)? = nil
  #if DEBUG
    var verificationMenu: ((@escaping @MainActor (MicrophoneInputPreference) -> Void) -> Void)? = nil
    /// 覆盖声纹模型的安装状态，只影响提示与登记入口是否可用。
    var modelSnapshot: LocalModelCapabilitySnapshot? = nil
  #endif
}

/// 面板内的称呼：昵称唯一时就是昵称；重名时按建档先后加序号「陈晨 1」「陈晨 2」，
/// 同一分钟建的也分得开。加序号后若和别人的真实昵称撞上（如真有人叫「陈晨 1」），
/// 再按同样规则续加，直到所有最终称呼互不相同。旧库里昵称就是「我」的人显示为
/// 「我（认识的人）」，不和本人混。只影响这个面板，档案、`displayNames` 与会议里的显示不变；
/// 操作一律按档案 ID。
struct VoiceprintPanelName {
  let title: String
  /// 只有重名且建档时间在组内唯一时才有：帮你认出是哪一位。
  let distinction: String?

  static let selfLabel = TranscriptSpeakerNaming.selfSpeakerLabel

  /// 认识的人不能用本人的保留称呼。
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
      ($0.id, isReserved($0.nickname) ? "\(selfLabel)（认识的人）" : $0.nickname)
    })
    // 本人永远占着「我」；别人的称呼与它、与彼此都不能相同。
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
      let times = group.map { $0.created.formatted(.dateTime.month(.defaultDigits).day().hour().minute()) }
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

/// 产品里的「管理…」与验证都从这里拿浮层，构造与尺寸一致。
enum TrialSettingsSheets {
  @MainActor static func models(card: LocalModelsSettingsCard, onDone: @escaping () -> Void)
    -> some View
  {
    SettingsSheetShell("本机模型", done: .manage, onDone: onDone) { card }
  }
}

// MARK: - 设置入口

/// 设置 › 模型与服务 › 会中速记，「本机模型」下一行。人和声音在名册里管，这里只留整个声音档案的事。
struct VoiceprintSettingsRow: View {
  #if DEBUG
    var verificationDependencies: VoiceprintTrialDependencies?
  #endif
  @Environment(RosterPageModel.self) private var roster: RosterPageModel?
  @State private var profiles = [VoiceprintProfile]()
  @State private var isLoaded = false
  @State private var pending = false
  @State private var retrying = false
  @State private var retryFailed = false
  @State private var isDamaged = false
  @State private var isClearing = false
  @State private var isBusy = false
  @State private var failure: String?

  var body: some View {
    VStack(spacing: 0) {
      SettingsFormRow("记住的声音", labelDetail: summary) {
        Button("在名册里管理") { roster?.openPeople() }
          .buttonStyle(.v1Outline)
          .disabled(roster == nil)
          .runtimeAccessibilityIdentifier("settings.voiceprint.manage")
      }
      if pending {
        MergeRecoveryNotice(identifier: "voiceprint.pending", retrying: retrying, failed: retryFailed) {
          retrying = true
          Task {
            await refresh()
            retryFailed = pending
            retrying = false
          }
        }
      } else if isDamaged || !profiles.isEmpty {
        SettingsFormRow(labelWidth: .fit) {
          Button("忘记全部声音…") { isClearing = true }
            .buttonStyle(.v1DestructiveText)
            // 没有框的字和上一行左缘对齐。
            .padding(.leading, -Tokens.V1.Space.sm)
            .disabled(isBusy)
            .runtimeAccessibilityIdentifier("voiceprint.clear")
        } content: {
          EmptyView()
        }
      }
      if let failure {
        SettingsFormNote(failure, tone: .warn).runtimeAccessibilityIdentifier("voiceprint.management.notice")
      }
    }
    .runtimeAccessibilityIdentifier("settings.voiceprint")
    .task {
      let changes = VoiceprintStore.nameChanges()
      await refresh()
      for await _ in changes { await refresh() }
    }
    .confirmationDialog(
      isDamaged ? VoiceprintClearText.damagedTitle : "忘记全部声音？", isPresented: $isClearing, titleVisibility: .visible
    ) {
      Button("忘记", role: .destructive, action: clear)
      Button("取消", role: .cancel) {}.keyboardShortcut(.defaultAction)
    } message: {
      Text(isDamaged ? VoiceprintClearText.damagedMessage : VoiceprintClearText.message(me: me != nil, others: others))
    }
    .escapeDismissesDialog($isClearing)
  }

  private var me: VoiceprintProfile? { profiles.first(where: \.isSelf) }
  private var others: Int { profiles.count(where: { !$0.isSelf }) }

  private var summary: String {
    guard isLoaded else { return "检查中" }
    if pending { return "" }
    if isDamaged { return "需要修复" }
    return (me == nil ? "你没登记" : "你已登记") + (others == 0 ? "" : " · 认识的人 \(others) 位")
  }

  private var dependencies: VoiceprintTrialDependencies {
    #if DEBUG
      if let verificationDependencies { return verificationDependencies }
    #endif
    return roster?.dependencies ?? VoiceprintTrialDependencies(store: .shared)
  }

  private func refresh() async {
    do {
      (profiles, isDamaged) = (try await dependencies.store.snapshot().profiles, false)
      pending = false
      retryFailed = false
    } catch is RosterStore.RecoveryRequired {
      pending = true
      profiles = []
      isDamaged = false
    } catch {
      pending = false
      (profiles, isDamaged) = ([], true)
    }
    isLoaded = true
  }

  private func clear() {
    let store = dependencies.store, meetings = dependencies.meetings ?? MeetingStore()
    isBusy = true
    failure = nil
    Task {
      do { try await store.forget(nil, meeting: meetings) }
      catch is RosterStore.RecoveryRequired { pending = true }
      catch { failure = "没删干净，再点一次。" }
      await refresh()
      isBusy = false
    }
  }
}

/// 清空整个声音档案的说明，设置和名册两处入口共用。人和叫法都留着。
enum VoiceprintClearText {
  static let damagedTitle = "清空全部声音？"
  /// 读不出库就数不出人，不能写成 0 位。
  static let damagedMessage =
    "声音档案读不出来，无法列出有多少人。清空会删除所有记住的声音，自动认出来的名字会改回编号。名册里的人和你填的昵称不变。"

  static func message(me: Bool, others: Int) -> String {
    let scope =
      switch (me, others) {
      case (true, 0): "只有你自己的声音"
      case (true, let count): "包括你自己和 \(count) 位认识的人"
      case (false, let count): "全部 \(count) 位认识的人"
      }
    return "\(scope)，不能恢复。自动认出来的名字会改回编号。名册里的人和你填的昵称不变。"
  }
}
