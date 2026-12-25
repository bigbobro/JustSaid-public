import Foundation

/// 一场会议的内存投影。与当前署名一起由显示层持有，后台工作只带走 Run。
struct LiveVoiceprintNames {
  struct Run: Equatable, Sendable {
    private let session = UUID()
    let meetingID: UUID
    let generation: Int
  }

  struct Evidence: Sendable {
    let seconds: Range<Double>
    let vector: [Float]
  }

  private(set) var run: Run
  private(set) var abandoned = false
  private let minimumClearSeconds: Double
  private var enabled: Set<UUID>
  private var aliases: [UUID: UUID] = [:]
  private var evidence: [Int: [Evidence]] = [:]
  private(set) var labels: [Int: UUID] = [:]
  private var retired: Set<Int> = []
  private var correctedLines: Set<String> = []

  /// enabled 只取启用的熟人档案。系统声不认成本人。
  init(meetingID: UUID, generation: Int, enabled: Set<UUID>, minimumClearSeconds: Double) {
    run = Run(meetingID: meetingID, generation: generation)
    self.enabled = enabled
    self.minimumClearSeconds = minimumClearSeconds
  }

  /// 只交给共用判定层本号的全部有效段。nil 表示过期或重复，不能触发判定。
  mutating func record(
    run: Run, number: Int, seconds: Range<Double>, vector: [Float]
  ) -> [Evidence]? {
    guard self.run == run, !abandoned, !enabled.isEmpty, !retired.contains(number),
      !seconds.isEmpty, seconds.lowerBound >= (evidence[number]?.last?.seconds.upperBound ?? 0)
    else { return nil }
    evidence[number, default: []].append(Evidence(seconds: seconds, vector: vector))
    return evidence[number]
  }

  /// 证据不足时不提交。冲突传 nil，迟到的匹配也不能复活已撤回的编号。
  mutating func resolve(run: Run, number: Int, match: UUID?) {
    guard self.run == run, let segments = evidence[number] else { return }
    guard let match, enabled.contains(match), labels[number].map({ (aliases[$0] ?? $0) == match }) ?? true else {
      correct(number: number)
      return
    }
    // 02 不返回 VAD 样本数，只累计通过质量门能证明的语音下限，不把整窗静音算进去。
    let quality = VoiceprintQuality.uncalibratedV1
    let clear = segments.reduce(0.0) { sum, segment in
      let duration = segment.seconds.upperBound - segment.seconds.lowerBound
      return sum + max(quality.minimumSpeechSeconds, duration * (1 - quality.maximumSilenceFraction))
    }
    guard minimumClearSeconds > 0, clear >= minimumClearSeconds else { return }
    if labels[number] == nil { labels[number] = match }
  }

  /// 手填（含清空）、排除、拒绝和冲突都终止本场整号联动。手工值由署名层持有。
  mutating func correct(number: Int) {
    retired.insert(number)
    labels[number] = nil
    evidence[number] = nil
  }

  mutating func correct(line: String) {
    correctedLines.insert(line)
  }

  func profile(_ number: Int, line: String) -> UUID? {
    correctedLines.contains(line) ? nil : labels[number]
  }

  /// 暂停先使已排队的回调失效，再取消消费者。继续时沿用已显示的昵称和证据。
  mutating func pause() {
    run = Run(meetingID: run.meetingID, generation: run.generation)
  }

  /// 积压或不可恢复的提取失败只影响本场自动署名，后续交给会后校准。
  mutating func abandon(run: Run) {
    guard self.run == run else { return }
    abandoned = true
    evidence.removeAll()
    labels.removeAll()
  }

  mutating func update(generation: Int, enabled: Set<UUID>, aliases: [UUID: UUID] = [:]) {
    guard generation > run.generation else { return }
    run = Run(meetingID: run.meetingID, generation: generation)
    self.enabled = enabled
    self.aliases = aliases
    for (number, id) in labels where !enabled.contains(aliases[id] ?? id) {
      correct(number: number)
    }
  }
}
