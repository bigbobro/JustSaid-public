import Foundation

/// 会议页详情头「云端临时录音还没删掉」那一行(2026-12-03 #257,设计系统 README「提示」)。
///
/// 删掉云端临时录音是 JustSaid 的事:App 启动时、存储设置保存并连通后会自动再删。
/// 所以文案只说 App 内能做的事,不让用户去存储后台操作。已完成和最终失败(票 06,
/// `hasFinalPostMeetingFailure`)的会议按 `remoteAudioCleanupEntries` 出这一行,最终失败的会议同时有失败提示,
/// 两行上下排列。中断待续查与处理中的会议只看签名已失效、仍待清理且账本记过删除失败原因的条目(票 08):
/// 没过期的火山可能还要读,不提示;过期了但还没试过删的,等自动清理去删,也不提示。
public struct RemoteAudioCleanupNotice: Equatable, Sendable {
  public enum Reason: Equatable, Sendable {
    /// 网络或服务出错,或还没试过。
    case willRetry
    /// 原桶拒绝(401/403):密钥失效或权限不够。
    case credentials
    /// 录音在之前用的存储里,当前密钥删不到(别的账号,或同账号换了桶后原桶拒绝)。
    /// `location` 是桶名或容器名,可能为空。
    case previousStorage(location: String)
  }

  public enum Action: Equatable, Sendable {
    case retryNow
    case openSettings
  }

  public let reason: Reason

  /// 一场会几种原因都有时只露一种:之前的存储、密钥、自动再试。前两种要用户在设置里改,
  /// 改完才删得掉;自动再试那种不用管。
  public init?(pending: [PostMeetingRemoteObject]) {
    let pending = pending.filter { $0.state == .pending }
    guard !pending.isEmpty else { return nil }
    if let elsewhere = pending.first(where: { $0.lastFailure == .unreachableTarget }) {
      reason = .previousStorage(location: elsewhere.storageLocationName)
    } else if pending.contains(where: { $0.lastFailure == .credentials }) {
      reason = .credentials
    } else {
      reason = .willRetry
    }
  }

  public var text: String {
    text(storageAvailable: true, isCleaning: false)
  }

  public func text(storageAvailable: Bool, isCleaning: Bool = false) -> String {
    if isCleaning {
      return "正在清理云端临时录音，完成前暂不能重新精转。"
    }
    switch reason {
    case .willRetry:
      if !storageAvailable {
        return "云端临时录音还没删掉：对象存储配置不完整或缺少密钥。补全配置后会自动删掉；按教程设过自动删除规则的，约 3 天内会由存储桶删掉。"
      }
      return "云端临时录音还没删掉，JustSaid 会自动再试。"
    case .credentials:
      return "云端临时录音还没删掉：对象存储的密钥失效或权限不够。更新密钥后会自动删掉；按教程设过自动删除规则的，约 3 天内会由存储桶删掉。"
    case .previousStorage(let location):
      let place = location.isEmpty ? "之前用的存储" : "之前用的存储「\(location)」"
      return "云端临时录音还在\(place)里，换了存储后 JustSaid 删不到；切回原存储会自动删掉，按教程设过自动删除规则的约 3 天内会由存储桶删掉。"
    }
  }

  public var action: Action {
    action(storageAvailable: true)
  }

  public func action(storageAvailable: Bool) -> Action {
    reason == .willRetry && storageAvailable ? .retryNow : .openSettings
  }

  public var actionTitle: String {
    actionTitle(storageAvailable: true, isCleaning: false)
  }

  public func actionTitle(storageAvailable: Bool, isCleaning: Bool = false) -> String {
    if isCleaning { return "清理中…" }
    return action(storageAvailable: storageAvailable) == .retryNow ? "现在重试" : "去设置"
  }
}

/// 设置页「对象存储」区域的待清理总览与切换前提醒文案（2026-12-04 票 03）。
/// 按场统计仍有清理提示且未点「知道了」的会议；已点「知道了」的会议保留账本记录，
/// 以后切回原存储或点「全部重试」时仍由 `startPendingRemoteAudioCleanups` 尝试删除。
public struct PendingRemoteAudioCleanupSummary: Equatable, Sendable {
  public let totalCount: Int
  public let willRetryCount: Int
  public let credentialsCount: Int
  public let previousStorageCount: Int

  public init(notices: [RemoteAudioCleanupNotice]) {
    totalCount = notices.count
    var willRetry = 0
    var credentials = 0
    var previousStorage = 0
    for notice in notices {
      switch notice.reason {
      case .willRetry: willRetry += 1
      case .credentials: credentials += 1
      case .previousStorage: previousStorage += 1
      }
    }
    willRetryCount = willRetry
    credentialsCount = credentials
    previousStorageCount = previousStorage
  }

  public static let empty = PendingRemoteAudioCleanupSummary(notices: [])

  public var isEmpty: Bool { totalCount == 0 }

  /// 设置页副标题里的原因概览。
  public var detailText: String {
    var parts: [String] = []
    if willRetryCount > 0 { parts.append("\(willRetryCount) 场等待重试") }
    if credentialsCount > 0 { parts.append("\(credentialsCount) 场密钥或权限需更新") }
    if previousStorageCount > 0 { parts.append("\(previousStorageCount) 场在之前用的存储里") }
    return parts.joined(separator: "，")
  }

  /// 设置页「云端临时录音」行的说明文案。
  public func overviewText(isCleaning: Bool) -> String {
    if isCleaning {
      return "正在清理待删除的云端临时录音…"
    }
    guard !isEmpty else { return "" }
    return "\(totalCount) 场待清理（\(detailText)）"
  }

  /// 切换对象存储（换提供方、换账号或换桶/容器）前的提醒正文。
  public var switchWarningMessage: String {
    let lead =
      previousStorageCount == 0
      ? "当前存储里还有 \(totalCount) 场会议的临时录音还没删掉。"
      : "还有 \(totalCount) 场会议的云端临时录音还没删掉。"
    return lead + "切走后 JustSaid 可能删不到这些录音；按教程设过自动删除规则的，约 3 天内会由存储桶删掉。"
  }
}

extension MeetingMetadata {
  /// 仅按精转终态即可安全删除的条目(票 06):
  /// - 已完成:账本里全部待清理条目;
  /// - 最终失败(`hasFinalPostMeetingFailure`):`RemoteObjectLedger.terminalFailureEntries`,
  ///   不碰带代次会议里升级前缺少代次的条目(票 02 原则);
  /// - 其余(中断待续查、处理中):空。这类会议只按保留期上界删已过期条目,提示另见 `remoteAudioCleanupNotice(at:)`。
  public var remoteAudioCleanupEntries: [PostMeetingRemoteObject] {
    let ledger = postMeetingRemoteObjects ?? []
    if status == .completed {
      return ledger.filter { $0.state == .pending }
    }
    if hasFinalPostMeetingFailure {
      return RemoteObjectLedger.terminalFailureEntries(
        in: ledger, currentRunGeneration: postMeetingRunGeneration)
    }
    return []
  }

  /// 精转已完成或最终失败、账本里还有要删的「待清理」对象。自动重试挑这些会议（含已点「知道了」的
  /// 会议，切回原存储后仍能自动删）。
  public var hasPendingRemoteAudioCleanup: Bool {
    !remoteAudioCleanupEntries.isEmpty
  }

  /// 签名地址已失效、仍待清理的条目(票 06 保留期上界),不论会议状态。
  public func expiredRemoteAudioEntries(
    signedURLLifetime: TimeInterval, now: Date
  ) -> [PostMeetingRemoteObject] {
    RemoteObjectLedger.expiredEntries(
      in: postMeetingRemoteObjects ?? [], signedURLLifetime: signedURLLifetime, now: now)
  }

  public var remoteAudioCleanupNotice: RemoteAudioCleanupNotice? {
    remoteAudioCleanupNotice(at: Date())
  }

  /// 会议页提示与设置页总览共用的口径。已完成、最终失败:`remoteAudioCleanupEntries`。
  /// 其余(中断待续查、处理中,票 08):`now` 时签名已失效、仍待清理且有失败原因的条目;失败发生在过期前还是
  /// 过期后不区分。没过期的条目不进提示,也不决定原因。「现在重试」「全部重试」照旧由
  /// `PendingRemoteAudioCleanup` 只删已过期条目。点过「知道了」的一律不出。
  public func remoteAudioCleanupNotice(
    at now: Date,
    signedURLLifetime: TimeInterval = PostMeetingPipelineConfiguration().signedURLLifetime
  ) -> RemoteAudioCleanupNotice? {
    guard remoteAudioCleanupNoticeDismissed != true else { return nil }
    if status == .completed || hasFinalPostMeetingFailure {
      return RemoteAudioCleanupNotice(pending: remoteAudioCleanupEntries)
    }
    let expired = expiredRemoteAudioEntries(signedURLLifetime: signedURLLifetime, now: now)
    return RemoteAudioCleanupNotice(pending: expired.filter { $0.lastFailure != nil })
  }
}
