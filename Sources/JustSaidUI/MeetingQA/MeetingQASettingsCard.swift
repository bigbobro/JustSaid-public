import JustSaidCore
import SwiftUI

/// 通用设置里的会中问答开关。
struct MeetingQASettingsCard: View {
  @AppStorage(MeetingQASettings.defaultsKey) private var enabled = MeetingQASettings.enabledByDefault

  var body: some View {
    // 整组只有这一个开关,和组名排在一行,不再写一遍行名。
    SettingsFormGroup(
      oneLine: "会中问答",
      hint: "开会时随时提问，也可以添加视角，让它从你关心的角度一直看着这场会。\n"
        + "提问时，转写、话题、补充记录、最近几轮问答和同项目之前的纪要会发给「模型与服务」里选的问答模型。"
    ) {
      Toggle("会中问答", isOn: $enabled)
        .toggleStyle(.v1Switch)
        .labelsHidden()
        .onChange(of: enabled) { _, value in
          if !value { MeetingQAControllerRegistry.shared.suspendPersonalViews() }
        }
        .runtimeAccessibilityIdentifier("settings.meeting-qa")
    }
    .runtimeAccessibilityIdentifier("settings.meeting-qa.card")
  }
}

/// 「模型与服务」中会中问答卡的一行。
struct MeetingQAWebSearchSettingsRow: View {
  @AppStorage(MeetingQASettings.webSearchDefaultsKey) private var enabled = true

  var body: some View {
    let title = "允许联网搜索"
    let detail = "问题里说「搜一下」「查一下」时才联网。"
    SettingsFormRow(title, labelDetail: detail) {
      Toggle(title, isOn: $enabled)
        .toggleStyle(.v1Switch)
        .labelsHidden()
        .runtimeAccessibilityIdentifier("settings.meeting-qa.web-search")
    }
    .runtimeAccessibilityIdentifier("settings.meeting-qa.web-search.row", probeLabel: "\(title)\n\(detail)")
  }
}
