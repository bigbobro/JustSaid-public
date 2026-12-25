import AppKit
import JustSaidCore
import SwiftUI

enum SummaryWidgetKind {
  case steps, table, timeline, tree, nums, chain, flow, architecture, workflow

  var badgeText: String {
    switch self {
    case .steps: return "步骤"
    case .table: return "表格"
    case .timeline: return "时间线"
    case .tree: return "层级"
    case .nums: return "数字"
    case .chain: return "因果"
    case .flow: return "流程"
    case .architecture: return "架构图"
    case .workflow: return "流程图"
    }
  }
}

extension SummaryWidgetKind {
  func isPlaceholder(_ title: String) -> Bool {
    if title.isEmpty || title == badgeText { return true }
    switch self {
    case .nums: return title == "数字带"
    case .tree: return title == "结构树"
    case .chain: return title == "链条"
    case .flow, .architecture, .workflow: return title == "关系图"
    default: return false
    }
  }

  var symbol: String {
    switch self {
    case .steps: "list.number"
    case .table: "tablecells"
    case .timeline: "clock"
    case .tree: "list.bullet.indent"
    case .nums: "chart.bar"
    case .chain: "link"
    case .architecture: "square.3.layers.3d"
    case .flow, .workflow: "arrow.triangle.branch"
    }
  }
}

private enum FigureSourceKey: EnvironmentKey {
  static var defaultValue: AnyView? { nil }
}

private enum FigureTopicKey: EnvironmentKey {
  static var defaultValue: String { "" }
}

private enum FigureExpansionKey: EnvironmentKey {
  static var defaultValue: Binding<Bool>? { nil }
}

private enum LiveFigureKey: EnvironmentKey {
  static var defaultValue: Bool { false }
}

extension EnvironmentValues {
  var figureSource: AnyView? {
    get { self[FigureSourceKey.self] }
    set { self[FigureSourceKey.self] = newValue }
  }
  var figureTopic: String {
    get { self[FigureTopicKey.self] }
    set { self[FigureTopicKey.self] = newValue }
  }
  var figureExpansion: Binding<Bool>? {
    get { self[FigureExpansionKey.self] }
    set { self[FigureExpansionKey.self] = newValue }
  }
  var liveFigure: Bool {
    get { self[LiveFigureKey.self] }
    set { self[LiveFigureKey.self] = newValue }
  }
}

struct SummaryWidgetContainer<Content: View>: View {
  private typealias V1 = Tokens.V1
  let title: String
  let kind: SummaryWidgetKind
  var review: AnyView? = nil
  @ViewBuilder let content: () -> Content
  @Environment(\.textScale) private var textScale
  @Environment(\.isOnPanel) private var panel
  @Environment(\.figureSource) private var source
  @Environment(\.figureTopic) private var topic
  @Environment(\.figureExpansion) private var expansion
  @Environment(\.figureChange) private var change
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var visible = false
  @State private var emphasis = false
  @State private var faded = false
  @State private var localExpansion = true
  @State private var hovering = false
  @FocusState private var focused: Bool

  var body: some View {
    let open = expansion ?? $localExpansion
    let headingStyle = open.wrappedValue ? V1.Text.strong : V1.Text.label
    let headingHeight = textScale.size(headingStyle.lineHeight)
    let shape = RoundedRectangle(cornerRadius: V1.Radius.lg)
    VStack(alignment: .leading, spacing: V1.Space.sm) {
      HStack(spacing: V1.Space.xs) {
        Image(systemName: kind.symbol)
          .font(V1.Text.strong.font)
          .foregroundStyle(V1.Color.accent)
          .accessibilityLabel(kind.badgeText)
          .help(kind.badgeText)
        if title != topic && !kind.isPlaceholder(title) {
          let heading = Text(title)
            .readingText(headingStyle, size: textScale.size(headingStyle.size))
            .foregroundStyle(V1.Color.ink)
            .fixedSize(horizontal: false, vertical: true)
          ViewThatFits(in: .horizontal) {
            HStack(spacing: V1.Space.xs) {
              heading.fixedSize()
              source.fixedSize()
            }
            VStack(alignment: .leading, spacing: V1.Space.s2xs) {
              heading
              source.fixedSize()
            }
          }
        } else {
          source.fixedSize()
        }
        Spacer(minLength: 0)
          .overlay(alignment: .trailing) {
            if open.wrappedValue, let review {
              review.fixedSize()
                .padding(.horizontal, V1.Space.s2xs)
                .background(panel ? V1.Color.raised : V1.Color.figureTo)
                .opacity(hovering || focused ? 1 : 0)
                .allowsHitTesting(hovering || focused)
            }
          }
        Button { open.wrappedValue.toggle() } label: {
          Image(systemName: open.wrappedValue ? "chevron.up" : "chevron.down")
            .font(V1.Text.meta.font)
            .foregroundStyle(V1.Color.ink2)
            .frame(width: V1.Space.lg, height: headingHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(open.wrappedValue ? "收起图表" : "展开图表")
        .runtimeAccessibilityIdentifier("summary.figure.toggle")
      }
      .focusSection()
      if open.wrappedValue { content() }
    }
    .focused($focused)
    .padding(.horizontal, V1.Space.md)
    .padding(.top, open.wrappedValue ? V1.Space.sm : V1.Space.xs)
    .padding(.bottom, open.wrappedValue ? V1.Space.md : V1.Space.xs)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background {
      if panel {
        shape.fill(V1.Color.raised)
      } else {
        shape.fill(LinearGradient(colors: [V1.Color.figureFrom, V1.Color.figureTo],
          startPoint: UnitPoint(x: 0, y: 0.5 - 0.5 / sqrt(3)),
          endPoint: UnitPoint(x: 1, y: 0.5 + 0.5 / sqrt(3))))
      }
    }
    .overlay(shape.strokeBorder(emphasis ? V1.Color.accent : V1.Color.figureRule,
      lineWidth: V1.Size.controlRuleWidth))
    .opacity(faded ? 0 : 1)
    .onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
    .task(id: change) {
      emphasis = false
      faded = false
      guard let change, change.time.duration(to: .now) < .milliseconds(200) else { return }
      // 新增块的第一次布局完成后才知道它是否落在可视区域。
      if !visible { try? await Task.sleep(for: .milliseconds(35)) }
      guard !Task.isCancelled, visible else { return }
      emphasis = true
      if change.inserted && !reduceMotion {
        faded = true
        await Task.yield()
        guard !Task.isCancelled else { return }
        withAnimation(.easeOut(duration: 0.2)) { faded = false }
      }
      try? await Task.sleep(for: .seconds(3))
      guard !Task.isCancelled else { return }
      withAnimation(reduceMotion ? nil : .easeOut(duration: 0.4)) { emphasis = false }
    }
    .onHover { hovering = $0 }
  }
}

private struct IsOnPanelKey: EnvironmentKey {
  static let defaultValue = false
}

extension EnvironmentValues {
  /// 部件画在辅助栏的浅底上，不在纸面上。
  var isOnPanel: Bool {
    get { self[IsOnPanelKey.self] }
    set { self[IsOnPanelKey.self] = newValue }
  }
}

private typealias V1 = Tokens.V1

private func figureWidth(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular) -> CGFloat {
  ceil((text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight)]).width)
}

private struct TrackEntry: Identifiable {
  let id: UUID
  let title: String
  let detail: String
  let evidence: SummaryEvidenceMark?
  let anchor: TranscriptAnchor?
  var owner: String?
  var date: String?
  var interval = false
  var prerequisite = false
}

struct StepsWidgetView: View {
  let title: String
  let items: [SummaryStepItem]
  var onJumpToTranscript: ((TimeInterval) -> Void)?

  var body: some View {
    let mixed = items.contains { !$0.isPrerequisite }
    SummaryWidgetContainer(title: title, kind: .steps) {
      FigureTrack(entries: items.map {
        TrackEntry(id: $0.id, title: $0.title, detail: $0.detail, evidence: $0.evidence,
          anchor: $0.anchor, prerequisite: mixed && $0.isPrerequisite)
      }, jump: onJumpToTranscript)
    }
  }
}

struct TimelineWidgetView: View {
  let title: String
  let items: [SummaryTimelineItem]
  var onJumpToTranscript: ((TimeInterval) -> Void)?

  var body: some View {
    SummaryWidgetContainer(title: title, kind: .timeline) {
      FigureTrack(entries: items.indices.map(entry), jump: onJumpToTranscript)
    }
  }

  private func entry(_ index: Int) -> TrackEntry {
    let item = items[index]
    let interval = item.interval ?? ""
    let includesStart = !item.timeLabel.isEmpty && interval.hasPrefix(item.timeLabel)
      && interval.dropFirst(item.timeLabel.count).first?.isNumber != true
    let suffix = includesStart || interval.isEmpty ? "" : " · \(interval)"
    let relation = index > 0 ? items[index - 1].relationToNext : nil
    let detail = [item.detail, relation].compactMap { $0 }.filter { !$0.isEmpty }
      .joined(separator: " · ")
    return TrackEntry(id: item.id, title: item.title + suffix, detail: detail,
      evidence: item.evidence, anchor: item.anchor, owner: item.owner, date: includesStart ? interval : item.timeLabel,
      interval: !interval.isEmpty)
  }
}

private struct FigureTrack: View {
  let entries: [TrackEntry]
  let jump: ((TimeInterval) -> Void)?
  @Environment(\.isOnPanel) private var panel
  @Environment(\.textScale) private var scale
  @Environment(\.figureColumnWidth) private var measured
  @State private var localWidth: CGFloat = 0
  private var width: CGFloat { measured > 0 ? measured : localWidth }

  private func dateWidth(_ date: String) -> CGFloat {
    let font = NSFont.monospacedSystemFont(ofSize: V1.Text.timecode.size, weight: .regular)
    return ceil((date as NSString).size(withAttributes: [.font: font]).width)
  }

  private var dateColumn: CGFloat {
    min(width / 2, entries.compactMap(\.date).map { dateWidth($0) }.max() ?? 0)
  }

  private var horizontal: Bool {
    guard !panel, (1...4).contains(entries.count) else { return false }
    let available = width / CGFloat(entries.count) - V1.Space.sm
    return entries.allSatisfy { entry in
      let name = (entry.prerequisite ? "前提  " : "") + entry.title + " " + (entry.evidence?.figureLabel ?? "")
      return figureWidth(name, size: scale.size(V1.Text.strong.size), weight: .semibold) <= available
        && dateWidth(entry.date ?? "") + V1.Space.xs <= available
        && figureWidth(entry.detail, size: scale.size(V1.Text.meta.size)) <= available * 8
    }
  }

  var body: some View {
    Group {
      if horizontal {
        HStack(alignment: .top, spacing: 0) {
          ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
            FigureItem(anchor: entry.anchor, jump: jump) {
              VStack(alignment: .leading, spacing: V1.Space.xs) {
                if let date = entry.date { dateLabel(date) }
                marker(index, entry)
                  .frame(maxWidth: .infinity, alignment: .leading)
                  .background {
                    if index + 1 < entries.count {
                      if entry.date == nil {
                        FigureArrow(vertical: false)
                          .padding(.leading, scale.size(V1.Space.lg) + V1.Space.s2xs)
                          .padding(.trailing, V1.Space.s2xs)
                      } else {
                        Rectangle().fill(FigureLine.color).frame(height: FigureLine.width)
                      }
                    }
                  }
                description(entry).padding(.trailing, V1.Space.sm)
              }
              .frame(width: width / CGFloat(entries.count), alignment: .leading)
            }
          }
        }
      } else {
        FigureRows(items: entries, spacing: 0) { entry in
          let index = entries.firstIndex { $0.id == entry.id } ?? 0
          FigureItem(anchor: entry.anchor, jump: jump) {
            HStack(alignment: .top, spacing: V1.Space.xs) {
              if let date = entry.date {
                dateLabel(date).frame(width: dateColumn, alignment: .leading)
              }
              marker(index, entry)
                .frame(height: scale.size(V1.Space.lg))
                .frame(maxHeight: .infinity, alignment: .top)
                .background {
                  if index + 1 < entries.count {
                    Rectangle().fill(FigureLine.color).frame(width: FigureLine.width)
                      .offset(y: scale.size(V1.Space.sm))
                  }
                }
              description(entry)
                .padding(.bottom, index + 1 < entries.count ? V1.Space.sm : 0)
            }
            .fixedSize(horizontal: false, vertical: true)
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if measured == 0 { localWidth = $0 } }
  }

  private func dateLabel(_ date: String) -> some View {
    Text(date).font(V1.Text.timecode.font).foregroundStyle(V1.Color.ink2)
      .fixedSize(horizontal: false, vertical: true)
      .frame(minHeight: scale.size(V1.Space.lg))
  }

  @ViewBuilder private func marker(_ index: Int, _ entry: TrackEntry) -> some View {
    if entry.date == nil {
      Text("\(index + 1)").font(.system(size: scale.size(V1.Text.strong.size), weight: .semibold))
        .foregroundStyle(V1.Color.accent)
        .frame(width: scale.size(V1.Space.lg), height: scale.size(V1.Space.lg))
        .background(Circle().fill(V1.Color.raised))
        .overlay(Circle().strokeBorder(V1.Color.accent, lineWidth: FigureLine.width))
    } else if entry.interval {
      Capsule(style: .circular).fill(V1.Color.accent)
        .frame(width: horizontal ? V1.Space.xl : V1.Space.xs, height: horizontal ? V1.Space.xs : V1.Space.lg)
    } else {
      Circle().fill(V1.Color.accent).frame(width: V1.Space.xs, height: V1.Space.xs)
    }
  }

  private func description(_ entry: TrackEntry) -> some View {
    let kind = entry.date == nil ? "steps" : "timeline"
    return VStack(alignment: .leading, spacing: V1.Space.s2xs) {
      HStack(alignment: .firstTextBaseline, spacing: V1.Space.s2xs) {
        if entry.prerequisite { RecapTypeTag(label: "前提") }
        FigureLabel(title: entry.title, evidence: entry.evidence)
      }
      .frame(minHeight: scale.size(V1.Space.lg))
      if let owner = entry.owner, !owner.isEmpty {
        HStack(alignment: .firstTextBaseline, spacing: V1.Space.s2xs) {
          Image(systemName: "person").accessibilityLabel("负责人")
          Text(owner).fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: scale.size(V1.Text.meta.size)))
        .foregroundStyle(V1.Color.ink2)
        .runtimeAccessibilityIdentifier("summary.widget.timeline.owner.\(entry.id)")
      }
      if !entry.detail.isEmpty {
        Text(entry.detail)
          .readingText(V1.Text.meta, size: scale.size(V1.Text.meta.size))
          .foregroundStyle(V1.Color.ink2)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .runtimeAccessibilityIdentifier("summary.widget.\(kind).body.\(entry.id)")
  }
}

struct TableWidgetView: View {
  let title: String
  let table: SummaryTable
  var onJumpToTranscript: ((TimeInterval) -> Void)?
  @Environment(\.textScale) private var scale
  @Environment(\.isOnPanel) private var panel
  @Environment(\.figureColumnWidth) private var measured
  @State private var localWidth: CGFloat = 0
  private var width: CGFloat { measured > 0 ? measured : localWidth }

  private var columns: Int {
    max(1, table.headers.count, table.rows.map(\.cells.count).max() ?? 0)
  }

  private var edgeTable: Bool { table.headers == ["从", "关系", "到"] }

  private var comparesObjects: Bool {
    guard !panel, !edgeTable, columns > 1, table.rows.count == 2 else { return false }
    let names = table.rows.map { $0.cells.first?.plainText.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
    return names[0] != names[1]
  }

  private func evidenceColumn(_ row: SummaryTableRow) -> Int {
    row.cells.firstIndex { !$0.plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? 0
  }

  private var fits: Bool {
    guard width > 0 else { return false }
    let cell = (width + V1.Space.xs) / CGFloat(columns) - V1.Space.xs
    let size = scale.size(V1.Text.body.size)
    guard panel else { return cell >= 3 * size }
    guard columns <= 3 else { return false }
    let labels = table.headers + table.rows.flatMap { row in
      row.cells.enumerated().map { index, value in
        let evidence = index == evidenceColumn(row) ? row.evidence : nil
        let label = evidence?.figureLabel ?? ""
        let text = value.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty && evidence == .toVerify { return label }
        let displayed = text.isEmpty ? "没说到" : text
        return label.isEmpty ? displayed : displayed + " " + label
      }
    }
    return labels.allSatisfy {
      let rect = ($0 as NSString).boundingRect(with: CGSize(width: cell, height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading],
        attributes: [.font: NSFont.systemFont(ofSize: size, weight: .semibold)])
      return rect.height <= 2 * scale.size(V1.Text.strong.lineHeight)
    }
  }

  var body: some View {
    SummaryWidgetContainer(title: title, kind: .table) {
      Group {
        if comparesObjects {
          comparison
        } else {
          let grid = edgeTable || fits
          FigureRows(items: table.rows, spacing: 0) { row in
            VStack(alignment: .leading, spacing: 0) {
              if grid {
                if row.id == table.rows.first?.id {
                  HStack(alignment: .top, spacing: V1.Space.xs) {
                    ForEach(0..<columns, id: \.self) { index in
                      header(index).frame(maxWidth: .infinity, alignment: .leading)
                    }
                  }
                  .padding(.bottom, V1.Space.xs)
                  rule
                }
                FigureItem(anchor: row.anchor, jump: onJumpToTranscript) {
                  HStack(alignment: .top, spacing: V1.Space.xs) {
                    ForEach(0..<columns, id: \.self) { index in
                      cell(row, index).frame(maxWidth: .infinity, alignment: .leading)
                    }
                  }
                  .padding(.vertical, V1.Space.xs)
                }
              } else {
                if row.id == table.rows.first?.id { rule }
                object(row).padding(.vertical, V1.Space.xs)
              }
              if row.id != table.rows.last?.id { rule }
            }
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if measured == 0 { localWidth = $0 } }
    }
  }

  private var rule: some View {
    Rectangle().fill(V1.Color.figureRule).frame(height: V1.Size.controlRuleWidth)
  }

  private func header(_ index: Int) -> some View {
    Text(index < table.headers.count ? table.headers[index] : "")
      .readingText(V1.Text.strong, size: scale.size(V1.Text.strong.size))
      .foregroundStyle(V1.Color.ink2).fixedSize(horizontal: false, vertical: true)
  }

  private var fieldWidth: CGFloat {
    let longest = table.headers.dropFirst().map { figureWidth($0, size: scale.size(V1.Text.meta.size)) }.max() ?? 0
    return min(width / 3, longest)
  }

  private func field(_ index: Int, comparison: Bool) -> some View {
    Text(index < table.headers.count ? table.headers[index] : "")
      .readingText(V1.Text.meta, size: scale.size(V1.Text.meta.size))
      .foregroundStyle(comparison ? V1.Color.ink2 : V1.Color.ink3)
      .fixedSize(horizontal: false, vertical: true)
      .frame(width: fieldWidth, alignment: .leading)
  }

  private struct ComparisonField: Identifiable {
    let id: Int
  }

  private var comparison: some View {
    FigureRows(items: (0..<columns).map { ComparisonField(id: $0) }, spacing: 0) { item in
      let index = item.id
      VStack(spacing: 0) {
        if index > 0 { rule }
        HStack(alignment: .firstTextBaseline, spacing: 0) {
          if index == 0 {
            Color.clear.frame(width: fieldWidth + V1.Space.md, height: 0)
          } else {
            field(index, comparison: true).padding(.trailing, V1.Space.md)
          }
          ForEach(table.rows) { row in
            FigureItem(anchor: row.anchor, jump: onJumpToTranscript) {
              cell(row, index)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, V1.Space.md)
            }
          }
        }
        .padding(.vertical, V1.Space.xs)
      }
      .overlay {
        GeometryReader { geometry in
          let first = fieldWidth + V1.Space.md
          Path { path in
            for x in [first, (first + geometry.size.width) / 2] {
              path.move(to: CGPoint(x: x, y: 0))
              path.addLine(to: CGPoint(x: x, y: geometry.size.height))
            }
          }.stroke(V1.Color.figureRule, lineWidth: V1.Size.controlRuleWidth)
        }.allowsHitTesting(false)
      }
    }
  }

  private func object(_ row: SummaryTableRow) -> some View {
    FigureItem(anchor: row.anchor, jump: onJumpToTranscript) {
      VStack(alignment: .leading, spacing: V1.Space.s2xs) {
        cell(row, 0)
        ForEach(1..<columns, id: \.self) { index in
          HStack(alignment: .firstTextBaseline, spacing: V1.Space.xs) {
            field(index, comparison: false)
            cell(row, index)
          }
        }
      }
    }
  }

  @ViewBuilder private func cell(_ row: SummaryTableRow, _ index: Int) -> some View {
    let value = index < row.cells.count ? row.cells[index] : SummaryRichText.plain("")
    let evidence = index == evidenceColumn(row) ? row.evidence : nil
    if value.plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      if evidence == .toVerify {
        SummaryEvidenceMark.toVerify.figureText(scale: scale)
      } else {
        let status = evidence?.figureText(scale: scale, trailing: true) ?? Text("")
        Text("没说到\(status)").foregroundStyle(V1.Color.ink3)
          .readingText(V1.Text.body, size: scale.size(V1.Text.body.size))
      }
    } else if index == 0 {
      FigureLabel(title: value.plainText, evidence: evidence)
    } else {
      let status = evidence?.figureText(scale: scale, trailing: true) ?? Text("")
      Text("\(Text(value.attributedString()))\(status)")
        .readingText(V1.Text.body, size: scale.size(V1.Text.body.size))
        .foregroundStyle(V1.Color.ink2)
        .fixedSize(horizontal: false, vertical: true)
        .runtimeAccessibilityIdentifier("summary.widget.table.body.\(row.id).\(index)")
    }
  }
}

private struct NumberRow: Identifiable {
  let values: ArraySlice<SummaryNumberItem>
  var id: UUID { values[values.startIndex].id }
}

struct NumbersWidgetView: View {
  let title: String
  let items: [SummaryNumberItem]
  var onJumpToTranscript: ((TimeInterval) -> Void)?
  @Environment(\.textScale) private var scale
  @Environment(\.isOnPanel) private var panel
  @Environment(\.figureColumnWidth) private var measured
  @State private var localWidth: CGFloat = 0
  private var width: CGFloat { measured > 0 ? measured : localWidth }

  private func split(_ value: String) -> (String, String) {
    guard let last = value.lastIndex(where: \.isNumber) else { return (value, "") }
    return (String(value[...last]), String(value[value.index(after: last)...]))
  }

  private var columns: Int {
    let number = NSFont.monospacedDigitSystemFont(ofSize: scale.size(30), weight: .semibold)
    let longest = items.reduce(CGFloat.zero) { result, item in
      let (digits, unit) = split(item.value)
      let measured = ceil((digits as NSString).size(withAttributes: [.font: number]).width)
      return max(result, measured + figureWidth(unit, size: scale.size(14)))
    }
    let minimum = max(longest, scale.size(V1.Text.body.size) * (panel ? 5 : 8))
    let capacity = Int((width + V1.Space.lg) / (minimum + V1.Space.lg))
    let preferred = min(items.count, panel ? 2 : 4)
    return capacity >= preferred ? max(1, preferred) : (capacity >= 2 ? 2 : 1)
  }

  var body: some View {
    let count = columns
    let rows = stride(from: 0, to: items.count, by: count).map {
      NumberRow(values: items[$0..<min($0 + count, items.count)])
    }
    SummaryWidgetContainer(title: title, kind: .nums) {
      FigureRows(items: rows, spacing: V1.Space.md, count: { $0.values.count }) { row in
        HStack(alignment: .top, spacing: V1.Space.lg) {
          ForEach(row.values) { item in
            FigureItem(anchor: item.anchor, jump: onJumpToTranscript) {
              measurement(item)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .runtimeAccessibilityIdentifier("summary.widget.nums.source.\(item.id)")
            .overlay(alignment: .leading) {
              if item.id != row.values.first?.id {
                Rectangle().fill(V1.Color.figureRule).frame(width: V1.Size.controlRuleWidth)
                  .offset(x: -V1.Space.lg / 2)
              }
            }
          }
          ForEach(row.values.count..<count, id: \.self) { _ in Color.clear.frame(height: 0) }
        }
        .fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if measured == 0 { localWidth = $0 } }
    }
  }

  private func measurement(_ item: SummaryNumberItem) -> some View {
    let (digits, unit) = split(item.value)
    let value = Text(digits).font(.system(size: scale.size(30), weight: .semibold)).monospacedDigit()
    let suffix = Text(unit).font(.system(size: scale.size(14)))
    let context = [item.context, item.evidence == .corrected ? "已修正" : nil]
      .compactMap { $0 }.joined(separator: " · ")
    return VStack(alignment: .leading, spacing: V1.Space.s2xs) {
      FigureLabel(title: item.label, evidence: item.evidence == .toVerify ? .toVerify : nil)
      Text("\(value)\(suffix)").foregroundStyle(V1.Color.ink)
        .runtimeAccessibilityIdentifier("summary.widget.nums.body.\(item.id)")
      if !context.isEmpty {
        Text(context).readingText(V1.Text.meta, size: scale.size(V1.Text.meta.size))
          .foregroundStyle(V1.Color.ink3)
      }
    }
    .fixedSize(horizontal: false, vertical: true)
  }
}

private struct NodeText {
  let title: String
  let detail: String?
  let mark: SummaryEvidenceMark?

  @MainActor func width(_ scale: TextScale) -> CGFloat? {
    let name = title + (mark.map { " " + $0.figureLabel } ?? "")
    let titleWidth = figureWidth(name, size: scale.size(V1.Text.strong.size), weight: .semibold)
    let detailWidth = figureWidth(detail ?? "", size: scale.size(V1.Text.meta.size))
    let limit = FigureNode.maximumWidth(scale) - 2 * V1.Space.sm
    guard max(titleWidth, detailWidth) <= 2 * limit, !name.contains("\n"),
      detail?.contains("\n") != true else { return nil }
    return min(limit, max(titleWidth, detailWidth)) + 2 * V1.Space.sm
  }

  @MainActor @ViewBuilder func view(_ scale: TextScale, boxed: Bool) -> some View {
    if boxed, let size = width(scale) {
      FigureNode(title: title, detail: detail, evidence: mark).frame(width: size)
    } else {
      VStack(alignment: .leading, spacing: V1.Space.s2xs) {
        FigureLabel(title: title, evidence: mark)
        if let detail {
          Text(detail).readingText(V1.Text.meta, size: scale.size(V1.Text.meta.size))
            .foregroundStyle(V1.Color.ink2).fixedSize(horizontal: false, vertical: true)
        }
      }
    }
  }
}

private extension SummaryTreeNode {
  var label: NodeText { NodeText(title: title, detail: detail, mark: evidence) }
}

private struct TreeRow: Identifiable {
  let node: SummaryTreeNode
  let continuing: [Bool]
  var depth: Int { continuing.count }
  var id: UUID { node.id }

  static func flatten(_ nodes: [SummaryTreeNode], ancestors: [Bool] = [], roots: Bool = true) -> [TreeRow] {
    nodes.enumerated().flatMap { index, node in
      let lines = roots ? [] : ancestors + [index + 1 < nodes.count]
      return [TreeRow(node: node, continuing: lines)] + flatten(node.children, ancestors: lines, roots: false)
    }
  }

  func connectors(_ size: CGSize) -> Path {
    var path = Path()
    for (level, continues) in continuing.enumerated() {
      let x = CGFloat(level) * V1.Space.md + V1.Space.s2xs
      if continues {
        path.move(to: CGPoint(x: x, y: 0))
        path.addLine(to: CGPoint(x: x, y: size.height))
      }
      if level == depth - 1 {
        path.move(to: CGPoint(x: x, y: 0))
        let end = CGPoint(x: x + V1.Space.xs, y: V1.Space.sm)
        path.addArc(tangent1End: CGPoint(x: x, y: V1.Space.sm), tangent2End: end, radius: V1.Radius.sm)
        path.addLine(to: end)
      }
    }
    return path
  }
}

struct TreeWidgetView: View {
  let title: String
  let roots: [SummaryTreeNode]
  var onJumpToTranscript: ((TimeInterval) -> Void)?
  @Environment(\.isOnPanel) private var panel
  @Environment(\.textScale) private var scale

  var body: some View {
    let rows = TreeRow.flatten(roots)
    SummaryWidgetContainer(title: title, kind: .tree) {
      ViewThatFits(in: .horizontal) {
        if !panel && rows.count <= 8 && rows.allSatisfy({ $0.node.label.width(scale) != nil }) {
          branches(roots, connected: false).fixedSize()
        }
        FigureRows(items: rows, spacing: 0) { row in
          FigureItem(anchor: row.node.anchor, jump: onJumpToTranscript) {
            row.node.label.view(scale, boxed: false)
              .padding(.vertical, V1.Space.s2xs)
              .padding(.leading, CGFloat(row.depth) * V1.Space.md)
              .frame(maxWidth: .infinity, alignment: .leading)
              .background {
                GeometryReader { proxy in
                  row.connectors(proxy.size).stroke(FigureLine.color, lineWidth: FigureLine.width)
                }
              }
          }
        }
      }
      .frame(maxWidth: .infinity)
    }
  }

  private func branches(_ nodes: [SummaryTreeNode], connected: Bool) -> AnyView {
    AnyView(HStack(alignment: .top, spacing: 0) {
      ForEach(Array(nodes.enumerated()), id: \.element.id) { index, node in
        VStack(spacing: 0) {
          if connected {
            Color.clear.frame(height: V1.Space.sm)
              .overlay {
                GeometryReader { proxy in
                  let width = proxy.size.width
                  Path { path in
                    let end = CGPoint(x: width / 2, y: V1.Space.sm)
                    if nodes.count > 1 && (index == 0 || index == nodes.count - 1) {
                      path.move(to: CGPoint(x: index == 0 ? width : 0, y: 0))
                      path.addArc(tangent1End: CGPoint(x: width / 2, y: 0), tangent2End: end, radius: V1.Radius.sm)
                    } else {
                      if nodes.count > 1 {
                        path.move(to: .zero)
                        path.addLine(to: CGPoint(x: width, y: 0))
                      }
                      path.move(to: CGPoint(x: width / 2, y: 0))
                    }
                    path.addLine(to: end)
                  }.stroke(FigureLine.color, lineWidth: FigureLine.width)
                }
              }
          }
          FigureItem(anchor: node.anchor, jump: onJumpToTranscript) {
            node.label.view(scale, boxed: true)
          }.padding(.horizontal, V1.Space.xs)
          if !node.children.isEmpty {
            Rectangle().fill(FigureLine.color).frame(width: FigureLine.width, height: V1.Space.sm)
            branches(node.children, connected: true)
          }
        }
      }
    })
  }
}

struct ChainWidgetView: View {
  let title: String
  let items: [SummaryChainItem]
  var onJumpToTranscript: ((TimeInterval) -> Void)?
  @Environment(\.textScale) private var scale
  @Environment(\.isOnPanel) private var panel

  private func label(_ item: SummaryChainItem) -> NodeText {
    NodeText(title: item.title, detail: item.detail, mark: item.evidence)
  }

  var body: some View {
    let boxed = items.allSatisfy { label($0).width(scale) != nil }
    SummaryWidgetContainer(title: title, kind: .chain) {
      ViewThatFits(in: .horizontal) {
        if !panel && boxed {
          HStack(spacing: 0) {
            ForEach(items) { item in
              node(item, boxed: true)
              if item.id != items.last?.id { arrow(item, vertical: false) }
            }
          }.fixedSize()
        }
        FigureRows(items: items, spacing: 0) { item in
          VStack(spacing: 0) {
            if let index = items.firstIndex(where: { $0.id == item.id }), index > 0 {
              arrow(items[index - 1], vertical: true)
            }
            node(item, boxed: boxed)
          }.frame(maxWidth: .infinity)
        }
      }.frame(maxWidth: .infinity)
    }
  }

  private func node(_ item: SummaryChainItem, boxed: Bool) -> some View {
    FigureItem(anchor: item.anchor, jump: onJumpToTranscript) {
      label(item).view(scale, boxed: boxed)
    }
  }

  private func arrow(_ item: SummaryChainItem, vertical: Bool) -> some View {
    let layout = vertical ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
    let length = V1.Space.md
    return layout {
      if let relation = item.relationToNext, !relation.isEmpty {
        Rectangle().fill(FigureLine.color)
          .frame(width: vertical ? FigureLine.width : length, height: vertical ? length : FigureLine.width)
        Text(relation).readingText(V1.Text.meta, size: scale.size(V1.Text.meta.size))
          .foregroundStyle(V1.Color.ink2).fixedSize(horizontal: false, vertical: true)
          .padding(vertical ? .vertical : .horizontal, V1.Space.s2xs)
      }
      let span = (item.relationToNext ?? "").isEmpty ? 2 * length : length
      FigureArrow(vertical: vertical)
        .frame(width: vertical ? V1.Space.xs : span, height: vertical ? span : V1.Space.xs)
    }
  }
}

extension SummaryVisualization {
  var figureKind: SummaryWidgetKind {
    switch self {
    case .steps: .steps
    case .table: .table
    case .timeline: .timeline
    case .tree: .tree
    case .nums: .nums
    case .chain: .chain
    case .flow(_, let nodes, _): nodes.contains { $0.group != nil } ? .architecture : .workflow
    }
  }

  private static func treeAnchors(_ node: SummaryTreeNode) -> [TranscriptAnchor] {
    [node.anchor].compactMap { $0 } + node.children.flatMap(treeAnchors)
  }

  var figureAnchor: TranscriptAnchor? {
    let anchors: [TranscriptAnchor]
    switch self {
    case .steps(_, let items): anchors = items.compactMap(\.anchor)
    case .table(_, let table): anchors = table.rows.compactMap(\.anchor)
    case .timeline(_, let items): anchors = items.compactMap(\.anchor)
    case .tree(_, let roots): anchors = roots.flatMap(Self.treeAnchors)
    case .nums(_, let items): anchors = items.compactMap(\.anchor)
    case .chain(_, let items): anchors = items.compactMap(\.anchor)
    case .flow(_, let nodes, let edges): anchors = nodes.compactMap(\.anchor) + edges.compactMap(\.anchor)
    }
    return anchors.compactMap(\.seconds).min().map(TranscriptAnchor.init(seconds:))
  }

  @MainActor
  package func makeView(
    onJumpToTranscript: ((TimeInterval) -> Void)? = nil
  ) -> some View {
    SummaryVisualizationView(visualization: self, onJumpToTranscript: onJumpToTranscript)
  }
}

private struct SummaryVisualizationView: View {
  let visualization: SummaryVisualization
  let onJumpToTranscript: ((TimeInterval) -> Void)?
  @Environment(\.liveReferenceNames) private var names

  @Environment(\.figureSource) private var source

  var body: some View {
    chart.environment(\.figureSource, source ?? firstTime)
  }

  private var firstTime: AnyView? {
    guard let anchor = visualization.figureAnchor, let onJumpToTranscript else { return nil }
    return AnyView(TranscriptAnchorButton(anchor: anchor, onJump: onJumpToTranscript))
  }

  @ViewBuilder private var chart: some View {
    switch visualization.renderingSpeakers(names) {
    case .steps(let title, let items):
      StepsWidgetView(
        title: title,
        items: items,
        onJumpToTranscript: onJumpToTranscript
      )
    case .table(let title, let table):
      TableWidgetView(
        title: title,
        table: table,
        onJumpToTranscript: onJumpToTranscript
      )
    case .timeline(let title, let items):
      TimelineWidgetView(
        title: title,
        items: items,
        onJumpToTranscript: onJumpToTranscript
      )
    case .tree(let title, let roots):
      TreeWidgetView(
        title: title,
        roots: roots,
        onJumpToTranscript: onJumpToTranscript
      )
    case .nums(let title, let items):
      NumbersWidgetView(
        title: title,
        items: items,
        onJumpToTranscript: onJumpToTranscript
      )
    case .chain(let title, let items):
      ChainWidgetView(
        title: title,
        items: items,
        onJumpToTranscript: onJumpToTranscript
      )
    case .flow(let title, let nodes, let edges):
      MeetingDiagramView(
        title: title,
        nodes: nodes,
        edges: edges,
        source: visualization,
        onJumpToTranscript: onJumpToTranscript
      )
    }
  }
}

/// 部件内的核验记号,和「这场会」同一套标记(ui-polish E-06、A-17):待核是提醒
/// (`type-meta` `color-warn`,不画底、不带括号),已修正、已确认是状态(`color-ink-3`)。
private struct EvidenceBadge: View {
  let mark: SummaryEvidenceMark?

  var body: some View {
    switch mark {
    case .toVerify: SummaryMarkerBadge(kind: .toVerify)
    case .corrected: SummaryMarkerBadge(kind: .revision)
    case .confirmed: SummaryMarkerBadge(kind: .convergence, label: "✓ 已确认")
    case nil: EmptyView()
    }
  }
}

/// 部件条目的最后一行:核验记号在前,能跳的时间在后。两样都是定长小件,按内在宽度画,
/// 窄列里也不把「待核」或「01:02」拆成几行(走查 P-1)。
private struct EvidenceMarkLine: View {
  let mark: SummaryEvidenceMark?
  let anchor: TranscriptAnchor?
  let onJump: ((TimeInterval) -> Void)?

  var body: some View {
    if mark != nil || TranscriptAnchorButton.canRender(anchor, onJump: onJump) {
      ViewThatFits(in: .horizontal) {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
          EvidenceBadge(mark: mark)
          TranscriptAnchorButton(anchor: anchor, onJump: onJump)
        }.fixedSize()
        VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
          EvidenceBadge(mark: mark)
          TranscriptAnchorButton(anchor: anchor, onJump: onJump)
        }.fixedSize()
      }
    }
  }
}

/// 界面上会内时码的唯一入口:不到一小时 `mm:ss`,到了一小时 `h:mm:ss`(小时不补零),
/// 写法本身在 `TopicTimeRangeDisplay.clock`。会中整理区和会中记录一场会一种写法(ui-polish A-05):
/// 整场到了一小时,调用方经 `meetingClockUsesHours` 让不到一小时的时间也写 `0:mm:ss`。
enum MeetingClock {
  static func label(seconds: TimeInterval, usesHours: Bool = false) -> String {
    TopicTimeRangeDisplay.clock(seconds, usesHours: usesHours || seconds >= 3_600)
  }

  static func label(_ anchor: TranscriptAnchor, usesHours: Bool = false) -> String {
    guard let seconds = anchor.seconds else { return anchor.timecode }
    return label(seconds: seconds, usesHours: usesHours)
  }

  /// 存盘的 `HH:MM:SS` 换成显示写法;认不出的原样显示。
  static func label(timecode: String, usesHours: Bool = false) -> String {
    label(TranscriptAnchor(timecode: timecode), usesHours: usesHours)
  }
}

private struct MeetingClockUsesHoursKey: EnvironmentKey {
  static let defaultValue = false
}

extension EnvironmentValues {
  /// 这场会的计时要不要写小时,由整理区、会中记录按整场话题算好注入。
  var meetingClockUsesHours: Bool {
    get { self[MeetingClockUsesHoursKey.self] }
    set { self[MeetingClockUsesHoursKey.self] = newValue }
  }
}

struct TranscriptAnchorButton: View {
  let anchor: TranscriptAnchor?
  let onJump: ((TimeInterval) -> Void)?
  @Environment(\.meetingClockUsesHours) private var usesHours

  /// 按钮是否会画出来。调用方要在「按钮」与「文字时间」之间二选一时用它,免得时间两头都没了。
  static func canRender(_ anchor: TranscriptAnchor?, onJump: ((TimeInterval) -> Void)?) -> Bool {
    anchor?.seconds != nil && onJump != nil
  }

  var body: some View {
    if let anchor, let seconds = anchor.seconds, let onJump {
      Button {
        onJump(seconds)
      } label: {
        TranscriptAnchorChip(label: MeetingClock.label(anchor, usesHours: usesHours))
      }
      .buttonStyle(.plain)
      .accessibilityLabel("回跳转写 \(MeetingClock.label(anchor, usesHours: usesHours))")
    }
  }
}
