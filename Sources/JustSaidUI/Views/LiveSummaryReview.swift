import JustSaidCore
import SwiftUI

/// 时间记录属于整轮小结，不把快总结里的每一句冒充为逐字引文。
struct LiveMomentList: View {
  static let readingSpace = "live-moment-column"

  let previous: ArraySlice<LiveSummaryMoment>
  @Binding var selection: UUID?
  let onJump: (TimeInterval) -> Void
  let onSelectionFrame: (CGRect) -> Void
  @Environment(\.textScale) private var textScale
  @Environment(\.liveReferenceNames) private var names
  @Environment(\.meetingClockUsesHours) private var usesHours

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.sm) {
      Text("小结回看")
        .readingText(Tokens.V1.Text.title, size: textScale.size(Tokens.V1.Text.title.size))
        .foregroundStyle(Tokens.V1.Color.ink)
      if let first = previous.first?.transcriptAnchor,
         let last = previous.last?.transcriptAnchor {
        Text(first < last ? "\(clock(first)) – \(clock(last))" : clock(last))
          .font(Tokens.V1.Text.timecode.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
      }
    }
    .padding(.vertical, Tokens.V1.Space.md)
    .runtimeAccessibilityIdentifier("cockpit.moments.title")
    ForEach(previous.reversed()) { moment in
      Button {
        guard let seconds = moment.transcriptAnchor else { return }
        selection = moment.id
        onJump(seconds)
      } label: {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.sm) {
          if let end = moment.transcriptAnchor {
            Text(clock(end))
              .font(Tokens.V1.Text.timecode.font)
              .foregroundStyle(Tokens.V1.Color.accent)
              .frame(width: Tokens.V1.Size.meetingAnchorWidth, alignment: .leading)
          }
          VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
            if let context = moment.state.context, moment.state.lines.isEmpty {
              Text(MeetingTranscriptSnapshot.renderSpeakerReferences(context.topicTitle, names: names))
                .readingText(size: textScale.size(Tokens.V1.Text.body.size))
            }
            ForEach(moment.state.lines) { line in
              RichText(line.text.renderingSpeakers(names))
                .readingText(size: textScale.size(Tokens.V1.Text.body.size))
                .fixedSize(horizontal: false, vertical: true)
            }
          }
          .foregroundStyle(Tokens.V1.Color.content)
          .frame(maxWidth: .infinity, alignment: .leading)
          if selection == moment.id {
            Image(systemName: "arrow.up.right")
              .font(Tokens.V1.Text.meta.font)
              .foregroundStyle(Tokens.V1.Color.accent)
          }
        }
        .padding(Tokens.V1.Space.sm)
        .background(
          selection == moment.id ? Tokens.V1.Color.paper2 : .clear,
          in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.md, style: .continuous))
        .overlay(alignment: .leading) {
          if selection == moment.id {
            Capsule().fill(Tokens.V1.Color.accent)
              .frame(width: Tokens.V1.Size.controlRuleWidth * 2)
              .padding(.vertical, Tokens.V1.Space.xs)
          }
        }
        .contentShape(Rectangle())
        .hoverRowBackground(cornerRadius: Tokens.V1.Radius.md)
      }
      .buttonStyle(.plain)
      .accessibilityAddTraits(selection == moment.id ? [.isSelected] : [])
      .help("查看这一段原话")
      .runtimeAccessibilityIdentifier("cockpit.moments.row.\(moment.id)")
      .onGeometryChange(for: CGRect?.self) { [selected = selection == moment.id, space = Self.readingSpace] geometry in
        selected ? geometry.frame(in: .named(space)) : nil
      } action: { frame in
        if let frame { onSelectionFrame(frame) }
      }
      .id(moment.id)
    }
  }

  private func clock(_ seconds: TimeInterval) -> String {
    MeetingClock.label(seconds: seconds, usesHours: usesHours)
  }
}

/// 图表由话题和原有图序定位。标题可能重复，也可能为空。
struct LiveDiagramTarget: Hashable {
  let topic: UUID
  let index: Int
  let chart: String
}

/// 当前有效的、有原话支持的进展。修订或已收敛的分歧优先于同一话题的普通补充。
struct MeetingProgressView: View {
  let topics: [SummaryTopic]
  let onJump: (TimeInterval) -> Void
  let showTopic: (UUID) -> Void
  let showDiagram: (LiveDiagramTarget) -> Void
  @State private var expanded = false
  @Environment(\.textScale) private var textScale
  @Environment(\.liveReferenceNames) private var names
  @Environment(\.meetingClockUsesHours) private var usesHours

  private struct Entry: Identifiable {
    let id: UUID
    let topic: String
    let bullet: SummaryBullet
    let source: SummarySourceReference
  }

  private var entries: [Entry] {
    var used = Set<TimeInterval>()
    var texts = Set<String>()
    var output: [Entry] = []
    for topic in topics {
      let replaced = Set((topic.revisions + topic.bullets.compactMap(\.revision)).map(\.originalText))
      let candidates = topic.bullets.compactMap { bullet -> Entry? in
        guard let source = bullet.sourceRef, !source.lines.isEmpty,
          source.transcriptAnchor.isFinite, source.transcriptAnchor >= 0,
          !replaced.contains(bullet.text.plainText),
          !texts.contains(bullet.text.plainText), !used.contains(source.transcriptAnchor)
        else { return nil }
        return Entry(id: topic.id, topic: topic.title, bullet: bullet, source: source)
      }
      if let best = candidates.max(by: {
        (importance($0.bullet), $0.source.transcriptAnchor)
          < (importance($1.bullet), $1.source.transcriptAnchor)
      }) {
        used.insert(best.source.transcriptAnchor)
        texts.insert(best.bullet.text.plainText)
        output.append(best)
      }
    }
    return output.count > 1 ? output : []
  }

  private func importance(_ bullet: SummaryBullet) -> Int {
    if bullet.revision != nil || bullet.disagreement?.status == .resolved
      || bullet.annotations.contains(where: { $0.kind == .convergence || $0.kind == .revision }) { return 2 }
    if bullet.disagreement != nil || !bullet.annotations.isEmpty { return 1 }
    return 0
  }

  private struct Diagram: Identifiable {
    let id: LiveDiagramTarget
    let topic: String
    let title: String
    let symbol: String

    static func symbol(for diagram: SummaryVisualization) -> String {
      switch diagram {
      case .steps: return "list.number"
      case .table: return "tablecells"
      case .timeline: return "clock"
      case .tree: return "list.bullet.indent"
      case .nums: return "chart.bar"
      case .chain: return "link"
      case .flow(_, let nodes, _):
        return nodes.contains { $0.group != nil } ? "square.3.layers.3d" : "arrow.triangle.branch"
      }
    }
  }

  private var diagrams: [Diagram] {
    topics.flatMap { topic in
      topic.visualizations.enumerated().map { index, diagram in
        let title = diagram.title.isEmpty ? "图表 \(index + 1)" : diagram.title
        return Diagram(
          id: LiveDiagramTarget(topic: topic.id, index: index, chart: diagram.id),
          topic: MeetingTranscriptSnapshot.renderSpeakerReferences(topic.title, names: names),
          title: MeetingTranscriptSnapshot.renderSpeakerReferences(title, names: names),
          symbol: Diagram.symbol(for: diagram))
      }
    }
  }

  @ViewBuilder
  var body: some View {
    let progress = entries
    if !progress.isEmpty {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
          Text("整场进展")
            .readingText(Tokens.V1.Text.title, size: textScale.size(Tokens.V1.Text.title.size))
            .foregroundStyle(Tokens.V1.Color.ink)
          Spacer()
          if progress.count > 3 {
            Button(expanded ? "收起" : "全部 \(progress.count) 个话题") { expanded.toggle() }
              .buttonStyle(.v1Quiet.height(Tokens.V1.Size.controlSm))
          }
        }
        ForEach(progress.prefix(expanded ? progress.count : 3)) { entry in
          progressLine(entry)
        }
      }
      .padding(.top, Tokens.V1.Space.lg)
      .runtimeAccessibilityIdentifier("cockpit.progress")
    }

    let charts = diagrams
    if !charts.isEmpty {
      HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.sm) {
        Text("图表").font(Tokens.V1.Text.meta.font.weight(.medium))
          .foregroundStyle(Tokens.V1.Color.ink3)
          .fixedSize()
        ForEach(charts.prefix(2)) { chart in
          Button { showDiagram(chart.id) } label: {
            HStack(spacing: Tokens.V1.Space.s2xs) {
              Image(systemName: chart.symbol).accessibilityHidden(true)
              Text(chart.title).lineLimit(1)
              Image(systemName: "chevron.down").font(Tokens.V1.Text.micro.font)
            }
            .font(Tokens.V1.Text.meta.font.weight(.medium))
            .foregroundStyle(Tokens.V1.Color.ink2)
          }
          .buttonStyle(.v1Quiet.height(Tokens.V1.Size.controlSm))
          .help("\(chart.topic) · \(chart.title)")
          .runtimeAccessibilityIdentifier("cockpit.visualization.\(chart.id.topic).\(chart.id.index)")
        }
        if charts.count > 2 {
          Menu("全部 \(charts.count) 张") {
            ForEach(charts) { chart in
              Button("\(chart.topic) · \(chart.title)") { showDiagram(chart.id) }
            }
          }
          .menuStyle(.borderlessButton)
          .fixedSize()
        }
        Spacer(minLength: 0)
      }
      .padding(.top, Tokens.V1.Space.sm)
      .runtimeAccessibilityIdentifier("cockpit.visualizations")
    }
  }

  private func progressLine(_ entry: Entry) -> some View {
    let bullet = entry.bullet
    return HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.sm) {
      Button { showTopic(entry.id) } label: {
        RichText(bullet.text.renderingSpeakers(names))
          .readingText(size: textScale.size(Tokens.V1.Text.body.size))
          .foregroundStyle(Tokens.V1.Color.content)
          .fixedSize(horizontal: false, vertical: true)
          .multilineTextAlignment(.leading)
          .frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(Rectangle())
          .hoverRowBackground(cornerRadius: Tokens.V1.Radius.sm)
      }
      .buttonStyle(.plain)
      .help("查看分段小结 · \(MeetingTranscriptSnapshot.renderSpeakerReferences(entry.topic, names: names))")
      .runtimeAccessibilityIdentifier("cockpit.progress.topic.\(entry.id)")
      if let status = progressStatus(bullet) {
        SummaryMarkerBadge(kind: status)
      }
      Button { onJump(entry.source.transcriptAnchor) } label: {
        Text(MeetingClock.label(seconds: entry.source.transcriptAnchor, usesHours: usesHours))
          .font(Tokens.V1.Text.timecode.font)
          .foregroundStyle(Tokens.V1.Color.accent)
      }
      .buttonStyle(.plain)
      .help("查看原话")
      .fixedSize()
      .runtimeAccessibilityIdentifier("cockpit.progress.source.\(entry.id)")
    }
  }

  private func progressStatus(_ bullet: SummaryBullet) -> SummaryAnnotationKind? {
    if bullet.disagreement?.status == .resolved
      || bullet.annotations.contains(where: { $0.kind == .convergence }) { return .convergence }
    if bullet.disagreement?.status == .open
      || bullet.annotations.contains(where: { $0.kind == .disagreement }) { return .disagreement }
    if bullet.annotations.contains(where: { $0.kind == .toVerify }) { return .toVerify }
    if bullet.revision != nil || bullet.annotations.contains(where: { $0.kind == .revision }) {
      return .revision
    }
    return nil
  }
}
