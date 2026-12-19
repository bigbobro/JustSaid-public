import SwiftUI

// 标记组件：内容下一行的标记、行首类型标签、展开的出处、悬停整条出「原话」。
// 从「这场会」（meeting-recap 票 08）挪进设计系统，接口不变（ui-polish E-06）：会中整理区、
// 会中记录、替你记、一页纸部件也用这一套，不再各画各的彩色胶囊。规则见设计系统 README
// 「「这场会」的阅读版式」。

// MARK: - 内容下一行的标记：按类别排序、按类别取样式

/// 内容下一行的一枚标记。类别决定排序与样式，调用点不各自挑颜色。
struct RecapMark: Identifiable {
  /// 按画出来的先后排：先提醒（要你处理），再取值（负责人、时限），再状态，最后是跳转。
  enum Kind: Int, Comparable {
    case remind, value, status, link

    static func < (lhs: Kind, rhs: Kind) -> Bool { lhs.rawValue < rhs.rawValue }

    var color: Color {
      switch self {
      case .remind: Tokens.V1.Color.warn
      case .value: Tokens.V1.Color.ink2
      case .status: Tokens.V1.Color.ink3
      case .link: Tokens.V1.Color.accent
      }
    }
  }

  enum Content {
    case text(String)
    /// 能展开的状态（已修正、更新 N、已撤回的说法）：后面跟展开箭头。
    /// `accessibilityLabel`：读屏念的说法（可见字不变）；展开态另给读屏值。
    case toggle(String, isOn: Binding<Bool>, accessibilityLabel: String?)
    case action(String, () -> Void)
    /// 带议题序号的跳转（概要里的题链，ui-polish F-13）：序号圆圈和目录同一个组件。
    case numberedAction(Int, String, () -> Void)
  }

  let id: String
  let kind: Kind
  let content: Content
  var probe: String? = nil
  var probeLabel: String? = nil
  var help: String? = nil

  static func remind(_ text: String, probe: String? = nil, help: String? = nil) -> RecapMark {
    RecapMark(id: "remind.\(text)", kind: .remind, content: .text(text), probe: probe, help: help)
  }
  static func value(_ text: String, probe: String? = nil, probeLabel: String? = nil) -> RecapMark {
    RecapMark(id: "value.\(text)", kind: .value, content: .text(text), probe: probe, probeLabel: probeLabel)
  }
  static func status(_ text: String, probe: String? = nil, help: String? = nil) -> RecapMark {
    RecapMark(id: "status.\(text)", kind: .status, content: .text(text), probe: probe, help: help)
  }
  static func toggle(
    _ text: String, isOn: Binding<Bool>, probe: String? = nil, accessibilityLabel: String? = nil
  ) -> RecapMark {
    RecapMark(
      id: "toggle.\(text)", kind: .status,
      content: .toggle(text, isOn: isOn, accessibilityLabel: accessibilityLabel), probe: probe)
  }
  static func link(_ text: String, probe: String? = nil, help: String? = nil, action: @escaping () -> Void) -> RecapMark {
    RecapMark(id: "link.\(text).\(probe ?? "")", kind: .link, content: .action(text, action), probe: probe, help: help)
  }
  static func topicLink(
    number: Int, _ text: String, probe: String? = nil, help: String? = nil, action: @escaping () -> Void
  ) -> RecapMark {
    RecapMark(
      id: "link.\(number).\(text).\(probe ?? "")", kind: .link, content: .numberedAction(number, text, action),
      probe: probe, help: help)
  }
}

/// 内容下一行：标记按类别排好，一行放不下就折行。
struct RecapMarksRow: View {
  let marks: [RecapMark]

  var body: some View {
    let ordered = marks.enumerated().sorted { ($0.element.kind, $0.offset) < ($1.element.kind, $1.offset) }.map(\.element)
    if !ordered.isEmpty {
      RecapFlowLayout(spacing: Tokens.V1.Space.sm, lineSpacing: Tokens.V1.Space.s3xs) {
        ForEach(ordered) { mark in
          markView(mark)
        }
      }
      .font(Tokens.V1.Text.meta.font)
    }
  }

  @ViewBuilder
  private func markView(_ mark: RecapMark) -> some View {
    switch mark.content {
    case .text(let text):
      Text(text)
        .foregroundStyle(mark.kind.color)
        .help(mark.help ?? "")
        .recapProbe(mark.probe, label: mark.probeLabel)
    case .toggle(let text, let isOn, let accessibilityLabel):
      Button {
        isOn.wrappedValue.toggle()
      } label: {
        HStack(spacing: Tokens.V1.Space.s2xs) {
          Text(text)
          Image(systemName: isOn.wrappedValue ? "chevron.down" : "chevron.right")
            .imageScale(.small)
            .accessibilityHidden(true)
        }
        .foregroundStyle(mark.kind.color)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(accessibilityLabel ?? text)
      .accessibilityValue(isOn.wrappedValue ? "已展开" : "已收起")
      .recapProbe(mark.probe, label: mark.probeLabel)
    case .action(let text, let action):
      Button(action: action) {
        Text(text).foregroundStyle(mark.kind.color).lineLimit(1)
      }
      .buttonStyle(.plain)
      .help(mark.help ?? "")
      .recapProbe(mark.probe, label: mark.probeLabel)
    case .numberedAction(let number, let text, let action):
      Button(action: action) {
        HStack(spacing: Tokens.V1.Space.s2xs) {
          RecapTopicNumber(number: number, phase: .upcoming)
          Text(text).foregroundStyle(mark.kind.color).lineLimit(1)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .help(mark.help ?? "")
      .accessibilityLabel(mark.help ?? text)
      .recapProbe(mark.probe, label: mark.probeLabel)
    }
  }
}

/// 从左到右排，一行放不下就换行（标记行用）。
struct RecapFlowLayout: Layout {
  var spacing: CGFloat
  var lineSpacing: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
    let width = rows.map(\.width).max() ?? 0
    let height = rows.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(rows.count - 1, 0))
    return CGSize(width: width, height: height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    var y = bounds.minY
    for row in arrange(width: bounds.width, subviews: subviews) {
      var x = bounds.minX
      for (index, size) in zip(row.indices, row.sizes) {
        subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: size.width, height: nil))
        x += size.width + spacing
      }
      y += row.height + lineSpacing
    }
  }

  private struct Row {
    var indices: [Int] = []
    var sizes: [CGSize] = []
    var width: CGFloat = 0
    var height: CGFloat = 0
  }

  /// 一枚标记最宽不超过可用宽度：单行的（题链）截断，文字类的折行，都不画出行宽。
  private func fitted(_ subview: LayoutSubview, width: CGFloat) -> CGSize {
    let ideal = subview.sizeThatFits(.unspecified)
    guard ideal.width > width else { return ideal }
    return subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
  }

  private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
    var rows: [Row] = []
    var current = Row()
    for index in subviews.indices {
      let size = fitted(subviews[index], width: width)
      let needed = current.indices.isEmpty ? size.width : current.width + spacing + size.width
      if needed > width, !current.indices.isEmpty {
        rows.append(current)
        current = Row()
      }
      current.width = current.indices.isEmpty ? size.width : current.width + spacing + size.width
      current.height = max(current.height, size.height)
      current.indices.append(index)
      current.sizes.append(size)
    }
    if !current.indices.isEmpty { rows.append(current) }
    return rows
  }
}

// MARK: - 类型标签

/// 行首类型标签。中性；只有「拍板」用强调色。
struct RecapTypeTag: View {
  let label: String
  var emphasized = false

  var body: some View {
    Text(label)
      .font(Tokens.V1.Text.micro.font)
      .foregroundStyle(emphasized ? Tokens.V1.Color.accentInk : Tokens.V1.Color.ink2)
      .lineLimit(1)
      .fixedSize()
      .padding(.horizontal, Tokens.V1.Space.s2xs)
      .padding(.vertical, Tokens.V1.Space.s3xs)
      .background(
        emphasized ? Tokens.V1.Color.accent : Tokens.V1.Color.recapTag,
        in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.xs))
  }
}

// MARK: - 出处长在句子上：悬停整条出「原话」

/// 悬停（或键盘聚焦到「原话」）时把句末的「原话」亮出来。宿主行设置，`OriginalQuoteButton` 读取。
private struct OriginalQuoteInlineRevealKey: EnvironmentKey {
  static let defaultValue: Bool? = nil
}

extension EnvironmentValues {
  /// nil：原样的独立「原话」按钮。非 nil：句末内嵌，true 时显示、false 时透明（仍可点、仍可获焦）。
  var originalQuoteInlineReveal: Bool? {
    get { self[OriginalQuoteInlineRevealKey.self] }
    set { self[OriginalQuoteInlineRevealKey.self] = newValue }
  }
}

/// 「这场会」阅读版式的共用值。
enum RecapReading {
  /// 「原话」入口的字：元信息字号加重。
  static let quoteFont = Font.system(size: Tokens.V1.Text.meta.size, weight: .semibold)
  /// 阅读列宽，同 `ReadingColumn.width`。
  static let columnWidth = ReadingColumn.width
}

/// 行宽右侧的「原话」边距：和这条第一行基线对齐；平时透明（仍可点、可获焦），悬停整条才显出。
/// 不在正文里占位，悬停前后正文不重排。
struct RecapQuoteGutter: View {
  let quote: AnyView?

  var body: some View {
    Group {
      if let quote { quote } else { Text(" ").font(RecapReading.quoteFont).hidden() }
    }
    .frame(width: Tokens.V1.Size.meetingRecapQuoteWidth, alignment: .leading)
  }
}

/// 一条可读的内容：悬停整条浅底高亮，并让句末的「原话」显出来。
/// 里层的一条（展开的更新、原说法、撤回原话）正悬停着：外层整条让出高亮和「原话」。
private struct RecapNestedHoverKey: PreferenceKey {
  static let defaultValue = false
  static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

/// 内容落在哪种底上：悬停底按它取色，块里块外都要看得出。
enum RecapSurface { case page, conclusion }

private struct RecapSurfaceKey: EnvironmentKey {
  static let defaultValue = RecapSurface.page
}

extension EnvironmentValues {
  var recapSurface: RecapSurface {
    get { self[RecapSurfaceKey.self] }
    set { self[RecapSurfaceKey.self] = newValue }
  }
}

#if DEBUG
  /// 只供离屏渲染用：把这一条当作悬停中画出来（后台窗口收不到悬停事件）。
  /// 只在 debug 构建（截图、检查程序）里有；发布构建没有这个入口。
  private struct RecapHoverPreviewKey: EnvironmentKey {
    static let defaultValue: String? = nil
  }

  extension EnvironmentValues {
    var recapHoverPreview: String? {
      get { self[RecapHoverPreviewKey.self] }
      set { self[RecapHoverPreviewKey.self] = newValue }
    }
  }
#endif

struct RecapHoverHighlight: ViewModifier {
  var hoverID: String? = nil
  @State private var isHovering = false
  @State private var isChildHovering = false
  @Environment(\.recapSurface) private var surface
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  #if DEBUG
    @Environment(\.recapHoverPreview) private var preview
  #endif

  /// 截图里指定这一条画成悬停中；发布构建恒为 false。
  private var isPreviewed: Bool {
    #if DEBUG
      hoverID != nil && preview == hoverID
    #else
      false
    #endif
  }

  func body(content: Content) -> some View {
    let hovering = isHovering || isPreviewed
    let highlighted = hovering && !isChildHovering
    content
      .environment(\.originalQuoteInlineReveal, highlighted)
      .onPreferenceChange(RecapNestedHoverKey.self) { isChildHovering = $0 }
      .padding(.vertical, Tokens.V1.Space.s2xs)
      // 浅底向两侧各外扩一格，不占正文宽度：行宽仍按封顶值折行。
      .background {
        RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm)
          .fill(highlighted ? hoverFill : .clear)
          .padding(.horizontal, -Tokens.V1.Space.xs)
      }
      .onHover { isHovering = $0 }
      .preference(key: RecapNestedHoverKey.self, value: hovering)
      .animation(reduceMotion ? nil : .easeOut(duration: Tokens.V1.Motion.fast), value: highlighted)
  }

  private var hoverFill: Color {
    switch surface {
    case .page: Tokens.V1.Color.recapHover
    case .conclusion: Tokens.V1.Color.recapHoverInConclusion
    }
  }
}

extension View {
  func recapHoverHighlight(id: String? = nil) -> some View { modifier(RecapHoverHighlight(hoverID: id)) }

  /// 有探针名才挂：标记、标签按需带标识，没有就不留空标识。
  @ViewBuilder
  func recapProbe(_ identifier: String?, label: String? = nil) -> some View {
    if let identifier {
      runtimeAccessibilityIdentifier(identifier, probeLabel: label)
    } else {
      self
    }
  }
}

/// 展开的出处（修订原说法、更新记录、撤回原话）：元信息字号、浅墨，左侧一道细竖线，原话同样长在句子上。
struct RecapEvidenceLine: View {
  let text: Text
  var quote: AnyView? = nil

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.sm) {
      text.font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.ink3)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, Tokens.V1.Space.sm)
        .frame(maxWidth: Tokens.V1.Size.meetingReadingMeasure, alignment: .leading)
        .overlay(alignment: .leading) {
          Rectangle().fill(Tokens.V1.Color.rule).frame(width: Tokens.V1.Size.meetingEvidenceBarWidth)
        }
      RecapQuoteGutter(quote: quote)
    }
    .recapHoverHighlight()
  }
}
