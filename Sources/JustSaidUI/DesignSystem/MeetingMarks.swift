import SwiftUI

// 标记组件：内容下一行的标记、行首类型标签、展开的出处、悬停整条出「原话」。
// 从「这场会」（meeting-recap 票 08）挪进设计系统，接口不变（ui-polish E-06）：会中整理区、
// 会中记录、替你记、一页纸部件也用这一套，不再各画各的彩色胶囊。规则见设计系统 README
// 「「这场会」的阅读版式」。

// MARK: - 内容下一行的标记：按类别排序、按类别取样式

/// 内容下一行的一枚标记。类别决定排序与样式，调用点不各自挑颜色。
struct RecapMark: Identifiable {
  /// 先说这一条定了没有，再提醒（要你处理），再取值（负责人、时限），再状态，最后是跳转。
  enum Kind: Int, Comparable {
    case meaning, remind, value, status, link

    static func < (lhs: Kind, rhs: Kind) -> Bool { lhs.rawValue < rhs.rawValue }

    var color: Color {
      switch self {
      case .remind: Tokens.V1.Color.warn
      case .meaning, .value: Tokens.V1.Color.ink2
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
  }

  let id: String
  let kind: Kind
  let content: Content
  var probe: String? = nil
  var probeLabel: String? = nil
  var help: String? = nil

  static func meaning(_ text: String, probe: String? = nil) -> RecapMark {
    RecapMark(id: "meaning", kind: .meaning, content: .text(text), probe: probe, probeLabel: text)
  }
  static func remind(_ text: String, probe: String? = nil, help: String? = nil) -> RecapMark {
    RecapMark(id: "remind.\(text)", kind: .remind, content: .text(text), probe: probe, help: help)
  }
  /// 「待核」。没有原话可看时说明白，免得去找。
  static func toVerify(hasQuote: Bool, probe: String) -> RecapMark {
    let text = toVerifyText(hasQuote: hasQuote)
    return RecapMark(id: "remind.\(text)", kind: .remind, content: .text(text), probe: probe, probeLabel: text)
  }
  static func toVerifyText(hasQuote: Bool) -> String { hasQuote ? "待核" : "待核：没有原话出处" }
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
}

/// 内容下一行：标记按类别排好，一行放不下就折行。
struct RecapMarksRow: View {
  let marks: [RecapMark]
  var verificationQuote: AnyView? = nil
  @Environment(\.textScale) private var textScale

  var body: some View {
    let ordered = marks.enumerated().sorted { ($0.element.kind, $0.offset) < ($1.element.kind, $1.offset) }.map(\.element)
    if !ordered.isEmpty {
      V1FlowLayout(spacing: Tokens.V1.Space.sm, lineSpacing: Tokens.V1.Space.s2xs) {
        ForEach(ordered) { mark in
          if mark.kind == .remind, let verificationQuote {
            HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
              markView(mark)
              verificationQuote
            }
          } else {
            markView(mark)
          }
        }
      }
      .font(Tokens.V1.Text.meta.font(at: textScale.size(Tokens.V1.Text.meta.size)))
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
      RecapTopicLink(title: text, action: action)
        .recapProbe(mark.probe, label: mark.probeLabel)
    }
  }
}

/// 题名和出处把焦点交给同一行。滚动时保留主句与证据之间的对应关系。
private enum RecapRowFocus: PreferenceKey {
  static let defaultValue = false
  static func reduce(value: inout Bool, nextValue: () -> Bool) {
    value = value || nextValue()
  }
}

/// SwiftUI 允许 Tab 落到屏幕外的按钮。只在焦点刚移入时让滚动区露出它，之后仍可自由滚动。
private struct RecapFocusReveal: NSViewRepresentable {
  @Environment(\.meetingHeaderScroll) private var header

  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    // 点题名或原话也会获焦。只为 Tab 和 Shift+Tab 露出来源行，避免覆盖题名跳转或挪动弹窗锚点。
    guard let event = NSApp.currentEvent, event.type == .keyDown || event.type == .keyUp,
      event.movesKeyFocus else { return view }
    DispatchQueue.main.async { [weak view, header] in
      guard let view, view.window != nil, let scroll = view.enclosingScrollView,
        let document = scroll.documentView else { return }
      let rect = view.convert(view.bounds, to: document)
      guard !rect.isEmpty else { return }
      let visible = scroll.documentVisibleRect
      let top = header?.scrollView === scroll ? (header?.covered ?? 0) + RecapReading.pinnedHeight : 0
      let space = Tokens.V1.Space.sm
      guard rect.minY < visible.minY + top + space || rect.maxY > visible.maxY - space else { return }
      // 超出视口才滚动，让前后几行同时可读。连续按 Tab 时不必每一行都滚动。
      let inset = max(0, (visible.height - top - rect.height) / 2)
      var target = rect.insetBy(dx: 0, dy: -inset)
      if document.isFlipped { target.origin.y -= top }
      target.size.height += top
      document.scrollToVisible(target)
    }
    return view
  }

  func updateNSView(_ view: NSView, context: Context) {}
}

extension View {
  func revealRecapFocus(_ rowFocused: Bool = false) -> some View {
    backgroundPreferenceValue(RecapRowFocus.self) { actionFocused in
      if rowFocused || actionFocused {
        RecapFocusReveal().allowsHitTesting(false).accessibilityHidden(true)
      }
    }
  }

  /// macOS 默认跳过只响应点按的按钮。正文出处和题名也要能逐一用键盘核对。
  @ViewBuilder
  func recapReadingAction(
    _ focus: FocusState<Bool>.Binding, inReadingRow: Bool = true, perform: @escaping () -> Void
  ) -> some View {
    if inReadingRow {
      focusable()
        .focused(focus)
        .preference(key: RecapRowFocus.self, value: focus.wrappedValue)
        .onKeyPress(keys: [.space, .return], phases: .down) { key in
          guard key.modifiers.isDisjoint(with: [.command, .control, .option, .shift]) else { return .ignored }
          perform()
          return .handled
        }
    } else {
      focused(focus)
    }
  }
}

/// 题名先让位给结论；箭头保留方向，长标题只在可用宽度不足时省略。
struct RecapTopicLink: View {
  let title: String
  let action: () -> Void
  @State private var hovered = false
  @FocusState private var focused: Bool

  var body: some View {
    Button(action: action) {
      HStack(spacing: Tokens.V1.Space.s2xs) {
        Text(title).lineLimit(1)
        Image(systemName: "chevron.right").imageScale(.small).fixedSize().accessibilityHidden(true)
      }
      .foregroundStyle(hovered || focused ? Tokens.V1.Color.accent : Tokens.V1.Color.ink3)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
    .help("看「\(title)」")
    .accessibilityLabel("看「\(title)」")
    .recapReadingAction($focused, perform: action)
  }
}

// MARK: - 类型标签

/// 名册、会中状态及速记页使用的短标记。正式纪要的决定、倾向与分歧用句下短语。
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
      .padding(.vertical, Tokens.V1.Space.s2xs)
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
  static let pinnedHeight = Tokens.V1.Size.control + Tokens.V1.Space.xs
  /// 「原话」入口的字：元信息字号加重。
  static let quoteFont = Font.system(size: Tokens.V1.Text.meta.size, weight: .semibold)
}

/// 行宽右侧的「原话」边距：和这条第一行基线对齐；平时透明（仍可点、可获焦），悬停整条才显出；待核的条目一直显出。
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
  /// 「原话」不等悬停，一直露出（待核的条目）。
  var pinsQuote = false
  @State private var isHovering = false
  @State private var isChildHovering = false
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
      .environment(\.originalQuoteInlineReveal, highlighted || pinsQuote)
      .onPreferenceChange(RecapNestedHoverKey.self) { isChildHovering = $0 }
      .padding(.vertical, Tokens.V1.Space.s2xs)
      // 浅底向两侧各外扩一格，不占正文宽度：行宽仍按封顶值折行。
      .background {
        RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm)
          .fill(highlighted ? Tokens.V1.Color.rowHover : .clear)
          .animation(reduceMotion ? nil : .easeOut(duration: Tokens.V1.Motion.fast), value: highlighted)
          .padding(.horizontal, -Tokens.V1.Space.xs)
      }
      .onHover { isHovering = $0 }
      .preference(key: RecapNestedHoverKey.self, value: hovering)
  }
}

extension View {
  func recapHoverHighlight(id: String? = nil, pinsQuote: Bool = false) -> some View {
    modifier(RecapHoverHighlight(hoverID: id, pinsQuote: pinsQuote))
  }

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
