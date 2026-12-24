import JustSaidCore
import SwiftUI

/// 每个阅读面自己记手动开合。块身份跨轮次保留，标题和所在下标都可能变化。
struct FigureReading {
  struct Change: Equatable {
    let inserted: Bool
    let time = ContinuousClock.now
  }

  private(set) var order: [UUID] = []
  private var automatic: Set<UUID> = []
  var expandedRows: Set<UUID> = []
  private var manual: [UUID: Bool] = [:]
  private var changes: [UUID: Change] = [:]
  private var previous: [UUID: SummaryVisualization]?

  mutating func update(_ blocks: [SummaryBlock], current: Set<UUID>, reading: Bool) {
    let figures = blocks.filter { $0.visualization != nil }
    let values = Dictionary(figures.compactMap { block in block.visualization.map { (block.id, $0) } },
      uniquingKeysWith: { _, latest in latest })
    let changed = figures.filter { $0.visualization != previous?[$0.id] }
      .sorted { ($0.latestSourceTime ?? 0) > ($1.latestSourceTime ?? 0) }.map(\.id)
    if let previous {
      for id in changed { changes[id] = Change(inserted: previous[id] == nil) }
    }
    let updated = Set(changed)
    order = changed + order.filter { values[$0] != nil && !updated.contains($0) }
    expandedRows.formIntersection(values.keys)
    manual = manual.filter { values[$0.key] != nil }
    changes = changes.filter { values[$0.key] != nil && $0.value.time.duration(to: .now) < .seconds(4) }
    previous = values
    let latest = Set(order.filter { current.contains($0) }.prefix(2))
    automatic = reading ? automatic.intersection(values.keys).union(latest) : latest
  }

  func expanded(_ id: UUID) -> Bool {
    manual[id] ?? (previous == nil || automatic.contains(id))
  }

  mutating func set(_ id: UUID, expanded: Bool) { manual[id] = expanded }

  func change(_ id: UUID) -> Change? { changes[id] }
}

private enum ReadingKey: EnvironmentKey {
  static var defaultValue: Binding<FigureReading>? { nil }
}

private enum FigureChangeKey: EnvironmentKey {
  static var defaultValue: FigureReading.Change? { nil }
}

private enum FigureRowsExpandedKey: EnvironmentKey {
  static var defaultValue: Binding<Bool>? { nil }
}

extension EnvironmentValues {
  var figureRowsExpanded: Binding<Bool>? {
    get { self[FigureRowsExpandedKey.self] }
    set { self[FigureRowsExpandedKey.self] = newValue }
  }

  var figureReading: Binding<FigureReading>? {
    get { self[ReadingKey.self] }
    set { self[ReadingKey.self] = newValue }
  }

  var figureChange: FigureReading.Change? {
    get { self[FigureChangeKey.self] }
    set { self[FigureChangeKey.self] = newValue }
  }
}

private struct ReadingRow: Equatable {
  let id: UUID
  let frame: CGRect
  let chart: Bool
}

private enum FigureColumn: Hashable { case content }

private enum ColumnWidthKey: EnvironmentKey {
  static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
  var figureColumnWidth: CGFloat {
    get { self[ColumnWidthKey.self] }
    set { self[ColumnWidthKey.self] = newValue }
  }
}

private struct ReadingRows: PreferenceKey {
  static var defaultValue: [ReadingRow] { [] }
  static func reduce(value: inout [ReadingRow], nextValue: () -> [ReadingRow]) {
    value.append(contentsOf: nextValue())
  }
}

extension View {
  @ViewBuilder func readingRow(_ id: UUID, enabled: Bool, chart: Bool = false) -> some View {
    if enabled {
      background {
        GeometryReader { geometry in
          Color.clear.preference(key: ReadingRows.self,
            value: [ReadingRow(id: id, frame: geometry.frame(in: .named(FigureColumn.content)), chart: chart)])
        }
      }
    } else {
      self
    }
  }

  func liveChart(_ id: UUID, reading: Binding<FigureReading>?) -> some View {
    let binding = reading.map { state in
      Binding(get: { state.wrappedValue.expanded(id) },
        set: { state.wrappedValue.set(id, expanded: $0) })
    }
    let rows = reading.map { state in
      Binding(get: { state.wrappedValue.expandedRows.contains(id) }, set: { expanded in
        if expanded { state.wrappedValue.expandedRows.insert(id) }
        else { state.wrappedValue.expandedRows.remove(id) }
      })
    }
    return environment(\.figureExpansion, binding)
      .environment(\.figureRowsExpanded, rows)
      .environment(\.figureChange, reading?.wrappedValue.change(id))
      .readingRow(id, enabled: reading != nil, chart: true)
  }

  func preserveReading(position: Binding<ScrollPosition>, enabled: Bool) -> some View {
    modifier(ReadingAnchor(position: position, enabled: enabled))
  }
}

/// 只比较正文坐标，滚动本身不会触发补偿。分多次量完的图也按每次实际高度差补偿。
private struct ReadingAnchor: ViewModifier {
  @Binding var position: ScrollPosition
  let enabled: Bool
  @State private var rows: [ReadingRow] = []
  @State private var offset: CGFloat = 0
  @State private var requested: CGFloat?

  func body(content: Content) -> some View {
    content.coordinateSpace(name: FigureColumn.content)
      .onGeometryChange(for: CGFloat.self) { -$0.frame(in: .scrollView).minY } action: { offset = $0 }
      .onPreferenceChange(ReadingRows.self) { next in
        defer { rows = next }
        let origin = requested ?? offset
        guard enabled, origin > Tokens.V1.Space.xl,
          let old = rows.first(where: { $0.chart ? $0.frame.minY >= origin : $0.frame.maxY > origin }),
          let new = next.first(where: { $0.id == old.id }),
          old.frame.width == new.frame.width, old.frame.minY != new.frame.minY else { return }
        requested = max(0, origin + new.frame.minY - old.frame.minY)
      }
      .task(id: requested) {
        guard let target = requested else { return }
        await Task.yield()
        guard !Task.isCancelled else { return }
        if enabled { position.scrollTo(y: target) }
        requested = nil
      }
  }
}
