import Foundation

extension MeetingPaths {
  /// 中文正式纪要被接受后写入的规范化结构；英文生成不得覆盖。
  public var minutesStructured: URL {
    directory.appendingPathComponent("minutes.json")
  }
}

public struct AnchoredText: Codable, Equatable, Sendable {
  public let text: String
  public let anchor: TranscriptAnchor?
  public let evidence: SummaryEvidenceMark?
  public let revision: SummaryRevisionTrace?

  public init(
    text: String,
    anchor: TranscriptAnchor? = nil,
    evidence: SummaryEvidenceMark? = nil,
    revision: SummaryRevisionTrace? = nil
  ) {
    self.text = text
    self.anchor = anchor
    self.evidence = evidence
    self.revision = revision
  }
}

public enum MeetingConclusionKind: String, Codable, Equatable, Sendable {
  case decision
  case consensus
  case direction
}

public struct MeetingConclusion: Identifiable, Codable, Equatable, Sendable {
  public let id: UUID
  public let kind: MeetingConclusionKind
  public let brief: String?
  public let content: AnchoredText

  public init(
    id: UUID = UUID(),
    kind: MeetingConclusionKind = .consensus,
    brief: String? = nil,
    content: AnchoredText
  ) {
    self.id = id
    self.kind = kind
    self.brief = brief
    self.content = content
  }
}

public struct MeetingDecisionOption: Identifiable, Codable, Equatable, Sendable {
  public let id: UUID
  public let speaker: String
  public let proposal: String
  public let anchor: TranscriptAnchor?

  public init(
    id: UUID = UUID(),
    speaker: String,
    proposal: String,
    anchor: TranscriptAnchor? = nil
  ) {
    self.id = id
    self.speaker = speaker
    self.proposal = proposal
    self.anchor = anchor
  }
}

public struct MeetingDecision: Identifiable, Codable, Equatable, Sendable {
  public let id: UUID
  public let issue: String
  public let options: [MeetingDecisionOption]
  public let rationale: String
  public let anchor: TranscriptAnchor?

  public init(
    id: UUID = UUID(),
    issue: String,
    options: [MeetingDecisionOption],
    rationale: String,
    anchor: TranscriptAnchor? = nil
  ) {
    self.id = id
    self.issue = issue
    self.options = options
    self.rationale = rationale
    self.anchor = anchor
  }
}

public enum MeetingOpenItemKind: String, Codable, Equatable, Sendable {
  case toVerify
  case disagreement
}

public struct MeetingOpenItem: Identifiable, Codable, Equatable, Sendable {
  public let id: UUID
  public let kind: MeetingOpenItemKind
  public let brief: String?
  public let content: AnchoredText
  public let disagreement: SummaryDisagreement?

  public init(
    id: UUID = UUID(),
    kind: MeetingOpenItemKind = .toVerify,
    brief: String? = nil,
    content: AnchoredText,
    disagreement: SummaryDisagreement? = nil
  ) {
    self.id = id
    self.kind = kind
    self.brief = brief
    self.content = content
    self.disagreement = disagreement
  }
}

/// 一页纸核心区。`semanticTemplate` 是开放字符串：新增会型只增加模型语义模板，
/// 不增加客户端渲染原语。
public struct MeetingSkeleton: Codable, Equatable, Sendable {
  public let semanticTemplate: String?
  public struct Chart: Codable, Equatable, Sendable {
    public let topic: Int?
    public let visualization: SummaryVisualization?
    public let fallback: [String]
    public let relationAnchors: [TranscriptAnchor]?

    package init(
      topic: Int?, visualization: SummaryVisualization?, fallback: [String], relationAnchors: [TranscriptAnchor]? = nil
    ) {
      self.topic = topic
      self.visualization = visualization
      self.fallback = fallback
      self.relationAnchors = relationAnchors
    }
  }

  // 旧稿只有 blocks，保留页尾排版。新稿按原顺序保存每张图和它自己的兜底。
  private enum CodingKeys: String, CodingKey {
    case legacyBlocks = "blocks"
    case semanticTemplate, charts, fallbackPoints
  }

  private let legacyBlocks: [SummaryVisualization]
  public let charts: [Chart]?
  public var blocks: [SummaryVisualization] { charts?.compactMap(\.visualization) ?? legacyBlocks }
  public let fallbackPoints: [AnchoredText]

  public init(
    semanticTemplate: String? = nil,
    blocks: [SummaryVisualization],
    fallbackPoints: [AnchoredText] = []
  ) {
    self.semanticTemplate = semanticTemplate
    self.legacyBlocks = blocks
    self.charts = nil
    self.fallbackPoints = fallbackPoints
  }

  package init(semanticTemplate: String? = nil, charts: [Chart], fallbackPoints: [AnchoredText] = []) {
    self.semanticTemplate = semanticTemplate
    self.charts = charts
    self.legacyBlocks = []
    self.fallbackPoints = fallbackPoints
  }
}

/// 生词收割候选(08-17 #4):纪要生成 pass 顺带报告的「不在名册中的专名」。
/// 只是待确认建议——入册永远由用户在收割箱里手动决定,绝不自动进词典。
///
/// `text` 是建议写法。`variants` 是转写里核对过的写法；`nil` 表示改动前的旧档，
/// 按只有 `text` 一种写法处理。新生成的候选一律写出非空 `variants`。minutes.json 仍是 v2。
public struct HarvestCandidate: Codable, Equatable, Sendable {
  /// 建议写法。拿不准时模型应填转写里最常见的写法。
  public let text: String
  /// 转写里实际出现过的写法。缺键是旧档；新档一律非空。
  public let variants: [String]?
  /// 本场出现次数(模型报告,展示用,不当真值)。
  public let count: Int
  /// 任一写法首次出现处,可回跳;模型给不出就为 nil,不编时间。
  public let anchor: TranscriptAnchor?

  public init(
    text: String,
    count: Int,
    anchor: TranscriptAnchor? = nil,
    variants: [String]? = nil
  ) {
    self.text = text
    self.count = count
    self.anchor = anchor
    self.variants = variants
  }
}

/// 说话人认名建议(08-17 #7):带证据的身份线索。只是预填建议——改名永远由用户确认,
/// 走既有 speakerNames 通道;无证据不预填(置信度不装)。
public struct SpeakerNameSuggestion: Codable, Equatable, Sendable {
  /// 证据级别:只有自我介绍级(selfIntro)才允许预填;称呼/第三方提及是弱证据。
  public enum Level: String, Codable, Sendable {
    case selfIntro
    case addressed
    case thirdParty
  }

  /// 原始说话人标签(如「发言人 2」),必须是本场转写里的真实标签。
  public let label: String
  /// 建议的真名/称呼。
  public let name: String
  /// 证据引文(转写原话)。
  public let evidenceQuote: String
  /// 证据所在处,可回跳。
  public let anchor: TranscriptAnchor?
  public let level: Level

  public init(
    label: String,
    name: String,
    evidenceQuote: String,
    anchor: TranscriptAnchor? = nil,
    level: Level
  ) {
    self.label = label
    self.name = name
    self.evidenceQuote = evidenceQuote
    self.anchor = anchor
    self.level = level
  }
}

/// `minutes.json` 的唯一规范化 payload。Markdown 仍是用户可编辑正文；本结构只为
/// 原生一页纸、回跳和导出复用同一份已接受的中文纪要数据。
///
/// version 2(08-17 #4+#7):新增两个可选字段 `unknownProperNouns` / `speakerSuggestions`,
/// 由既有纪要生成调用顺带产出(不发独立云调用)。v1 sidecar 缺字段解码为 nil,
/// 渲染路径零变化,完全向后兼容;revert 后旧 decode 忽略多余键,无迁移。
public struct MeetingMinutesDocument: Codable, Equatable, Sendable {
  public let version: Int
  public let suggestedTitle: String?
  public let topicTrail: [String]
  public let recapLinks: MeetingRecap.Links?
  /// 旧版中文正文只写前三条结论。即使模型没给图和短句，也要能严格核对新稿全文。
  public let usesTopicLayout: Bool?

  package var markdownConclusions: [MeetingConclusion] {
    usesTopicLayout == true ? coreConclusions : Array(coreConclusions.prefix(3))
  }
  public let coreConclusions: [MeetingConclusion]
  public let keyDiscussions: [AnchoredText]
  public let decisions: [MeetingDecision]
  public let actionItems: [SummaryActionItem]
  public let openQuestions: [MeetingOpenItem]
  public let skeleton: MeetingSkeleton?
  /// 未入册专名候选(收割箱原料)。nil = v1 旧档或本轮没有提取。
  public let unknownProperNouns: [HarvestCandidate]?
  /// 说话人身份证据(认名预填原料)。nil = v1 旧档或本轮没有提取。
  public let speakerSuggestions: [SpeakerNameSuggestion]?

  public init(
    version: Int = 1,
    suggestedTitle: String? = nil,
    topicTrail: [String] = [],
    recapLinks: MeetingRecap.Links? = nil,
    usesTopicLayout: Bool? = nil,
    coreConclusions: [MeetingConclusion],
    keyDiscussions: [AnchoredText],
    decisions: [MeetingDecision],
    actionItems: [SummaryActionItem],
    openQuestions: [MeetingOpenItem],
    skeleton: MeetingSkeleton? = nil,
    unknownProperNouns: [HarvestCandidate]? = nil,
    speakerSuggestions: [SpeakerNameSuggestion]? = nil
  ) {
    self.version = version
    self.suggestedTitle = suggestedTitle
    self.topicTrail = topicTrail
    self.recapLinks = recapLinks?.excludingAmbiguousActions(actionItems)
    self.usesTopicLayout = usesTopicLayout
    self.coreConclusions = coreConclusions
    self.keyDiscussions = keyDiscussions
    self.decisions = decisions
    self.actionItems = actionItems
    self.openQuestions = openQuestions
    self.skeleton = skeleton
    self.unknownProperNouns = unknownProperNouns
    self.speakerSuggestions = speakerSuggestions
  }
}

extension MeetingMinutesDocument {
  public init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      version: try fields.decode(Int.self, forKey: .version),
      suggestedTitle: try fields.decodeIfPresent(String.self, forKey: .suggestedTitle),
      topicTrail: try fields.decode([String].self, forKey: .topicTrail),
      recapLinks: try? fields.decode(MeetingRecap.Links.self, forKey: .recapLinks),
      usesTopicLayout: try fields.decodeIfPresent(Bool.self, forKey: .usesTopicLayout),
      coreConclusions: try fields.decode([MeetingConclusion].self, forKey: .coreConclusions),
      keyDiscussions: try fields.decode([AnchoredText].self, forKey: .keyDiscussions),
      decisions: try fields.decode([MeetingDecision].self, forKey: .decisions),
      actionItems: try fields.decode([SummaryActionItem].self, forKey: .actionItems),
      openQuestions: try fields.decode([MeetingOpenItem].self, forKey: .openQuestions),
      skeleton: try fields.decodeIfPresent(MeetingSkeleton.self, forKey: .skeleton),
      unknownProperNouns: try fields.decodeIfPresent([HarvestCandidate].self, forKey: .unknownProperNouns),
      speakerSuggestions: try fields.decodeIfPresent([SpeakerNameSuggestion].self, forKey: .speakerSuggestions)
    )
  }

  // A presentation copy only. Candidate signatures and persistence use the original document.
  package func renderingSpeakerReferences(_ names: [String: String]) -> Self {
    func render(_ text: String) -> String {
      MeetingTranscriptSnapshot.renderSpeakerReferences(text, names: names)
    }
    func anchored(_ value: AnchoredText) -> AnchoredText {
      AnchoredText(
        text: render(value.text), anchor: value.anchor, evidence: value.evidence,
        revision: value.revision.map {
          SummaryRevisionTrace(
            id: $0.id, originalText: render($0.originalText), reason: $0.reason.map(render), revisedAt: $0.revisedAt)
        })
    }
    func disagreement(_ value: SummaryDisagreement) -> SummaryDisagreement {
      SummaryDisagreement(
        id: value.id, status: value.status,
        positions: value.positions.map {
          .init(id: $0.id, speaker: render($0.speaker), text: render($0.text), anchor: $0.anchor)
        },
        resolution: value.resolution.map(render), resolvedAt: value.resolvedAt)
    }
    return Self(
      version: version, suggestedTitle: suggestedTitle, topicTrail: topicTrail.map(render),
      recapLinks: recapLinks, usesTopicLayout: usesTopicLayout,
      coreConclusions: coreConclusions.map { .init(id: $0.id, kind: $0.kind, brief: $0.brief.map(render), content: anchored($0.content)) },
      keyDiscussions: keyDiscussions.map(anchored),
      decisions: decisions.map { decision in
        MeetingDecision(id: decision.id, issue: render(decision.issue), options: decision.options.map {
          .init(id: $0.id, speaker: render($0.speaker), proposal: render($0.proposal), anchor: $0.anchor)
        }, rationale: render(decision.rationale), anchor: decision.anchor)
      },
      actionItems: actionItems.map { $0.renderingSpeakers(names) },
      openQuestions: openQuestions.map {
        .init(id: $0.id, kind: $0.kind, brief: $0.brief.map(render), content: anchored($0.content), disagreement: $0.disagreement.map(disagreement))
      },
      skeleton: skeleton.map {
        if let charts = $0.charts {
          return MeetingSkeleton(semanticTemplate: $0.semanticTemplate, charts: charts.map {
            .init(topic: $0.topic, visualization: $0.visualization?.renderingSpeakers(names),
              fallback: $0.fallback.map(render), relationAnchors: $0.relationAnchors)
          }, fallbackPoints: $0.fallbackPoints.map(anchored))
        }
        return MeetingSkeleton(semanticTemplate: $0.semanticTemplate, blocks: $0.blocks.map { $0.renderingSpeakers(names) },
          fallbackPoints: $0.fallbackPoints.map(anchored))
      },
      unknownProperNouns: unknownProperNouns, speakerSuggestions: speakerSuggestions)
  }
}

extension MeetingRecap.Links {
  fileprivate func excludingAmbiguousActions(_ actions: [SummaryActionItem]) -> Self {
    let groups = Dictionary(grouping: actions, by: \.id)
    let ambiguous = groups.filter { _, rows in rows.dropFirst().contains { $0 != rows.first } }
    guard !ambiguous.isEmpty else { return self }
    func valid(_ item: MeetingRecap.Item) -> Bool {
      guard case .action(let id) = item else { return true }
      return ambiguous[id] == nil
    }
    return Self(byTopic: byTopic.mapValues { $0.filter(valid) }, withdrawn: withdrawn.filter(valid))
  }

  private enum Field: String, CodingKey { case byTopic, withdrawn }

  private struct Entry<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
      value = try? Value(from: decoder)
    }
  }

  public init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: Field.self)
    typealias Items = [Entry<MeetingRecap.Item>]
    let topics = try fields.decode([String: Entry<Items>].self, forKey: .byTopic)
    var byTopic: [Int: [MeetingRecap.Item]] = [:]
    for (key, topic) in topics {
      guard let index = Int(key), index >= 0, String(index) == key else { continue }
      byTopic[index] = topic.value?.compactMap(\.value)
    }
    let withdrawn = try? fields.decode(Items.self, forKey: .withdrawn)
    self.init(byTopic: byTopic, withdrawn: withdrawn?.compactMap(\.value) ?? [])
  }
}
