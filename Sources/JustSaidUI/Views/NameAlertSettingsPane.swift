import JustSaidCore
import SwiftUI

/// 设置 · 点名提醒。两种方式的预览直接承担选择入口，预览复用实际提醒组件。
struct NameAlertSettingsPane: View {
  @ObservedObject var preferences: NameAlertPreferencesStore
  @Environment(RosterPageModel.self) private var roster: RosterPageModel?

  private var aliases: [String] { preferences.preferences.aliases }
  private var hasValidAliases: Bool { !NameAlertAliasSet(aliases).isEmpty }
  /// 名册里「我」的名字和叫法，加上名册还没接过去的。
  private var names: [String] {
    let mine = roster?.roster.me.allNames ?? []
    return mine + aliases.filter { !mine.contains($0) }
  }
  private var remindersEnabled: Bool { preferences.preferences.remindersEnabled }

  /// 预览使用第一个已设名字，不编造会议内容。
  private var previewEvent: NameAlertEvent {
    NameAlertEvent(
      id: 1,
      meeting: 1,
      aliasID: 0,
      aliasText: aliases.first(where: { !$0.isEmpty }) ?? "你的名字",
      kind: .partial,
      decodedRange: 0...1,
      newCallCount: 1
    )
  }

  var body: some View {
    SettingsPage {
      VStack(alignment: .leading, spacing: 0) {
        remindGroup
        displayGroup
          .disabled(!remindersEnabled)
        styleGroup
          .disabled(!remindersEnabled)
        aliasGroup
      }
    }
    .runtimeAccessibilityIdentifier("settings.name-alerts")
  }

  private var remindGroup: some View {
    SettingsFormGroup("提醒") {
      SettingsFormRow("点名提醒", isFirst: true) {
        Toggle(
          "点名提醒",
          isOn: Binding(
            get: { preferences.preferences.remindersEnabled },
            set: { preferences.setRemindersEnabled($0) }
          )
        )
        .labelsHidden()
        .toggleStyle(.v1Switch)
        .runtimeAccessibilityIdentifier("settings.name-alerts.enabled")
      }
      SettingsFormRow("提示音") {
        Toggle(
          "提示音",
          isOn: Binding(
            get: { preferences.preferences.soundEnabled },
            set: { preferences.setSoundEnabled($0) }
          )
        )
        .labelsHidden()
        .toggleStyle(.v1Switch)
        .runtimeAccessibilityIdentifier("settings.name-alerts.sound")
      }
      .disabled(!remindersEnabled)
    }
  }

  /// 名字和叫法在名册里改，这里只管听哪几个。
  private var aliasGroup: some View {
    SettingsFormGroup("名字或昵称", hint: "在本机识别") {
      SettingsFormRow("你的名字和叫法", isFirst: true) {
        Button("在名册里改") { roster?.openPeople(selecting: roster?.roster.me.id) }
          .buttonStyle(.v1Outline)
          .disabled(roster == nil)
          .runtimeAccessibilityIdentifier("settings.name-alerts.roster")
      }
      ForEach(names, id: \.self) { name in
        SettingsFormRow(name) {
          Toggle(name, isOn: Binding(get: { aliases.contains(name) }, set: { setHeard(name, $0) }))
            .labelsHidden()
            .toggleStyle(.v1Switch)
            .disabled(!remindersEnabled || roster?.canEdit == false)
            .runtimeAccessibilityIdentifier("settings.name-alerts.alias.\(name)")
        }
      }
      if !hasValidAliases {
        SettingsFormNote("先加一个名字", tone: .warn)
          .runtimeAccessibilityIdentifier("settings.name-alerts.needs-aliases")
      }
    }
    .task { await roster?.observe() }
  }

  /// 只动听哪几个，名册不变。照名册的先后排，提醒预览用第一个。
  private func setHeard(_ name: String, _ on: Bool) {
    let order = names
    preferences.setAliases(order.filter { $0 == name ? on : aliases.contains($0) })
  }

  /// 「悬浮显示」管的是主窗在后时会中内容的位置,不是提醒方式的一层,单独成组(ui-polish D-15)。
  private var displayGroup: some View {
    SettingsFormGroup(oneLine: "悬浮显示") {
      V1SegmentedPicker(
        "悬浮显示",
        selection: Binding(
          get: { preferences.preferences.displayMode },
          set: { preferences.setDisplayMode($0) }
        ),
        options: [
          .init(NameAlertPreferences.DisplayMode.dock, "侧边吸附"),
          .init(NameAlertPreferences.DisplayMode.window, "悬浮小窗"),
          .init(NameAlertPreferences.DisplayMode.off, "关闭悬浮显示"),
        ]
      )
      .fixedSize()
      .runtimeAccessibilityIdentifier("settings.name-alerts.display-mode")
    }
  }

  private var styleGroup: some View {
    SettingsFormGroup("提醒方式") {
      ReminderPreviews { previewCard($0) }
        .runtimeAccessibilityIdentifier("settings.name-alerts.previews")
        .runtimeAccessibilityIdentifier("settings.name-alerts.reminder-style")
    }
  }

  private func previewCard(_ style: NameAlertPreferences.ReminderStyle) -> some View {
    let isCurrent = preferences.preferences.reminderStyle == style
    let title = style == .quiet ? "静默高亮" : "独立强提醒"
    let key = style == .quiet ? "quiet" : "strong"
    return Button {
      preferences.setReminderStyle(style)
    } label: {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
        HStack(spacing: Tokens.V1.Space.xs) {
          Text(title)
            .font(Tokens.V1.Text.body.font.weight(.semibold))
            .foregroundStyle(Tokens.V1.Color.readInk)
          Spacer(minLength: .zero)
          Image(systemName: isCurrent ? "checkmark.circle.fill" : "circle")
            .font(Tokens.V1.Text.heading.font)
            .foregroundStyle(isCurrent ? Tokens.V1.Color.accent : Tokens.V1.Color.controlRule)
            .opacity(remindersEnabled ? 1 : Tokens.V1.Feedback.disabledOpacity)
        }
        if style == .strong {
          Text("投屏时可见")
            .font(Tokens.V1.Text.meta.font)
            .foregroundStyle(Tokens.V1.Color.warn)
            .fixedSize(horizontal: false, vertical: true)
            .runtimeAccessibilityIdentifier("settings.name-alerts.screen-share-warning")
        }
        // 两张卡的说明行数不同，把提醒推到底部，左右对齐。
        Spacer(minLength: Tokens.V1.Space.sm)
        preview(style)
          .opacity(remindersEnabled ? 1 : Tokens.V1.Feedback.disabledOpacity)
      }
      .padding(Tokens.V1.Space.md)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .contentShape(RoundedRectangle(cornerRadius: Tokens.V1.Radius.md))
    }
    .buttonStyle(NameAlertPreviewButtonStyle(isSelected: isCurrent))
    .accessibilityLabel(title)
    .accessibilityValue(isCurrent ? "已选择" : "未选择")
    .accessibilityAddTraits(isCurrent ? [.isSelected] : [])
    .runtimeAccessibilityIdentifier("settings.name-alerts.reminder-style.\(key)")
  }

  /// 会上真正出现的那个提醒，只看不能点，读屏跳过。
  private func preview(_ style: NameAlertPreferences.ReminderStyle) -> some View {
    Group {
      if style == .quiet {
        NameAlertNameZone(event: previewEvent) { _ in }
          .padding(Tokens.V1.Space.xs)
          .background(
            Tokens.V1.Color.accentSoft, in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm))
      } else {
        NameAlertStrongCard(event: previewEvent, onAcknowledge: { _ in }, showsShadow: false)
      }
    }
    .frame(maxWidth: .infinity, minHeight: Tokens.V1.Size.chipsRowHeight + Tokens.V1.Space.md)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

/// 宽窗两张预览等宽，窄窗依次展示。切换时保留原来的按钮和键盘焦点。
private struct ReminderPreviews<Card: View>: View {
  @Environment(\.settingsGeometry) private var geometry
  @ViewBuilder var card: (NameAlertPreferences.ReminderStyle) -> Card

  var body: some View {
    let minimum = Tokens.V1.Size.sideWidth - Tokens.V1.Space.lg - Tokens.V1.Space.md
    let width = (geometry.width - Tokens.V1.Space.md) / 2
    let beside = width >= minimum
    let layout = beside
      ? AnyLayout(HStackLayout(alignment: .top, spacing: Tokens.V1.Space.md))
      : AnyLayout(VStackLayout(alignment: .leading, spacing: Tokens.V1.Space.md))
    layout {
      card(.quiet).frame(width: beside ? width : nil)
      card(.strong).frame(width: beside ? width : nil)
    }
    .fixedSize(horizontal: false, vertical: true)
  }
}

private struct NameAlertPreviewButtonStyle: ButtonStyle {
  let isSelected: Bool

  func makeBody(configuration: Configuration) -> some View {
    PreviewBody(configuration: configuration, isSelected: isSelected)
  }

  private struct PreviewBody: View {
    let configuration: ButtonStyleConfiguration
    let isSelected: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    var body: some View {
      configuration.label
        .background(
          isEnabled && isHovering ? Tokens.V1.Color.rowHover : Tokens.V1.Color.paper,
          in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.md)
        )
        .overlay {
          RoundedRectangle(cornerRadius: Tokens.V1.Radius.md)
            .strokeBorder(
              isSelected ? Tokens.V1.Color.accent : Tokens.V1.Color.controlRule,
              lineWidth: isSelected ? Tokens.V1.Size.focusWidth : Tokens.V1.Size.controlRuleWidth)
            .opacity(isEnabled ? 1 : Tokens.V1.Feedback.disabledOpacity)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: Tokens.V1.Motion.fast), value: isHovering)
        .animation(reduceMotion ? nil : .easeOut(duration: Tokens.V1.Motion.fast), value: isSelected)
        .opacity(configuration.isPressed ? Tokens.V1.Feedback.pressedOpacity : 1)
        .onHover { isHovering = $0 }
    }
  }
}
