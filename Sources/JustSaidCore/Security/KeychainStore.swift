import Foundation
import LocalAuthentication
import Security
import Synchronization

public protocol ProviderSecretStore: Sendable {
  func save(_ secret: String, account: String) throws
  func contains(account: String) -> Bool
  func load(account: String) throws -> String?
  /// 一次提交多项改动(值为 nil = 删除该账户):要么全部生效,要么都不变(ui-polish D-13,
  /// 渠道编辑一次保存多把密钥)。
  func commit(_ changes: [String: String?]) throws
}

/// 默认实现给验证里的内存桩用:空批次直接返回,一项写入转调 `save`;多项或含删除时
/// 在写第一项之前就报错,不会写进一半。真正的多项提交由 `KeychainStore` 自己实现。
extension ProviderSecretStore {
  public func commit(_ changes: [String: String?]) throws {
    guard !changes.isEmpty else { return }
    guard changes.count == 1, let (account, value) = changes.first, let value else {
      throw ProviderSecretStoreError.batchUnsupported
    }
    try save(value, account: account)
  }
}

public enum ProviderSecretStoreError: LocalizedError {
  case batchUnsupported

  public var errorDescription: String? {
    "这个凭证存储不能一次保存多项，本次没有写入。"
  }
}

public enum KeychainError: LocalizedError {
  case unexpectedStatus(OSStatus)
  case corrupted
  case corruptedLegacy

  public var errorDescription: String? {
    switch self {
    case .unexpectedStatus(let status):
      switch status {
      case errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed:
        return "无法访问钥匙串（错误码 \(status)）。请解锁登录钥匙串，在设置中重新点「保存」并在系统弹窗中允许访问；或重启 JustSaid 后在系统弹窗中允许访问。"
      default:
        return "钥匙串操作失败（错误码 \(status)）。请在设置中重新点「保存」，或重启应用后重试。"
      }
    case .corrupted:
      return
        "钥匙串中的密钥记录已损坏，本次未改动原数据。可在「钥匙串访问」中找到「JustSaid 凭证(全部)」并手动备份内容；删除该条目后需重新填写全部密钥。也可到 GitHub Issues 求助：https://github.com/bigbobro/JustSaid-public/issues，请勿附上密钥。"
    case .corruptedLegacy:
      return
        "旧版独立密钥记录已损坏，本次未改动原数据。请在设置中重新填写该密钥并保存；也可到 GitHub Issues 求助：https://github.com/bigbobro/JustSaid-public/issues，请勿附上密钥。"
    }
  }
}

/// 凭证统一存放于**单个** Keychain 条目(内含一份 account → secret 的 JSON)。
///
/// 为什么这么做:每个条目都有独立 ACL,应用重新签名后系统会**逐条**索要授权;
/// 4 个角色的密钥就意味着开机后连弹 4 次以上(2026-07-29 用户实测反馈)。
/// 合并成一条后,授权只需一次;条目内部再按 account 键取值。
/// 旧的多条目格式仍会被读取(向后兼容),读到后自动并入合并条目。
/// 进程内缓存:成功值与读取错误分开保存；失败阻断普通读取，主动保存才重试。
/// 目的是消除"一轮下来被问好几次"的体验(每次 SecItemCopyMatching 都可能触发授权框)。
/// Safety invariant: services 由 Mutex 保护(service 注册表)；每个 service 的 lock 保护
/// cached 与整个读取/合并/写入。注册表锁不跨 Keychain IO，私有读写 helper 由调用方持锁。
private final class KeychainServiceState: @unchecked Sendable {
  private static let services = Mutex<[String: KeychainServiceState]>([:])

  // 独立短锁只保护账户名，不跨 Security 调用；主线程发布配置时无需等待读改写。
  @MainActor lazy var publication = ProviderSettingsStore.Publication()
  let invalidPolicy = Mutex(false)
  let unavailable = Mutex<Set<String>>([])
  let removed = Mutex<Set<String>>([])
  // 仅在核实写入时借用上次成功的总包，变更账户一律先经 checkReadable 拦截。
  let previousBundle = Mutex<[String: String]>([:])
  let lock = NSLock()
  var cached: Result<[String: String], KeychainError>?

  static func shared(for service: String) -> KeychainServiceState {
    services.withLock { services in
      if let state = services[service] { return state }
      let state = KeychainServiceState()
      services[service] = state
      return state
    }
  }
}

public struct KeychainStore: ProviderSecretStore, Sendable {
  public static let defaultService = "com.justsaid.provider-api-keys"
  public static let bundleAccount = "__justsaid_all_secrets__"

  private let service: String
  private let security: any SecurityItemAccess
  private let state: KeychainServiceState

  public init(service: String = KeychainStore.defaultService) {
    self.service = service
    security = SystemSecurityItemAccess()
    state = .shared(for: service)
  }

  @_spi(KeychainVerification)
  public init(service: String, security: any SecurityItemAccess) {
    self.service = service
    self.security = security
    state = .shared(for: service)
  }

  struct UnconfirmedWrite: LocalizedError {
    let cause: Error
    var errorDescription: String? { cause.localizedDescription }
  }

  @MainActor var publication: ProviderSettingsStore.Publication { state.publication }

  func setAccountPolicy(unavailable: Set<String>, removed: Set<String>, valid: Bool) {
    state.invalidPolicy.withLock { $0 = !valid }
    state.removed.withLock { $0 = removed }
    state.unavailable.withLock { $0 = unavailable }
  }

  func hasSnapshot(for accounts: Dictionary<String, UInt64>.Keys) -> Bool {
    state.previousBundle.withLock { bundle in accounts.allSatisfy { bundle[$0] != nil } }
  }

  private func checkReadable(_ account: String) throws {
    if state.invalidPolicy.withLock({ $0 }) || state.unavailable.withLock({ $0.contains(account) }) { throw PostMeetingSettingsChanged() }
  }

  private func wasRemoved(_ account: String) -> Bool {
    state.removed.withLock { $0.contains(account) }
  }

  /// 设置写入必须用磁盘原包做比较。普通 load 既可能读到旧缓存，又可能迁移独立项。
  /// `purging` 是删渠道时要彻底删掉的账户：总包写后读回没了，再删同名的旧独立项并核实。
  func commitVerified(
    _ changes: [String: String?], candidates: Set<String>, purging: Set<String> = []
  ) throws {
    state.lock.lock()
    defer { state.lock.unlock() }
    if case .success(let bundle) = state.cached { state.previousBundle.withLock { $0 = bundle } }
    defer { state.previousBundle.withLock { $0 = [:] } }
    func freshBundle() throws -> [String: String] {
      state.cached = nil
      return try loadBundle()
    }
    func legacyValues(missingFrom bundle: [String: String]) throws -> [String: Data] {
      var values: [String: Data] = [:]
      for account in candidates where bundle[account] == nil && !wasRemoved(account) {
        let query: [String: Any] = [
          kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
          kSecAttrAccount as String: account, kSecReturnData as String: true,
          kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = security.copyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { continue }
        guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
        guard let data = result as? Data else { throw KeychainError.corruptedLegacy }
        values[account] = data
      }
      return values
    }
    /// 不取内容，只看独立项还在不在。
    func deleteLegacyItem(_ account: String) throws {
      let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
        kSecAttrAccount as String: account,
      ]
      let status = security.delete(query as CFDictionary)
      guard status == errSecSuccess || status == errSecItemNotFound else {
        throw KeychainError.unexpectedStatus(status)
      }
      let left = security.copyMatching(
        query.merging([kSecReturnData as String: false]) { _, new in new } as CFDictionary, nil)
      guard left == errSecItemNotFound else { throw KeychainError.unexpectedStatus(left) }
    }
    let old = try freshBundle()
    let legacy = try legacyValues(missingFrom: old)
    var expected = old
    for (account, value) in changes { expected[account] = value }
    do {
      // 总包里本来就没有要删的，就不写：没有总包时也不会平白建一个空的。
      if purging.isEmpty || expected != old { try writeBundle(expected) }
      let actual = try freshBundle()
      guard actual == expected else { throw PostMeetingSettingsChanged() }
      for account in purging.sorted() { try deleteLegacyItem(account) }
      // 删除槽不允许再经同名旧项恢复，发布时会持久化禁回退标记。
      let after = try legacyValues(missingFrom: actual)
      for account in candidates where changes[account] == nil {
        guard after[account] == legacy[account] else { throw PostMeetingSettingsChanged() }
      }
    } catch {
      // 写后报错时缓存可能仍是旧值。重新读取也失败时保留失败缓存，禁止旧包覆盖后续更新。
      guard let actual = try? freshBundle(), actual == old,
        let current = try? legacyValues(missingFrom: actual), current == legacy
      else { throw UnconfirmedWrite(cause: error) }
      throw error
    }
  }

  /// 一个就绪探测内只取一次总包。读取旧账户时不并入总包，也不接触运行时缓存。
  func nonInteractiveReader() -> (String) throws -> String? {
    let context = LAContext()
    context.interactionNotAllowed = true
    var bundle: Result<[String: String], Error>?

    func read(_ account: String) throws -> Data? {
      let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account,
        kSecReturnData as String: true,
        kSecMatchLimit as String: kSecMatchLimitOne,
        kSecUseAuthenticationContext as String: context,
      ]
      var result: AnyObject?
      let status = security.copyMatchingNonInteractive(query as CFDictionary, &result)
      if status == errSecItemNotFound { return nil }
      guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
      guard let data = result as? Data else { throw KeychainError.corrupted }
      return data
    }

    return { account in
      try checkReadable(account)
      guard !wasRemoved(account) else { return nil }
      let snapshot = bundle ?? Result {
        guard let data = try read(Self.bundleAccount) else { return [:] }
        return try JSONDecoder().decode([String: String].self, from: data)
      }
      bundle = snapshot
      if let secret = try snapshot.get()[account] { return secret }
      guard let legacy = try read(account) else { return nil }
      guard let secret = String(data: legacy, encoding: .utf8) else {
        throw KeychainError.corruptedLegacy
      }
      return secret
    }
  }

  /// 仅供后台清理。上次普通读取被拒时只尝试非交互快照，不解除其他调用的失败保护。
  func cleanupReader() -> (String) throws -> String? {
    let retry = state.lock.withLock {
      guard case .failure(.unexpectedStatus(let status))? = state.cached else { return false }
      return [errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed, errSecNotAvailable]
        .contains(status)
    }
    return retry ? nonInteractiveReader() : load(account:)
  }

  // MARK: - 合并条目读写

  private func recordReadFailure(_ error: KeychainError) -> KeychainError {
    state.cached = .failure(error)
    return error
  }

  private func loadBundle() throws -> [String: String] {
    if let cached = state.cached { return try cached.get() }
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: Self.bundleAccount,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var result: AnyObject?
    let status = security.copyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { return [:] }
    guard status == errSecSuccess else {
      throw recordReadFailure(.unexpectedStatus(status))
    }
    guard let data = result as? Data,
      let decoded = try? JSONDecoder().decode([String: String].self, from: data)
    else {
      throw recordReadFailure(.corrupted)
    }
    state.cached = .success(decoded)
    return decoded
  }

  private func writeBundle(_ bundle: [String: String]) throws {
    let data = try JSONEncoder().encode(bundle)
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: Self.bundleAccount,
    ]
    let status = security.update(
      query as CFDictionary,
      [kSecValueData as String: data] as CFDictionary
    )
    if status == errSecItemNotFound {
      var newItem = query
      newItem[kSecValueData as String] = data
      newItem[kSecAttrLabel as String] = "JustSaid 凭证(全部)"
      let status = security.add(newItem as CFDictionary, nil)
      guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
    } else {
      guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
    }
    state.cached = .success(bundle)
  }

  public func save(_ secret: String, account: String) throws {
    state.lock.lock()
    defer { state.lock.unlock() }
    // 只有用户主动保存解除读取阻断；必须重新读取，不能把失败当成空包。
    if case .failure? = state.cached { state.cached = nil }
    var bundle = try loadBundle()
    bundle[account] = secret
    try writeBundle(bundle)
  }

  /// 同一把锁下读出现有总包(读取失败就报错,不当成空包),并入本次改动、保留无关账户,
  /// 只提交一次;提交失败时总包和进程内缓存都不变,成功才更新缓存。
  public func commit(_ changes: [String: String?]) throws {
    guard !changes.isEmpty else { return }
    state.lock.lock()
    defer { state.lock.unlock() }
    // 与 `save` 相同:主动保存才解除读取阻断,重新读取。
    if case .failure? = state.cached { state.cached = nil }
    var bundle = try loadBundle()
    for (account, value) in changes {
      bundle[account] = value
    }
    try writeBundle(bundle)
  }

  public func contains(account: String) -> Bool {
    // 禁回退的账户在显式保存新值前一律不可读，总包里的同名遗留项也一样。
    guard (try? checkReadable(account)) != nil, !wasRemoved(account) else { return false }
    if Thread.isMainThread, state.previousBundle.withLock({ $0[account] != nil }) { return true }
    state.lock.lock()
    defer { state.lock.unlock() }
    guard (try? checkReadable(account)) != nil else { return false }
    // 展示用查询保留 Bool 接口；读取失败后不再访问总包或其他旧项。
    guard let bundle = try? loadBundle() else { return false }
    if bundle[account] != nil { return true }
    // 兼容旧的独立条目
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      kSecReturnData as String: false,
    ]
    let status = security.copyMatching(query as CFDictionary, nil)
    if status == errSecSuccess { return true }
    if status != errSecItemNotFound { _ = recordReadFailure(.unexpectedStatus(status)) }
    return false
  }

  /// 供界面摘要与运行时配置的普通读取；读取失败后由主动保存解除阻断。
  /// 密钥本身不应在读回后落盘或写日志。
  public func load(account: String) throws -> String? {
    try checkReadable(account)
    guard !wasRemoved(account) else { return nil }
    if Thread.isMainThread, let value = state.previousBundle.withLock({ $0[account] }) { return value }
    state.lock.lock()
    defer { state.lock.unlock() }
    try checkReadable(account)
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var bundle = try loadBundle()
    if let merged = bundle[account] {
      return merged
    }
    var result: AnyObject?
    let status = security.copyMatching(query as CFDictionary, &result)
    switch status {
    case errSecSuccess:
      guard let data = result as? Data,
        let secret = String(data: data, encoding: .utf8)
      else {
        throw recordReadFailure(.corruptedLegacy)
      }
      // 旧格式读到后并入合并条目,后续不再逐条索要授权。
      bundle[account] = secret
      try? writeBundle(bundle)
      return secret
    case errSecItemNotFound:
      return nil
    default:
      throw recordReadFailure(.unexpectedStatus(status))
    }
  }
}
