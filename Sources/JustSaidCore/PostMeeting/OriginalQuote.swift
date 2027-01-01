import Foundation

/// 「原话」的一处出处（meeting-recap 票 03）。只取纪要条目上已有的锚点，不按时间远近、相似词或会中快照推断。
public struct OriginalQuoteSource: Equatable, Sendable {
  public enum Role: Equatable, Sendable {
    /// 这条内容自己的锚点。
    case statement
    /// 决策里某一方的提议。
    case proposal(speaker: String)
    /// 分歧里某一方的说法。
    case position(speaker: String)
    /// 分歧收口的地方。
    case resolution
    /// 行动后来的更新。
    case update(String)
    /// 纪要记下的改动处。识别更正、复核改写也会留下它，所以它不说明会上改了决定；
    /// 明确撤回由阅读投影的 `withdrawn` 表达，不由这里推断。
    case revision(originalText: String)
  }

  public let role: Role
  public let anchor: TranscriptAnchor

  public init(role: Role, anchor: TranscriptAnchor) {
    self.role = role
    self.anchor = anchor
  }
}

public enum OriginalQuote {
  /// 阅读投影里一条引用的全部出处。引用只在同一份文档里有效，越界或找不到的行动返回空。
  public static func sources(for item: MeetingRecap.Item, in recap: MeetingRecap) -> [OriginalQuoteSource] {
    let document = recap.document
    switch item {
    case .conclusion(let index):
      return document.coreConclusions.indices.contains(index)
        ? sources(for: document.coreConclusions[index]) : []
    case .discussion(let index):
      return document.keyDiscussions.indices.contains(index)
        ? sources(for: document.keyDiscussions[index]) : []
    case .decision(let index):
      return document.decisions.indices.contains(index)
        ? sources(for: document.decisions[index]) : []
    case .action(let id):
      // 旧稿里同一个 UUID 可能挂着不同事项：引用认不出是哪一行，就不给出处。拿着具体那一行的调用方用 `sources(for: SummaryActionItem)`。
      let matches = document.actionItems.filter { $0.id == id }
      return matches.count == 1 ? sources(for: matches[0]) : []
    case .question(let index):
      return document.openQuestions.indices.contains(index)
        ? sources(for: document.openQuestions[index]) : []
    }
  }

  public static func sources(for text: AnchoredText) -> [OriginalQuoteSource] {
    unique([
      text.anchor.map { .init(role: .statement, anchor: $0) },
      text.revision.flatMap { trace in
        trace.revisedAt.map { .init(role: .revision(originalText: trace.originalText), anchor: $0) }
      },
    ])
  }

  public static func sources(for conclusion: MeetingConclusion) -> [OriginalQuoteSource] {
    sources(for: conclusion.content)
  }

  public static func sources(for decision: MeetingDecision) -> [OriginalQuoteSource] {
    unique(
      [decision.anchor.map { .init(role: .statement, anchor: $0) }]
        + decision.options.map { option in
          option.anchor.map { .init(role: .proposal(speaker: option.speaker), anchor: $0) }
        })
  }

  public static func sources(for action: SummaryActionItem) -> [OriginalQuoteSource] {
    unique(
      [action.recordedAt.map { .init(role: .statement, anchor: $0) }]
        + action.updates.map { update in
          update.anchor.map { .init(role: .update(update.text), anchor: $0) }
        })
  }

  public static func sources(for question: MeetingOpenItem) -> [OriginalQuoteSource] {
    let disagreement = question.disagreement
    return unique(
      sources(for: question.content).map(Optional.some)
        + (disagreement?.positions ?? []).map { position in
          position.anchor.map { .init(role: .position(speaker: position.speaker), anchor: $0) }
        }
        + [disagreement?.resolvedAt.map { .init(role: .resolution, anchor: $0) }])
  }

  private static func unique(_ candidates: [OriginalQuoteSource?]) -> [OriginalQuoteSource] {
    var result: [OriginalQuoteSource] = []
    for case let candidate? in candidates where !result.contains(candidate) {
      result.append(candidate)
    }
    return result
  }
}

/// 一处出处在这场会里落到哪里。
public enum OriginalQuoteSpot: Equatable, Sendable {
  /// 时间写法解析不了、超出会议时长，或这场会没有可定位的转写：不给跳转，也不给回听。
  case unlocatable
  case located(OriginalQuoteLocation)
}

public struct OriginalQuoteLocation: Equatable, Sendable {
  /// 锚点在会议时间轴上的秒数，也是回听起点。
  public let seconds: TimeInterval
  /// 完整转写里要定位的那一行（锚点所在的发言），跳转按它落行，不再按时间就近另找。
  public let lineKey: String
  /// 落在排除的内容上：不给摘录，也不给回听；完整转写里本来就灰显它，照常可打开。
  public let isExcluded: Bool
  /// 前一条未排除的发言加上命中行。排除时为空。
  public let excerpt: [TranscriptSpeechLine]
  /// 回听到这里为止：起点之后最近的排除时间段起点或被排除发言的起点；有整人排除的会议再以下一行起点为限。
  /// nil 表示一直放到录音结束。
  public let listenUntil: TimeInterval?
  /// 能不能回听：排除内容上不能；截止点不在起点之后（同秒、没有下一行、时间不明）也不能。
  public let canListen: Bool
}

/// 一场会的「原话」时间轴：同一份转写行、会议时长与排除记录。纯值，不读盘。
public struct OriginalQuoteTimeline: Sendable {
  /// 全部发言行，按原文顺序；时间写法解析不了的行 `seconds` 为 nil，留着它才不会把句尾越过去。
  private let lines: [(line: TranscriptSpeechLine, seconds: TimeInterval?)]
  package let duration: TimeInterval?
  package let transcriptVersion: String?
  private let ordered: [(seconds: TimeInterval, key: String)]
  private let exclusions: ExclusionPolicy

  /// `duration` 用会议时间轴上的录音时长（`MeetingMetadata.recordedDuration`）。
  /// 缺时长且尚未加载音轨时，以最后一行发言的起点为上限。
  public init(rows: [TranscriptDisplayRow], duration: TimeInterval?, exclusions: ExclusionPolicy, transcriptVersion: String? = nil) {
    self.transcriptVersion = transcriptVersion
    lines = rows.compactMap { row in
      guard case .speech(let line) = row else { return nil }
      return (line, TranscriptAnchor(timecode: line.timestamp).seconds)
    }
    ordered = lines.compactMap { entry in
      entry.seconds.map { (seconds: $0, key: entry.line.overrideKey) }
    }.sorted { $0.seconds < $1.seconds }
    self.duration = duration
    self.exclusions = exclusions
  }

  /// 判定顺序与票 03「回听规则表」一致：0 → A2/B2 → 普通会议 A3、A1 → 整人排除会议 B3、B4、B5、B1/B6。
  public func locate(_ anchor: TranscriptAnchor) -> OriginalQuoteSpot {
    guard let seconds = anchor.seconds else { return .unlocatable }
    return locate(seconds: seconds)
  }

  /// 高频进度只查行键。相同起点优先用户点中的行，未指定时与 locate 一样取最后一行。
  package func currentLine(at seconds: TimeInterval, preferred: String? = nil) -> String? {
    var low = 0
    var high = ordered.count
    while low < high {
      let mid = low + (high - low) / 2
      if ordered[mid].seconds <= seconds { low = mid + 1 } else { high = mid }
    }
    guard low > 0 else { return nil }
    let last = ordered[low - 1]
    if let preferred {
      while low > 0 && ordered[low - 1].seconds == last.seconds {
        low -= 1
        if ordered[low].key == preferred { return preferred }
      }
    }
    return last.key
  }

  package func sentence(at seconds: TimeInterval) -> Range<TimeInterval>? {
    guard let start = ordered.last(where: { $0.seconds <= seconds })?.seconds else { return nil }
    let end = ordered.first(where: { $0.seconds > start })?.seconds ?? .infinity
    return start..<end
  }

  /// 拖动保留小数秒，不能经整秒时间码取整后再判断排除。
  package func locate(seconds: TimeInterval, loadedDuration: TimeInterval? = nil) -> OriginalQuoteSpot {
    let starts = lines.compactMap(\.seconds)
    guard seconds.isFinite, seconds >= 0, let first = starts.min(),
      let limit = duration ?? loadedDuration ?? starts.max(), seconds <= limit
    else { return .unlocatable }
    let hitStart = starts.filter { $0 <= seconds }.max() ?? first
    // 同一秒开头的几行一起算，与它们在文件里的先后无关：其中任何一行被排除，这一处就按排除处理。
    let sameStart = lines.indices.filter { lines[$0].seconds == hitStart }
    let isExcluded = { (index: Int) in exclusions.isExcluded(line: lines[index].line) }
    let hitIndex = sameStart.last { !isExcluded($0) } ?? sameStart[sameStart.count - 1]
    let lineKey = lines[hitIndex].line.overrideKey
    if sameStart.contains(where: isExcluded) || exclusions.isExcluded(time: seconds) {
      return .located(.init(seconds: seconds, lineKey: lineKey, isExcluded: true, excerpt: [], listenUntil: nil, canListen: false))
    }
    let previous = hitIndex > 0 && !isExcluded(hitIndex - 1) ? [lines[hitIndex - 1].line] : []
    let excerpt = previous + [lines[hitIndex].line]
    func located(_ excerpt: [TranscriptSpeechLine], until: TimeInterval?) -> OriginalQuoteSpot {
      .located(
        .init(
          seconds: seconds, lineKey: lineKey, isExcluded: false, excerpt: excerpt, listenUntil: until,
          canListen: until.map { $0 > seconds } ?? true))
    }
    let nextExcludedLine = lines.indices.compactMap { isExcluded($0) ? lines[$0].seconds : nil }.filter { $0 > seconds }.min()
    let nextRange = exclusions.normalizedRanges.map(\.lowerBound).filter { $0 > seconds }.min()
    let until = [nextExcludedLine, nextRange].compactMap { $0 }.min()

    guard exclusions.excludesSpeakers else {
      // A3：时间不明的被排除行不知道从哪开始，按起放点算，不给回听。
      let unclearExcluded = lines.indices.contains { $0 > hitIndex && lines[$0].seconds == nil && isExcluded($0) }
      return located(excerpt, until: unclearExcluded ? seconds : until)
    }
    // 有整人排除的会议只回听当前句（Shaobo 2026-12-15 选 C）。
    if sameStart.count > 1 {
      // B3：同秒多条分不出句，全组按原文顺序各展示一次，不加前文。
      return located(sameStart.map { lines[$0].line }, until: seconds)
    }
    let followIndex = sameStart[0] + 1
    let nextLine = starts.filter { $0 > seconds }.min()
    guard nextLine != nil, !(lines.indices.contains(followIndex) && lines[followIndex].seconds == nil)
    else { return located(excerpt, until: seconds) }  // B4 末句、B5 紧跟的下一条时间不明
    return located(excerpt, until: [until, nextLine].compactMap { $0 }.min())  // B1/B6
  }
}

/// 票 03 的句旁按钮只需判断已知起点。逆序一次读完整原稿，保留原文后继与同秒分组，
/// 不为每个新起点生成摘录或计算截止。点击仍由最新时间轴 locate 重判并给出截止。
package struct OriginalQuoteLinePermissions: Equatable, Sendable {
  private let duration: TimeInterval?
  private var denied = Set<TimeInterval>()

  package init(rows: [TranscriptDisplayRow], duration: TimeInterval?, exclusions: ExclusionPolicy) {
    self.duration = duration
    guard exclusions != .none else { return }
    var seen = Set<TimeInterval>()
    var nextUnknown = false
    var laterUnknownExcluded = false
    var lastStart: TimeInterval?
    for case .speech(let line) in rows.reversed() {
      if Task.isCancelled { return }
      let excluded = exclusions.isExcluded(line: line)
      guard let start = TranscriptAnchor(timecode: line.timestamp).seconds else {
        nextUnknown = true
        laterUnknownExcluded = laterUnknownExcluded || excluded
        continue
      }
      let duplicate = !seen.insert(start).inserted
      if excluded || exclusions.isExcluded(time: start)
        || (exclusions.excludesSpeakers ? (duplicate || nextUnknown) : (!duplicate && laterUnknownExcluded)) {
        denied.insert(start)
      }
      nextUnknown = false
      lastStart = max(lastStart ?? start, start)
    }
    if exclusions.excludesSpeakers, let lastStart { denied.insert(lastStart) }
  }

  package func canListenToLine(at seconds: TimeInterval) -> Bool {
    seconds.isFinite && seconds >= 0 && seconds < (duration ?? .infinity) && !denied.contains(seconds)
  }
}
