import AppKit
import JustSaidCore
import SwiftUI

private typealias V1 = Tokens.V1

enum FigureLine {
  static let color = V1.Color.ink3
  static let width: CGFloat = 1.5
}

struct FigureArrow: View {
  let vertical: Bool

  var body: some View {
    Canvas { context, size in
      let d = V1.Space.s2xs
      let length = vertical ? size.height : size.width
      func point(_ distance: CGFloat, _ offset: CGFloat = 0) -> CGPoint {
        vertical ? CGPoint(x: size.width / 2 + offset, y: distance)
          : CGPoint(x: distance, y: size.height / 2 + offset)
      }
      var line = Path()
      line.move(to: point(0))
      line.addLine(to: point(length - d))
      context.stroke(line, with: .color(FigureLine.color), lineWidth: FigureLine.width)
      var head = Path()
      head.move(to: point(length))
      head.addLine(to: point(length - 2 * d, d))
      head.addLine(to: point(length - 2 * d, -d))
      head.closeSubpath()
      context.fill(head, with: .color(FigureLine.color))
    }
  }
}

enum FigureNodeShape: Shape {
  case box, decision, terminal

  func path(in rect: CGRect) -> Path {
    switch self {
    case .box: return RoundedRectangle(cornerRadius: V1.Radius.md).path(in: rect)
    case .terminal:
      let radius = min(rect.width, rect.height) / 2
      var path = Path()
      path.addArc(center: CGPoint(x: rect.maxX - radius, y: rect.midY), radius: radius,
        startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
      path.addArc(center: CGPoint(x: rect.minX + radius, y: rect.midY), radius: radius,
        startAngle: .degrees(90), endAngle: .degrees(270), clockwise: false)
      path.closeSubpath()
      return path
    case .decision:
      let inset = min(V1.Space.sm, rect.width / 2)
      var path = Path()
      path.move(to: CGPoint(x: rect.minX, y: rect.midY))
      path.addLine(to: CGPoint(x: rect.minX + inset, y: rect.minY))
      path.addLine(to: CGPoint(x: rect.maxX - inset, y: rect.minY))
      path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
      path.addLine(to: CGPoint(x: rect.maxX - inset, y: rect.maxY))
      path.addLine(to: CGPoint(x: rect.minX + inset, y: rect.maxY))
      path.closeSubpath()
      return path
    }
  }
}

extension SummaryEvidenceMark {
  var figureLabel: String {
    switch self {
    case .toVerify: "待核"
    case .corrected: "已修正"
    case .confirmed: ""
    }
  }

  func figureText(scale: TextScale, trailing: Bool = false) -> Text {
    Text(trailing && !figureLabel.isEmpty ? " " + figureLabel : figureLabel)
      .font(.system(size: scale.size(V1.Text.meta.size)))
      .foregroundColor(self == .toVerify ? V1.Color.warn : V1.Color.ink3)
  }
}

struct FigureLabel: View {
  let title: String
  let marks: [SummaryEvidenceMark]
  /// 只用来指路的小号序号。
  var number: Int?
  @Environment(\.textScale) private var scale

  init(title: String, evidence: SummaryEvidenceMark?) {
    self.init(title: title, marks: [evidence].compactMap { $0 })
  }

  init(title: String, marks: [SummaryEvidenceMark], number: Int? = nil) {
    self.title = title
    self.marks = marks
    self.number = number
  }

  var body: some View {
    let index = Text(number.map { "\($0)  " } ?? "")
      .font(.system(size: scale.size(V1.Text.meta.size)))
      .foregroundColor(V1.Color.ink3)
    marks.reduce(Text("\(index)\(Text(title))")) { text, mark in
      let status = mark.figureText(scale: scale, trailing: true)
      return Text("\(text)\(status)")
    }
      .readingText(V1.Text.strong, size: scale.size(V1.Text.strong.size))
      .foregroundStyle(V1.Color.ink)
      .fixedSize(horizontal: false, vertical: true)
  }
}

struct FigureNode: View {
  let title: String
  let detail: String?
  let marks: [SummaryEvidenceMark]
  let shape: FigureNodeShape
  let number: Int?

  init(title: String, detail: String?, evidence: SummaryEvidenceMark? = nil, shape: FigureNodeShape = .box) {
    self.init(title: title, detail: detail, marks: [evidence].compactMap { $0 }, shape: shape)
  }

  init(title: String, detail: String?, marks: [SummaryEvidenceMark], shape: FigureNodeShape,
    number: Int? = nil) {
    self.title = title
    self.detail = detail
    self.marks = marks
    self.shape = shape
    self.number = number
  }
  @Environment(\.textScale) private var scale

  static func maximumWidth(_ scale: TextScale) -> CGFloat {
    12 * scale.size(V1.Text.body.size)
  }

  var body: some View {
    VStack(spacing: V1.Space.s3xs) {
      FigureLabel(title: title, marks: marks, number: number)
      if let detail, !detail.isEmpty {
        Text(detail)
          .readingText(V1.Text.meta, size: scale.size(V1.Text.meta.size))
          .foregroundStyle(V1.Color.ink2)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .multilineTextAlignment(.center)
    .padding(.horizontal, V1.Space.sm)
    .padding(.vertical, V1.Space.s2xs)
    .frame(maxWidth: Self.maximumWidth(scale), minHeight: scale.size(38))
    .background(shape.fill(shape == .terminal ? V1.Color.accentSoft : V1.Color.raised))
    .overlay(shape.stroke(V1.Color.controlRule, lineWidth: V1.Size.controlRuleWidth))
  }
}

private enum FigureSourceActionKey: EnvironmentKey {
  static var defaultValue: (() -> Void)? { nil }
}

extension EnvironmentValues {
  var figureSourceAction: (() -> Void)? {
    get { self[FigureSourceActionKey.self] }
    set { self[FigureSourceActionKey.self] = newValue }
  }
}

struct FigureItem<Content: View>: View {
  @Environment(\.figureSourceAction) private var showSource
  let anchor: TranscriptAnchor?
  let jump: ((TimeInterval) -> Void)?
  @ViewBuilder let content: () -> Content

  private var action: (() -> Void)? {
    if let seconds = anchor?.seconds, let jump { return { jump(seconds) } }
    return showSource
  }

  var body: some View {
    if let action {
      Button(action: action) {
        content().contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .help("查看原话")
    } else {
      content()
    }
  }
}

private struct FigureHeights: PreferenceKey {
  static var defaultValue: [Int: CGFloat] { [:] }
  static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) {
    value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
  }
}

/// 全部行按实际列宽测量。裁掉的行同时退出点击、键盘和读屏范围。
struct FigureRows<Item: Identifiable, Row: View>: View {
  let items: [Item]
  let spacing: CGFloat
  var unit = "项"
  var count: (Item) -> Int = { _ in 1 }
  @ViewBuilder let row: (Item) -> Row
  @Environment(\.liveFigure) private var live
  @Environment(\.textScale) private var scale
  @State private var heights: [Int: CGFloat] = [:]
  @Environment(\.figureRowsExpanded) private var savedExpansion
  @State private var localExpansion = false

  private var limit: (height: CGFloat, visible: Int)? {
    guard live, heights.count == items.count else { return nil }
    var height: CGFloat = 0
    for index in items.indices {
      guard let measured = heights[index] else { return nil }
      let next = height + (index == 0 ? 0 : spacing) + measured
      if index > 0, next > scale.size(460) { return (height, index) }
      height = next
    }
    return nil
  }

  var body: some View {
    let expanded = savedExpansion?.wrappedValue ?? localExpansion
    let cutoff = limit
    let visible = expanded ? items.count : cutoff?.visible ?? items.count
    VStack(alignment: .leading, spacing: V1.Space.xs) {
      VStack(alignment: .leading, spacing: spacing) {
        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
          row(item)
            .background {
              if live {
                GeometryReader { proxy in
                  Color.clear.preference(key: FigureHeights.self, value: [index: proxy.size.height])
                }
              }
            }
            .accessibilityHidden(index >= visible)
            .disabled(index >= visible)
            .allowsHitTesting(index < visible)
            .opacity(index < visible ? 1 : 0)
        }
      }
      .fixedSize(horizontal: false, vertical: true)
      .frame(height: expanded ? nil : cutoff?.height, alignment: .top)
      .onPreferenceChange(FigureHeights.self) { heights = $0 }
      if let cutoff {
        let remaining = items.dropFirst(cutoff.visible).reduce(0) { $0 + count($1) }
        Button {
          if let savedExpansion { savedExpansion.wrappedValue.toggle() }
          else { localExpansion.toggle() }
        } label: {
          HStack(spacing: V1.Space.s2xs) {
            Text(expanded ? "收起" : "还有 \(remaining) \(unit)")
            Image(systemName: expanded ? "chevron.up" : "chevron.down")
          }
          .font(V1.Text.meta.font)
          .foregroundStyle(V1.Color.ink2)
        }
        .buttonStyle(.plain)
        .runtimeAccessibilityIdentifier("summary.figure.more")
      }
    }
  }
}
