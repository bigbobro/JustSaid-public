import Foundation

/// 会中慢路话题和个人视角共用的一块原生表达。身份、原话和原说法由宿主写入，模型只给内容。
public struct SummaryBlock: Identifiable, Codable, Equatable, Sendable {
  public enum Content: Codable, Equatable, Sendable {
    case text(SummaryRichText)
    case visualization(SummaryVisualization)

  }

  public let id: UUID
  public let group: String?
  public let content: Content
  /// 本地转写取回的原话。模型只给编号。
  public let source: SummarySourceReference?
  /// 有更晚原话支持的改口。旧说法取自宿主保存的上一版，不取模型复述。
  public let revision: SummaryRevisionTrace?
  /// 模型自己的计算、比较或判断，不是会上有人说的话。
  public let inferred: Bool
  /// 慢路一句话沿用要点的重点、待核、收敛和分歧。
  public let annotations: [SummaryAnnotation]
  public let disagreement: SummaryDisagreement?
  /// 图里各处内容分别靠哪几句原话。nil 表示都靠 `source` 的全部。
  package let grounds: [SummaryChartGround]?

  public init(
    id: UUID = UUID(), group: String? = nil, content: Content,
    source: SummarySourceReference?, revision: SummaryRevisionTrace? = nil, inferred: Bool = false,
    annotations: [SummaryAnnotation] = [], disagreement: SummaryDisagreement? = nil,
    grounds: [SummaryChartGround]? = nil
  ) {
    self.id = id
    self.group = group
    self.content = content
    self.source = source
    self.revision = revision
    self.inferred = inferred
    self.annotations = annotations
    self.disagreement = disagreement
    self.grounds = grounds
  }

  private enum CodingKeys: String, CodingKey {
    case id, group, content, source, revision, inferred, annotations, disagreement, grounds
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(UUID.self, forKey: .id)
    group = try container.decodeIfPresent(String.self, forKey: .group)
    content = try container.decode(Content.self, forKey: .content)
    source = try container.decodeIfPresent(SummarySourceReference.self, forKey: .source)
    revision = try container.decodeIfPresent(SummaryRevisionTrace.self, forKey: .revision)
    inferred = try container.decodeIfPresent(Bool.self, forKey: .inferred) ?? false
    annotations = try container.decodeIfPresent([SummaryAnnotation].self, forKey: .annotations) ?? []
    disagreement = try container.decodeIfPresent(SummaryDisagreement.self, forKey: .disagreement)
    // 坏了就当没记，按「都靠全部原话」处理，不丢这一块。
    grounds = try? container.decodeIfPresent([SummaryChartGround].self, forKey: .grounds)
  }

  /// 旧读者、会后链路和导出只认要点。
  public var bullet: SummaryBullet? {
    guard case .text(let text) = content else { return nil }
    return SummaryBullet(
      id: id, text: text, sourceRef: source, annotations: annotations, revision: revision,
      disagreement: disagreement)
  }

  package func marked(annotations: [SummaryAnnotation]?, disagreement: SummaryDisagreement?) -> Self {
    SummaryBlock(
      id: id, group: group, content: content, source: source, revision: revision, inferred: inferred,
      annotations: annotations ?? self.annotations, disagreement: disagreement ?? self.disagreement,
      grounds: grounds)
  }

  public var visualization: SummaryVisualization? {
    guard case .visualization(let visualization) = content else { return nil }
    return visualization
  }

  /// 闲聊追标命中任一原话时整块隐藏，避免断章取义。
  public func cites(excludedBy policy: ExclusionPolicy) -> Bool {
    source?.lines.contains { policy.isExcluded(quoted: $0.timestamp) } ?? false
  }

  package var latestSourceTime: TimeInterval? { source?.lines.map(\.timestamp).max() }
}

extension SummaryBlock {
  /// 旧话题第一次按块修订时，要点和图按原顺序变成块，身份沿用。
  /// 图没有自己的身份，按话题和位置派生，同一轮请求和解析拿到同一个编号。
  package static func seeded(
    bullets: [SummaryBullet], visualizations: [SummaryVisualization], owner: UUID
  ) -> [Self] {
    bullets.map {
      SummaryBlock(
        id: $0.id, content: .text($0.text), source: $0.sourceRef, revision: $0.revision,
        annotations: $0.annotations, disagreement: $0.disagreement)
    } + visualizations.enumerated().map { index, visualization in
      var bytes = owner.uuid
      bytes.14 ^= 0xB1
      bytes.15 &+= UInt8(truncatingIfNeeded: index + 1)
      return SummaryBlock(id: UUID(uuid: bytes), content: .visualization(visualization), source: nil)
    }
  }
}

extension SummarySourceReference {
  /// 慢路和视角都按本地片段生成原话。时刻、原文和声道只取自转写。
  package static func lines(_ segments: [TranscriptSegment]) -> SummarySourceReference? {
    quoted(segments.map { SummaryQuotedLine(source: $0.source, timestamp: $0.t0, text: $0.text) })
  }

  static func relation(anchors: [TranscriptAnchor], in segments: [TranscriptSegment]) -> SummarySourceReference? {
    let starts = Set(anchors.compactMap(\.seconds))
    guard !starts.isEmpty else { return nil }
    return lines(segments.filter { starts.contains($0.t0.rounded(.down)) })
  }

  /// 并进别的原话，同一句只留一次，按时间排。
  fileprivate func adding(_ others: [SummaryQuotedLine]) -> SummarySourceReference {
    var all = lines
    for line in others where !all.contains(where: { SummaryChartGrounds.same($0, line) }) { all.append(line) }
    guard all.count > lines.count else { return self }
    return .quoted(all.sorted { $0.timestamp < $1.timestamp }) ?? self
  }

  package static func quoted(_ lines: [SummaryQuotedLine]) -> SummarySourceReference? {
    guard !lines.isEmpty else { return nil }
    let sources = Set(lines.map(\.source))
    let label =
      if sources == [.me] { "麦克风（我）" } else if sources == [.others] { "系统音频（对方）" } else { "双路转写" }
    let start = lines.map(\.timestamp).min() ?? 0
    let end = lines.map(\.timestamp).max() ?? start
    return SummarySourceReference(
      sourceLabel: label,
      rangeLabel: "\(TranscriptAnchor(seconds: start).timecode) – \(TranscriptAnchor(seconds: end).timecode)",
      lines: lines, transcriptAnchor: start)
  }
}

// MARK: - 模型给出的修改

/// 一块的修改。字段坏了只丢这一块。
struct SummaryBlockWire: Decodable {
  let id: String?
  let type: String
  let text: String?
  let group: String?
  let groupGiven: Bool
  let after: String?
  let inferred: Bool
  let refs: [Int]
  /// 由这几块合并而来。收下这一块以后才撤下它们，原话一起带过来。
  let merges: [String]
  let visualization: SummaryVisualizationWire?

  private enum CodingKeys: String, CodingKey { case id, type, text, group, after, inferred, refs, merges }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    func scalar(_ key: CodingKeys) -> String? {
      if let text = try? container.decode(String.self, forKey: key) { return text }
      return (try? container.decode(Int.self, forKey: key)).map(String.init)
    }
    id = scalar(.id)
    type = try container.decode(String.self, forKey: .type).trimmingCharacters(in: .whitespaces).lowercased()
    text = try? container.decode(String.self, forKey: .text)
    groupGiven = container.contains(.group)
    group = try? container.decode(String.self, forKey: .group)
    after = scalar(.after)
    inferred = (try? container.decode(Bool.self, forKey: .inferred)) ?? false
    refs = (try? container.decode([Int].self, forKey: .refs)) ?? []
    merges = (try? container.decode([SummaryBlockEdits.Scalar].self, forKey: .merges))?.compactMap(\.value) ?? []
    visualization =
      SummaryBlockEdits.visualizationTypes.contains(type)
      ? try? SummaryVisualizationWire(from: decoder) : nil
  }

  init(
    id: String? = nil, type: String, text: String?, refs: [Int],
    visualization: SummaryVisualizationWire? = nil
  ) {
    self.id = id
    self.type = type
    self.text = text
    group = nil
    groupGiven = false
    after = nil
    inferred = false
    self.refs = refs
    merges = []
    self.visualization = visualization
  }
}

/// 一个容器（慢路话题或一个视角）一轮的修改：有序的新增或修订，加上撤下。
struct SummaryBlockEdits {
  static let visualizationTypes: Set<String> = ["steps", "table", "timeline", "tree", "nums", "chain", "flow"]

  /// nil 表示这一块解码失败。
  var items: [SummaryBlockWire?] = []
  var retract: [String] = []

  var isEmpty: Bool { items.isEmpty && retract.isEmpty }

  init(items: [SummaryBlockWire?] = [], retract: [String] = []) {
    self.items = items
    self.retract = retract
  }

  /// 慢路话题用 `items`，视角用 `blocks`。键在才算按块修改。
  static func decode<Key: CodingKey>(
    _ container: KeyedDecodingContainer<Key>, items itemsKey: Key, retract retractKey: Key
  ) -> Self? {
    guard container.contains(itemsKey) || container.contains(retractKey) else { return nil }
    let items = (try? container.decode([Lossy].self, forKey: itemsKey))?.map(\.value) ?? []
    let retract = (try? container.decode([Scalar].self, forKey: retractKey))?.compactMap(\.value) ?? []
    return Self(items: items, retract: retract)
  }

  private struct Lossy: Decodable {
    let value: SummaryBlockWire?
    init(from decoder: Decoder) { value = try? SummaryBlockWire(from: decoder) }
  }

  fileprivate struct Scalar: Decodable {
    let value: String?
    init(from decoder: Decoder) {
      guard let container = try? decoder.singleValueContainer() else {
        value = nil
        return
      }
      value = (try? container.decode(String.self)) ?? (try? container.decode(Int.self)).map(String.init)
    }
  }

  /// `b3`、`B3`、`#b3`、`3` 都指 b3。
  static func normalizedID(_ raw: String?) -> String? {
    guard var value = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !value.isEmpty
    else { return nil }
    if value.hasPrefix("#") { value.removeFirst() }
    if value.hasPrefix("b") { value.removeFirst() }
    guard let number = Int(value), number > 0 else { return raw }
    return "b\(number)"
  }
}

struct SummaryBlockStatistics: Equatable {
  /// 模型写了几句话、几张图、收下几张图。图被丢的原因只用固定词，不带内容。
  var texts = 0
  var charts = 0
  var chartsApplied = 0
  var chartRejections: [String: Int] = [:]
  /// 并进别的块、因此撤下的块。
  var merged = 0
  var applied = 0
  var rejected = 0
  var unknownIDs = 0
  var retracted = 0
  /// 声称改口但没有更晚的原话、目标是推断或不是一句话，按普通修订或新块处理。
  var downgradedChanges = 0

  mutating func add(_ other: Self) {
    texts += other.texts
    charts += other.charts
    chartsApplied += other.chartsApplied
    chartRejections.merge(other.chartRejections, uniquingKeysWith: +)
    merged += other.merged
    applied += other.applied
    rejected += other.rejected
    unknownIDs += other.unknownIDs
    retracted += other.retracted
    downgradedChanges += other.downgradedChanges
  }

  /// 只有计数和固定词，没有话题、文字或原话。
  func diagnostic(droppedTopics: Int = 0) -> DiagnosticSummaryBlocks {
    DiagnosticSummaryBlocks(
      texts: texts, charts: charts, chartsApplied: chartsApplied,
      chartRejections: chartRejections.isEmpty ? nil : chartRejections, merged: merged, rejected: rejected,
      droppedTopics: droppedTopics)
  }
}

/// 宿主落地一轮修改。编号已在发请求前锁定，原话和图形由调用方按本轮的允许范围核对。
struct SummaryBlockApplier {
  /// 返回 nil 表示有编号不在本轮可引用范围内。
  let source: ([Int]) -> SummarySourceReference?
  /// 第二个参数是被修订块的上一版图形。没有图形表示拒收，原因在诊断里。
  let visualization: (SummaryVisualizationWire, SummaryVisualization?) -> VizNormalization
  let relationSegments: [TranscriptSegment]
  var acceptsText: (String) -> Bool = { _ in true }

  init(
    source: @escaping ([Int]) -> SummarySourceReference?,
    visualization: @escaping (SummaryVisualizationWire, SummaryVisualization?) -> VizNormalization,
    relationSegments: [TranscriptSegment] = [],
    acceptsText: @escaping (String) -> Bool = { _ in true }
  ) {
    self.source = source
    self.visualization = visualization
    self.relationSegments = relationSegments
    self.acceptsText = acceptsText
  }

  struct Result {
    let blocks: [SummaryBlock]
    let statistics: SummaryBlockStatistics
    /// 第几项修改落成了哪一块。
    let produced: [Int: UUID]
  }

  func apply(
    _ edits: SummaryBlockEdits, to existing: [SummaryBlock], references: [String: UUID]
  ) -> Result {
    var blocks = existing
    var stats = SummaryBlockStatistics()
    var produced: [Int: UUID] = [:]
    var previous: UUID?
    var absorbed = Set<UUID>()
    /// nil 表示没写编号；写了但本轮没有这一块时整块丢弃，不当成新增。
    func target(_ raw: String?) -> Int?? {
      guard raw != nil else { return .some(nil) }
      guard let id = SummaryBlockEdits.normalizedID(raw).flatMap({ references[$0] }),
        let index = blocks.firstIndex(where: { $0.id == id })
      else {
        stats.unknownIDs += 1
        return nil
      }
      return index
    }
    for (offset, item) in edits.items.enumerated() {
      let isChart = item.map { SummaryBlockEdits.visualizationTypes.contains($0.type) } ?? false
      if isChart { stats.charts += 1 } else { stats.texts += 1 }
      var reason = "blockID"
      guard let item, let resolved = target(item.id) else {
        if isChart { stats.chartRejections[reason, default: 0] += 1 }
        stats.rejected += 1
        continue
      }
      let old = resolved.map { blocks[$0] }
      // 推断不接收会上说过的话，有分歧的一句话并进图里会丢掉各方说法，都原样留着。
      let merging = item.inferred ? [] : item.merges.compactMap { raw -> SummaryBlock? in
        guard let id = SummaryBlockEdits.normalizedID(raw).flatMap({ references[$0] }), id != old?.id else { return nil }
        return blocks.first { $0.id == id && !$0.inferred && $0.disagreement == nil }
      }
      guard let block = make(item, target: old, merging: merging, reason: &reason, stats: &stats) else {
        if isChart { stats.chartRejections[reason, default: 0] += 1 }
        stats.rejected += 1
        continue
      }
      if block.visualization != nil { stats.chartsApplied += 1 }
      // 合并出来的新块放在原来那几块的位置。
      let gap = old == nil ? blocks.firstIndex { block in merging.contains { $0.id == block.id } } : nil
      let count = blocks.count
      blocks.removeAll { block in merging.contains { $0.id == block.id } }
      stats.merged += count - blocks.count
      absorbed.formUnion(merging.map(\.id))
      let position = blocks.firstIndex { $0.id == block.id }
      if let position { blocks.remove(at: position) }
      // 修订原位不动；新块接在本轮上一个新块之后，没有就放到最后。`after` 明确指定时以它为准。
      var index = position ?? gap ?? previous.flatMap { id in blocks.firstIndex { $0.id == id } }.map { $0 + 1 }
        ?? blocks.endIndex
      var placed = position == nil
      if let after = item.after?.trimmingCharacters(in: .whitespaces).lowercased() {
        if after == "top" {
          index = 0
          placed = true
        } else if let id = SummaryBlockEdits.normalizedID(after).flatMap({ references[$0] }),
          let anchor = blocks.firstIndex(where: { $0.id == id })
        {
          index = anchor + 1
          placed = true
        }
      }
      blocks.insert(block, at: min(index, blocks.endIndex))
      if placed { previous = block.id }
      produced[offset] = block.id
      stats.applied += 1
    }
    for raw in edits.retract {
      let target = SummaryBlockEdits.normalizedID(raw).flatMap { references[$0] }
      if let target, absorbed.contains(target) { continue }
      guard let id = target,
        let index = blocks.firstIndex(where: { $0.id == id })
      else {
        stats.unknownIDs += 1
        continue
      }
      blocks.remove(at: index)
      stats.retracted += 1
    }
    return Result(blocks: blocks, statistics: stats, produced: produced)
  }

  private func make(
    _ item: SummaryBlockWire, target: SummaryBlock?, merging: [SummaryBlock], reason: inout String,
    stats: inout SummaryBlockStatistics
  ) -> SummaryBlock? {
    var seen = Set<Int>()
    let refs = item.refs.filter { seen.insert($0).inserted }
    reason = "refs"
    guard !refs.isEmpty, let source = source(refs) else { return nil }
    let group: String? = {
      guard item.groupGiven else { return target?.group }
      let cleaned = item.group.map(TextAssetSanitizer.sanitize)?.trimmingCharacters(in: .whitespacesAndNewlines)
      guard let cleaned, !cleaned.isEmpty, cleaned.count <= 16 else { return nil }
      return cleaned
    }()
    var content: SummaryBlock.Content
    var revision: SummaryRevisionTrace?
    switch item.type {
    case "text", "point", "change":
      guard let raw = item.text else { return nil }
      let text = TextAssetSanitizer.sanitize(raw).trimmingCharacters(in: .whitespacesAndNewlines)
      guard !text.isEmpty, acceptsText(text) else { return nil }
      content = .text(.plain(text))
      if case .text(let old)? = target?.content {
        // 改成推断后不再是发言人的说法，不沿用「已修正」。
        revision = item.inferred ? nil : target?.revision
        if item.type == "change" {
          // 改口要有晚于原说法的原话。推断和新块都不能写成发言人改口。
          let after = source.lines.map(\.timestamp).filter { $0 > (target?.latestSourceTime ?? .infinity) }
          if let target, !target.inferred, !item.inferred, let revisedAt = after.min() {
            revision = SummaryRevisionTrace(
              originalText: old.plainText, revisedAt: TranscriptAnchor(seconds: revisedAt))
          } else {
            stats.downgradedChanges += 1
          }
        }
      } else if item.type == "change" {
        stats.downgradedChanges += 1
      }
    default:
      // 推断只支持一句话。自称推断的图既不能当原话整理进会后链路，也没有推断的画法，整块丢弃。
      reason = item.inferred ? "inferred" : "decode"
      guard !item.inferred, let wire = item.visualization else { return nil }
      let normalization = visualization(wire, target?.visualization)
      reason = normalization.rejection ?? "unknown"
      guard normalization.rejection == nil, let built = normalization.visualization else { return nil }
      content = .visualization(built)
    }
    var cited = source.adding(merging.flatMap { $0.source?.lines ?? [] })
    var grounds: [SummaryChartGround]?
    if case .visualization(let chart) = content {
      let carried = SummaryChartGrounds.carry(chart, incoming: cited.lines, previous: target)
      cited = .quoted(carried.lines) ?? cited
      if let relation = chart.singleRelation {
        // refs 可能只列了最后一句，节点和边单独引用的原话也要参与闲聊排除。
        if let support = SummarySourceReference.relation(anchors: relation.anchors, in: relationSegments) {
          cited = cited.adding(support.lines)
        }
        content = .text(.plain(relation.text))
      } else {
        grounds = carried.grounds
      }
    }
    return SummaryBlock(
      id: target?.id ?? UUID(), group: group, content: content, source: cited,
      revision: revision, inferred: item.inferred,
      annotations: target?.annotations ?? [], disagreement: target?.disagreement, grounds: grounds)
  }
}

// MARK: - 回传给模型的上一版

enum SummaryBlockPrompt {
  static let chartRules = """
    下面几种内容画成图形块，不写成几条文字：
    - 两个以上方案或对象按同样几项比较：table。
    - 同一组三个以上的数字：nums，一个数字一项。
    - 三步以上有先后的做法：steps；三个以上有明确日期或时刻的安排：timeline。
    - 按条件走不同去向，或一件事在几个人、几个部门、几个系统之间转：flow。
    - 一环扣一环的原因：chain；层级或归属：tree。
    拿不准用哪种时，按 flow、timeline、table、steps、nums、chain、tree 的顺序取第一个合适的。同一件事只画一张。
    闲聊、单一事实、没有结论的争执、只凑得出一两项的，写文字。图里每一项都要有人说过，没说到的格子留空，不补猜。
    """

  /// 慢路和视角共用的块写法。编号含义由各自的提示词说明。
  static let grammar = """
    块按数组顺序从上到下显示，每块是一个对象：
    {"type":"text","text":"一句话","refs":[编号]}
    {"type":"change","id":"b3","text":"现在的说法","refs":[编号]}：会上有人改口或更正，id 是被改的那一块，refs 含改口的原话。
    图形块的 type 是 steps|table|timeline|tree|nums|chain|flow 之一，字段见下，另加 refs。
    可选字段："id":"b3" 修订既有块，整块替换、原位不动；省略 id 是新块。
    "group":"短组名" 同组的块挨着放，显示组标题；修订时省略沿用原组。
    "after":"b2" 或 "after":"top" 放到某块之后或最前；省略时新块接在本轮上一块之后。
    "merges":["b2","b5"] 这一块由同一话题里的这几块合并而来：应用撤下它们，原话一起带过来，不用再写 retract。
    "inferred":true 这句是你自己的计算、比较或判断，不是会上有人说的话。
    撤下不再成立的块：在同一层写 "retract":["b4"]。
    每块都用 refs 指向直接依据的原话编号，只用本轮给出的编号。
    有人改口时用 change 修订原来那一块，不要另起一块让旧说法留着；应用会自动保留原说法。
    其他已经不成立的块也要修订或撤下，不能让旧值继续当作现状。
    只有你自己的推算和判断写 inferred，推断不能写成 change。数字计算要核对。
    一两句话能说清的单件事写一句话。
    \(chartRules)
    这些内容常常分几轮说完。每轮先把上一版的块和本轮原话合起来看：凑齐了就画，用 merges 把讲同一件事的几条文字并进来。
    图里有的不再另写文字，图里放不下的结论、分歧和待定仍写文字。已有图的内容变了，带 id 修订那张图。
    没有需要修改的内容时不输出块。
    """

  /// 视角用的图形字段。慢路另有带原话时刻的完整写法。
  static let chartFields = """
    图形块字段：steps 用 items[{title,detail,isPrerequisite}]；table 用 headers 与 rows（二维文字数组）；
    timeline 用 items[{timeLabel,title,detail}]；tree 用 roots[{title,detail,children}]；
    nums 用 items[{value,label,context}]，value 逐字保留数字原文；chain 用 items[{title,detail,relationToNext}]；
    flow 用 nodes[{id,title}] 与 edges[{from,to,label}]，条件写在 label。每张图都写一个说明内容的 title。
    steps 每项的 title 和 detail 都要写。每种至少两项，不够就写成一句话。
    """

  struct Entry: Encodable {
    let id: String
    var type: String
    var text: String?
    var group: String?
    var inferred: Bool?
    var title: String?
    var headers: [String]?
    var rows: [[String]]?
    var items: [Item]?
    var roots: [Node]?
    var nodes: [FlowNode]?
    var edges: [FlowEdge]?
  }

  struct Item: Encodable {
    var timeLabel: String?
    var title: String?
    var detail: String?
    var isPrerequisite: Bool?
    var value: String?
    var label: String?
    var context: String?
    var relationToNext: String?
  }

  struct Node: Encodable {
    let title: String
    let detail: String?
    let children: [Node]
  }

  struct FlowNode: Encodable {
    let id: String
    let title: String
    let group: String?
    let decision: Bool?
    let anchor: String?
  }

  /// 关系图整张核对原话时刻。改一条边也要重发其余部分，模型得看到原来的时刻才照抄得回来。
  struct FlowEdge: Encodable {
    let from: String
    let to: String
    let label: String?
    let status: SummaryFlowStatus?
    let anchor: String?
    let feedback: Bool?
  }

  /// 完整内容。修订表格和数字必须先看到当前值。
  static func json(_ blocks: [SummaryBlock], references: [UUID: String]) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return (try? encoder.encode(entries(blocks, references: references)))
      .map { String(decoding: $0, as: UTF8.self) } ?? "[]"
  }

  static func entries(_ blocks: [SummaryBlock], references: [UUID: String]) -> [Entry] {
    blocks.compactMap { block in
      guard let id = references[block.id] else { return nil }
      var entry = Entry(id: id, type: "text", group: block.group, inferred: block.inferred ? true : nil)
      switch block.content {
      case .text(let text):
        entry.text = text.plainText
      case .visualization(let visualization):
        fill(&entry, visualization)
      }
      return entry
    }
  }

  /// 已收尾话题的短摘要：编号加前 24 个字或图形标题。
  static func brief(_ blocks: [SummaryBlock], references: [UUID: String]) -> String {
    blocks.compactMap { block in
      guard let id = references[block.id] else { return nil }
      switch block.content {
      case .text(let text):
        let plain = text.plainText
        return "\(id) " + (plain.count > 24 ? String(plain.prefix(24)) + "…" : plain)
      case .visualization(let visualization):
        return "\(id) \(visualization.badgeLabel)·\(visualization.title)"
      }
    }.joined(separator: "；")
  }

  private static func fill(_ entry: inout Entry, _ visualization: SummaryVisualization) {
    entry.title = visualization.title
    entry.type = visualization.badgeLabel
    switch visualization {
    case .steps(_, let items):
      entry.items = items.map { Item(title: $0.title, detail: $0.detail, isPrerequisite: $0.isPrerequisite ? true : nil) }
    case .table(_, let table):
      entry.headers = table.headers
      entry.rows = table.rows.map { $0.cells.map(\.plainText) }
    case .timeline(_, let items):
      entry.items = items.map { Item(timeLabel: $0.timeLabel, title: $0.title, detail: $0.detail) }
    case .tree(_, let roots):
      func node(_ value: SummaryTreeNode) -> Node {
        Node(title: value.title, detail: value.detail, children: value.children.map(node))
      }
      entry.roots = roots.map(node)
    case .nums(_, let items):
      entry.items = items.map { Item(value: $0.value, label: $0.label, context: $0.context) }
    case .chain(_, let items):
      entry.items = items.map { Item(title: $0.title, detail: $0.detail, relationToNext: $0.relationToNext) }
    case .flow(_, let nodes, let edges):
      entry.nodes = nodes.map { FlowNode(id: $0.nodeID, title: $0.title, group: $0.group, decision: $0.decision, anchor: $0.anchor?.timecode) }
      entry.edges = edges.map {
        FlowEdge(
          from: $0.from, to: $0.to, label: $0.label, status: $0.status, anchor: $0.anchor?.timecode,
          feedback: $0.feedbackMarked ? true : nil)
      }
    }
  }
}
