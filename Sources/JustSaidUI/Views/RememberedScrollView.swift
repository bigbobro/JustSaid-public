import AppKit
import JustSaidCore
import SwiftUI

/// 滚轮事件只更新这个非观察对象；不得把每一帧都升级成 SwiftUI 状态发布。
private final class ScrollOffsetTracker {
  var latestOffset: CGFloat?
}

/// 页签互斥切走会销毁 ScrollView;把 contentOffset.y 写回调用方,回来时按点还原。
/// 精度就是 SwiftUI `ScrollPosition.scrollTo(y:)` 能稳定做到的程度:内容高度没变时
/// 对齐到点,字号/窗宽变了只是近似落点。
struct RememberedScrollOffsetModifier: ViewModifier {
  @Binding var offset: CGFloat
  var restoresOnAppear: Bool
  var versionedDocument: Bool
  /// 页面自己也要按 id 跳(「这场会」目录)时传进来,两边共用一个滚动位置。
  var sharedPosition: Binding<ScrollPosition>?

  @State private var ownPosition = ScrollPosition()

  private var position: Binding<ScrollPosition> { sharedPosition ?? $ownPosition }
  @State private var isTracking = false
  @State private var tracker = ScrollOffsetTracker()

  func body(content: Content) -> some View {
    content
      .scrollPosition(position)
      .onScrollGeometryChange(for: Bool.self) { geometry in
        versionedDocument && geometry.containerSize.height > 0
          && geometry.contentSize.height > geometry.containerSize.height
      } action: { _, scrollable in
        // 历史正文刚挂载时还没有可滚范围，在此之前恢复会被夹回顶端。
        if scrollable, offset > 0.5, tracker.latestOffset == nil {
          position.wrappedValue.scrollTo(y: offset)
        }
      }
      .onScrollGeometryChange(for: CGFloat.self) { geometry in
        geometry.contentOffset.y
      } action: { _, y in
        guard isTracking else { return }
        tracker.latestOffset = y
      }
      .onScrollPhaseChange { _, phase in
        guard
          isTracking,
          phase == .idle,
          let latestOffset = tracker.latestOffset,
          abs(offset - latestOffset) > 0.5
        else {
          return
        }
        // `offset` 来自 AppCoordinator 的 @Published；只在滚动停下时提交一次。
        // 逐帧提交会让整个主窗边滚边重算，并与文字选择布局形成反馈循环。
        offset = latestOffset
        HangSentinel.shared.note("scroll-commit:\(Int(latestOffset))")
      }
      .onAppear {
        tracker.latestOffset = nil
        if restoresOnAppear, offset > 0.5 {
          position.wrappedValue.scrollTo(y: offset)
        }
        Task { @MainActor in
          await Task.yield()
          isTracking = true
        }
      }
      .onDisappear {
        if versionedDocument, let latest = tracker.latestOffset { offset = latest }
        isTracking = false
        tracker.latestOffset = nil
      }
  }
}

extension View {
  @ViewBuilder
  func rememberedScrollOffset(
    _ offset: Binding<CGFloat>?,
    restoresOnAppear: Bool = true,
    position: Binding<ScrollPosition>? = nil,
    versionedDocument: Bool = false
  ) -> some View {
    if let offset {
      modifier(
        RememberedScrollOffsetModifier(
          offset: offset, restoresOnAppear: restoresOnAppear, versionedDocument: versionedDocument,
          sharedPosition: position)
      )
    } else if let position {
      scrollPosition(position)
    } else {
      self
    }
  }
}

/// 普通 ID 是要完整露出的会议，滚到最上面；手动滚动记的是物理顶行，恢复时不能再让出一行。
/// 上下键换选中用 `revealPrefix`：看得见就不滚，露不全才滚到刚好露全。
enum LibraryListAnchor {
  static let sectionPrefix = "@section:"
  static let viewportPrefix = "@viewport:"
  static let revealPrefix = "@reveal:"

  static func prefix(_ anchor: String) -> String? {
    [sectionPrefix, viewportPrefix, revealPrefix].first(where: anchor.hasPrefix)
  }

  static func meetingID(_ anchor: String) -> String {
    guard let prefix = prefix(anchor) else { return anchor }
    return String(anchor.dropFirst(prefix.count))
  }
}

/// List 不消费 ScrollView 的 scrollPosition / onScrollPhaseChange。
/// 用它实际的 NSTableView 行位置保留锚点，只在手势结束或卸载时回写。
struct RememberedListScrollPositionModifier<Header: View>: ViewModifier {
  @State private var pinned: PinnedGroup?
  private let header: (Int) -> Header
  @Binding var retainedID: String?
  let rowIDs: [String?]
  let grouping: LibraryGrouping

  init(
    _ retainedID: Binding<String?>, rowIDs: [String?], grouping: LibraryGrouping,
    @ViewBuilder header: @escaping (Int) -> Header
  ) {
    self.grouping = grouping
    self.header = header
    _retainedID = retainedID
    self.rowIDs = rowIDs
  }

  func body(content: Content) -> some View {
    content
      .background {
        ListScrollAnchorBridge(
          pinned: $pinned, retainedID: $retainedID, rowIDs: rowIDs, grouping: grouping)
          .allowsHitTesting(false)
      }
      .overlay(alignment: .top) {
        if let pinned, pinned.grouping == grouping {
          header(pinned.index)
            .padding(.horizontal, Tokens.V1.Space.xs)
            .frame(height: Tokens.V1.Size.libraryRow)
            .background(Tokens.V1.Color.paper)
            .overlay { PinnedGroupInput(scroll: pinned.scroll) }
            .offset(y: pinned.offset)
            .accessibilityHidden(true)
        }
      }
      .clipped()
  }
}

/// 吸顶条是列表的兄弟视图，滚轮沿默认响应链到不了列表。点击在此消化。
private struct PinnedGroupInput: NSViewRepresentable {
  weak var scroll: NSScrollView?

  final class Surface: NSView {
    weak var scroll: NSScrollView?

    override func scrollWheel(with event: NSEvent) {
      scroll?.scrollWheel(with: event)
    }

    override func mouseDown(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
  }

  func makeNSView(context: Context) -> Surface { Surface() }

  func updateNSView(_ view: Surface, context: Context) {
    view.scroll = scroll
  }
}

private struct PinnedGroup: Equatable {
  weak var scroll: NSScrollView?
  let grouping: LibraryGrouping
  let index: Int
  let offset: CGFloat
}

private struct ListScrollAnchorBridge: NSViewRepresentable {
  @Binding var pinned: PinnedGroup?
  @Binding var retainedID: String?
  let rowIDs: [String?]
  let grouping: LibraryGrouping

  func makeNSView(context: Context) -> ListScrollAnchorView {
    let view = ListScrollAnchorView()
    view.setAccessibilityElement(false)
    return view
  }

  func updateNSView(_ view: ListScrollAnchorView, context: Context) {
    view.pinned = $pinned
    view.configure(rowIDs: rowIDs, grouping: grouping, retainedID: $retainedID)
  }

  static func dismantleNSView(_ view: ListScrollAnchorView, coordinator: ()) {
    view.detach()
  }
}

@MainActor
private final class ListScrollAnchorView: NSView {
  var pinned: Binding<PinnedGroup?>?
  private var grouping: LibraryGrouping = .none
  private var groupIndices: [Int] = []
  private var lastPinned: PinnedGroup?
  private weak var table: NSTableView?
  private weak var scroll: NSScrollView?
  private var rowIDs: [String?] = []
  private var retainedID: Binding<String?>?
  private var requestedID: String?
  private var latestID: String?
  private var hasTrackedPosition = false
  private var needsRestore = true
  private var isLiveScrolling = false
  private var idleCommit: DispatchWorkItem?
  private var tabMonitor: Any?

  func configure(rowIDs: [String?], grouping: LibraryGrouping, retainedID: Binding<String?>) {
    let rowsChanged = self.grouping != grouping || self.rowIDs != rowIDs
    self.grouping = grouping
    if rowsChanged || requestedID != retainedID.wrappedValue {
      needsRestore = true
    }
    // 只在首次挂载或行未变时当场恢复：原地改动列表（同行数重排）时表格还没重载，
    // 当场按旧几何定位会错，交给下一轮主队列在重载之后恢复（#161 评审 S）。
    let restoresInThisUpdate = self.rowIDs.isEmpty || !rowsChanged
    if rowsChanged {
      // nil 是普通组头行。仅在行序变化时建索引，滚动时直接按表格行号取组。
      var group = -1
      groupIndices = !rowIDs.isEmpty && rowIDs[0] == nil ? rowIDs.map { id in
        if id == nil { group += 1 }
        return group
      } : []
    }
    self.rowIDs = rowIDs
    self.retainedID = retainedID
    requestedID = retainedID.wrappedValue
    // 先在这次 SwiftUI 更新里当场恢复:从别的页回到会议库时,表格此刻已装好缓存的行,
    // 与列表首帧同一个事务提交。只靠下面的下一轮主队列恢复,带行的列表会先在 y=0
    // 上屏一帧再跳回原处(owner 2026-09-30,build 1162)。表格还没就绪时这里什么都不做,
    // 仍由下一轮补上。
    if restoresInThisUpdate { attachAndRestore() }
    DispatchQueue.main.async { [weak self] in self?.attachAndRestore() }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    stopWatchingTab()
    if window != nil {
      DispatchQueue.main.async { [weak self] in self?.attachAndRestore() }
      // 整张列表已经是一站（`focusedPane`），里面的系统表格又是一站，每圈连停两次、画面不变。
      // 表格不能干脆不接焦点：点一行以后，上下键靠它。
      tabMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
        self?.window?.passesTab(event) { $0 === self?.table }
        return event
      }
    }
  }

  private func stopWatchingTab() {
    if let tabMonitor { NSEvent.removeMonitor(tabMonitor) }
    tabMonitor = nil
  }

  private func attachAndRestore() {
    guard window != nil else { return }
    if table == nil {
      func findTable(in view: NSView) -> NSTableView? {
        if let table = view as? NSTableView { return table }
        for child in view.subviews {
          if let table = findTable(in: child) { return table }
        }
        return nil
      }
      var ancestor = superview
      while let view = ancestor {
        if let found = findTable(in: view), let scroll = found.enclosingScrollView {
          table = found
          self.scroll = scroll
          // macOS 的 List 会忽略滚动内容的底边距，直接给底下的表格留出回执高度。
          scroll.automaticallyAdjustsContentInsets = false
          scroll.contentInsets.bottom = V1ReceiptMetrics.listBottomRoom
          let center = NotificationCenter.default
          scroll.contentView.postsBoundsChangedNotifications = true
          center.addObserver(
            self, selector: #selector(boundsChanged),
            name: NSView.boundsDidChangeNotification, object: scroll.contentView)
          center.addObserver(
            self, selector: #selector(scrollStarted),
            name: NSScrollView.willStartLiveScrollNotification, object: scroll)
          center.addObserver(
            self, selector: #selector(scrollEnded),
            name: NSScrollView.didEndLiveScrollNotification, object: scroll)
          break
        }
        ancestor = view.superview
      }
    }
    guard needsRestore, let table, let scroll, table.numberOfRows == rowIDs.count else { return }
    needsRestore = false
    if let requestedID,
      let meetingRow = rowIDs.firstIndex(where: { $0 == LibraryListAnchor.meetingID(requestedID) })
    {
      let row =
        requestedID.hasPrefix(LibraryListAnchor.sectionPrefix)
        ? rowIDs[...meetingRow].lastIndex(where: { $0 == nil }) ?? meetingRow : meetingRow
      let rect = table.convert(table.rect(ofRow: row), to: scroll.documentView)
      let reveals = requestedID.hasPrefix(LibraryListAnchor.revealPrefix)
      let showTarget = grouping != .none && (reveals || LibraryListAnchor.prefix(requestedID) == nil)
      let top = rect.minY - (showTarget ? Tokens.V1.Size.libraryRow : 0)
      let visible = scroll.contentView.bounds
      // 回执的留白可以手动滚出来。会议行全放得下时，定位到末行也不应把开头推出去。
      let lastRow = table.convert(table.rect(ofRow: table.numberOfRows - 1), to: scroll.documentView)
      let target = !reveals || top < visible.minY ? top : max(visible.minY, rect.maxY - visible.height)
      let isThere = scrollList(to: lastRow.maxY <= visible.height ? 0 : target)
      // 到了就换回视口锚点，没滚也换：留着这一场，下次再选到它不当成新的请求，行一变又会照它再定位一次，
      // 把插到前面的行推出顶上。列表太短到不了的先留着，取消筛选后还回得去。
      if isThere { scheduleIdleCommit() }
    }
    trackPosition()
  }

  /// 只滚到列表自己滚得到的地方，返回到没到 `y`。`scroll(to:)` 不管这个，列表短时会把前几场顶到上面，下面空一片。
  private func scrollList(to y: CGFloat) -> Bool {
    guard let scroll else { return false }
    let clip = scroll.contentView
    let target = clip.constrainBoundsRect(NSRect(origin: NSPoint(x: 0, y: y), size: clip.bounds.size)).origin
    if target != clip.bounds.origin {
      clip.scroll(to: target)
      scroll.reflectScrolledClipView(clip)
    }
    return abs(target.y - y) < 1
  }

  // 这三个通知用 selector 注册、不带 queue,在发送方线程同步送达，没有写明一定在主线程。
  // @objc 入口不隔离(否则 Swift 6 在 thunk 里插主线程检查),再交给主 actor;在主线程时同步执行，时序不变。
  @objc private nonisolated func boundsChanged() {
    MainActorDelivery.run { [weak self] in self?.handleBoundsChanged() }
  }

  @objc private nonisolated func scrollStarted() {
    MainActorDelivery.run { [weak self] in self?.handleScrollStarted() }
  }

  @objc private nonisolated func scrollEnded() {
    MainActorDelivery.run { [weak self] in self?.handleScrollEnded() }
  }

  private func handleBoundsChanged() {
    guard !needsRestore else { return }
    trackPosition()
    // 非触控板路径（滚动条、程序性滚动）没有 live-scroll 阶段，静止后同样提交。
    if !isLiveScrolling { scheduleIdleCommit() }
  }

  private func scheduleIdleCommit() {
    idleCommit?.cancel()
    let work = DispatchWorkItem { [weak self] in self?.commitPosition() }
    idleCommit = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
  }

  private func handleScrollStarted() {
    isLiveScrolling = true
    idleCommit?.cancel()
  }

  private func handleScrollEnded() {
    isLiveScrolling = false
    idleCommit?.cancel()
    trackPosition()
    commitPosition()
  }

  private func trackPosition() {
    guard let table, let scroll, table.numberOfRows == rowIDs.count else { return }
    let visible = table.convert(scroll.contentView.bounds, from: scroll.contentView)
    let row = table.row(at: NSPoint(x: visible.midX, y: visible.minY + 1))
    guard row >= 0, row < rowIDs.count else { return }
    updatePinnedGroup(row: row, visible: visible, table: table)
    hasTrackedPosition = true
    // Top means no restoration scroll on the next mount, so the first section title stays visible.
    if scroll.contentView.bounds.minY <= 0 {
      latestID = nil
    } else if let id = rowIDs[row] {
      latestID = grouping == .none ? id : LibraryListAnchor.viewportPrefix + id
    } else {
      latestID = rowIDs[row...].compactMap { $0 }.first.map { LibraryListAnchor.sectionPrefix + $0 }
    }
  }

  private func updatePinnedGroup(row: Int, visible: NSRect, table: NSTableView) {
    var next: PinnedGroup?
    if groupIndices.indices.contains(row),
      rowIDs[row] != nil || visible.minY > table.rect(ofRow: row).minY
    {
      // 下一组的普通行从下方推走吸顶层；原组头恰在顶端时只显示原行。
      var offset: CGFloat = 0
      if row + 1 < rowIDs.count, rowIDs[row + 1] == nil {
        offset = min(0, table.rect(ofRow: row + 1).minY - visible.minY - Tokens.V1.Size.libraryRow)
      }
      next = PinnedGroup(scroll: scroll, grouping: grouping, index: groupIndices[row], offset: offset)
    }
    guard next != lastPinned else { return }
    lastPinned = next
    // 恢复锚点也会在 updateNSView 内同步触发，避开当前 SwiftUI 更新。
    DispatchQueue.main.async { [weak self] in
      guard let self, self.lastPinned == next else { return }
      self.pinned?.wrappedValue = next
    }
  }

  private func commitPosition() {
    guard !isLiveScrolling, !needsRestore, hasTrackedPosition, let retainedID,
      retainedID.wrappedValue != latestID
    else { return }
    requestedID = latestID
    retainedID.wrappedValue = latestID
  }

  func detach() {
    stopWatchingTab()
    isLiveScrolling = false
    idleCommit?.cancel()
    commitPosition()
    NotificationCenter.default.removeObserver(self)
    table = nil
    scroll = nil
  }
}
