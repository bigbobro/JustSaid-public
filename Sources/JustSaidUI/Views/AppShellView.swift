import SwiftUI

/// 侧栏只调整工作区的可用宽度。窄窗临时展开时，正文保留原尺寸与滚动位置。
struct WorkspaceRailLayout {
  var width: CGFloat = Tokens.V1.Size.railWidth
  var height: CGFloat = .infinity
  /// 收起盖在页面上的侧栏，不改偏好。选页、进会议都先调它。
  var dismissPreview: @MainActor () -> Void = {}
  /// 轨底的侧栏开关和「显示」菜单走的是这一个，不经过 `dismissPreview`。
  var toggle: @MainActor () -> Void = {}
  var expanded: Bool { width > Tokens.V1.Size.railWidth }
  /// 图标格的左缘：收起时格子在轨里居中，展开时留在原处。
  var itemInset: CGFloat { (Tokens.V1.Size.railWidth - Tokens.V1.Size.railItem.width) / 2 }
  /// 最窄的三档（148、152、156）右边距收到 12，「收起侧栏」四个字才放得下。
  private var trailingInset: CGFloat {
    width < Tokens.V1.Size.railExpandedMin + Tokens.V1.Space.sm ? Tokens.V1.Space.sm : itemInset
  }
  var itemWidth: CGFloat {
    expanded ? width - itemInset - trailingInset : Tokens.V1.Size.railItem.width
  }
}

private enum WorkspaceRailKey: EnvironmentKey {
  static var defaultValue: WorkspaceRailLayout { WorkspaceRailLayout() }
}

extension EnvironmentValues {
  var workspaceRail: WorkspaceRailLayout {
    get { self[WorkspaceRailKey.self] }
    set { self[WorkspaceRailKey.self] = newValue }
  }
}

struct AppShellView<Rail: View, Content: View>: View {
  /// 「显示」菜单的一次开合请求；处理完在这里清掉。
  var toggleRequest: Binding<Bool> = .constant(false)
  /// 侧栏此刻画成展开还是收起，菜单按它换字；外壳不在窗口里时报 nil。
  var onExpandedChange: (Bool?) -> Void = { _ in }
  @ViewBuilder let rail: () -> Rail
  @ViewBuilder let content: () -> Content
  @AppStorage("justsaid.rail.expanded") private var prefersExpanded = false
  @FocusState private var previewHasFocus: Bool
  @State private var previewing = false

  var body: some View {
    GeometryReader { proxy in
      let available = proxy.size.width - Tokens.Layout.cockpitMinWidth
      let narrow = available < Tokens.V1.Size.railExpandedMin
      let expanded = narrow ? previewing : prefersExpanded
      // 侧栏和正文的分界对齐 4 点刻度。收窄时可占宽度向下取整，保证工作区下限。
      let grid = Tokens.V1.Space.s2xs
      let preferred = (proxy.size.width * Tokens.V1.Size.railExpandedShare / grid).rounded() * grid
      let budget = (available / grid).rounded(.down) * grid
      let width = max(
        Tokens.V1.Size.railExpandedMin, min(budget, Tokens.V1.Size.railExpandedMax, preferred))
      let layout = WorkspaceRailLayout(
        width: expanded ? (narrow ? Tokens.V1.Size.railExpandedMax : width) : Tokens.V1.Size.railWidth,
        height: proxy.size.height, dismissPreview: { previewing = false },
        toggle: { if narrow { previewing.toggle() } else { prefersExpanded.toggle() } })
      HStack(spacing: 0) {
        rail()
          .environment(\.workspaceRail, layout)
          .frame(width: layout.width)
          .frame(maxHeight: .infinity)
          // 同 `surfaceBackground`。窄窗里侧栏盖在遮罩上时才接收点击，不然点侧栏的空白会落到遮罩，把自己收起来。
          .background { Tokens.V1.Color.wing.allowsHitTesting(narrow && previewing) }
          .runtimeAccessibilityIdentifier("app.rail")
          .runtimeAccessibilityIdentifier("cockpit.rail")
          // 窄窗里展开的侧栏只盖住正文，不能改变正文的位置。
          .frame(width: narrow ? Tokens.V1.Size.railWidth : layout.width, alignment: .leading)
          .zIndex(1)

        content()
          .environment(\.isCoveredByRail, narrow && previewing)
          .accessibilityHidden(true, isEnabled: narrow && previewing)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .overlay {
            if narrow && previewing {
              Button { previewing = false } label: {
                Tokens.V1.Color.scrim.contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .focusable()
              .focusEffectDisabled()
              .focused($previewHasFocus)
              .focusedOnAppear($previewHasFocus)
              .onExitCommand { previewing = false }
              .keyboardShortcut(.cancelAction)
              .accessibilityHidden(true)
            }
          }
      }
      .environment(
        \.workspaceTopHeight,
        proxy.size.height <= Tokens.V1.Size.shortWindowHeight
          ? Tokens.V1.Size.barHeight : Tokens.V1.Size.topRegularHeight)
      .onChange(of: narrow) { _, _ in previewing = false }
      // 关掉主窗再打开时也要重新回报，所以不靠 onChange 的首次触发。
      .onAppear { onExpandedChange(expanded) }
      .onChange(of: expanded) { _, expanded in onExpandedChange(expanded) }
      .onChange(of: toggleRequest.wrappedValue) { _, requested in
        guard requested else { return }
        toggleRequest.wrappedValue = false
        layout.toggle()
      }
    }
    .surfaceBackground(Tokens.V1.Color.paper)
    // 系统窗口按钮落在轨顶，页面内容顶到窗口顶。
    .ignoresSafeArea(.container, edges: .top)
    .onDisappear { onExpandedChange(nil) }
    .runtimeAccessibilityIdentifier("app.shell")
  }
}
