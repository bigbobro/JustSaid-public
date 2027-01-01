import AppKit
import SwiftUI

/// 会后页头收起了多少，三个页签共用一份。
///
/// 正文容器的大小不跟着页头变：它一直从吸顶线排到底，正文最前面空出「能收起的高度」。往下滚先滚掉这段
/// 空白，页头一比一往上收；空白滚完才轮到正文。所以收放时正文不改尺寸、不重排，滚动条、惯性和键盘都是系统的。
///
/// 容器滚到的位置 = 收起量 + 这一签读到的位置。收起量是单独的状态，不能反过来从容器位置算：切页签时
/// 收起量不变，两边读到的位置各是各的。
@MainActor @Observable
final class MeetingHeaderScroll {
  /// 收起了多少，0 到 `limit`。逐帧变，只给画页头的小视图读；命令式代码读 `value`。
  var amount: CGFloat {
    access(keyPath: \.amount)
    return shown.amount
  }
  var isCollapsed: Bool {
    access(keyPath: \.isCollapsed)
    return shown.amount > 0
  }
  var isPinned: Bool {
    access(keyPath: \.isPinned)
    return shown.isPinned
  }
  /// 能收起的高度：展开高减去吸顶后的一行。随会名折行变。
  var limit: CGFloat {
    access(keyPath: \.limit)
    return height
  }

  /// 分页右端的工具现在画的是哪一档。
  var toolsFit: MeetingToolsFit {
    access(keyPath: \.toolsFit)
    return fit
  }

  /// 和 `amount` 同一个数，读它不会让视图跟着逐帧重算。
  @ObservationIgnored private(set) var value: CGFloat = 0
  /// 界面看到的。先写好再通知：滚动中系统有时在通知那一刻就当场重画，照 `@Observable` 默认的「先通知
  /// 后赋值」，画出来的是旧值，页头会停在展开的样子、盖住正文。
  @ObservationIgnored private var shown = (amount: CGFloat(0), isPinned: false)
  @ObservationIgnored private var height: CGFloat = 0
  @ObservationIgnored private var fit = MeetingToolsFit.full
  @ObservationIgnored private(set) weak var scrollView: NSScrollView?
  @ObservationIgnored private var observers: [NSObjectProtocol] = []
  @ObservationIgnored private var position: CGFloat = 0
  /// 程序在挪正文，容器位置的变化不算读的人滚的。
  @ObservationIgnored private var isHeld = false
  @ObservationIgnored private var holdGeneration: UInt = 0

  /// 还露着的那一段页头，盖在正文容器最上面。
  var covered: CGFloat { limit - value }

  private var isFullyCollapsed: Bool { value > 0 && value >= limit }

  private func set(_ newValue: CGFloat) {
    value = min(max(0, newValue), limit)
    publish()
  }

  private func publish() {
    let old = shown
    shown = (value, isFullyCollapsed)
    if old.amount != shown.amount { withMutation(keyPath: \.amount) {} }
    if (old.amount > 0) != (shown.amount > 0) { withMutation(keyPath: \.isCollapsed) {} }
    if old.isPinned != shown.isPinned { withMutation(keyPath: \.isPinned) {} }
  }

  func toolsShown(_ newFit: MeetingToolsFit) {
    guard fit != newFit else { return }
    fit = newFit
    withMutation(keyPath: \.toolsFit) {}
  }

  /// 换会：回到展开。
  func reset() {
    set(0)
    position = 0
  }

  /// 退回上一场会：页头收成离开时的样子，同一行才停在同一个高度。
  func resume(_ amount: CGFloat) { set(amount) }

  func measured(limit newLimit: CGFloat) {
    let newLimit = max(0, newLimit)
    guard abs(newLimit - limit) > 0.25 else { return }
    let wasPinned = isFullyCollapsed
    height = newLimit
    value = min(wasPinned ? newLimit : value, newLimit)
    withMutation(keyPath: \.limit) {}
    publish()
  }

  // MARK: 跟着正文容器

  func attach(_ scrollView: NSScrollView) {
    guard self.scrollView !== scrollView else { return }
    stopObserving()
    self.scrollView = scrollView
    position = containerPosition
    let center = NotificationCenter.default
    scrollView.contentView.postsBoundsChangedNotifications = true
    observers = [
      // Safety invariant: 只听这一个 NSClipView，AppKit 在主线程改它的 bounds 时当场同步发；`queue: nil` 就在
      // 发的线程上收，页头才和这一帧的正文一起画。不在主线程会当场中止。
      center.addObserver(
        forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: nil
      ) { [weak self] _ in MainActor.assumeIsolated { self?.containerMoved() } },
      // Safety invariant: 只听这一个 NSScrollView，AppKit 在主线程处理滚动手势时同步发，收也在主线程。
      center.addObserver(
        forName: NSScrollView.willStartLiveScrollNotification, object: scrollView, queue: nil
      ) { [weak self] _ in MainActor.assumeIsolated { self?.readerTookOver() } },
    ]
    // 新的一签从头画起，再回到它自己读到的地方：这一段不能动页头。
    hold(for: Self.restoreWindow)
    DispatchQueue.main.async { [weak self, weak scrollView] in
      guard let self, let scrollView, self.scrollView === scrollView, self.isHeld else { return }
      self.alignContainer()
    }
  }

  func detach(_ scrollView: NSScrollView) {
    guard self.scrollView === scrollView else { return }
    stopObserving()
    self.scrollView = nil
  }

  private func stopObserving() {
    observers.forEach(NotificationCenter.default.removeObserver)
    observers = []
  }

  private static let restoreWindow: TimeInterval = 0.5

  private var reach: CGFloat {
    guard let scrollView, let document = scrollView.documentView else { return 0 }
    return max(0, document.frame.height - scrollView.contentView.bounds.height)
  }

  /// 到头到尾的回弹不算滚动。
  private var containerPosition: CGFloat {
    guard let scrollView else { return position }
    return min(max(0, scrollView.contentView.bounds.minY), reach)
  }

  /// 往下先收页头；往上先滚正文，容器位置回到收起量以内时页头跟着放出来。
  private func containerMoved() {
    let old = position
    position = containerPosition
    // 老式滚轮滚动前后没有通知，只能认事件。
    if isHeld, NSApp.currentEvent?.type == .scrollWheel { isHeld = false }
    guard !isHeld else { return }
    // 换列宽、筛选时正文会忽然变短，容器被顶回来，不是读的人滚的。
    if old > reach + 0.5 {
      if position < value { hold() }
      return
    }
    set(min(position > old ? value + position - old : value, position))
  }

  /// 接下来这段时间容器位置是程序在挪。
  func hold(for duration: TimeInterval = restoreWindow) {
    isHeld = true
    holdGeneration &+= 1
    let generation = holdGeneration
    DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
      guard let self, self.isHeld, self.holdGeneration == generation else { return }
      self.isHeld = false
      self.alignContainer()
      self.settle()
    }
  }

  /// 读的人开始滚：不再等程序那一段结束。
  func readerTookOver() {
    guard isHeld else { return }
    isHeld = false
    settle()
  }

  /// 正文还没读出来、没有那么长时先不动页头：等它排好，会自己回到读过的地方。
  private func settle() {
    position = containerPosition
    if reach >= value { set(min(value, position)) }
  }

  /// 页头收着、正文还停在空白里时，把空白滚掉。
  private func alignContainer() {
    guard let scrollView, scrollView.contentView.bounds.minY < value, reach >= value else { return }
    scrollContainer(to: value)
  }

  /// 正文长回来了：收着的页头下面不能空一段。
  func containerGrew() {
    guard let scrollView, scrollView.contentView.bounds.minY < value, reach >= value else { return }
    DispatchQueue.main.async { [weak self] in self?.alignContainer() }
  }

  private func scrollContainer(to y: CGFloat) {
    guard let scrollView else { return }
    scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
    scrollView.reflectScrolledClipView(scrollView.contentView)
  }

  /// 最前面的空白变高或变矮了。页头收着时正在读的那一行不跳。
  /// 切页签时新旧两个容器会同时在，`container` 不是现在跟着的那个就不管。
  func leadingSpaceChanged(by change: CGFloat, in container: NSScrollView? = nil) {
    guard change != 0, isFullyCollapsed, let scrollView, container == nil || container === scrollView else { return }
    hold()
    scrollContainer(to: max(0, scrollView.contentView.bounds.minY + change))
  }

  // MARK: 跳转

  /// 跳转时告诉页头：目标在开头就放出来，不在开头就收好，和正文同一段动画。
  /// 正文本来就不用滚的，页头不动。
  ///
  /// `isUpdatingView`：完整转写的跳转在文本视图的更新函数里做。那时通知界面会冲掉同一轮的其他更新
  /// （点发言人时昵称框拿不到光标），所以数先记下，下一拍再通知。
  func move(
    toStart: Bool, animation: Animation?, lasting duration: TimeInterval, isUpdatingView: Bool = false
  ) {
    guard toStart || value > 0 || scrollView == nil || reach > 0.5 else { return }
    hold(for: animation == nil ? Self.restoreWindow : duration + 0.1)
    guard isUpdatingView else { return withAnimation(animation) { set(toStart ? 0 : limit) } }
    value = toStart ? 0 : limit
    DispatchQueue.main.async { [weak self] in withAnimation(animation) { self?.publish() } }
  }

  /// 回到这一签读过的位置，返回容器该滚到哪。
  func move(toReading offset: CGFloat, animation: Animation?, lasting duration: TimeInterval) -> CGFloat {
    move(toStart: offset <= 0.5, animation: animation, lasting: duration)
    return offset + value
  }

  /// 这一签没有能带着页头滚的正文时，页头放出来。
  func expand() {
    guard value > 0 else { return }
    set(0)
  }
}

@MainActor
extension MeetingHeaderScroll? {
  /// 各签存的是读到的位置，滚动容器用的是容器位置。
  func containerOffset(_ reading: Binding<CGFloat>?) -> Binding<CGFloat>? {
    guard let header = self, let reading else { return reading }
    return Binding(
      get: { reading.wrappedValue + header.value },
      set: { reading.wrappedValue = max(0, $0 - header.value) })
  }

  /// 容器位置换成读到的位置。
  func readingOffset(_ container: CGFloat) -> CGFloat {
    max(0, container - (self?.value ?? 0))
  }

  var coveredHeight: CGFloat { self?.covered ?? 0 }
}

private struct MeetingHeaderScrollKey: EnvironmentKey {
  static let defaultValue: MeetingHeaderScroll? = nil
}

extension EnvironmentValues {
  /// 只给会后正文列。右栏和单独渲染的正文没有它，滚动照原样。
  var meetingHeaderScroll: MeetingHeaderScroll? {
    get { self[MeetingHeaderScrollKey.self] }
    set { self[MeetingHeaderScrollKey.self] = newValue }
  }
}

// MARK: - 放进正文的滚动容器

/// `ScrollView` 里的内容：前面空出页头能收起的高度，并把容器接到页头上。
struct MeetingHeaderScrollContent<Content: View>: View {
  @Environment(\.meetingHeaderScroll) private var header
  let content: Content

  init(@ViewBuilder content: () -> Content) { self.content = content() }

  var body: some View {
    if let header {
      ZStack(alignment: .topLeading) {
        VStack(alignment: .leading, spacing: .zero) {
          Color.clear.frame(height: header.limit)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { old, new in
              header.leadingSpaceChanged(by: new - old)
            }
          content
        }
        // 内容再短，页头收着的时候容器也滚得动，不然页头会自己弹出来。
        if header.isCollapsed {
          Color.clear.frame(width: 1)
            .containerRelativeFrame(.vertical) { height, _ in height + header.limit }
        }
      }
      .background(alignment: .top) { MeetingHeaderScrollLink(header: header) }
    } else {
      content
    }
  }
}

private struct MeetingHeaderScrollLink: NSViewRepresentable {
  let header: MeetingHeaderScroll

  func makeNSView(context: Context) -> LinkView { LinkView(header: header) }
  func updateNSView(_ view: LinkView, context: Context) {}
  static func dismantleNSView(_ view: LinkView, coordinator: ()) { view.unlink() }

  final class LinkView: NSView {
    private let header: MeetingHeaderScroll
    private weak var linked: NSScrollView?

    init(header: MeetingHeaderScroll) {
      self.header = header
      super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard window != nil, let scrollView = enclosingScrollView else { return unlink() }
      linked = scrollView
      header.attach(scrollView)
    }

    func unlink() {
      if let linked { header.detach(linked) }
      linked = nil
    }
  }
}

extension View {
  /// 叠在正文上面的条，跟着页头下沿走。
  func belowMeetingHeader() -> some View { modifier(BelowMeetingHeader()) }

  /// 自己没有接上页头的正文：整块让到页头下面，页头放出来。
  func clearOfMeetingHeader() -> some View { modifier(ClearOfMeetingHeader()) }

  /// 滚动条从展开的页头下面开始，不被盖住。
  func meetingHeaderScrollIndicators() -> some View { modifier(MeetingHeaderScrollIndicators()) }
}

extension View {
  /// 页头里收上去的那几样看不见了，键盘也不停在上面。正在改会名时不管它。
  func disabledWhenCollapsed(_ header: MeetingHeaderScroll, unless isEditing: Bool) -> some View {
    modifier(DisabledWhenCollapsed(header: header, isEditing: isEditing))
  }
}

private struct DisabledWhenCollapsed: ViewModifier {
  let header: MeetingHeaderScroll
  let isEditing: Bool

  func body(content: Content) -> some View { content.disabled(header.isPinned && !isEditing) }
}

private struct BelowMeetingHeader: ViewModifier {
  @Environment(\.meetingHeaderScroll) private var header

  func body(content: Content) -> some View {
    content.offset(y: header.map { $0.limit - $0.amount } ?? 0)
  }
}

private struct ClearOfMeetingHeader: ViewModifier {
  @Environment(\.meetingHeaderScroll) private var header

  func body(content: Content) -> some View {
    content
      .padding(.top, header.map { $0.limit - $0.amount } ?? 0)
      .onAppear { header?.expand() }
  }
}

private struct MeetingHeaderScrollIndicators: ViewModifier {
  @Environment(\.meetingHeaderScroll) private var header

  func body(content: Content) -> some View {
    content.contentMargins(.top, header?.limit ?? 0, for: .scrollIndicators)
  }
}

// MARK: - 页头和正文列的排法

/// 正文列里每一块是什么。排法见 `MeetingDetailLayout`。
enum MeetingDetailPart {
  case body
  /// 页头和条件行底下的纸面，挡住滚上来的正文。
  case backdrop
  /// 页头里能拖窗口的空白。
  case dragArea
  /// 分页下面钉着的提示、条件行和回听条。
  case rows
  case rule
  case title
  case details
  case tabs
  case trail
  case tools
  /// 下一步主动作，在 `actions` 左边。
  case nextStep
  /// 「复制本版纪要」和「⋯」。
  case actions
  case back
  /// 高度等于能收起的高度，只用来量。
  case gauge
}

private struct MeetingDetailPartKey: LayoutValueKey {
  static let defaultValue: MeetingDetailPart = .body
}

extension View {
  func meetingDetailPart(_ part: MeetingDetailPart) -> some View {
    layoutValue(key: MeetingDetailPartKey.self, value: part)
  }
}

private struct MeetingNextStepIdleKey: LayoutValueKey {
  static let defaultValue = false
}

extension View {
  /// `isIdle`：现在点不了。页头展开时照样画着（停用的样子和原因），收上去时跟着滚动淡掉，不占分页那一行。
  func meetingHeaderNextStep(_ header: MeetingHeaderScroll, isIdle: Bool) -> some View {
    modifier(MeetingHeaderNextStep(header: header, isIdle: isIdle))
      .layoutValue(key: MeetingNextStepIdleKey.self, value: isIdle)
  }
}

private struct MeetingHeaderNextStep: ViewModifier {
  let header: MeetingHeaderScroll
  let isIdle: Bool

  func body(content: Content) -> some View {
    let gone = isIdle ? MeetingHeaderMetrics.yielding(amount: header.amount, limit: header.limit) : 0
    content
      .opacity(1 - gone)
      .allowsHitTesting(gone < 1)
      .accessibilityHidden(gone >= 1)
      .runtimeAccessibilityIdentifier("meeting.next-step", probeLabel: gone >= 1 ? "hidden" : "shown")
  }
}

/// 只有它和分页的字逐帧读收起量，外面整页不跟着重算。
struct MeetingDetailFrame<Content: View>: View {
  @Environment(\.workspaceTopHeight) private var topHeight
  let header: MeetingHeaderScroll
  let content: Content

  init(header: MeetingHeaderScroll, @ViewBuilder content: () -> Content) {
    self.header = header
    self.content = content()
  }

  var body: some View {
    MeetingDetailLayout(amount: header.amount, topHeight: topHeight) {
      content
      Color.clear.allowsHitTesting(false).accessibilityHidden(true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { header.measured(limit: $0) }
        .meetingDetailPart(.gauge)
    }
  }
}

/// 三个页签。字跟着收起量往上挪一点，吸顶后和返回箭头同一中线。
struct MeetingHeaderTabs<Value: Hashable>: View {
  let header: MeetingHeaderScroll
  let tabs: [V1PageTabs<Value>.Tab]
  @Binding var selection: Value

  var body: some View {
    let left = header.limit > 0 ? 1 - min(1, header.amount / header.limit) : 1
    V1PageTabs(tabs: tabs, selection: $selection, labelDrop: MeetingHeaderMetrics.pinnedLift * left)
      .fixedSize(horizontal: true, vertical: false)
  }
}

/// 分页右端的工具放得下多少。越往后越省。
enum MeetingToolsFit {
  /// 图标加字，或只留字。
  case full
  /// 只留字，不画「发言人」：它的栏正开着，栏头有收起，填表时本来就点不了。
  case words
  case icons
  /// 图标收窄，「发言人」和看哪一版都不画。
  case tightIcons
  /// 有回程按钮的那几秒放不下，一样都不画。
  case none

  var isIconOnly: Bool { self == .icons || self == .tightIcons }
  var dropsOpenRail: Bool { self == .words || self == .tightIcons || self == .none }
}

/// 分页右端的工具。放不下先省图标，字不截；窄窗右边又开着一栏时先省「发言人」，再才只剩图标，
/// 不压住分页。有回程按钮的那几秒还放不下，先让给回程。没画出来的都收进「⋯」，见 `MeetingToolsOverflow`。
struct MeetingHeaderTools<Row: View>: View {
  let header: MeetingHeaderScroll
  let hasTrail: Bool
  let row: (MeetingToolsFit) -> Row

  var body: some View {
    ViewThatFits(in: .horizontal) {
      shown(.full, row(.full).labelStyle(.titleAndIcon))
      shown(.full, row(.full).labelStyle(.titleOnly))
      shown(.words, row(.words).labelStyle(.titleOnly))
      shown(.icons, row(.icons).labelStyle(.iconOnly))
      shown(.tightIcons, row(.tightIcons).labelStyle(.iconOnly))
      if hasTrail { shown(.none, Color.clear.frame(width: 0, height: 0)) }
    }
  }

  /// `ViewThatFits` 只让选中的那一个出现。
  private func shown(_ fit: MeetingToolsFit, _ content: some View) -> some View {
    content.fixedSize().onAppear { header.toolsShown(fit) }
  }
}

/// 「⋯」里补上分页那一行没画出来的。单独一个视图读放得下多少，换档时外面整页不跟着重算。
struct MeetingToolsOverflow<Items: View>: View {
  let header: MeetingHeaderScroll
  @ViewBuilder let items: (MeetingToolsFit) -> Items

  var body: some View { items(header.toolsFit) }
}

enum MeetingHeaderMetrics {
  /// 会名能用的宽低于这个数时，「复制本版纪要」先让。
  static let titleMinWidth: CGFloat = 440
  /// 正文列低于这个宽时，会名降到 18 号、最多三行；右边在填表时不出下一步。
  static let narrowBody: CGFloat = 560
  /// 吸顶后分页和右端工具往上挪这么多，和返回箭头同一中线。
  static let pinnedLift = (Tokens.V1.Size.barHeight - Tokens.V1.Size.tabRowHeight) / 2

  /// 分页那一行升到和右端按钮同高以前，工具要让完，点不了的下一步要淡完。0 是还没开始，1 是让完了。
  static func yielding(amount: CGFloat, limit: CGFloat) -> CGFloat {
    min(1, max(0, amount) / max(1, limit - Tokens.V1.Size.control))
  }
}

/// 会后正文列的排法。返回箭头和会名右端的按钮始终可用。会名、信息行、分页和它下面的条一起往上收，
/// 收到分页停在返回那一行为止。正文的位置和大小只跟窗口和条件行走，不跟收起量走。
///
/// 分页右端的工具收上来时要让到按钮左边，所以按钮和工具的宽在这里一起定。
private struct MeetingDetailLayout: Layout {
  var amount: CGFloat
  let topHeight: CGFloat

  var animatableData: CGFloat {
    get { amount }
    set { amount = newValue }
  }

  private typealias Size = Tokens.V1.Size
  private typealias Space = Tokens.V1.Space

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    proposal.replacingUnspecifiedDimensions()
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    func part(_ part: MeetingDetailPart) -> LayoutSubview? {
      subviews.first { $0[MeetingDetailPartKey.self] == part }
    }
    func size(_ part: LayoutSubview?, width: CGFloat? = nil) -> CGSize {
      part?.sizeThatFits(ProposedViewSize(width: width, height: nil)) ?? .zero
    }
    func place(_ part: LayoutSubview?, x: CGFloat, y: CGFloat, width: CGFloat?, height: CGFloat? = nil) {
      part?.place(
        at: CGPoint(x: bounds.minX + x, y: bounds.minY + y), proposal: ProposedViewSize(width: width, height: height))
    }

    let trailing = bounds.width - Space.md
    let tabs = part(.tabs)
    let trail = part(.trail)
    let tools = part(.tools)
    let actions = part(.actions)
    let tabsEnd = Size.pagePad + size(tabs).width
    let trailWidth = size(trail).width
    let trailSpace = trailWidth > 0 ? trailWidth + Space.xs : 0

    // 下一步点不了时，吸顶那一行没有它。
    let nextStep = part(.nextStep)
    let nextWidth = size(nextStep).width
    let nextSpace = nextWidth > 0 ? nextWidth + Space.xs : 0
    let pinnedNextSpace = nextStep?[MeetingNextStepIdleKey.self] == true ? 0 : nextSpace

    // 会名和吸顶后的分页行都要放得下，不然「复制本版纪要」先让。展开和吸顶时按钮保持同宽。
    let actionsRoom = min(
      trailing - Size.pagePad - Space.lg - MeetingHeaderMetrics.titleMinWidth - nextSpace,
      trailing - tabsEnd - size(tools).width - Space.xs - pinnedNextSpace)
    let actionsSize = size(actions, width: max(0, actionsRoom))

    let title = part(.title)
    let details = part(.details)
    let titleWidth = max(0, trailing - Size.pagePad - Space.lg - actionsSize.width - nextSpace)
    let detailsWidth = max(0, trailing - Size.pagePad)
    let titleHeight = size(title, width: titleWidth).height
    let titleTop = topHeight == Size.barHeight ? Space.sm : Space.md
    let detailsTop = titleTop + titleHeight + Space.s2xs
    let expanded = detailsTop + size(details, width: detailsWidth).height + Space.xs + Size.tabRowHeight
    let limit = expanded - Size.barHeight
    let collapsed = min(max(0, amount), limit)
    let progress = limit > 0 ? collapsed / limit : 0
    let bottom = expanded - collapsed
    // 不改变正文滚动坐标。展开时返回与首行内容对齐，折起后与固定页签对齐。
    let controlsCenter = (topHeight - (topHeight - Size.barHeight) * progress) / 2

    let rows = part(.rows)
    let rowsHeight = size(rows, width: bounds.width).height
    let bodyTop = Size.barHeight + rowsHeight
    place(part(.body), x: 0, y: bodyTop, width: bounds.width, height: max(0, bounds.height - bodyTop))
    place(part(.backdrop), x: 0, y: -collapsed, width: bounds.width, height: expanded + rowsHeight)
    place(part(.dragArea), x: 0, y: -collapsed, width: bounds.width, height: expanded)
    place(rows, x: 0, y: bottom, width: bounds.width)
    place(part(.gauge), x: 0, y: 0, width: 1, height: limit)

    place(title, x: Size.pagePad, y: titleTop - collapsed, width: titleWidth)
    place(details, x: Size.pagePad, y: detailsTop - collapsed, width: detailsWidth)
    actions?.place(
      at: CGPoint(x: bounds.minX + trailing, y: bounds.minY + controlsCenter), anchor: .trailing,
      proposal: ProposedViewSize(width: actionsSize.width, height: nil))
    nextStep?.place(
      at: CGPoint(x: bounds.minX + trailing - actionsSize.width - Space.xs, y: bounds.minY + controlsCenter),
      anchor: .trailing, proposal: .unspecified)
    place(part(.back), x: 0, y: controlsCenter - Size.barHeight / 2, width: Size.pagePad, height: Size.barHeight)
    place(part(.rule), x: 0, y: bottom - Size.controlRuleWidth, width: bounds.width, height: Size.controlRuleWidth)
    place(tabs, x: Size.pagePad, y: bottom - Size.barHeight, width: nil, height: Size.barHeight)

    // 工具升到和按钮同高以前先让开。
    let shift =
      MeetingHeaderMetrics.yielding(amount: collapsed, limit: limit)
      * (actionsSize.width + Space.xs + pinnedNextSpace)
    let toolsEnd = trailing - shift
    let toolsRoom = max(0, toolsEnd - tabsEnd - trailSpace)
    let toolsWidth = size(tools, width: toolsRoom).width
    let centre = bottom - Size.tabRowHeight / 2 - MeetingHeaderMetrics.pinnedLift * progress
    tools?.place(
      at: CGPoint(x: bounds.minX + toolsEnd, y: bounds.minY + centre), anchor: .trailing,
      proposal: ProposedViewSize(width: toolsRoom, height: nil))
    trail?.place(
      at: CGPoint(x: bounds.minX + toolsEnd - (toolsWidth > 0 ? toolsWidth + Space.xs : 0), y: bounds.minY + centre),
      anchor: .trailing, proposal: .unspecified)
  }
}
