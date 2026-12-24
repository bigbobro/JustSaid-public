import AppKit
import Combine
import JustSaidCore
import SwiftUI

// 2026-08-20 批4 拆分:自 ProviderSettingsView.swift 机械迁出,零行为变更。
// MARK: - 会后精转 · 对象存储(独立区域)

/// 切换对象存储渠道前的二次确认状态（票 03 第 1 项）：存在未收起的待清理会议时拦截落盘。
@MainActor
final class StorageSwitchState: ObservableObject {
  @Published var pendingProviderSwitch: StorageProviderKind?
  @Published var pendingSwitchSummary: PendingRemoteAudioCleanupSummary?

  func requestSwitch(
    from current: StorageProviderKind,
    to newKind: StorageProviderKind,
    summary: PendingRemoteAudioCleanupSummary,
    apply: (StorageProviderKind) -> Void
  ) {
    guard newKind != current else { return }
    if !summary.isEmpty {
      pendingSwitchSummary = summary
      pendingProviderSwitch = newKind
    } else {
      apply(newKind)
    }
  }

  func cancel() {
    pendingProviderSwitch = nil
    pendingSwitchSummary = nil
  }
}

/// 对象存储不是 AI 渠道:TOS / Azure / R2 的配置与凭证独立维护在这张卡里,
/// 不进渠道列表,也不进任何模型选择器。存储槽位的密钥经绑定坐标路由到
/// 独立 `StorageConfiguration` 的冻结账户,与渠道账户互不相干。
struct StorageSettingsCard: View {
  @ObservedObject var settingsStore: ProviderSettingsStore
  @Environment(\.postMeetingTranscriptionSettings) private var transcriptionSettings
  let secretDigest: any StoredSecretDigest
  var meetingStore: MeetingStore? = nil
  var postMeetingTasks: PostMeetingTaskCoordinator? = nil
  var onDone: (() -> Void)? = nil
  @StateObject private var switchState: StorageSwitchState

  @State private var tosAccessKeyDraft = ""
  @State private var tosSecretKeyDraft = ""
  @State private var azureAccountKeyDraft = ""
  @State private var r2AccessKeyDraft = ""
  @State private var r2SecretKeyDraft = ""
  @State private var azureContainerDraft: String
  @State private var r2AccountIDDraft: String
  @State private var r2BucketDraft: String
  @State private var tosBucketDraft: String
  @State private var tosRegionDraft: String
  @State private var lastSavedAt: Date?
  @State private var storageTestState: ConnectionTestState = .idle
  @State private var cleanupSummary: PendingRemoteAudioCleanupSummary
  @State private var isCleaningRemoteAudio: Bool
  @State private var isConfirmingUnsavedDone = false

  private let role = ProviderRole.batchASR

  private enum StorageSecretSaveError: LocalizedError {
    case unsavedTargetScope(field: String, confirmTitle: String)

    var errorDescription: String? {
      switch self {
      case .unsavedTargetScope(let field, let confirmTitle):
        return "\(field) 的修改还没保存。请先点上方「\(confirmTitle)」或「恢复原值」，再保存密钥，避免覆写旧账号的钥匙串。"
      }
    }
  }

  init(
    settingsStore: ProviderSettingsStore,
    secretDigest: any StoredSecretDigest,
    meetingStore: MeetingStore? = nil,
    postMeetingTasks: PostMeetingTaskCoordinator? = nil,
    switchState: StorageSwitchState? = nil,
    onDone: (() -> Void)? = nil
  ) {
    self.settingsStore = settingsStore
    self.secretDigest = secretDigest
    self.meetingStore = meetingStore
    self.postMeetingTasks = postMeetingTasks
    self.onDone = onDone
    _switchState = StateObject(wrappedValue: switchState ?? StorageSwitchState())
    let initial = settingsStore.binding(for: .batchASR)
    _azureContainerDraft = State(initialValue: initial.azureContainerURL ?? "")
    _r2AccountIDDraft = State(initialValue: initial.r2AccountID ?? "")
    _r2BucketDraft = State(initialValue: initial.r2Bucket ?? "")
    _tosBucketDraft = State(initialValue: initial.tosBucket)
    _tosRegionDraft = State(initialValue: initial.tosRegion)
    _cleanupSummary = State(
      initialValue: meetingStore?.pendingRemoteAudioCleanupSummary() ?? .empty)
    _isCleaningRemoteAudio = State(
      initialValue: postMeetingTasks?.isCleaningAnyRemoteAudio ?? false)
  }

  private var binding: RoleProviderBinding { settingsStore.binding(for: role) }

  private var isConfirmingSwitch: Binding<Bool> {
    Binding(
      get: { switchState.pendingProviderSwitch != nil },
      set: { if !$0 { switchState.cancel() } })
  }

  private var cleanupChangePublisher: AnyPublisher<PostMeetingTaskEvent, Never> {
    postMeetingTasks?.changes.eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher()
  }

  var body: some View {
    Group {
      if onDone != nil {
        SettingsSheetShell(
          "对象存储",
          onDone: { [binding] in handleSheetDone(from: binding) }
        ) {
          cardContent
        }
      } else {
        cardContent
      }
    }
    .disabled(settingsStore.savingCredentials)
    .interactiveDismissDisabled(settingsStore.savingCredentials)
    .onAppear {
      syncDraftsFromBinding()
      refreshCleanupStatus()
    }
    .onReceive(cleanupChangePublisher) { _ in
      refreshCleanupStatus()
    }
    .onChange(of: settingsStore.configuration.storage) { oldStorage, newStorage in
      if oldStorage.selectedKind != newStorage.selectedKind
        || !hasUnsavedTargetDraft(comparedTo: oldStorage)
      {
        syncDraftsFromBinding()
      }
      refreshCleanupStatus()
    }
    // 目标或密钥变了，上一次的结果不再说明现在的配置。没保存的改动也算：结果就写在改过的字段下面。
    .onChange(of: settingsStore.storageProbeVersion) { _, _ in storageTestState = .idle }
    .onChange(of: targetDrafts) { _, _ in storageTestState = .idle }
    .confirmationDialog(
      "切换对象存储？",
      isPresented: isConfirmingSwitch,
      titleVisibility: .visible,
      presenting: switchState.pendingProviderSwitch
    ) { targetKind in
      Button("仍要切换", role: .destructive) { [binding] in
        switchState.cancel()
        applyStorageKindSwitch(to: targetKind, from: binding)
      }
      Button("先不切换", role: .cancel) {
        switchState.cancel()
      }
      .keyboardShortcut(.defaultAction)
    } message: { _ in
      Text((switchState.pendingSwitchSummary ?? cleanupSummary).switchWarningMessage)
    }
    .escapeDismissesDialog(isConfirmingSwitch)
    .confirmationDialog(
      "切换对象存储？",
      isPresented: $isConfirmingUnsavedDone,
      titleVisibility: .visible
    ) {
      Button("仍要切换", role: .destructive) { [binding] in
        commitTargetDrafts(from: binding)
        onDone?()
      }
      Button("放弃修改") {
        syncDraftsFromBinding()
        onDone?()
      }
      Button("继续编辑", role: .cancel) {}
        .keyboardShortcut(.defaultAction)
    } message: {
      Text(cleanupSummary.switchWarningMessage)
    }
    .escapeDismissesDialog($isConfirmingUnsavedDone)
  }

  private var cardContent: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
      if !cleanupSummary.isEmpty || isCleaningRemoteAudio {
        NoticeShell(
          level: .hint, systemImage: "icloud", text: cleanupNoticeText, density: .compact,
          actionsAtEdge: true
        ) {
          Button(isCleaningRemoteAudio ? "清理中…" : "全部重试") {
            postMeetingTasks?.startPendingRemoteAudioCleanups()
            refreshCleanupStatus()
          }
          .buttonStyle(.v1Outline)
          .disabled(
            isCleaningRemoteAudio
              || postMeetingTasks?.hasRemoteCleanupResolver != true
              || transcriptionSettings.cleanupStorageAvailable != true
          )
          .help(transcriptionSettings.cleanupRetryHelp)
          .environment(\.v1ControlHeight, Tokens.V1.Size.controlSm)
          .runtimeAccessibilityIdentifier("settings.storage.card.cleanup.retry-all")
        }
        .runtimeAccessibilityIdentifier("settings.storage.card.cleanup")
      }

      // 下拉自己带框，不套 `LabeledField`。
      VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
        Text("存储渠道")
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.ink2)
          .accessibilityHidden(true)
        V1Dropdown(
          value: binding.selectedStorageProviderKind.displayName,
          identifier: "settings.storage.card.kind"
        ) {
          ForEach(StorageProviderKind.allCases) { kind in
            Button(kind.displayName) { [binding] in requestStorageKindSwitch(to: kind, from: binding) }
          }
        }
        .accessibilityLabel("存储渠道，\(binding.selectedStorageProviderKind.displayName)")
        Text(binding.selectedStorageProviderKind.selectionHint)
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
          .fixedSize(horizontal: false, vertical: true)
          .runtimeAccessibilityIdentifier("settings.storage-kind-hint")
      }

      switch binding.selectedStorageProviderKind {
      case .azureBlob:
        azureFields
      case .volcengineTOS:
        tosFields
      case .cloudflareR2:
        r2Fields
      }

      ConnectionTestRow(
        state: storageTestState,
        kind: .storage
      ) {
        runStorageConnectionTest()
      }
      .runtimeAccessibilityIdentifier("settings.storage.test")

      EffectiveConfigurationRow(
        summary: ProviderEffectiveSummary.text(
          segments: [storageSegment],
          savedAt: lastSavedAt
        ),
        pendingWarning: pendingDraftWarning
      )
    }
    .runtimeAccessibilityIdentifier("settings.storage")
  }

  /// 场数、原因、按钮为什么点不了，各占一行；写成一句会在末尾折出几个字。
  private var cleanupNoticeText: String {
    let overview = cleanupSummary.overviewText(isCleaning: isCleaningRemoteAudio)
    guard !isCleaningRemoteAudio, let reason = transcriptionSettings.cleanupBlockedReason else { return overview }
    return "\(overview)\n\(reason)"
  }

  /// 目标字段（账号/桶/容器）处于未保存草稿态时的就地确认条：
  /// 放在目标字段紧下方、密钥行之前，避免用户按自上而下顺序把新账号密钥写进旧账号的钥匙串槽位；
  /// 若编辑期间待清理录音已全部清完，转为中性提示并改配「保存修改」，与底部草稿文案保持一致。
  @ViewBuilder
  private var targetChangeNotice: some View {
    if hasUnsavedTargetDraft {
      if !cleanupSummary.isEmpty {
        NoticeShell(
          level: .warn,
          systemImage: "exclamationmark.triangle",
          text: cleanupSummary.switchWarningMessage,
          density: .compact,
          actionsBelowText: true
        ) {
          targetChangeActions("仍要保存")
        }
        .runtimeAccessibilityIdentifier("settings.storage.target-change.warning")
      } else {
        NoticeShell(
          level: .hint,
          systemImage: "info.circle",
          text: "待清理录音已全部处理完，可以保存刚才修改的存储目标。",
          density: .compact,
          actionsBelowText: true
        ) {
          targetChangeActions("保存修改")
        }
        .runtimeAccessibilityIdentifier("settings.storage.target-change.ready")
      }
    }
  }

  private func targetChangeActions(_ confirmTitle: String) -> some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      Button(confirmTitle) { [binding] in
        commitTargetDrafts(from: binding)
      }
      .buttonStyle(.v1Outline)
      .runtimeAccessibilityIdentifier("settings.storage.target-change.confirm")
      Button("恢复原值") {
        syncDraftsFromBinding()
      }
      .buttonStyle(.v1Quiet)
      .runtimeAccessibilityIdentifier("settings.storage.target-change.revert")
    }
    .environment(\.v1ControlHeight, Tokens.V1.Size.controlSm)
  }

  @ViewBuilder
  private var azureFields: some View {
    LabeledField(label: "容器地址", savedTrigger: binding.azureContainerURL ?? "") {
      TextField(
        "如 https://账户名.blob.core.windows.net/容器名",
        text: azureContainerBinding
      )
      .runtimeAccessibilityIdentifier("settings.storage.azure.container")
    }
    targetChangeNotice
    if hasUnsavedAzureContainerDraft {
      Text("容器地址尚未保存，请先点上方「\(targetConfirmButtonTitle)」或「恢复原值」，再保存账户密钥。")
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.warn)
        .fixedSize(horizontal: false, vertical: true)
        .runtimeAccessibilityIdentifier("settings.storage.azure.secret-blocked")
    }
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      SecretRow(
        label: "账户密钥",
        summary: secretDigest.summary(slot: .azureAccountKey, for: binding),
        draft: $azureAccountKeyDraft,
        onSave: { [binding] submitted in
          guard !hasUnsavedAzureContainerDraft else {
            throw StorageSecretSaveError.unsavedTargetScope(
              field: "容器地址", confirmTitle: targetConfirmButtonTitle)
          }
          try await settingsStore.saveSecretDraft(
            submitted, slot: .azureAccountKey, for: binding)
          lastSavedAt = Date()
        },
        identifierPrefix: "settings.storage.azure.account-key"
      )
      .disabled(hasUnsavedAzureContainerDraft)
      Text("只需账户密钥；上传/删除所需的短效 SAS 由应用现场派生，无需手动准备。")
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.ink3)
    }
  }

  @ViewBuilder
  private var tosFields: some View {
    LabeledField(label: "存储桶 Bucket", savedTrigger: binding.tosBucket) {
      TextField("如 justsaid-audio", text: tosBucketBinding)
        .runtimeAccessibilityIdentifier("settings.storage.tos.bucket")
    }
    LabeledField(label: "区域 Region", savedTrigger: binding.tosRegion) {
      TextField("如 cn-beijing", text: tosRegionBinding)
        .runtimeAccessibilityIdentifier("settings.storage.tos.region")
    }
    targetChangeNotice
    SecretRow(
      label: "Access Key",
      summary: secretDigest.summary(slot: .tosAccessKey, for: binding),
      draft: $tosAccessKeyDraft,
      onSave: { [binding] submitted in
        try await settingsStore.saveSecretDraft(submitted, slot: .tosAccessKey, for: binding)
        lastSavedAt = Date()
      }
    )
    SecretRow(
      label: "Secret Key",
      summary: secretDigest.summary(slot: .tosSecretKey, for: binding),
      draft: $tosSecretKeyDraft,
      onSave: { [binding] submitted in
        try await settingsStore.saveSecretDraft(submitted, slot: .tosSecretKey, for: binding)
        lastSavedAt = Date()
      }
    )
  }

  @ViewBuilder
  private var r2Fields: some View {
    LabeledField(label: "Account ID", savedTrigger: binding.r2AccountID ?? "") {
      TextField("Cloudflare 控制台右侧的 Account ID", text: r2AccountIDBinding)
        .runtimeAccessibilityIdentifier("settings.storage.r2.account-id")
    }
    LabeledField(label: "存储桶 Bucket", savedTrigger: binding.r2Bucket ?? "") {
      TextField("如 justsaid-audio", text: r2BucketBinding)
        .runtimeAccessibilityIdentifier("settings.storage.r2.bucket")
    }
    targetChangeNotice
    if hasUnsavedR2AccountDraft {
      Text("Account ID 尚未保存，请先点上方「\(targetConfirmButtonTitle)」或「恢复原值」，再保存密钥。")
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.warn)
        .fixedSize(horizontal: false, vertical: true)
        .runtimeAccessibilityIdentifier("settings.storage.r2.secret-blocked")
    }
    SecretRow(
      label: "Access Key ID",
      summary: secretDigest.summary(slot: .r2AccessKey, for: binding),
      draft: $r2AccessKeyDraft,
      onSave: { [binding] submitted in
        guard !hasUnsavedR2AccountDraft else {
          throw StorageSecretSaveError.unsavedTargetScope(
            field: "Account ID", confirmTitle: targetConfirmButtonTitle)
        }
        try await settingsStore.saveSecretDraft(submitted, slot: .r2AccessKey, for: binding)
        lastSavedAt = Date()
      },
      identifierPrefix: "settings.storage.r2.access-key"
    )
    .disabled(hasUnsavedR2AccountDraft)
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      SecretRow(
        label: "Secret Access Key",
        summary: secretDigest.summary(slot: .r2SecretKey, for: binding),
        draft: $r2SecretKeyDraft,
        onSave: { [binding] submitted in
          guard !hasUnsavedR2AccountDraft else {
            throw StorageSecretSaveError.unsavedTargetScope(
              field: "Account ID", confirmTitle: targetConfirmButtonTitle)
          }
          try await settingsStore.saveSecretDraft(submitted, slot: .r2SecretKey, for: binding)
          lastSavedAt = Date()
        },
        identifierPrefix: "settings.storage.r2.secret-key"
      )
      .disabled(hasUnsavedR2AccountDraft)
      Text("Access Key / Secret Key 只进钥匙串，不会写入会议档案。")
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.ink3)
    }
  }

  private var storageSegment: String {
    switch binding.selectedStorageProviderKind {
    case .azureBlob:
      let container = binding.azureContainerURL ?? ""
      let label =
        container.isEmpty ? "未填容器" : ProviderEffectiveSummary.host(from: container)
      return "Azure \(label)"
    case .volcengineTOS:
      return "TOS \(binding.tosBucket.isEmpty ? "未填桶" : binding.tosBucket)"
    case .cloudflareR2:
      let bucket = binding.r2Bucket ?? ""
      return "R2 \(bucket.isEmpty ? "未填桶" : bucket)"
    }
  }

  private var targetConfirmButtonTitle: String {
    cleanupSummary.isEmpty ? "保存修改" : "仍要保存"
  }

  private var hasUnsavedR2AccountDraft: Bool {
    normalizedOptional(r2AccountIDDraft) != normalizedOptional(binding.r2AccountID ?? "")
  }

  private var hasUnsavedAzureContainerDraft: Bool {
    normalizedAzureContainer(azureContainerDraft)
      != normalizedOptional(binding.azureContainerURL ?? "")
  }

  /// 容器地址保存前会去掉 SAS 查询串等（`ProviderSettingsStore.sanitizedAzureContainerURL`），
  /// 草稿按同一规则比较；否则从来没有待清理时粘贴 SAS 地址也会被当成未保存，
  /// 出「待清理录音已全部处理完」确认条并挡住密钥行（remote-audio-cleanup-timing 票 07）。
  private func normalizedAzureContainer(_ draft: String) -> String? {
    normalizedOptional(ProviderSettingsStore.sanitizedAzureContainerURL(draft))
  }

  private var hasUnsavedSecretScopeDraft: Bool {
    switch binding.selectedStorageProviderKind {
    case .cloudflareR2: return hasUnsavedR2AccountDraft
    case .azureBlob: return hasUnsavedAzureContainerDraft
    case .volcengineTOS: return false
    }
  }

  private var hasUnsavedTargetDraft: Bool {
    hasUnsavedTargetDraft(comparedTo: settingsStore.configuration.storage)
  }

  private func hasUnsavedTargetDraft(comparedTo storage: StorageConfiguration) -> Bool {
    switch storage.selectedKind {
    case .azureBlob:
      return normalizedAzureContainer(azureContainerDraft)
        != normalizedOptional(storage.azureContainerURL ?? "")
    case .cloudflareR2:
      return normalizedOptional(r2AccountIDDraft)
        != normalizedOptional(storage.r2AccountID ?? "")
        || normalizedOptional(r2BucketDraft) != normalizedOptional(storage.r2Bucket ?? "")
    case .volcengineTOS:
      return tosBucketDraft != storage.tosBucket || tosRegionDraft != storage.tosRegion
    }
  }

  /// 与角色卡同理:唯一真会不一致的是还没点保存的密钥草稿（或待确认的存储目标草稿）。
  private var pendingDraftWarning: String? {
    // 账号或容器地址没保存时，密钥上方已写明原因；这里照写「当前生效」。
    if hasUnsavedSecretScopeDraft { return nil }
    let drafts = [
      tosAccessKeyDraft,
      tosSecretKeyDraft,
      azureAccountKeyDraft,
      r2AccessKeyDraft,
      r2SecretKeyDraft,
    ]
    let hasPending = drafts.contains {
      !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    if hasPending {
      return "有密钥框还没点「保存」，在保存之前，生效的仍是原来的密钥。"
    }
    if hasUnsavedTargetDraft {
      return "存储目标已修改但尚未保存，点上方「\(targetConfirmButtonTitle)」才会生效。"
    }
    return nil
  }

  private func requestStorageKindSwitch(to newKind: StorageProviderKind, from shown: RoleProviderBinding) {
    refreshCleanupStatus()
    switchState.requestSwitch(
      from: shown.selectedStorageProviderKind,
      to: newKind,
      summary: cleanupSummary,
      apply: { applyStorageKindSwitch(to: $0, from: shown) }
    )
  }

  // 整绑定按展示时取得的版本提交，期间设置已变就不保存。
  private func applyStorageKindSwitch(to newKind: StorageProviderKind, from shown: RoleProviderBinding) {
    var updated = shown
    updated.storageProviderKind = newKind
    settingsStore.update(updated)
    syncDraftsFromBinding()
    lastSavedAt = Date()
    refreshCleanupStatus()
  }

  private func handleSheetDone(from shown: RoleProviderBinding) {
    refreshCleanupStatus()
    if hasUnsavedTargetDraft && !cleanupSummary.isEmpty {
      isConfirmingUnsavedDone = true
      return
    }
    if hasUnsavedTargetDraft {
      commitTargetDrafts(from: shown)
    }
    onDone?()
  }

  private func commitTargetDrafts(from shown: RoleProviderBinding) {
    var updated = shown
    updated.azureContainerURL = normalizedOptional(azureContainerDraft)
    updated.r2AccountID = normalizedOptional(r2AccountIDDraft)
    updated.r2Bucket = normalizedOptional(r2BucketDraft)
    updated.tosBucket = tosBucketDraft
    updated.tosRegion = tosRegionDraft
    settingsStore.update(updated)
    lastSavedAt = Date()
    refreshCleanupStatus()
  }

  private var targetDrafts: [String] {
    [azureContainerDraft, r2AccountIDDraft, r2BucketDraft, tosBucketDraft, tosRegionDraft]
  }

  private func syncDraftsFromBinding() {
    azureContainerDraft = binding.azureContainerURL ?? ""
    r2AccountIDDraft = binding.r2AccountID ?? ""
    r2BucketDraft = binding.r2Bucket ?? ""
    tosBucketDraft = binding.tosBucket
    tosRegionDraft = binding.tosRegion
  }

  private func refreshCleanupStatus() {
    cleanupSummary = meetingStore?.pendingRemoteAudioCleanupSummary() ?? .empty
    isCleaningRemoteAudio = postMeetingTasks?.isCleaningAnyRemoteAudio ?? false
  }

  private func normalizedOptional(_ value: String) -> String? {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }

  private func runStorageConnectionTest() {
    storageTestState = .running
    let drafts = targetDrafts
    Task { @MainActor in
      if let result = await settingsStore.testStorageConnection(), drafts == targetDrafts {
        storageTestState = result
      }
      refreshCleanupStatus()
    }
  }

  private var azureContainerBinding: Binding<String> {
    Binding(
      get: { azureContainerDraft },
      set: { [binding] newValue in
        azureContainerDraft = newValue
        // 复用已由 onAppear / onReceive / onChange 维护的 cleanupSummary，避免每次击键同步扫盘。
        guard cleanupSummary.isEmpty else { return }
        var updated = binding
        updated.azureContainerURL = normalizedOptional(newValue)
        settingsStore.update(updated)
        lastSavedAt = Date()
      }
    )
  }

  private var r2AccountIDBinding: Binding<String> {
    Binding(
      get: { r2AccountIDDraft },
      set: { [binding] newValue in
        r2AccountIDDraft = newValue
        guard cleanupSummary.isEmpty else { return }
        var updated = binding
        updated.r2AccountID = normalizedOptional(newValue)
        settingsStore.update(updated)
        lastSavedAt = Date()
      }
    )
  }

  private var r2BucketBinding: Binding<String> {
    Binding(
      get: { r2BucketDraft },
      set: { [binding] newValue in
        r2BucketDraft = newValue
        guard cleanupSummary.isEmpty else { return }
        var updated = binding
        updated.r2Bucket = normalizedOptional(newValue)
        settingsStore.update(updated)
        lastSavedAt = Date()
      }
    )
  }

  private var tosBucketBinding: Binding<String> {
    Binding(
      get: { tosBucketDraft },
      set: { [binding] newValue in
        tosBucketDraft = newValue
        guard cleanupSummary.isEmpty else { return }
        var updated = binding
        updated.tosBucket = newValue
        settingsStore.update(updated)
        lastSavedAt = Date()
      }
    )
  }

  private var tosRegionBinding: Binding<String> {
    Binding(
      get: { tosRegionDraft },
      set: { [binding] newValue in
        tosRegionDraft = newValue
        guard cleanupSummary.isEmpty else { return }
        var updated = binding
        updated.tosRegion = newValue
        settingsStore.update(updated)
        lastSavedAt = Date()
      }
    )
  }
}

/// 会后精转组里的对象存储行。提供方与连接配置分行，仍属于同一阶段卡：
/// 录音先传到这里再交给 ASR 拉取,它是这个角色链路的一环,不是另一张卡。
/// 地址与凭证收进「配置…」浮层——填一次就不再看,不该常驻在你改主意用的表单上。
struct StorageSettingsRow: View {
  @ObservedObject var settingsStore: ProviderSettingsStore
  @Environment(\.postMeetingTranscriptionSettings) private var transcriptionSettings
  let secretDigest: any StoredSecretDigest
  var meetingStore: MeetingStore? = nil
  var postMeetingTasks: PostMeetingTaskCoordinator? = nil
  @StateObject private var switchState: StorageSwitchState

  @State private var isConfiguring = false
  @State private var testState: ConnectionTestState = .idle
  @State private var cleanupSummary: PendingRemoteAudioCleanupSummary = .empty
  @State private var isCleaningRemoteAudio = false

  private let role = ProviderRole.batchASR

  init(
    settingsStore: ProviderSettingsStore,
    secretDigest: any StoredSecretDigest,
    meetingStore: MeetingStore? = nil,
    postMeetingTasks: PostMeetingTaskCoordinator? = nil,
    switchState: StorageSwitchState? = nil
  ) {
    self.settingsStore = settingsStore
    self.secretDigest = secretDigest
    self.meetingStore = meetingStore
    self.postMeetingTasks = postMeetingTasks
    _switchState = StateObject(wrappedValue: switchState ?? StorageSwitchState())
  }

  private var binding: RoleProviderBinding { settingsStore.binding(for: role) }

  private var isConfirmingSwitch: Binding<Bool> {
    Binding(
      get: { switchState.pendingProviderSwitch != nil },
      set: { if !$0 { switchState.cancel() } })
  }

  private var cleanupChangePublisher: AnyPublisher<PostMeetingTaskEvent, Never> {
    postMeetingTasks?.changes.eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher()
  }

  @ViewBuilder
  private var connectionRows: some View {
    SettingsFormRow("对象存储") {
      V1Dropdown(
        value: binding.selectedStorageProviderKind.displayName,
        identifier: "settings.storage.kind"
      ) {
        ForEach(StorageProviderKind.allCases) { kind in
          Button(kind.displayName) { [binding] in requestStorageKindSwitch(to: kind, from: binding) }
        }
      }
      .frame(width: Tokens.V1.Size.settingsModelField)
      // 只有 R2 有随包教程；选别的存储时不出这个按钮。
      if binding.selectedStorageProviderKind == .cloudflareR2 {
        Button("怎么申请") { BundledTutorial.cloudflareR2.open() }
          .buttonStyle(.v1Outline)
          .help("打开 Cloudflare R2 的申请教程")
          .runtimeAccessibilityIdentifier("settings.tutorial.r2")
      }
    }
    .runtimeAccessibilityIdentifier("settings.storage.provider")
    SettingsFormRow("连接配置", labelDetail: summary) {
      Button("配置…") { isConfiguring = true }
        .buttonStyle(.v1Outline)
        .runtimeAccessibilityIdentifier("settings.storage.configure")
      Button(testState.isRunning ? "测试中…" : "测试连接") { runStorageConnectionTest() }
        .buttonStyle(.v1Outline)
        .disabled(testState.isRunning)
        .runtimeAccessibilityIdentifier("settings.storage.test")
    }
    .runtimeAccessibilityIdentifier("settings.storage.connection")
    if testState != .idle {
      ConnectionTestResult(state: testState, kind: .storage)
        .runtimeAccessibilityIdentifier("settings.storage.test-result")
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, Tokens.V1.Space.xs)
    }
  }

  var body: some View {
    VStack(spacing: .zero) {
      if settingsStore.hasAssignedBatchChannel {
        connectionRows
      } else {
        // 缺少精转渠道时旧绑定返回整套默认值，存储类型必须从独立配置读。
        let kind = settingsStore.configuration.storage.selectedKind.displayName
        SettingsFormRow("对象存储", labelDetail: "选择会后精转渠道后可编辑。") {
          Text(kind)
            .font(Tokens.V1.Text.label.font)
            .foregroundStyle(Tokens.V1.Color.ink2)
            .runtimeAccessibilityIdentifier("settings.storage.unassigned", probeLabel: kind)
        }
        .runtimeAccessibilityIdentifier("settings.storage.provider")
      }
      if !cleanupSummary.isEmpty || isCleaningRemoteAudio {
        SettingsFormRow(
          "云端临时录音",
          labelDetail: cleanupSummary.overviewText(isCleaning: isCleaningRemoteAudio)
        ) {
          Button(isCleaningRemoteAudio ? "清理中…" : "全部重试") {
            postMeetingTasks?.startPendingRemoteAudioCleanups()
            refreshCleanupStatus()
          }
          .buttonStyle(.v1Outline)
          .disabled(
            isCleaningRemoteAudio
              || postMeetingTasks?.hasRemoteCleanupResolver != true
              || transcriptionSettings.cleanupStorageAvailable != true
          )
          .help(transcriptionSettings.cleanupRetryHelp)
          .runtimeAccessibilityIdentifier("settings.storage.cleanup.retry-all")
        }
        .runtimeAccessibilityIdentifier("settings.storage.cleanup")
        if !isCleaningRemoteAudio, let reason = transcriptionSettings.cleanupBlockedReason {
          SettingsFormNote(reason, tone: .warn)
            .runtimeAccessibilityIdentifier("settings.storage.cleanup.blocked")
        }
      }
    }
    .runtimeAccessibilityIdentifier("settings.storage")
    .onAppear { refreshCleanupStatus() }
    .onReceive(cleanupChangePublisher) { _ in refreshCleanupStatus() }
    .onChange(of: isConfiguring) { _, configuring in
      if !configuring { refreshCleanupStatus() }
    }
    .onChange(of: settingsStore.configuration.storage) { _, _ in
      refreshCleanupStatus()
    }
    .onChange(of: settingsStore.storageProbeVersion) { _, _ in testState = .idle }
    .sheet(isPresented: $isConfiguring) {
      StorageSettingsCard(
        settingsStore: settingsStore,
        secretDigest: secretDigest,
        meetingStore: meetingStore,
        postMeetingTasks: postMeetingTasks,
        onDone: { isConfiguring = false }
      )
    }
    .confirmationDialog(
      "切换对象存储？",
      isPresented: isConfirmingSwitch,
      titleVisibility: .visible,
      presenting: switchState.pendingProviderSwitch
    ) { targetKind in
      Button("仍要切换", role: .destructive) { [binding] in
        switchState.cancel()
        applyStorageKindSwitch(to: targetKind, from: binding)
      }
      Button("先不切换", role: .cancel) {
        switchState.cancel()
      }
      .keyboardShortcut(.defaultAction)
    } message: { _ in
      Text((switchState.pendingSwitchSummary ?? cleanupSummary).switchWarningMessage)
    }
    .escapeDismissesDialog(isConfirmingSwitch)
  }

  /// 「现在往哪儿传、密钥在不在」——一行说清,不用点开就知道要不要点开。
  private var summary: String {
    let target: String
    switch binding.selectedStorageProviderKind {
    case .azureBlob:
      let container = binding.azureContainerURL ?? ""
      target = container.isEmpty ? "未填容器" : ProviderEffectiveSummary.host(from: container)
    case .volcengineTOS:
      target = binding.tosBucket.isEmpty ? "未填桶" : binding.tosBucket
    case .cloudflareR2:
      let bucket = binding.r2Bucket ?? ""
      target = bucket.isEmpty ? "未填桶" : bucket
    }
    let key = storedSecret
    if key == .loading { return target }
    if key == .unconfirmed { return "\(target) · 暂时无法确认凭证" }
    return "\(target) · \(key.suffix != nil ? "密钥已保存" : "未存密钥")"
  }

  private var storedSecret: StoredSecretSummary {
    switch binding.selectedStorageProviderKind {
    case .azureBlob:
      return secretDigest.summary(slot: .azureAccountKey, for: binding)
    case .volcengineTOS:
      return secretDigest.summary(slot: .tosAccessKey, for: binding)
    case .cloudflareR2:
      return secretDigest.summary(slot: .r2AccessKey, for: binding)
    }
  }

  private func requestStorageKindSwitch(to newKind: StorageProviderKind, from shown: RoleProviderBinding) {
    refreshCleanupStatus()
    switchState.requestSwitch(
      from: shown.selectedStorageProviderKind,
      to: newKind,
      summary: cleanupSummary,
      apply: { applyStorageKindSwitch(to: $0, from: shown) }
    )
  }

  private func applyStorageKindSwitch(to newKind: StorageProviderKind, from shown: RoleProviderBinding) {
    var updated = shown
    updated.storageProviderKind = newKind
    settingsStore.update(updated)
    refreshCleanupStatus()
  }

  private func refreshCleanupStatus() {
    cleanupSummary = meetingStore?.pendingRemoteAudioCleanupSummary() ?? .empty
    isCleaningRemoteAudio = postMeetingTasks?.isCleaningAnyRemoteAudio ?? false
  }

  private func runStorageConnectionTest() {
    testState = .running
    Task { @MainActor in
      if let result = await settingsStore.testStorageConnection() { testState = result }
      refreshCleanupStatus()
    }
  }
}

private extension PostMeetingTranscriptionSettings {
  var cleanupRetryHelp: String {
    cleanupStorageAvailable == true ? "重新尝试删除当前对象存储中待清理的临时录音" : ""
  }

  /// 「全部重试」点不了的原因，写在按钮附近；还在读凭证时不写。
  var cleanupBlockedReason: String? {
    switch cleanupStorageAvailable {
    case .some(true): nil
    case .some(false): "请先完成对象存储配置并保存密钥"
    case nil: checkingStorageCredentials ? nil : "暂时无法确认凭证"
    }
  }
}

extension ProviderSettingsStore {
  /// 对象存储「测试连接」，设置那一行和弹层共用。等结果时目标或密钥变了就返回 nil，不拿旧结果说新目标。
  fileprivate func testStorageConnection() async -> ConnectionTestState? {
    let version = storageProbeVersion
    let result = await refreshStorageHealth(showConfigurationErrors: true)
    guard version == storageProbeVersion else { return nil }
    return switch result {
    case .passed(let message): .succeeded(latencyMilliseconds: 0, replyPreview: message)
    case .failed(let message): .failed(message: message)
    case nil: .idle
    }
  }

  /// 只判断界面指向哪个渠道，不读取凭证，也不代替云端精转就绪检查。
  var hasAssignedBatchChannel: Bool {
    guard let id = selection(for: ProviderRole.batchASR)?.channelID,
      let channel = configuration.channel(id: id)
    else { return false }
    return channel.supportedRoles.contains(.batchASR)
      && registry.provider(id: channel.providerID, for: .batchASR) != nil
  }
}
