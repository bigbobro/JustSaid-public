import SwiftUI

// 正文样式限定在 SettingsPage，配置 sheet 沿用紧凑表单。
private struct SettingsPageLayoutKey: EnvironmentKey {
  static let defaultValue = false
}

extension EnvironmentValues {
  var settingsCardLayout: Bool {
    get { self[SettingsPageLayoutKey.self] }
    set { self[SettingsPageLayoutKey.self] = newValue }
  }
}

/// 设置里的一组：组标题、说明和行，不套框。`tag` 是标题后的类型小标签，`accessory` 排在标题行右端：
/// 组级动作，或者整组只有一项、行名又和组名相同时的那个控件（这时不给 `content`）。
public struct SettingsFormGroup<Content: View, Accessory: View>: View {
  let title: String
  var hint: String?
  var tag: String?
  @Environment(\.settingsCardLayout) private var cardLayout
  @ViewBuilder var content: () -> Content
  @ViewBuilder var accessory: () -> Accessory

  public init(
    _ title: String, hint: String? = nil, tag: String? = nil,
    @ViewBuilder content: @escaping () -> Content,
    @ViewBuilder accessory: @escaping () -> Accessory
  ) {
    self.title = title
    self.hint = hint
    self.tag = tag
    self.content = content
    self.accessory = accessory
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      HStack(alignment: .center, spacing: Tokens.V1.Space.xs) {
        titleLabel
        if let tag, !tag.isEmpty { RecapTypeTag(label: tag) }
        Spacer(minLength: Tokens.V1.Space.xs)
        // 控件比标题高，但不撑高这一行：说明离标题仍是 4。
        HStack(spacing: Tokens.V1.Space.xs) { accessory() }
          .fixedSize(horizontal: false, vertical: true)
          .frame(height: .zero)
      }
      .runtimeAccessibilityIdentifier("settings.group.\(title).heading")
      hintLabel
      if Content.self != EmptyView.self {
        VStack(spacing: .zero) { content() }
          .frame(maxWidth: .infinity, alignment: .leading)
          .runtimeAccessibilityIdentifier("settings.group.\(title).box")
      }
    }
    // 没有行时补上行的下内距，和下一组隔得一样远。
    .padding(.bottom, Content.self == EmptyView.self ? Tokens.V1.Space.xs : .zero)
    .frame(maxWidth: .infinity, alignment: .leading)
    .runtimeAccessibilityIdentifier("settings.group.\(title).card")
    .modifier(SettingsContentsEntry(title: title))
  }

  private var titleLabel: some View {
    Text(title).font(cardLayout ? Tokens.V1.Text.title.font : Tokens.V1.Text.heading.font)
      .foregroundStyle(Tokens.V1.Color.ink)
      .accessibilityAddTraits(.isHeader)
  }

  @ViewBuilder private var hintLabel: some View {
    if let hint, !hint.isEmpty {
      Text(hint).font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.ink3)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}

extension SettingsFormGroup where Accessory == EmptyView {
  public init(
    _ title: String, hint: String? = nil,
    @ViewBuilder content: @escaping () -> Content
  ) {
    self.init(title, hint: hint, content: content) { EmptyView() }
  }
}

extension SettingsFormGroup where Content == EmptyView {
  /// 整组只有一项：控件和组标题同一行，说明在下面。
  public init(
    oneLine title: String, hint: String? = nil, tag: String? = nil,
    @ViewBuilder control: @escaping () -> Accessory
  ) {
    self.init(title, hint: hint, tag: tag, content: { EmptyView() }, accessory: control)
  }
}

/// 表单里的一行:左标签定宽,右控件。控件下面可以再带一行只读的当前值。
///
/// `labelWidth` 传 nil 时标签按内容取宽、控件靠右——渠道那种「一行一个东西 + 右侧动作」
/// 的表用这一档;四个角色组用定宽档,两档控件均贴右。
public struct SettingsFormRow<Label: View, Content: View>: View {
  /// 标签列宽。`.standard` = 标签定宽、控件贴右;
  /// `.fit` = 标签按内容取宽、控件靠右(渠道那种「一行一个东西 + 右侧动作」的表)。
  public enum LabelWidth: Equatable, Sendable {
    case standard
    case fit

    var points: CGFloat? {
      switch self {
      case .standard: return Tokens.V1.Size.settingsLabel
      case .fit: return nil
      }
    }
  }

  @Environment(\.settingsCardLayout) private var cardLayout
  var labelWidth: LabelWidth
  /// 控件下面的只读当前值。**只在它和你刚选的不一样时才给**——
  /// 一样的时候说一遍就够了(设计系统:没有状态就什么都不显示)。
  var value: String?
  /// 行间细线。第一行不画。
  var isFirst: Bool
  @ViewBuilder var label: () -> Label
  @ViewBuilder var content: () -> Content

  public init(
    labelWidth: LabelWidth = .standard,
    value: String? = nil,
    isFirst: Bool = false,
    @ViewBuilder label: @escaping () -> Label,
    @ViewBuilder content: @escaping () -> Content
  ) {
    self.labelWidth = labelWidth
    self.value = value
    self.isFirst = isFirst
    self.label = label
    self.content = content
  }

  public var body: some View {
    Group {
      if cardLayout { cardRowContent } else { rowContent }
    }
    .padding(.vertical, cardLayout ? Tokens.V1.Space.xs : Tokens.V1.Space.s3xs)
    .frame(
      minHeight: cardLayout
        ? Tokens.V1.Size.controlLg + Tokens.V1.Space.md : Tokens.V1.Size.settingsRow
    )
    .frame(maxWidth: .infinity, alignment: .leading)
    .overlay(alignment: .top) {
      if !isFirst {
        Rectangle()
          .fill(Tokens.V1.Color.rule)
          .frame(height: Tokens.V1.Size.controlRuleWidth)
      }
    }
  }

  private var cardRowContent: some View {
    ViewThatFits(in: .horizontal) {
      HStack(alignment: .center, spacing: Tokens.V1.Space.md) {
        cardLabel.fixedSize(horizontal: true, vertical: false)
        Spacer(minLength: Tokens.V1.Space.xs)
        cardControls.fixedSize(horizontal: true, vertical: false)
      }
      VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
        cardLabel.fixedSize(horizontal: false, vertical: true)
        cardControls.frame(maxWidth: .infinity, alignment: .trailing)
      }
    }
  }

  private var cardLabel: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      label()
      if labelWidth == .fit { valueText }
    }
  }

  private var cardControls: some View {
    VStack(alignment: .trailing, spacing: Tokens.V1.Space.s2xs) {
      HStack(spacing: Tokens.V1.Space.xs) { content() }
      if labelWidth != .fit { valueText }
    }
  }

  @ViewBuilder
  private var rowContent: some View {
    switch labelWidth {
    case .standard:
      // 标准档:控件作为一组贴右,只读当前值跟随同一右边缘。
      HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.sm) {
        label()
          .frame(width: Tokens.V1.Size.settingsLabel, alignment: .leading)
        VStack(alignment: .trailing, spacing: Tokens.V1.Space.s3xs) {
          HStack(spacing: Tokens.V1.Space.xs) {
            content()
          }
          valueText
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
      }
    case .fit:
      // 表档(渠道、名字清单):左边是这一行说的**那个东西**,副行跟着它;
      // 右边是对它的动作,各行右端必须对齐成一列——
      // 副行一长一短就把动作推得参差,眼睛要沿着锯齿找「删除」。
      HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.sm) {
        VStack(alignment: .leading, spacing: Tokens.V1.Space.s3xs) {
          label()
          valueText
        }
        Spacer(minLength: Tokens.V1.Space.xs)
        HStack(spacing: Tokens.V1.Space.xs) {
          content()
        }
        .fixedSize()
      }
    }
  }

  @ViewBuilder
  private var valueText: some View {
    if let value, !value.isEmpty {
      Text(value)
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.ink3)
        .lineLimit(1)
        .truncationMode(.middle)
    }
  }
}

/// 定宽档的标签:一行标题,底下可以再挂一行小字(如「按全长计费」)。
/// `tag` 是标题后面的类型小标签(如「实验」),画法同「这场会」的类型标签(ui-polish D-07)。
public struct SettingsFormRowLabel: View {
  let label: String
  var detail: String?
  var tag: String?

  public init(label: String, detail: String? = nil, tag: String? = nil) {
    self.label = label
    self.detail = detail
    self.tag = tag
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: .zero) {
      HStack(alignment: .center, spacing: Tokens.V1.Space.xs) {
        Text(label)
          .font(Tokens.V1.Text.body.font)
          .foregroundStyle(Tokens.V1.Color.ink2)
        if let tag, !tag.isEmpty {
          RecapTypeTag(label: tag)
        }
      }
      if let detail, !detail.isEmpty {
        Text(detail)
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
      }
    }
  }
}

extension SettingsFormRow where Label == SettingsFormRowLabel {
  public init(
    _ label: String,
    labelDetail: String? = nil,
    tag: String? = nil,
    value: String? = nil,
    isFirst: Bool = false,
    labelWidth: LabelWidth = .standard,
    @ViewBuilder content: @escaping () -> Content
  ) {
    self.init(
      labelWidth: labelWidth,
      value: value,
      isFirst: isFirst,
      label: { SettingsFormRowLabel(label: label, detail: labelDetail, tag: tag) },
      content: content)
  }
}

/// 表单里整行宽的一句话。**只用于有后果的提示**——
/// 「选到中高推理档会缺轮」是后果,「渠道在这里统一维护」是解释,后者不上画面。
///
/// 警示一律走这一种画法(ui-polish D-09):行下一条,警示字形加原因,右端最多一颗描边动作
/// (缺项「去配置」、凭证「重新检查」、模型需要修复「修复」、下载失败「重试」)。
/// 它说的是上面那一行，和那一行之间不画线。
public struct SettingsFormNote<Action: View>: View {
  public enum Tone { case meta, warn }

  let text: String
  var tone: Tone = .meta
  @ViewBuilder var action: () -> Action

  public init(
    _ text: String, tone: Tone = .meta,
    @ViewBuilder action: @escaping () -> Action
  ) {
    self.text = text
    self.tone = tone
    self.action = action
  }

  public var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
      if tone == .warn {
        Image(systemName: "exclamationmark.triangle.fill")
          .font(Tokens.V1.Text.micro.font)
          .foregroundStyle(Tokens.V1.Color.warn)
      }
      Text(text)
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(tone == .warn ? Tokens.V1.Color.warn : Tokens.V1.Color.ink3)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: .zero)
      action()
    }
    .padding(.bottom, Tokens.V1.Space.xs)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

extension SettingsFormNote where Action == EmptyView {
  public init(_ text: String, tone: Tone = .meta) {
    self.init(text, tone: tone) { EmptyView() }
  }
}

/// 设置里下载进度那一条细线:知道总量画确定进度,`accent` 填色;不知道画不定进度;不显示百分比
/// (同首页「正在准备本机模型」,ui-polish D-16)。系统线性进度条在窗口不在前台时会褪成灰色,
/// 所以确定进度自己画。
struct SettingsProgressBar: View {
  let fraction: Double?

  var body: some View {
    if let fraction {
      GeometryReader { geometry in
        ZStack(alignment: .leading) {
          Capsule().fill(Tokens.V1.Color.paper3)
          Capsule().fill(Tokens.V1.Color.accent)
            .frame(width: geometry.size.width * min(1, max(0, fraction)))
        }
      }
      .frame(height: Tokens.V1.Space.s2xs)
      .accessibilityElement()
      .accessibilityValue("\(Int((min(1, max(0, fraction)) * 100).rounded()))%")
    } else {
      ProgressView()
        .progressViewStyle(.linear)
        .controlSize(.small)
        .tint(Tokens.V1.Color.accent)
    }
  }
}

/// 设置弹层的外壳：头、正文、底栏。渠道编辑、对象存储、本机模型、声纹管理共用。
/// 凭证、模型清单这类**配置一次就不再看**的东西放进来,
/// 主表单上只留一行「现在是什么 + 去配置」——表单是给你改主意用的,不是给你填表用的。
///
/// 宽 `settings-form-w`，按内容收高，最高 `settings-sheet-max-h`，超出只滚正文。
/// 底栏的按钮靠右；要把一颗放最左（如「删除渠道」），在 `footer` 里它后面加 `Spacer`。
public struct SettingsSheetShell<Content: View, Footer: View>: View {
  let title: String
  /// 头部右端的灰字，如「已选 3 / 40」。
  var status: String?
  /// 整张保存失败的原因。钉在底栏上方，不随正文滚走。
  var saveError: String?
  @ViewBuilder var content: () -> Content
  @ViewBuilder var footer: () -> Footer
  @State private var contentHeight: CGFloat = 0
  @State private var errorHeight: CGFloat = 0

  public init(
    _ title: String,
    status: String? = nil,
    saveError: String? = nil,
    @ViewBuilder content: @escaping () -> Content,
    @ViewBuilder footer: @escaping () -> Footer
  ) {
    self.title = title
    self.status = status
    self.saveError = saveError
    self.content = content
    self.footer = footer
  }

  /// 正文能占的高：上限减去头、底栏和正在显示的保存失败提示。
  private var scrollHeight: CGFloat {
    let limit =
      Tokens.V1.Size.settingsSheetMaxHeight - 2 * Tokens.V1.Size.barHeight
      - (saveError == nil ? 0 : errorHeight)
    return min(max(contentHeight, 1), limit)
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: .zero) {
      HStack(spacing: Tokens.V1.Space.sm) {
        Text(title)
          .font(Tokens.V1.Text.title.font)
          .foregroundStyle(Tokens.V1.Color.ink)
          .accessibilityAddTraits(.isHeader)
        Spacer(minLength: Tokens.V1.Space.xs)
        if let status { V1CountText(status) }
      }
      .padding(.horizontal, Tokens.V1.Space.lg)
      .frame(height: Tokens.V1.Size.barHeight)
      .overlay(alignment: .bottom) { edgeRule }

      ScrollView {
        VStack(alignment: .leading, spacing: Tokens.V1.Space.lg) {
          content()
        }
        .padding(.horizontal, Tokens.V1.Space.lg)
        .padding(.vertical, Tokens.V1.Space.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
      }
      .frame(idealHeight: scrollHeight, maxHeight: scrollHeight)

      if let saveError {
        NoticeShell(
          level: .warn, systemImage: "exclamationmark.triangle.fill", text: saveError,
          density: .compact
        ) { EmptyView() }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, Tokens.V1.Space.lg)
        .padding(.vertical, Tokens.V1.Space.xs)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { errorHeight = $0 }
        .runtimeAccessibilityIdentifier("settings.sheet.save-error")
      }

      HStack(spacing: Tokens.V1.Space.xs) { footer() }
        .padding(.horizontal, Tokens.V1.Space.lg)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .frame(height: Tokens.V1.Size.barHeight)
        .overlay(alignment: .top) { edgeRule }
    }
    .frame(width: Tokens.V1.Size.settingsForm)
    .background(Tokens.V1.Color.raised)
    // 弹层从设置页里打开时会带进页面的行样式，这里换回弹层自己的。
    .environment(\.settingsCardLayout, false)
  }

  private var edgeRule: some View {
    Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
  }
}

extension SettingsSheetShell where Footer == SettingsSheetDoneButton {
  /// 只有一颗收起按钮的弹层。
  public init(
    _ title: String,
    done kind: SettingsSheetDoneButton.Kind = .form,
    isHeld: Bool = false,
    onDone: @escaping () -> Void,
    @ViewBuilder content: @escaping () -> Content
  ) {
    self.init(title, content: content) { SettingsSheetDoneButton(kind: kind, isHeld: isHeld, action: onDone) }
  }
}

/// 弹层的收起按钮，回车也收起。
public struct SettingsSheetDoneButton: View {
  public enum Kind: Sendable {
    /// 填表的弹层：「完成」是这张的主按钮。
    case form
    /// 管理的弹层没有东西要提交：「关闭」用描边，实底留给里面此刻要做的那一步。
    case manage
  }

  var kind: Kind = .form
  /// 里面有一步收起就会丢东西（如正在录登记的声音）：这颗先点不动，回车让给那一步自己的按钮。
  var isHeld = false
  let action: () -> Void

  public var body: some View {
    Group {
      switch kind {
      case .form:
        Button("完成", action: action).buttonStyle(.v1Primary)
      case .manage:
        Button("关闭", action: action).buttonStyle(.v1Outline)
      }
    }
    .keyboardShortcut(isHeld ? nil : .defaultAction)
    .disabled(isHeld)
    .runtimeAccessibilityIdentifier("settings.sheet.done")
  }
}

/// 弹层里清单的一行：左边名称和副行，右边一列动作，`below` 是这一行下面的进度或失败原因。
/// 行间一条线，左右贴正文边。
struct SettingsSheetRow<Label: View, Actions: View, Below: View>: View {
  var isFirst = false
  @ViewBuilder var label: () -> Label
  @ViewBuilder var actions: () -> Actions
  @ViewBuilder var below: () -> Below

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      HStack(alignment: .center, spacing: Tokens.V1.Space.sm) {
        VStack(alignment: .leading, spacing: Tokens.V1.Space.s3xs) { label() }
          .frame(maxWidth: .infinity, alignment: .leading)
        HStack(spacing: Tokens.V1.Space.xs) { actions() }
          .fixedSize()
      }
      below()
    }
    .padding(.vertical, Tokens.V1.Space.xs)
    .frame(maxWidth: .infinity, alignment: .leading)
    .overlay(alignment: .top) {
      if !isFirst {
        Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
      }
    }
  }
}

/// 清单行左边的标准写法：名称，下面一行灰字。
struct SettingsSheetRowLabel: View {
  let title: String
  var detail: Text?

  var body: some View {
    Text(title)
      .font(Tokens.V1.Text.label.font)
      .foregroundStyle(Tokens.V1.Color.ink)
      .lineLimit(1)
      .truncationMode(.middle)
    if let detail {
      detail
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.ink3)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}

extension SettingsSheetRow where Label == SettingsSheetRowLabel, Below == EmptyView {
  init(
    _ title: String, detail: Text? = nil, isFirst: Bool = false,
    @ViewBuilder actions: @escaping () -> Actions
  ) {
    self.init(
      isFirst: isFirst, label: { SettingsSheetRowLabel(title: title, detail: detail) },
      actions: actions, below: { EmptyView() })
  }
}

/// 设置三个分区共用的横向尺寸：目录贴着图标轨，内容离它 `page-pad`、左对齐，宽窗多出来的留在右边。
/// 分区那一行和内容都从这里取左缘，切分区时位置不动。
enum SettingsPageGeometry {
  /// 内容放得下这么宽才画目录。主窗最窄时仍有 624，只有单独渲染的窄画布会收起。
  private static let contentMinWidth: CGFloat = 600

  static func contentsWidth(for width: CGFloat) -> CGFloat {
    width >= Tokens.V1.Size.panelWidth + contentMinWidth + 2 * Tokens.V1.Size.pagePad
      ? Tokens.V1.Size.panelWidth : 0
  }

  static func contentLeading(for width: CGFloat) -> CGFloat {
    contentsWidth(for: width) + Tokens.V1.Size.pagePad
  }

  static func contentWidth(for width: CGFloat) -> CGFloat {
    max(0, min(Tokens.V1.Size.settingsContent, width - contentLeading(for: width) - Tokens.V1.Size.pagePad))
  }
}

extension View {
  /// 设置页里能跳到的位置。锚点比内容高出一点，跳过去时标题不贴着分区那一行。
  func settingsJumpTarget(_ id: some Hashable) -> some View {
    background(alignment: .top) {
      Color.clear.frame(height: 1)
        .id(id)
        .alignmentGuide(.top) { $0[.top] + Tokens.V1.Space.xs }
    }
  }
}

// MARK: - 组目录（ui-polish D-06）

/// 页面直属的组把自己的位置报给跟踪器；组里套的组不报。
private struct SettingsContentsTrackerKey: EnvironmentKey {
  static let defaultValue: SettingsContentsTracker? = nil
}

extension EnvironmentValues {
  var settingsContents: SettingsContentsTracker? {
    get { self[SettingsContentsTrackerKey.self] }
    set { self[SettingsContentsTrackerKey.self] = newValue }
  }
}

/// 页内组标题的先后顺序，按视图树顺序拼起来；组的出没（如会中问答）跟着变。
private struct SettingsContentsTitlesKey: PreferenceKey {
  static let defaultValue: [String] = []
  static func reduce(value: inout [String], nextValue: () -> [String]) {
    value += nextValue()
  }
}

/// 滚动锚点：和别处的 `.id` 分开，免得目录跳到同名的别的东西上。
private struct SettingsContentsAnchor: Hashable {
  let title: String
}

private struct SettingsContentsEntry: ViewModifier {
  let title: String
  @Environment(\.settingsContents) private var tracker

  func body(content: Content) -> some View {
    if let tracker {
      content
        .environment(\.settingsContents, nil)
        .settingsJumpTarget(SettingsContentsAnchor(title: title))
        .preference(key: SettingsContentsTitlesKey.self, value: [title])
        .onGeometryChange(for: CGFloat.self) {
          $0.frame(in: .named(SettingsPageScroll.coordinateSpace)).minY
        } action: { minY in
          tracker.report(title, top: minY)
        }
    } else {
      content
    }
  }
}

private enum SettingsPageScroll {
  static let coordinateSpace = "settings-page-scroll"
}

/// 当前组的认定（同「这场会」目录的做法）：组顶边已到视口顶部附近的最后一组，滚到底时是最后一组。
///
/// 只有 `titles`、`focused` 被观察，逐帧写入的几何不触发重算；当前组真变了才发布。
/// 不持有页面或回调，页面卸载时跟着释放。
@MainActor @Observable
final class SettingsContentsTracker {
  private(set) var titles: [String] = []
  private(set) var focused: String?

  @ObservationIgnored private var tops: [String: CGFloat] = [:]
  @ObservationIgnored private var isAtBottom = false
  @ObservationIgnored private var offset: CGFloat = .zero
  /// 目录或页内动作跳转后保持目标组，即使它不在视口顶端。
  @ObservationIgnored private var holdsSelection = false
  /// 记录停稳位置，离开后恢复按视口跟踪。
  @ObservationIgnored private var heldOffset: CGFloat?
  /// 连点两次目录时，前一次的兜底计时不替后一次记停点。
  @ObservationIgnored private var jump = 0

  func setTitles(_ value: [String]) {
    var seen = Set<String>()
    let unique = value.filter { seen.insert($0).inserted }
    if unique != titles { titles = unique }
    refresh()
  }

  func report(_ title: String, top: CGFloat) {
    tops[title] = top
    refresh()
  }

  func setAtBottom(_ value: Bool) {
    isAtBottom = value
    refresh()
  }

  func setOffset(_ value: CGFloat) {
    offset = value
    if holdsSelection, let heldOffset, abs(value - heldOffset) > 1 { release() }
  }

  func select(_ title: String) {
    holdsSelection = true
    heldOffset = nil
    jump += 1
    if focused != title { focused = title }
    // 减少动态效果或原地跳转时可能没有动画阶段，等布局稳定后也记录停点。
    let id = jump
    Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(Tokens.V1.Motion.base + 0.1))
      self?.settle(jump: id)
    }
  }

  /// 跳转的滚动停下了：记住停在哪里。`jump` 给了就只认这一次跳转。
  func settle(jump id: Int? = nil) {
    if let id, id != jump { return }
    if holdsSelection, heldOffset == nil { heldOffset = offset }
  }

  func release() {
    holdsSelection = false
    heldOffset = nil
    refresh()
  }

  private func refresh() {
    guard !holdsSelection, let first = titles.first else { return }
    var current = first
    for title in titles {
      if let top = tops[title], top <= Tokens.V1.Space.xl { current = title }
    }
    if isAtBottom, let last = titles.last { current = last }
    if current != focused { focused = current }
  }
}

/// 目录与组标题一一对应。贴边的左侧辅助栏，没有标题和收起按钮；
/// 从分区那一行下面开始排，看得出目录跟着分区换。
private struct SettingsContentsSidebar: View {
  let titles: [String]
  let focused: String?
  let onSelect: (String) -> Void

  var body: some View {
    VStack(spacing: .zero) {
      WindowDragArea().frame(height: Tokens.V1.Size.barHeight)
      ScrollView {
        VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
          ForEach(titles, id: \.self) { title in
            item(title)
          }
        }
        .padding(.horizontal, Tokens.V1.Space.sm)
        .padding(.top, Tokens.V1.Space.xs)
        .padding(.bottom, Tokens.V1.Space.sm)
        .runtimeAccessibilityIdentifier("settings.toc")
      }
    }
    .modifier(V1SecondaryPanelSurface())
  }

  private func item(_ title: String) -> some View {
    let selected = focused == title
    return Button { onSelect(title) } label: {
      Text(title)
        .font(selected ? Tokens.V1.Text.strong.font : Tokens.V1.Text.label.font)
        .lineLimit(2)
        .padding(.horizontal, Tokens.V1.Space.sm)
        .padding(.vertical, Tokens.V1.Space.s2xs)
        .frame(maxWidth: .infinity, minHeight: Tokens.V1.Size.chipsRowHeight, alignment: .leading)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .modifier(V1SecondaryPanelRowSurface(selected: selected))
    .accessibilityAddTraits(selected ? .isSelected : [])
    // 未选中给空标签，不留上一次的「selected」。
    .runtimeAccessibilityIdentifier("settings.toc.\(title)", probeLabel: selected ? "selected" : "")
  }
}

/// 设置一个分区的版面：左边目录，右边一列内容。没有页题，图标轨和分区已经写着你在哪一页。
///
/// 最上面 `bar-h` 高的一条留给分区切换（由 `ProviderSettingsView` 放上去，换分区时它不重建），
/// 空白处能拖窗口。内容滚到它下面时出一条细线，免得半行字像被裁坏；回到开头细线收起。
struct SettingsPage<Content: View>: View {
  @ViewBuilder var content: () -> Content

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var tracker = SettingsContentsTracker()
  @State private var isScrolled = false

  var body: some View {
    page
      .environment(\.settingsCardLayout, true)
      .environment(\.settingsContents, tracker)
      .onPreferenceChange(SettingsContentsTitlesKey.self) { tracker.setTitles($0) }
      .surfaceBackground(Tokens.V1.Color.paper)
      .tint(Tokens.V1.Color.accent)
  }

  private var page: some View {
    GeometryReader { geometry in
      let width = geometry.size.width
      ScrollViewReader { proxy in
        HStack(spacing: .zero) {
          if SettingsPageGeometry.contentsWidth(for: width) > .zero {
            SettingsContentsSidebar(
              titles: tracker.titles, focused: tracker.focused ?? tracker.titles.first
            ) { jump(to: $0, proxy: proxy) }
          }
          VStack(spacing: .zero) {
            WindowDragArea()
              .frame(height: Tokens.V1.Size.barHeight)
              .overlay(alignment: .bottom) {
                if isScrolled {
                  Rectangle().fill(Tokens.V1.Color.rule)
                    .frame(height: Tokens.V1.Size.controlRuleWidth)
                }
              }
            contentColumn(width: SettingsPageGeometry.contentWidth(for: width))
          }
        }
      }
    }
  }

  private func contentColumn(width: CGFloat) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.xl) {
        content()
        SettingsBuildFooter()
      }
      .frame(width: width, alignment: .leading)
      .runtimeAccessibilityIdentifier("settings.form-column")
      .padding(.leading, Tokens.V1.Size.pagePad)
      .padding(.top, Tokens.V1.Space.md)
      .padding(.bottom, Tokens.V1.Space.lg)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .coordinateSpace(.named(SettingsPageScroll.coordinateSpace))
    .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, y in
      tracker.setOffset(y)
      if isScrolled != (y > 1) { isScrolled = y > 1 }
    }
    .onScrollGeometryChange(for: Bool.self) { geometry in
      // 内容不满一屏时谈不上「滚到底」，不拿它把当前组推到最后一组。
      geometry.contentSize.height > geometry.containerSize.height + 2
        && geometry.contentOffset.y + geometry.containerSize.height
          >= geometry.contentSize.height - 2
    } action: { _, atBottom in
      tracker.setAtBottom(atBottom)
    }
    .onScrollPhaseChange { _, phase in
      switch phase {
      case .interacting, .tracking, .decelerating: tracker.release()
      case .idle: tracker.settle()
      case .animating: break
      @unknown default: break
      }
    }
  }

  private func jump(to title: String, proxy: ScrollViewProxy) {
    tracker.select(title)
    withAnimation(reduceMotion ? nil : .easeOut(duration: Tokens.V1.Motion.base)) {
      proxy.scrollTo(SettingsContentsAnchor(title: title), anchor: .top)
    }
  }
}

struct SettingsBuildFooter: View {
  var body: some View {
    Text(ProviderSettingsView.buildLabel)
      .font(Tokens.V1.Text.meta.font.monospaced())
      .foregroundStyle(Tokens.V1.Color.ink3)
      .textSelection(.enabled)
      .runtimeAccessibilityIdentifier("settings.build-footer")
  }
}
