import JustSaidCore
import SwiftUI

/// 「排除时间段」UI 入口的共享逻辑(08-14 单)。数据契约在 Core
/// (`docs/specs/core/exclusion-ranges-contract.md`),这里只做覆盖判定、
/// 话题时间标签解析与会中常驻细带——读写一律走 `MeetingStore` 四个 API,
/// 本文件不碰 meeting.json,更不碰 transcript.md。
enum ExclusionUI {
  /// 契约 origin 的四个合法取值。origin 是自由字符串、无编译期约束,
  /// 所有写入入口只允许从这里取,新增取值先改契约 spec。
  enum Origin {
    static let liveToggle = "liveToggle"
    static let liveRetro = "liveRetro"
    static let bulletMark = "bulletMark"
    static let postSelect = "postSelect"
  }

  /// 完整转写传原文行键以精确匹配，没记行键的按整秒比（和 `ExclusionPolicy` 同一份边界）；
  /// 会中传的是精确时间，不带行键。
  /// 必须用原始 excludedRanges 自己判:
  /// `ExclusionPolicy` 把区间归并了,按 id 撤销时拿不到归并前的记录。
  /// 多条同时覆盖(会中开区间压住会前已封口的段)时,优先撤会中标记
  /// (liveRetro/liveToggle),再撤最短区间——误标的通常是更具体的那条。
  static func coveringRange(
    at time: TimeInterval,
    in ranges: [ExcludedRange],
    transcriptLineKey: String? = nil
  ) -> ExcludedRange? {
    let covering = ranges.filter { range in
      if let transcriptLineKey {
        return range.transcriptLineKeys?.contains(transcriptLineKey)
          ?? range.wholeSecondBounds.contains { $0.contains(time) }
      }
      return range.exactBounds.contains { $0.contains(time) }
    }
    let live = covering.filter {
      $0.origin == Origin.liveRetro || $0.origin == Origin.liveToggle
    }
    let candidates = live.isEmpty ? covering : live
    return candidates.min { lhs, rhs in
      (lhs.end ?? .infinity) - lhs.start < (rhs.end ?? .infinity) - rhs.start
    }
  }

  struct Restorable: Identifiable, Equatable {
    /// 要撤的那条排除记录。
    let id: UUID
    let title: String
  }

  /// 这句没被排除，但引用过它的话题或要点排除了：这句别的内容也在用，所以留着、不变灰。
  /// 回执收了以后，从这句的右键菜单还能撤回来：一个话题一项；单独排除的几条名字一样，只列最近的，撤了再列下一条。
  static func restorable(
    quoting time: TimeInterval, in ranges: [ExcludedRange], names: [String: String] = [:]
  ) -> [Restorable] {
    var latest: [UUID?: Restorable] = [:]
    var order: [UUID?] = []
    for range in ranges {
      guard let topic = range.topic, topic.covers(second: time) else { continue }
      let key = topic.itemID == nil ? topic.id : nil
      if latest[key] == nil { order.append(key) }
      latest[key] = Restorable(id: range.id, title: restoreTitle(topic, names: names))
    }
    return order.compactMap { latest[$0] }
  }

  private static func restoreTitle(_ topic: ExcludedTopic, names: [String: String]) -> String {
    guard topic.itemID == nil else { return "恢复已排除的一条" }
    let name = MeetingTranscriptSnapshot.renderSpeakerReferences(topic.title ?? "", names: names)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { return "恢复已排除的话题" }
    return "恢复已排除的话题「\(name.count > nameLimit ? name.prefix(nameLimit) + "…" : name)」"
  }

  /// 菜单里话题名最多写这么多字。
  private static let nameLimit = 16

  /// 最近的未封口区间(start 最大者)。「结束闲聊」与散会兜底封的都是它;
  /// 不限 origin——liveRetro 追标的开区间同样靠这个开关封口。
  static func openRange(in ranges: [ExcludedRange]) -> ExcludedRange? {
    ranges.filter { $0.end == nil }.max { $0.start < $1.start }
  }

  /// 解析话题块的 `timeRangeLabel`(如 "00:12:03–00:18:40")。
  /// 镜像 Core `ExclusionPolicy.topicRange` 的私有逻辑(分隔符集一致);
  /// 它不对外,UI 侧只能自写一份。解析失败返回 nil。只用来取起点和显示,排除不看它。
  static func topicRangeSeconds(_ label: String) -> ClosedRange<TimeInterval>? {
    let parts =
      label
      .components(separatedBy: CharacterSet(charactersIn: "–—-~至"))
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    guard
      parts.count == 2,
      let start = TranscriptAnchor(timecode: parts[0]).seconds,
      let end = TranscriptAnchor(timecode: parts[1]).seconds,
      start <= end
    else {
      return nil
    }
    return start...end
  }
}

/// 「不进纪要」小标记(08-14):会中实时段与会后转写行共用,灰阶描边款,
/// 只是状态、不需要行动——权重对齐 ✓✎● 那一档。只用灰阶不占色相,
/// 与发言人高亮(并行任务)不冲突。
struct ExcludedMarker: View {
  var body: some View {
    Text("不进纪要")
      .font(.system(size: Tokens.V1.Text.micro.size, weight: .semibold))
      .foregroundStyle(Tokens.V1.Color.ink3)
      .padding(.horizontal, Tokens.V1.Space.s2xs)
      .padding(.vertical, Tokens.V1.Space.s2xs)
      .overlay(Capsule().stroke(Tokens.V1.Color.rule, lineWidth: Tokens.V1.Size.controlRuleWidth))
  }
}

/// 右键排除一条或整块话题以后的回执。内容当场就没了，得说一声是谁拿走的，还能拿回来。
struct ChatExclusionReceipt: View {
  /// 这次加的那条排除记录。
  let rangeID: UUID
  /// 排除的是一条要点，不是整个话题。
  var isOneItem = false
  let onUndo: (UUID) -> Void
  let onExpire: () -> Void

  var body: some View {
    let message = isOneItem ? "已排除这一条" : "已排除这个话题"
    V1Receipt(message: message) {
      Button("撤销") { onUndo(rangeID) }
        .runtimeAccessibilityIdentifier("cockpit.exclusion.receipt.undo")
    }
    .runtimeAccessibilityIdentifier("cockpit.exclusion.receipt", probeLabel: message)
    .task(id: rangeID) {
      do { try await Task.sleep(for: .seconds(Tokens.V1.Motion.receipt)) } catch { return }
      onExpire()
    }
  }
}

/// 「闲聊中」常驻细带(08-14):只要存在未封口的排除区间就必须常驻显眼——
/// 开区间的语义是「start 之后整场不进纪要」,隐蔽状态会悄悄吞掉后半场纪要。
/// 显隐判断收在视图内部(验证红线 6),调用点无条件实例化。
/// 样式对齐 legHealthBanner:amber 底 + warn 字 + 底部细线,chrome 不走 textScale。
public struct ChatExclusionBanner: View {
  /// 未封口区间的起点(会议时间轴秒);nil = 没有闲聊在进行,整条结构不存在。
  public let openRangeStart: TimeInterval?
  public let onClose: () -> Void

  public init(openRangeStart: TimeInterval?, onClose: @escaping () -> Void) {
    self.openRangeStart = openRangeStart
    self.onClose = onClose
  }

  public var body: some View {
    if let openRangeStart {
      NoticeShell(
        level: .warn,
        systemImage: "bubble.left.and.bubble.right.fill",
        text: "闲聊中：从 \(MeetingClock.label(seconds: openRangeStart)) 起的内容不进纪要"
      ) {
        Button("结束闲聊", action: onClose)
          .buttonStyle(.v1Outline)
          .accessibilityLabel("结束闲聊，之后的会议内容重新进纪要")
          .runtimeAccessibilityIdentifier("toolbar.chat-banner.close")
      }
      .runtimeAccessibilityIdentifier("toolbar.chat-banner")
    }
  }
}
