import Foundation

/// 会议页详情头「云端临时录音还没删掉」那一行(2026-12-03 #257,设计系统 README「提示」)。
///
/// 删掉云端临时录音是 JustSaid 的事:App 启动时、存储设置保存并连通后会自动再删。
/// 所以文案只说 App 内能做的事,不让用户去存储后台操作。只给已完成的会议出这一行,
/// 会后处理失败的会议由失败提示负责。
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
    switch reason {
    case .willRetry:
      return "云端临时录音还没删掉，JustSaid 会自动再试。"
    case .credentials:
      return "云端临时录音还没删掉：对象存储的密钥失效或权限不够。更新密钥后会自动删掉。"
    case .previousStorage(let location):
      let place = location.isEmpty ? "之前用的存储" : "之前用的存储「\(location)」"
      return "云端临时录音还在\(place)里。切回那个存储后会自动删掉。"
    }
  }

  public var action: Action {
    reason == .willRetry ? .retryNow : .openSettings
  }

  public var actionTitle: String {
    action == .retryNow ? "现在重试" : "去设置"
  }
}

extension MeetingMetadata {
  /// 精转已完成、账本里还有「待清理」对象。自动重试只挑这些会议。
  public var hasPendingRemoteAudioCleanup: Bool {
    status == .completed
      && (postMeetingRemoteObjects ?? []).contains { $0.state == .pending }
  }

  public var remoteAudioCleanupNotice: RemoteAudioCleanupNotice? {
    guard hasPendingRemoteAudioCleanup else { return nil }
    return RemoteAudioCleanupNotice(pending: postMeetingRemoteObjects ?? [])
  }
}
