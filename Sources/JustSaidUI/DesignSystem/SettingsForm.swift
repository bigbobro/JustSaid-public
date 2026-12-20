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

public struct SettingsFormGroup<Content: View, Accessory: View>: View {
  let title: String
  var hint: String?
  @Environment(\.settingsCardLayout) private var cardLayout
  @ViewBuilder var content: () -> Content
  @ViewBuilder var accessory: () -> Accessory

  public init(
    _ title: String, hint: String? = nil,
    @ViewBuilder content: @escaping () -> Content,
    @ViewBuilder accessory: @escaping () -> Accessory
  ) {
    self.title = title
    self.hint = hint
    self.content = content
    self.accessory = accessory
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: cardLayout ? Tokens.V1.Space.sm : Tokens.V1.Space.xs) {
      HStack(alignment: .center, spacing: Tokens.V1.Space.sm) {
        titleLabel
        if !cardLayout { hintLabel }
        Spacer(minLength: .zero)
        accessory()
      }
      .runtimeAccessibilityIdentifier("settings.group.\(title).heading")
      if cardLayout { hintLabel }
      VStack(spacing: .zero) { content() }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
          if !cardLayout {
            RoundedRectangle(cornerRadius: Tokens.V1.Radius.md)
              .fill(Tokens.V1.Color.paper2)
              .strokeBorder(Tokens.V1.Color.rule, lineWidth: Tokens.V1.Size.controlRuleWidth)
          }
        }
        .runtimeAccessibilityIdentifier("settings.group.\(title).box")
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .runtimeAccessibilityIdentifier("settings.group.\(title).card")
    .modifier(SettingsContentsEntry(title: title))
  }
  private var titleLabel: some View {
    Text(title).font(cardLayout ? Tokens.V1.Text.title.font : Tokens.V1.Text.heading.font).foregroundStyle(Tokens.V1.Color.ink)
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
    .padding(.horizontal, cardLayout ? .zero : Tokens.V1.Space.sm)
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

/// 密钥尾号徽标。照 `styles.css` 的 `.key`:一把锁 + 后四位,锁用 ok 色。
/// 没存密钥时换成 warn 的一句话——这是设置页唯一需要用户回头处理的状态。
public struct SettingsKeyBadge: View {
  let suffix: String?

  public init(suffix: String?) {
    self.suffix = suffix
  }

  public var body: some View {
    if let suffix, !suffix.isEmpty {
      HStack(spacing: Tokens.V1.Space.s3xs) {
        Image(systemName: "lock.fill")
          .font(Tokens.V1.Text.micro.font)
          .foregroundStyle(Tokens.V1.Color.accent)
        Text("····\(suffix)")
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.ink2)
      }
      .accessibilityElement(children: .combine)
      .accessibilityLabel("密钥已存，尾号 \(suffix)")
    } else {
      Text("未存密钥")
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.warn)
    }
  }
}

/// 表单里整行宽的一句话。**只用于有后果的提示**——
/// 「选到中高推理档会缺轮」是后果,「渠道在这里统一维护」是解释,后者不上画面。
///
/// 警示一律走这一种画法(ui-polish D-09):行下一条,警示字形加原因,右端最多一颗描边动作
/// (缺项「去配置」、凭证「重新检查」、模型需要修复「修复」、下载失败「重试」)。
public struct SettingsFormNote<Action: View>: View {
  @Environment(\.settingsCardLayout) private var pageLayout
  public enum Tone { case meta, warn }

  let text: String
  var tone: Tone = .meta
  var isFirst: Bool = false
  @ViewBuilder var action: () -> Action

  public init(
    _ text: String, tone: Tone = .meta, isFirst: Bool = false,
    @ViewBuilder action: @escaping () -> Action
  ) {
    self.text = text
    self.tone = tone
    self.isFirst = isFirst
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
    .padding(.horizontal, pageLayout ? .zero : Tokens.V1.Space.sm)
    .padding(.vertical, Tokens.V1.Space.xs)
    .frame(maxWidth: .infinity, alignment: .leading)
    .overlay(alignment: .top) {
      if !isFirst {
        Rectangle()
          .fill(Tokens.V1.Color.rule)
          .frame(height: Tokens.V1.Size.controlRuleWidth)
      }
    }
  }
}

extension SettingsFormNote where Action == EmptyView {
  public init(_ text: String, tone: Tone = .meta, isFirst: Bool = false) {
    self.init(text, tone: tone, isFirst: isFirst) { EmptyView() }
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

/// 设置页浮层的外壳:页名一条、内容、底栏右端的按钮(默认一个「完成」)。
/// 凭证、模型清单这类**配置一次就不再看**的东西放进来,
/// 主表单上只留一行「现在是什么 + 去配置」——表单是给你改主意用的,不是给你填表用的。
/// 要先填完再一起保存的浮层(渠道编辑,ui-polish D-13)传自己的底栏按钮,外壳只管位置。
public struct SettingsSheetShell<Content: View, Footer: View>: View {
  let title: String
  var subtitle: String?
  /// 按内容收短：不留 `settings-sheet-min-h` 的底，滚动区按实测内容高度、
  /// 封顶 `settings-sheet-max-h`，超出才滚。默认关，其他浮层不变。
  var fitsContent = false
  var onClose: (() -> Void)?
  @ViewBuilder var content: () -> Content
  @ViewBuilder var footer: () -> Footer
  @State private var contentHeight: CGFloat = 0

  public init(
    _ title: String,
    subtitle: String? = nil,
    fitsContent: Bool = false,
    onClose: (() -> Void)? = nil,
    @ViewBuilder content: @escaping () -> Content,
    @ViewBuilder footer: @escaping () -> Footer
  ) {
    self.title = title
    self.subtitle = subtitle
    self.fitsContent = fitsContent
    self.onClose = onClose
    self.content = content
    self.footer = footer
  }

  /// 顶栏与底栏各占一条 `bar-h`，余下给滚动区。
  private var maxScrollHeight: CGFloat {
    Tokens.V1.Size.settingsSheetMaxHeight - 2 * Tokens.V1.Size.barHeight
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: .zero) {
      HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
        Text(title)
          .font(Tokens.V1.Text.title.font)
          .foregroundStyle(Tokens.V1.Color.ink)
        if let subtitle, !subtitle.isEmpty {
          Text(subtitle)
            .font(Tokens.V1.Text.meta.font)
            .foregroundStyle(Tokens.V1.Color.ink3)
        }
        Spacer(minLength: Tokens.V1.Space.xs)
        if let onClose {
          Button(action: onClose) {
            Image(systemName: "xmark")
              .font(Tokens.V1.Text.meta.font)
              .frame(width: Tokens.V1.Size.controlSm, height: Tokens.V1.Size.controlSm)
              .background(Tokens.V1.Color.paper2, in: Circle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel("关闭")
        }
      }
      .padding(.horizontal, Tokens.V1.Space.lg)
      .frame(minHeight: Tokens.V1.Size.barHeight)
      .overlay(alignment: .bottom) {
        Rectangle().fill(Tokens.V1.Color.rule)
          .frame(height: Tokens.V1.Size.controlRuleWidth)
      }

      ScrollView {
        VStack(alignment: .leading, spacing: Tokens.V1.Space.md) {
          content()
        }
        .padding(.horizontal, Tokens.V1.Space.lg)
        .padding(.vertical, Tokens.V1.Space.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
          if fitsContent { contentHeight = height }
        }
      }
      .frame(
        idealHeight: fitsContent ? min(max(contentHeight, 1), maxScrollHeight) : nil,
        maxHeight: fitsContent ? min(max(contentHeight, 1), maxScrollHeight) : nil)

      HStack(spacing: Tokens.V1.Space.xs) {
        if onClose == nil { Spacer() }
        footer()
      }
      .padding(.horizontal, Tokens.V1.Space.lg)
      .padding(.vertical, Tokens.V1.Space.sm)
      .background(Tokens.V1.Color.paper2)
      .overlay(alignment: .top) {
        Rectangle().fill(Tokens.V1.Color.rule)
          .frame(height: Tokens.V1.Size.controlRuleWidth)
      }
    }
    .frame(
      minWidth: Tokens.V1.Size.settingsForm,
      minHeight: fitsContent ? nil : Tokens.V1.Size.settingsSheetMinHeight)
    .background(Tokens.V1.Color.paper)
  }
}

extension SettingsSheetShell {
  public init(
    _ title: String,
    subtitle: String? = nil,
    fitsContent: Bool = false,
    onDone: @escaping () -> Void,
    @ViewBuilder content: @escaping () -> Content
  ) where Footer == SettingsSheetDoneButton {
    self.init(title, subtitle: subtitle, content: content) {
      SettingsSheetDoneButton(action: onDone)
    }
    self.fitsContent = fitsContent
  }
}

public struct SettingsSheetDoneButton: View {
  let action: () -> Void

  public var body: some View {
    Button("完成", action: action)
      .buttonStyle(.v1Primary)
      .keyboardShortcut(.defaultAction)
  }
}

/// 前三页共用居中单列，词典双区使用全部可用宽度。
///
/// 组目录（ui-polish D-06）：正文始终居中；居中后左边留白放得下目录栏加 `space-xl` 间隔时，
/// 目录和表单共同居中。窗口变窄时先收正文，保留完整的选择列。
enum SettingsPageGeometry {
  static let contentsGap = Tokens.V1.Space.xl

  static func showsContents(for width: CGFloat) -> Bool {
    width >= Tokens.V1.Size.meetingReadingMinWidth + Tokens.V1.Size.meetingTocWidth
      + contentsGap + 2 * Tokens.V1.Space.md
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
        .id(SettingsContentsAnchor(title: title))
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

/// 目录栏与组标题一一对应，当前组用 `paper-3` 底与 `ink` 强调字，其余用 `ink-2`。
private struct SettingsContentsSidebar: View {
  let titles: [String]
  let focused: String?
  let onSelect: (String) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s3xs) {
      ForEach(titles, id: \.self) { title in
        item(title)
      }
    }
    .padding(.horizontal, Tokens.V1.Space.xs)
    .padding(.vertical, Tokens.V1.Space.sm)
    .runtimeAccessibilityIdentifier("settings.toc")
  }

  private func item(_ title: String) -> some View {
    let selected = focused == title
    return Button { onSelect(title) } label: {
      Text(title)
        .font(selected ? Tokens.V1.Text.strong.font : Tokens.V1.Text.label.font)
        .foregroundStyle(selected ? Tokens.V1.Color.ink : Tokens.V1.Color.ink2)
        .lineLimit(2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Tokens.V1.Space.xs)
        .padding(.vertical, Tokens.V1.Space.xs)
        .background(
          selected ? Tokens.V1.Color.paper3 : .clear,
          in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .hoverRowBackground(cornerRadius: Tokens.V1.Radius.sm)
    .accessibilityAddTraits(selected ? .isSelected : [])
    // 未选中给空标签，不留上一次的「selected」。
    .runtimeAccessibilityIdentifier("settings.toc.\(title)", probeLabel: selected ? "selected" : "")
  }
}

/// 没有页题。设置三段的分段控件、词典页的顶栏已经写着你在哪一页，下面再放一行同名页题
/// 加一句说明，同一个名字在 60 点内出现两到三次（2026-11-11 设计走查；README 原则 1
/// 「标题下不放副标题，解释性句子不上画面」）。
struct SettingsPage<Content: View>: View {
  var fullWidth = false
  @ViewBuilder var content: () -> Content

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var tracker = SettingsContentsTracker()

  var body: some View {
    GeometryReader { geometry in
      let width = geometry.size.width
      let titles = tracker.titles
      let sidebar =
        !fullWidth && !titles.isEmpty && SettingsPageGeometry.showsContents(for: width)
        ? Tokens.V1.Size.meetingTocWidth : .zero
      let gap = sidebar > .zero ? SettingsPageGeometry.contentsGap : .zero
      let inset = fullWidth ? Tokens.V1.Space.lg :
        max(Tokens.V1.Space.md, (width - sidebar - gap - Tokens.V1.Size.settingsContent) / 2)
      ScrollViewReader { proxy in
        HStack(alignment: .top, spacing: gap) {
          if sidebar > .zero {
            ScrollView {
              SettingsContentsSidebar(titles: titles, focused: tracker.focused ?? titles.first) {
                jump(to: $0, proxy: proxy)
              }
            }
            .frame(width: sidebar)
            .background(Tokens.V1.Color.paper2, in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.lg))
            .padding(.bottom, Tokens.V1.Space.sm)
          }
          ScrollView {
            VStack(alignment: .leading, spacing: Tokens.V1.Space.lg) {
              content()
              SettingsBuildFooter()
            }
            .frame(width: max(.zero, width - inset * 2 - sidebar - gap), alignment: .leading)
            .runtimeAccessibilityIdentifier("settings.form-column")
            .padding(.top, fullWidth ? .zero : Tokens.V1.Space.md)
            .padding(.bottom, Tokens.V1.Space.md)
            .frame(maxWidth: .infinity, alignment: .leading)
          }
          .coordinateSpace(.named(SettingsPageScroll.coordinateSpace))
          .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, y in
            tracker.setOffset(y)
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
        .padding(.horizontal, inset)
      }
    }
    .environment(\.settingsCardLayout, true)
    .environment(\.settingsContents, fullWidth ? nil : tracker)
    .onPreferenceChange(SettingsContentsTitlesKey.self) { value in
      if !fullWidth { tracker.setTitles(value) }
    }
    .background(Tokens.V1.Color.paper)
    .tint(Tokens.V1.Color.accent)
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
