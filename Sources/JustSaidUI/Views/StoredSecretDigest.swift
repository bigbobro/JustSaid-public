import JustSaidCore

/// 视图只看状态和末四位。验证与预览注入内存摘要，不能触碰系统钥匙串。
@MainActor
public protocol StoredSecretDigest: Sendable {
  func summary(slot: ProviderSecretSlot, for binding: RoleProviderBinding) -> StoredSecretSummary
  func summary(slot: ProviderSecretSlot, forChannel channel: ProviderChannel) -> StoredSecretSummary
  /// 删这个渠道会一起删掉的那把密钥，没有就是 `.missing`。
  func summaryRemoved(with channel: ProviderChannel) -> StoredSecretSummary
}

public struct KeychainSecretDigest: StoredSecretDigest {
  private let settingsStore: ProviderSettingsStore

  public init(settingsStore: ProviderSettingsStore) {
    self.settingsStore = settingsStore
  }

  public func summary(slot: ProviderSecretSlot, for binding: RoleProviderBinding) -> StoredSecretSummary {
    settingsStore.summary(slot: slot, for: binding)
  }

  public func summary(slot: ProviderSecretSlot, forChannel channel: ProviderChannel) -> StoredSecretSummary {
    settingsStore.summary(slot: slot, forChannel: channel)
  }

  public func summaryRemoved(with channel: ProviderChannel) -> StoredSecretSummary {
    settingsStore.secretRemoved(with: channel)
  }
}

public struct InMemorySecretDigest: StoredSecretDigest {
  private let suffixes: [ProviderSecretSlot: String]

  public init(suffixes: [ProviderSecretSlot: String] = [:]) {
    self.suffixes = suffixes
  }

  public func summary(slot: ProviderSecretSlot, for binding: RoleProviderBinding) -> StoredSecretSummary {
    suffixes[slot].map(StoredSecretSummary.saved) ?? .missing
  }

  public func summary(slot: ProviderSecretSlot, forChannel channel: ProviderChannel) -> StoredSecretSummary {
    suffixes[slot].map(StoredSecretSummary.saved) ?? .missing
  }

  public func summaryRemoved(with channel: ProviderChannel) -> StoredSecretSummary {
    suffixes.values.first.map(StoredSecretSummary.saved) ?? .missing
  }
}
