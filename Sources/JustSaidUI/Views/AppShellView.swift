import SwiftUI

/// 侧栏只调整工作区的可用宽度。窄窗临时展开时，正文保留原尺寸与滚动位置。
struct WorkspaceRailLayout {
  var width: CGFloat = Tokens.V1.Size.railWidth
  var dismissPreview: @MainActor () -> Void = {}
  var expanded: Bool { width > Tokens.V1.Size.railWidth }
  var itemWidth: CGFloat {
    expanded ? width - Tokens.V1.Space.sm * 2 : Tokens.V1.Size.railItem.width
  }
  var iconSize: CGFloat {
    expanded ? Tokens.V1.Size.railLabelIcon : Tokens.V1.Size.railCompactIcon
  }
  var itemHeight: CGFloat {
    expanded ? Tokens.V1.Size.railExpandedRow : Tokens.V1.Size.railItem.height
  }
}

private enum WorkspaceRailKey: EnvironmentKey {
  static var defaultValue: WorkspaceRailLayout { WorkspaceRailLayout() }
}

private enum RailToggleInsetKey: EnvironmentKey {
  static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
  var railToggleInset: CGFloat {
    get { self[RailToggleInsetKey.self] }
    set { self[RailToggleInsetKey.self] = newValue }
  }

  var workspaceRail: WorkspaceRailLayout {
    get { self[WorkspaceRailKey.self] }
    set { self[WorkspaceRailKey.self] = newValue }
  }
}

extension View {
  /// 只有窗口顶边的第一行需要给侧栏开关留位，独立页面与其余正文沿用自己的页边。
  func reservingRailToggle(_ enabled: Bool = true) -> some View {
    modifier(RailToggleInset(enabled: enabled))
  }
}

private struct RailToggleInset: ViewModifier {
  @Environment(\.railToggleInset) private var inset

  let enabled: Bool

  func body(content: Content) -> some View {
    content.padding(.leading, enabled ? inset : 0)
  }
}

struct AppShellView<Rail: View, Content: View>: View {
  @ViewBuilder let rail: () -> Rail
  @ViewBuilder let content: () -> Content
  @AppStorage("justsaid.rail.expanded") private var prefersExpanded = true
  @FocusState private var previewHasFocus: Bool
  @State private var previewing = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
        dismissPreview: { previewing = false })
      // 窄窗预览只覆盖正文，不能改变它的顶栏位置。
      let inlineWidth = narrow ? Tokens.V1.Size.railWidth : layout.width
      let toggleInset = inlineWidth == Tokens.V1.Size.railWidth ? Tokens.V1.Size.control : 0
      HStack(spacing: 0) {
        rail()
          .environment(\.workspaceRail, layout)
          .padding(.top, Tokens.V1.Size.barHeight + Tokens.V1.Space.lg)
          .frame(width: layout.width)
          .frame(maxHeight: .infinity)
          .background(expanded ? Tokens.V1.Color.rail : Tokens.V1.Color.paper)
          .overlay(alignment: .trailing) {
            if !expanded {
              Rectangle().fill(Tokens.V1.Color.rule)
                .frame(width: Tokens.V1.Size.controlRuleWidth)
                .padding(.top, Tokens.V1.Size.barHeight)
            }
          }
          .runtimeAccessibilityIdentifier("app.rail")
          .runtimeAccessibilityIdentifier("cockpit.rail")
          .frame(width: inlineWidth, alignment: .leading)
          .zIndex(1)

        content()
          .environment(\.railToggleInset, toggleInset)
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
              .onAppear { previewHasFocus = true }
              .onExitCommand { previewing = false }
              .keyboardShortcut(.cancelAction)
              .accessibilityHidden(true)
            }
          }
      }
      .overlay(alignment: .topLeading) {
        // 展开时品牌占据系统按钮与开关之间的空间。收起时，页名接到开关右侧。
        let fullBrand = expanded && layout.width == Tokens.V1.Size.railExpandedMax
        let compactBrand = layout.width == Tokens.V1.Size.railExpandedMin
        HStack(spacing: Tokens.V1.Space.s2xs) {
          if expanded {
            brand
              .frame(maxWidth: .infinity, alignment: .leading)
              .transition(
                reduceMotion ? .identity : .asymmetric(
                  insertion: .opacity.animation(.easeOut(duration: Tokens.V1.Motion.fast)),
                  removal: .identity))
          }
          toggle(expanded: expanded, narrow: narrow)
        }
        .padding(.leading, Tokens.V1.Size.railWidth + (fullBrand ? Tokens.V1.Space.md : Tokens.V1.Space.xs))
        .padding(.trailing, compactBrand ? Tokens.V1.Space.s2xs : Tokens.V1.Space.xs)
        .frame(width: expanded ? layout.width : nil, height: Tokens.V1.Size.barHeight, alignment: .leading)
      }
      .onChange(of: narrow) { _, _ in previewing = false }
    }
    .background(Tokens.V1.Color.paper)
    // 系统控制、品牌与页面顶栏共享窗口的第一行。
    .ignoresSafeArea(.container, edges: .top)
    .runtimeAccessibilityIdentifier("app.shell")
  }

  private var brand: some View {
    let side = Tokens.V1.Size.railMark
    let mark = BrandMark()
      .scaleEffect(side / Tokens.V1.Size.railBrand)
      .frame(width: side, height: side)
    let name = Text("JustSaid").font(Tokens.V1.Text.strong.font).fixedSize()
    return ViewThatFits(in: .horizontal) {
      HStack(spacing: Tokens.V1.Space.s2xs) { mark; name }
        .fixedSize()
      name
      mark
    }
    .foregroundStyle(Tokens.V1.Color.ink)
    .help("JustSaid  \(ProviderSettingsView.buildLabel)")
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("JustSaid,版本 \(ProviderSettingsView.buildLabel)")
    .runtimeAccessibilityIdentifier("app.rail.brand")
  }

  private func toggle(expanded: Bool, narrow: Bool) -> some View {
    let title = expanded ? "收起侧栏" : "展开侧栏"
    return Button {
      if narrow {
        previewing.toggle()
      } else {
        prefersExpanded.toggle()
      }
    } label: {
      Image(systemName: "sidebar.left")
        .font(.system(size: Tokens.V1.Size.railLabelIcon))
        .foregroundStyle(Tokens.V1.Color.ink3)
    }
    .buttonStyle(.v1Icon)
    .help(title)
    .accessibilityLabel(title)
    .runtimeAccessibilityIdentifier("app.rail.toggle")
  }
}
