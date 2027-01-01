import SwiftUI

/// 页面级分页：换整页正文时用，用标签字号加下划线，压在一条通栏细线上。细线和右端的工具由所在的页给。
/// 栏内切换和取值用 `V1SegmentedPicker`。
///
/// 第一格的字和所在列的左缘对齐，点击区向左多伸 `tab-pad-x`。
struct V1PageTabs<Value: Hashable>: View {
  struct Tab {
    let value: Value
    let title: String
    /// 悬停提示。空分页在这里写原因。
    var help: String?
    /// 空分页字更灰，仍可点。
    var isEmpty = false
    /// 有事要处理时字的右上叠一个点，这里写给读屏的说明。
    var attention: String?
    /// ⌘ 加这个键。
    var shortcut: KeyEquivalent?
    var accessibilityHint: String?
    var identifier: String?
    /// 验证探针读的状态，如 "empty"。
    var probeLabel: String?
    var waveMeetingID: UUID?
  }

  let tabs: [Tab]
  @Binding var selection: Value
  /// 整行按顶带高 `bar-h` 占位，下沿就是那条细线。在页头里字按 `tab-row-h` 居中，比整行的中线低一点；
  /// 往上收时页头把它减到 0，吸顶后和顶带同一中线。设置页可用负值把字移到工作区首行中线。
  var labelDrop: CGFloat = 0

  var body: some View {
    HStack(spacing: 0) {
      ForEach(tabs, id: \.value) { tab in button(tab) }
        .fixedSize(horizontal: true, vertical: false)
      Spacer(minLength: Tokens.V1.Space.sm)
    }
    .padding(.leading, -Tokens.V1.Size.tabPadX)
    .frame(height: Tokens.V1.Size.barHeight)
  }

  @ViewBuilder private func button(_ tab: Tab) -> some View {
    let selected = tab.value == selection
    let button = Button {
      selection = tab.value
    } label: {
      // 按加粗后的字宽占位，切换时后面的分页不挪。
      label(tab.title, weight: .semibold)
        .hidden()
        .overlay {
          label(tab.title, weight: selected ? .semibold : .regular)
            .foregroundStyle(
              selected
                ? Tokens.V1.Color.accent : (tab.isEmpty ? Tokens.V1.Color.tabEmpty : Tokens.V1.Color.ink2))
        }
        .overlay(alignment: .topTrailing) {
          if tab.attention != nil {
            Circle().fill(Tokens.V1.Color.warn)
              .frame(width: Tokens.V1.Radius.sm, height: Tokens.V1.Radius.sm)
              .offset(x: Tokens.V1.Space.xs)
          }
        }
        .offset(y: labelDrop)
        .frame(maxHeight: .infinity)
        .overlay(alignment: .bottom) {
          if selected {
            let rule = Rectangle().fill(Tokens.V1.Color.accent).frame(height: Tokens.V1.Size.tabUnderline)
            if let id = tab.waveMeetingID {
              rule
                .modifier(WaveUnderline(meetingID: id))
                .anchorPreference(key: LaunchAnchors.self, value: .bounds) { [.onePage: $0] }
            } else { rule }
          }
        }
        .padding(.horizontal, Tokens.V1.Size.tabPadX)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(tab.help ?? "")
    .accessibilityLabel([tab.title, tab.attention].compactMap { $0 }.joined(separator: "，"))
    .accessibilityHint(tab.accessibilityHint ?? "")
    .accessibilityAddTraits(selected ? .isSelected : [])
    .keyboardShortcut(tab.shortcut.map { KeyboardShortcut($0, modifiers: .command) })
    if let identifier = tab.identifier {
      button.runtimeAccessibilityIdentifier(identifier, probeLabel: tab.probeLabel)
    } else {
      button
    }
  }

  private func label(_ title: String, weight: Font.Weight) -> some View {
    Text(title).font(.system(size: Tokens.V1.Text.label.size, weight: weight)).lineLimit(1)
  }
}
