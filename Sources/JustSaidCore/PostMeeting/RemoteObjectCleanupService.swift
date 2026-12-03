import Foundation
import os

struct RemoteObjectCleanupResult: Sendable {
  let deletedCount: Int
  let failures: [(StoredObject, Error)]
}

/// Owns the remote-object deletion side effect for the post-meeting orchestrator. The policy is
/// deliberately narrow: one retry for the user-visible cleanup stage, and best-effort deletion for
/// failure unwinding. It does not own pipeline state or meeting metadata.
struct RemoteObjectCleanupService: Sendable {
  private static let logger = Logger(
    subsystem: "com.justsaid.app",
    category: "post-meeting-storage"
  )

  let storage: any StorageProvider

  func deleteWithSingleRetry(_ objects: [StoredObject]) async -> RemoteObjectCleanupResult {
    var deletedCount = 0
    var failures: [(StoredObject, Error)] = []
    for object in objects {
      let startedAt = Date()
      do {
        try await storage.delete(object)
        deletedCount += 1
        let elapsed = String(format: "%.1fs", Date().timeIntervalSince(startedAt))
        Self.logger.notice(
          "delete 完成 key=\(object.identifier, privacy: .public) 耗时=\(elapsed, privacy: .public)"
        )
      } catch {
        do {
          try await storage.delete(object)
          deletedCount += 1
          Self.logger.notice("delete 重试成功 key=\(object.identifier, privacy: .public)")
        } catch {
          Self.logger.error(
            "delete 失败 key=\(object.identifier, privacy: .public) error=\(error.localizedDescription, privacy: .private)"
          )
          failures.append((object, error))
        }
      }
    }
    return RemoteObjectCleanupResult(deletedCount: deletedCount, failures: failures)
  }

  /// 返回删成功的对象,调用方据此划掉上传记录。
  func deleteBestEffort(_ objects: [StoredObject]) async -> [StoredObject] {
    var deleted: [StoredObject] = []
    for object in objects where (try? await storage.delete(object)) != nil {
      deleted.append(object)
    }
    return deleted
  }
}

/// 账本清理的共用规则(续查清理与自动重试同一份):只删原存储。
enum RemoteObjectLedger {
  /// 「待清理」条目按当前存储分两份。和当前存储同一 https 主机(同一账号,只换了桶或容器)的,
  /// 用当前凭证对原地址发删除;主机不同就是别的账号,当前凭证够不着,不发请求。
  static func partition(
    _ entries: [PostMeetingRemoteObject],
    storage: any StorageProvider
  ) -> (targets: [StoredObject], unreachable: [StoredObject]) {
    var targets: [StoredObject] = []
    var unreachable: [StoredObject] = []
    for entry in entries where entry.state == .pending {
      let original = StoredObject(identifier: entry.identifier, objectURL: entry.objectURL)
      if let current = try? storage.storedObject(named: entry.identifier),
        sameStorageHost(current.objectURL, entry.objectURL)
      {
        targets.append(original)
      } else {
        unreachable.append(original)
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
    guard case HTTPTransportError.unsuccessfulStatus(let code, _) = error, code == 401 || code == 403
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

/// 已完成会议里还「待清理」的云端临时录音,再删一次(#257 第 4 条)。App 启动时、存储设置
/// 保存并连通后由 `PostMeetingTaskCoordinator` 发起,与这场会议的其他会后任务互斥。
/// 只发删除请求:不上传、不签名、不提交、不计费;只删原存储,结果写回账本。
public struct PendingRemoteAudioCleanup: Sendable {
  public enum Outcome: Equatable, Sendable {
    case nothingPending
    case finished(deleted: Int, remaining: Int)
  }

  private static let logger = Logger(subsystem: "com.justsaid.app", category: "storage")

  private let storage: any StorageProvider
  private let meetingStore: MeetingStore

  public init(storage: any StorageProvider, meetingStore: MeetingStore) {
    self.storage = storage
    self.meetingStore = meetingStore
  }

  public func run(at paths: MeetingPaths) async -> Outcome {
    guard let metadata = try? meetingStore.read(from: paths),
      metadata.hasPendingRemoteAudioCleanup,
      let ledger = metadata.postMeetingRemoteObjects
    else {
      return .nothingPending
    }
    let (targets, unreachable) = RemoteObjectLedger.partition(ledger, storage: storage)
    let cleanup = await RemoteObjectCleanupService(storage: storage).deleteWithSingleRetry(targets)
    let failedObjects = cleanup.failures.map(\.0)
    let deleted = targets.filter { !failedObjects.contains($0) }
    let failed =
      cleanup.failures.map {
        ($0.0, RemoteObjectLedger.failure($0.1, deleting: $0.0, storage: storage))
      }
      + unreachable.map { ($0, PostMeetingRemoteObject.CleanupFailure.unreachableTarget) }
    do {
      _ = try meetingStore.recordPostMeetingRemoteCleanup(
        deleted: deleted, failed: failed, at: paths)
    } catch {
      Self.logger.error(
        "云端清理重试结果写盘失败 meeting=\(String(metadata.id.uuidString.prefix(8)), privacy: .public) error=\(error.localizedDescription, privacy: .private)"
      )
    }
    Self.logger.notice(
      "云端清理重试 meeting=\(String(metadata.id.uuidString.prefix(8)), privacy: .public) deleted=\(deleted.count, privacy: .public) failed=\(cleanup.failures.count, privacy: .public) unreachable=\(unreachable.count, privacy: .public)"
    )
    return .finished(deleted: deleted.count, remaining: failed.count)
  }
}
