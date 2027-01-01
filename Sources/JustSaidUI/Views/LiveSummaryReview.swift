import JustSaidCore
import SwiftUI

enum LiveReading {
  /// 句末时码离正文多远。
  static let timeGap = Tokens.V1.Space.xs

  @MainActor private static var rooms: [CGFloat: NSImage] = [:]

  /// 句末的空位。同样宽的共用一张空图：每次都新建的话，没变的句子也会被当成改过，整行重排。
  @MainActor static func room(width: CGFloat) -> Image {
    let image = rooms[width] ?? NSImage(size: NSSize(width: width, height: 1))
    rooms[width] = image
    return Image(nsImage: image)
  }
}

/// 一句话，时码紧跟在最后一个字后面，折行时也是。
/// 句末留一个和时码一样宽的空位参与折行，再把 `tail`（原来那颗按钮）放到空位上；放不下时空位自己换到下一行。
/// 并排放（HStack）做不到：折行的文字占满整块宽度，时码会被推到右边。
struct SentenceWithTail<Sentence: View, Tail: View>: View {
  let text: Text
  /// 第一次排版前先按这个时码估宽，量到以后用实际宽度。
  let time: String
  @ViewBuilder let sentence: (Text) -> Sentence
  @ViewBuilder let tail: () -> Tail
  @State private var measured: CGFloat?

  private var tailWidth: CGFloat {
    measured ?? ceil(
      (time as NSString).size(withAttributes: [
        .font: NSFont.monospacedSystemFont(ofSize: Tokens.V1.Text.timecode.size, weight: .regular)
      ]).width)
  }

  var body: some View {
    let room = LiveReading.room(width: LiveReading.timeGap + tailWidth)
    sentence(Text("\(text)\(Text(room))"))
      .overlayPreferenceValue(Text.LayoutKey.self) { layouts in
        GeometryReader { geometry in
          if let placed = layouts.last, let line = placed.layout.last, let slot = line.last {
            let origin = geometry[placed.origin]
            // 空位自己换到下一行时从行首排起，不留前面那点间隔。
            let x = origin.x + (line.count == 1
              ? slot.typographicBounds.rect.minX : slot.typographicBounds.rect.maxX - tailWidth)
            let baseline = origin.y + line.origin.y
            ZStack(alignment: .topLeading) {
              Color.clear.allowsHitTesting(false)
              tail()
                .fixedSize()
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { measured = $0 }
                .alignmentGuide(.leading) { _ in -x }
                .alignmentGuide(.top) { $0[.firstTextBaseline] - baseline }
            }
          }
        }
      }
  }
}

/// 同上，句末是能回跳转写的时间；时间跳不了时只画句子。
struct SentenceWithAnchor<Sentence: View>: View {
  let text: Text
  /// 读屏念的句子，不带句末的空位。
  let spoken: String
  let anchor: TranscriptAnchor?
  let onJump: ((TimeInterval) -> Void)?
  @ViewBuilder let sentence: (Text) -> Sentence
  @Environment(\.meetingClockUsesHours) private var usesHours

  var body: some View {
    if let anchor, TranscriptAnchorButton.canRender(anchor, onJump: onJump) {
      SentenceWithTail(text: text, time: MeetingClock.label(anchor, usesHours: usesHours)) {
        sentence($0).accessibilityLabel(spoken)
      } tail: {
        TranscriptAnchorButton(anchor: anchor, onJump: onJump)
      }
    } else {
      sentence(text)
    }
  }
}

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
        .foregroundStyle(Tokens.V1.Color.readInk)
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
              .underline()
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
          .foregroundStyle(Tokens.V1.Color.readInk)
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(Tokens.V1.Space.sm)
        .background(
          selection == moment.id ? Tokens.V1.Color.rowHover : .clear,
          in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm))
        .overlay(alignment: .leading) {
          if selection == moment.id {
            Capsule().fill(Tokens.V1.Color.accent)
              .frame(width: Tokens.V1.Size.controlRuleWidth * 2)
              .padding(.vertical, Tokens.V1.Space.xs)
          }
        }
        .contentShape(Rectangle())
        .hoverRowBackground(cornerRadius: Tokens.V1.Radius.sm)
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

/// 图表按话题和块身份定位，顺序只用于界面标识。
struct LiveDiagramTarget: Hashable {
  let topic: UUID
  let index: Int
  let chart: UUID
}

/// 当前有效的、有原话支持的进展。修订或已收敛的分歧优先于同一话题的普通补充。
struct MeetingProgressView: View {
  let topics: [SummaryTopic]
  var figureOrder: [UUID] = []
  let onJump: (TimeInterval) -> Void
  let showTopic: (UUID) -> Void
  let showDiagram: (LiveDiagramTarget) -> Void
  @State private var expanded = false
  @Environment(\.liveColumns) private var columns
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
  }

  private var diagrams: [Diagram] {
    let ranks = Dictionary(figureOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
    return topics.flatMap { topic in
      topic.currentBlocks.filter { $0.visualization != nil }.enumerated().compactMap { index, block -> Diagram? in
        guard let diagram = block.visualization else { return nil }
        let title = diagram.title.isEmpty ? "图表 \(index + 1)" : diagram.title
        return Diagram(
          id: LiveDiagramTarget(topic: topic.id, index: index, chart: block.id),
          topic: MeetingTranscriptSnapshot.renderSpeakerReferences(topic.title, names: names),
          title: MeetingTranscriptSnapshot.renderSpeakerReferences(title, names: names),
          symbol: diagram.figureKind.symbol)
      }
    }.sorted { ranks[$0.id.chart, default: .max] < ranks[$1.id.chart, default: .max] }
  }

  @ViewBuilder
  var body: some View {
    let progress = entries
    let charts = diagrams
    if !progress.isEmpty {
      // 窗口很矮时只留标题一行，要看再展开。
      let folded = columns.isShort ? 0 : 3
      VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
          Text("整场进展")
            .readingText(Tokens.V1.Text.title, size: textScale.size(Tokens.V1.Text.title.size))
            .foregroundStyle(Tokens.V1.Color.readInk)
          if columns.isShort {
            Text("\(progress.count)")
              .font(Tokens.V1.Text.meta.font.monospacedDigit())
              .foregroundStyle(Tokens.V1.Color.ink3)
          }
          Spacer(minLength: 0)
          if progress.count > folded {
            LiveFoldButton(
              title: expanded ? "收起" : columns.isShort ? "展开" : "全部 \(progress.count) 个话题",
              isExpanded: expanded
            ) { expanded.toggle() }
              .runtimeAccessibilityIdentifier("cockpit.progress.toggle")
          }
        }
        if expanded || folded > 0 {
          VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
            ForEach(progress.prefix(expanded ? progress.count : folded)) { entry in
              progressLine(entry).transition(V1Disclosure.transition)
            }
          }
          .transition(V1Disclosure.transition)
        }
      }
      .padding(.bottom, charts.isEmpty ? Tokens.V1.Space.lg : Tokens.V1.Space.sm)
      .runtimeAccessibilityIdentifier("cockpit.progress")
    }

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
            .foregroundStyle(Tokens.V1.Color.accent)
            .frame(minHeight: Tokens.V1.Size.controlSm)
            .contentShape(Rectangle())
          }
          .buttonStyle(.textAction)
          .help("\(chart.topic) · \(chart.title)")
          .runtimeAccessibilityIdentifier("cockpit.visualization.\(chart.id.topic).\(chart.id.index)")
        }
        if charts.count > 2 {
          Menu {
            ForEach(charts) { chart in
              Button("\(chart.topic) · \(chart.title)") { showDiagram(chart.id) }
            }
          } label: {
            HStack(spacing: Tokens.V1.Space.s2xs) {
              Text("全部 \(charts.count) 张")
              Image(systemName: "chevron.down").font(Tokens.V1.Text.micro.font)
            }
            .font(Tokens.V1.Text.meta.font.weight(.medium))
            .foregroundStyle(Tokens.V1.Color.accent)
            .contentShape(Rectangle())
          }
          .menuStyle(.button)
          .buttonStyle(.textAction)
          .menuIndicator(.hidden)
          .fixedSize()
        }
        Spacer(minLength: 0)
      }
      .padding(.bottom, Tokens.V1.Space.lg)
      .runtimeAccessibilityIdentifier("cockpit.visualizations")
    }
  }

  private func progressLine(_ entry: Entry) -> some View {
    let bullet = entry.bullet
    let content = bullet.text.renderingSpeakers(names)
    let time = MeetingClock.label(seconds: entry.source.transcriptAnchor, usesHours: usesHours)
    return SentenceWithTail(text: Text(content.attributedString()), time: time) { text in
      Button { showTopic(entry.id) } label: {
        text
          .readingText(size: textScale.size(Tokens.V1.Text.body.size))
          .foregroundStyle(Tokens.V1.Color.readInk)
          .fixedSize(horizontal: false, vertical: true)
          .multilineTextAlignment(.leading)
          .contentShape(Rectangle())
          .hoverRowBackground(cornerRadius: Tokens.V1.Radius.sm)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(content.plainText)
      .help("查看分段小结 · \(MeetingTranscriptSnapshot.renderSpeakerReferences(entry.topic, names: names))")
      .runtimeAccessibilityIdentifier("cockpit.progress.topic.\(entry.id)")
    } tail: {
      HStack(alignment: .firstTextBaseline, spacing: LiveReading.timeGap) {
        if let status = progressStatus(bullet) {
          SummaryMarkerBadge(kind: status)
        }
        Button { onJump(entry.source.transcriptAnchor) } label: {
          Text(time)
            .underline()
            .font(Tokens.V1.Text.timecode.font)
            .foregroundStyle(Tokens.V1.Color.accent)
        }
        .buttonStyle(.plain)
        .help("查看原话")
        .runtimeAccessibilityIdentifier("cockpit.progress.source.\(entry.id)")
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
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

/// 小节标题行右端的展开、收起：墨青字加箭头。
struct LiveFoldButton: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let title: String
  let isExpanded: Bool
  let action: () -> Void

  var body: some View {
    Button {
      V1Disclosure.change(expanding: !isExpanded, reduceMotion: reduceMotion, action)
    } label: {
      HStack(spacing: Tokens.V1.Space.s2xs) {
        Text(title)
        V1Disclosure.chevron(isExpanded: isExpanded)
      }
      .font(Tokens.V1.Text.meta.font.weight(.medium))
      .foregroundStyle(Tokens.V1.Color.accent)
      .contentShape(Rectangle())
      .fixedSize()
    }
    .buttonStyle(.textAction)
  }
}
