import Foundation
import os

/// 同地址云端临时录音的上传/删除串行闸门(remote-audio-cleanup-timing 票 02):
/// 防止上一轮的删除请求与新一轮向同一 `objectURL` 的上传并发,不同地址互不阻塞。
actor RemoteObjectAddressGate {
  static let shared = RemoteObjectAddressGate()

  private var lockedKeys: Set<String> = []
  private var waiters: [String: [(id: UUID, continuation: CheckedContinuation<Void, Error>)]] = [:]

  func withLock<T: Sendable>(
    for objectURL: URL,
    operation: @Sendable () async throws -> T
  ) async throws -> T {
    let key = objectURL.absoluteString
    try await acquire(key: key)
    defer { release(key: key) }
    return try await operation()
  }

  private func acquire(key: String) async throws {
    if !lockedKeys.contains(key) {
      lockedKeys.insert(key)
      return
    }
    try Task.checkCancellation()
    let waiterID = UUID()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, Error>) in
        if !lockedKeys.contains(key) {
          lockedKeys.insert(key)
          continuation.resume()
        } else if Task.isCancelled {
          continuation.resume(throwing: CancellationError())
        } else {
          waiters[key, default: []].append((waiterID, continuation))
        }
      }
    } onCancel: {
      Task { await self.cancelWaiter(key: key, id: waiterID) }
    }
  }

  private func cancelWaiter(key: String, id: UUID) {
    guard var queue = waiters[key],
      let index = queue.firstIndex(where: { $0.id == id })
    else {
      return
    }
    let removed = queue.remove(at: index)
    if queue.isEmpty {
      waiters.removeValue(forKey: key)
    } else {
      waiters[key] = queue
    }
    removed.continuation.resume(throwing: CancellationError())
  }

  private func release(key: String) {
    if var queue = waiters[key], !queue.isEmpty {
      let next = queue.removeFirst()
      if queue.isEmpty {
        waiters.removeValue(forKey: key)
      } else {
        waiters[key] = queue
      }
      next.continuation.resume()
    } else {
      lockedKeys.remove(key)
    }
  }
}

struct RemoteObjectCleanupResult: Sendable {
  let deleted: [PostMeetingRemoteCleanupTarget]
  let failures: [(PostMeetingRemoteCleanupTarget, Error)]
  let skipped: [PostMeetingRemoteCleanupTarget]

  var deletedCount: Int { deleted.count }
}

/// Owns the remote-object deletion side effect for the post-meeting orchestrator. The policy is
/// deliberately narrow: one retry for the user-visible cleanup stage, and best-effort deletion for
/// failure unwinding. It does not own pipeline state or meeting metadata.
struct RemoteObjectCleanupService: Sendable {
  private enum DeleteAttemptOutcome: Sendable {
    case deleted
    case skipped
    case failed(Error)
  }

  private static let logger = Logger(
    subsystem: "com.justsaid.app",
    category: "post-meeting-storage"
  )

  let storage: any StorageProvider
  let meetingStore: MeetingStore
  let paths: MeetingPaths
  let expectedRecovery: PostMeetingRecoveryCandidate?
  /// 普通任务的归属。每次发删除前和记回执时在会议库锁内核，网络等待在锁外。
  let claim: PostMeetingRunClaim?

  init(
    storage: any StorageProvider,
    meetingStore: MeetingStore,
    paths: MeetingPaths,
    expectedRecovery: PostMeetingRecoveryCandidate? = nil,
    claim: PostMeetingRunClaim? = nil
  ) {
    self.claim = claim
    self.storage = storage
    self.meetingStore = meetingStore
    self.paths = paths
    self.expectedRecovery = expectedRecovery
  }

  private func mayDelete(_ target: PostMeetingRemoteCleanupTarget) -> Bool {
    meetingStore.synchronized {
      if let claim, !meetingStore.mayDeleteAudio(claim, at: paths) { return false }
      return meetingStore.canDeleteRemoteObject(target, at: paths, ifCurrentRecovery: expectedRecovery)
    }
  }

  private func attemptDelete(
    _ target: PostMeetingRemoteCleanupTarget
  ) async -> DeleteAttemptOutcome {
    do {
      return try await RemoteObjectAddressGate.shared.withLock(for: target.object.objectURL) {
        guard mayDelete(target) else { return .skipped }
        try await storage.delete(target.object)
        // 释放同地址闸门前先把本条目划为已删除(核对代次与续查快照),
        // 防止排在闸门后的并发清理读到仍为 .pending 而重复发删。
        do {
          _ = try meetingStore.recordPostMeetingRemoteCleanup(
            deleted: [target],
            failed: [],
            at: paths,
            ifCurrentRecovery: expectedRecovery,
            claim: claim
          )
        } catch {
          Self.logger.error(
            "单对象云端清理写盘失败 key=\(target.object.identifier, privacy: .public) error=\(error.localizedDescription, privacy: .private)"
          )
        }
        return .deleted
      }
    } catch {
      return .failed(error)
    }
  }

  /// `retryOnce`:失败后立即再试一次(默认)。运行期间的过期检查传 false,每次检查每个对象只试一次,
  /// 失败留给下一次检查(票 06 运行期上界,不立即重试)。
  func deleteWithSingleRetry(
    _ targets: [PostMeetingRemoteCleanupTarget],
    retryOnce: Bool = true
  ) async -> RemoteObjectCleanupResult {
    var deleted: [PostMeetingRemoteCleanupTarget] = []
    var failures: [(PostMeetingRemoteCleanupTarget, Error)] = []
    var skipped: [PostMeetingRemoteCleanupTarget] = []
    for target in targets {
      let startedAt = Date()
      switch await attemptDelete(target) {
      case .deleted:
        deleted.append(target)
        let elapsed = String(format: "%.1fs", Date().timeIntervalSince(startedAt))
        Self.logger.notice(
          "delete 完成 key=\(target.object.identifier, privacy: .public) 耗时=\(elapsed, privacy: .public)"
        )
      case .skipped:
        skipped.append(target)
      case .failed(let firstError) where !retryOnce:
        Self.logger.error(
          "delete 失败(本次检查不重试) key=\(target.object.identifier, privacy: .public) error=\(firstError.localizedDescription, privacy: .private)"
        )
        failures.append((target, firstError))
      case .failed:
        switch await attemptDelete(target) {
        case .deleted:
          deleted.append(target)
          Self.logger.notice(
            "delete 重试成功 key=\(target.object.identifier, privacy: .public)"
          )
        case .skipped:
          skipped.append(target)
        case .failed(let retryError):
          Self.logger.error(
            "delete 失败 key=\(target.object.identifier, privacy: .public) error=\(retryError.localizedDescription, privacy: .private)"
          )
          failures.append((target, retryError))
        }
      }
    }
    return RemoteObjectCleanupResult(deleted: deleted, failures: failures, skipped: skipped)
  }

  /// 返回删成功的对象,调用方据此划掉上传记录。
  func deleteBestEffort(
    _ targets: [PostMeetingRemoteCleanupTarget]
  ) async -> [PostMeetingRemoteCleanupTarget] {
    var deleted: [PostMeetingRemoteCleanupTarget] = []
    for target in targets {
      if case .deleted = await attemptDelete(target) {
        deleted.append(target)
      }
    }
    return deleted
  }

  /// 升级前无账本旧会议按名尝试删除:发删除前同样经同地址闸门复核未出现同址新上传。
  func deleteUnrecordedWithSingleRetry(_ objects: [StoredObject]) async -> Int {
    var failedCount = 0
    for object in objects {
      let attempt: @Sendable () async -> DeleteAttemptOutcome = {
        do {
          return try await RemoteObjectAddressGate.shared.withLock(for: object.objectURL) {
            guard
              meetingStore.canDeleteUnrecordedRemoteObject(
                object, at: paths, ifCurrentRecovery: expectedRecovery)
            else {
              return .skipped
            }
            try await storage.delete(object)
            return .deleted
          }
        } catch {
          return .failed(error)
        }
      }
      if case .failed = await attempt() {
        if case .failed = await attempt() {
          failedCount += 1
        }
      }
    }
    return failedCount
  }
}

/// 云端临时对象账本的不变量名(agent-reliability 票 14),经 `InvariantViolationReporter` 上报,
/// 诊断账本 `invariant.violated` 的 `operation` 只带这个名字。口径见 `docs/specs/core/justsaidcore-architecture.md`。
enum RemoteObjectLedgerInvariant: String, CaseIterable, Sendable {
  /// 同名同址条目两次都带代次时,写入后的代次不低于写入前。
  case remoteObjectGenerationNeverDecreases
  /// 同名同址、同一代次(含都无代次)的条目记为 `.deleted` 后不再回到 `.pending`。
  case deletedRemoteObjectStaysDeletedInSameGeneration
}

/// 账本清理的共用规则(续查清理、手动重转清旧与自动重试同一份):只删原存储并核对任务代次。
enum RemoteObjectLedger {
  /// 在元数据锁内比较同一条目的写入前后。只上报,不改写入内容、不改控制流。
  static func checkReplacement(
    of previous: PostMeetingRemoteObject, with next: PostMeetingRemoteObject
  ) {
    if let previousGeneration = previous.runGeneration,
      let nextGeneration = next.runGeneration,
      nextGeneration < previousGeneration
    {
      InvariantViolationReporter.report(
        .remoteObjectGenerationNeverDecreases, source: "RemoteObjectLedger", ledger: .shared)
    }
    if previous.runGeneration == next.runGeneration,
      previous.state == .deleted, next.state == .pending
    {
      InvariantViolationReporter.report(
        .deletedRemoteObjectStaysDeletedInSameGeneration, source: "RemoteObjectLedger",
        ledger: .shared)
    }
  }

  /// 已确认被当前轮取代的旧条目:状态仍待清理、带明确代次且严格早于当前轮次。
  /// 升级前缺少代次(`runGeneration == nil`)的条目绝不推定已被取代。
  static func supersededEntries(
    in ledger: [PostMeetingRemoteObject],
    currentRunGeneration: Int?
  ) -> [PostMeetingRemoteObject] {
    guard let currentRunGeneration else { return [] }
    return ledger.filter { entry in
      entry.state == .pending && entry.runGeneration.map { $0 < currentRunGeneration } == true
    }
  }

  /// 续查拿到终态失败时允许清理的条目:
  /// - 升级前无代次会议(`currentRunGeneration == nil`):沿用整本清理;
  /// - 带代次会议:只清本轮及更早带代次条目,不碰升级前无代次记录或更高代次条目。
  static func terminalFailureEntries(
    in ledger: [PostMeetingRemoteObject],
    currentRunGeneration: Int?
  ) -> [PostMeetingRemoteObject] {
    ledger.filter { entry in
      guard entry.state == .pending else { return false }
      guard let currentRunGeneration else { return true }
      return entry.runGeneration.map { $0 <= currentRunGeneration } == true
    }
  }

  /// 续查成功、会议即将完成时允许清理的条目:含本轮、已取代旧轮与升级前遗留记录,不碰更高代次。
  static func completionEntries(
    in ledger: [PostMeetingRemoteObject],
    currentRunGeneration: Int?
  ) -> [PostMeetingRemoteObject] {
    ledger.filter { entry in
      guard entry.state == .pending else { return false }
      guard let currentRunGeneration, let entryGeneration = entry.runGeneration else { return true }
      return entryGeneration <= currentRunGeneration
    }
  }

  /// 签名地址已失效的条目(票 06 保留期上界):仍待清理、有登记时间且已过 `signedURLLifetime`,
  /// 不论代次与任务终态。没有登记时间的升级前旧条目不算。
  static func expiredEntries(
    in ledger: [PostMeetingRemoteObject],
    signedURLLifetime: TimeInterval,
    now: Date
  ) -> [PostMeetingRemoteObject] {
    ledger.filter { $0.isExpired(signedURLLifetime: signedURLLifetime, now: now) }
  }

  /// 运行期过期检查会去试的条目(票 06 第二轮评审 F2):当前存储够得着(同一 https 主机),且上次没删掉的
  /// 原因不是密钥失效或权限不够(`.credentials`)、也不是原桶拒绝(`.unreachableTarget`)。后两种要用户处理,
  /// 保存存储设置、存储恢复连通、「全部重试」、「现在重试」与 App 启动都会再删;没试过的或上次网络类失败的照常试。
  static func runtimeRetryableEntries(
    _ entries: [PostMeetingRemoteObject],
    storage: any StorageProvider
  ) -> [PostMeetingRemoteObject] {
    entries.filter { entry in
      guard entry.state == .pending,
        entry.lastFailure != .credentials, entry.lastFailure != .unreachableTarget,
        let current = try? storage.storedObject(named: entry.identifier)
      else {
        return false
      }
      return sameStorageHost(current.objectURL, entry.objectURL)
    }
  }

  /// 「待清理」条目按当前存储分两份。和当前存储同一 https 主机(同一账号,只换了桶或容器)的,
  /// 用当前凭证对原地址发删除;主机不同就是别的账号,当前凭证够不着,不发请求。
  /// `requiringRegisteredAt`:过期删除用,发删前与写回时还核对登记时间没变。
  static func partition(
    _ entries: [PostMeetingRemoteObject],
    storage: any StorageProvider,
    requiringRegisteredAt: Bool = false
  ) -> (targets: [PostMeetingRemoteCleanupTarget], unreachable: [PostMeetingRemoteCleanupTarget]) {
    var targets: [PostMeetingRemoteCleanupTarget] = []
    var unreachable: [PostMeetingRemoteCleanupTarget] = []
    for entry in entries where entry.state == .pending {
      let target = PostMeetingRemoteCleanupTarget(
        entry: entry, requiringRegisteredAt: requiringRegisteredAt)
      if let current = try? storage.storedObject(named: entry.identifier),
        sameStorageHost(current.objectURL, entry.objectURL)
      {
        targets.append(target)
      } else {
        unreachable.append(target)
      }
    }
    return (targets, unreachable)
  }

  /// 原地址拒绝(401/403)分两种:地址和当前存储算出的一样,是密钥失效或权限不够,更新密钥能删;
  /// 桶或容器不同(同一账号换了桶),令牌常只授权一个桶,R2 密钥又按账号存,「更新密钥」做不到,
  /// 实情是录音在之前用的存储里,切回那个存储才删得掉。
  static func failure(
    _ error: Error,
    deleting object: StoredObject,
    storage: (any StorageProvider)?
  ) -> PostMeetingRemoteObject.CleanupFailure {
    guard case HTTPTransportError.unsuccessfulStatus(let code, _) = error,
      code == 401 || code == 403
    else {
      return .transient
    }
    guard let current = try? storage?.storedObject(named: object.identifier),
      current.objectURL != object.objectURL
    else {
      return .credentials
    }
    return .unreachableTarget
  }

  /// 同一 https 主机:R2 与 Azure 的主机就是账号,桶或容器在路径里;火山 TOS 把桶放进主机名,
  /// 换桶即视作够不着。
  static func sameStorageHost(_ current: URL, _ original: URL) -> Bool {
    current.scheme?.lowercased() == "https" && original.scheme?.lowercased() == "https"
      && current.host?.lowercased() == original.host?.lowercased()
      && current.port == original.port
  }
}

/// 云端临时录音还「待清理」的会议,再删一次(#257 第 4 条;票 06)。App 启动时、存储设置
/// 保存并连通后由 `PostMeetingTaskCoordinator` 发起,与这场会议的其他会后任务互斥。
/// 删哪些:ASR 已结算会议的待清理条目，加上任何状态下签名地址已失效的条目
/// (传了 `signedURLLifetime` 时)。只发删除请求:不上传、不签名、不提交、不计费;只删原存储,结果写回账本。
public struct PendingRemoteAudioCleanup: Sendable {
  public enum Outcome: Equatable, Sendable {
    case nothingPending
    case finished(deleted: Int, remaining: Int)
  }

  /// 删哪些(票 06):
  /// - `all`:ASR 已结算会议的待清理条目加已过期条目,失败立即再试一次(启动、存储连通、「全部重试」、「现在重试」);
  /// - `expiredOnly`:只删签名已失效的条目,每个对象只试一次(App 运行期间的过期检查)。未过期的待清理条目
  ///   重试频率不变,不被运行期检查提前重试。
  public enum Scope: Equatable, Sendable {
    case all
    case expiredOnly
  }

  private static let logger = Logger(subsystem: "com.justsaid.app", category: "storage")

  private let storage: any StorageProvider
  private let meetingStore: MeetingStore
  private let signedURLLifetime: TimeInterval?
  private let now: @Sendable () -> Date
  private let scope: Scope

  public init(
    storage: any StorageProvider,
    meetingStore: MeetingStore,
    signedURLLifetime: TimeInterval? = nil,
    scope: Scope = .all,
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.storage = storage
    self.meetingStore = meetingStore
    self.signedURLLifetime = signedURLLifetime
    self.scope = scope
    self.now = now
  }

  public func run(at paths: MeetingPaths) async -> Outcome {
    guard let metadata = try? meetingStore.read(from: paths),
      let ledger = metadata.postMeetingRemoteObjects
    else {
      return .nothingPending
    }
    let settled = scope == .all
      ? meetingStore.settledRemoteAudioCleanupEntries(at: paths, metadata: metadata) : []
    // 已过期、但不在已完成/最终失败那份里的条目(例如中断待续查的会议):带登记时间核对,
    // 发删前在同地址闸门内确认还是那一次登记。
    var expired: [PostMeetingRemoteObject] = []
    if let signedURLLifetime {
      expired = RemoteObjectLedger.expiredEntries(
        in: ledger, signedURLLifetime: signedURLLifetime, now: now()
      ).filter { entry in !settled.contains(entry) }
      if scope == .expiredOnly {
        // 运行期检查:够不着的、密钥或权限类失败的不发请求也不写盘。
        expired = RemoteObjectLedger.runtimeRetryableEntries(expired, storage: storage)
      }
    }
    guard !settled.isEmpty || !expired.isEmpty else { return .nothingPending }
    let settledParts = RemoteObjectLedger.partition(settled, storage: storage)
    let expiredParts = RemoteObjectLedger.partition(
      expired, storage: storage, requiringRegisteredAt: true)
    let unreachable = settledParts.unreachable + expiredParts.unreachable
    let cleanup = await RemoteObjectCleanupService(
      storage: storage, meetingStore: meetingStore, paths: paths
    ).deleteWithSingleRetry(
      settledParts.targets + expiredParts.targets, retryOnce: scope == .all)
    let failed =
      cleanup.failures.map {
        ($0.0, RemoteObjectLedger.failure($0.1, deleting: $0.0.object, storage: storage))
      }
      + unreachable.map { ($0, PostMeetingRemoteObject.CleanupFailure.unreachableTarget) }
    do {
      _ = try meetingStore.recordPostMeetingRemoteCleanup(
        deleted: cleanup.deleted, failed: failed, at: paths)
    } catch {
      Self.logger.error(
        "云端清理重试结果写盘失败 meeting=\(String(metadata.id.uuidString.prefix(8)), privacy: .public) error=\(error.localizedDescription, privacy: .private)"
      )
    }
    Self.logger.notice(
      "云端清理重试 meeting=\(String(metadata.id.uuidString.prefix(8)), privacy: .public) expired=\(expired.count, privacy: .public) deleted=\(cleanup.deletedCount, privacy: .public) failed=\(cleanup.failures.count, privacy: .public) unreachable=\(unreachable.count, privacy: .public) skipped=\(cleanup.skipped.count, privacy: .public)"
    )
    return .finished(deleted: cleanup.deletedCount, remaining: failed.count)
  }
}
