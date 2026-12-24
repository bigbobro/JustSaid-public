import JustSaidCore
import SwiftUI

struct MeetingQuestionAction {
  var enabled: Bool
  let open: () -> Void
}

private struct QuestionKey: FocusedValueKey {
  typealias Value = MeetingQuestionAction
}

extension FocusedValues {
  var meetingQuestion: MeetingQuestionAction? {
    get { self[QuestionKey.self] }
    set { self[QuestionKey.self] = newValue }
  }
}

/// 会议菜单「问这场会」⌘J。开关关着时不出现;会议页优先。
/// 其他页面由调用方切到驾驶舱，再聚焦会中问答。
public struct MeetingQAMenuItem: View {
  @AppStorage(MeetingQASettings.defaultsKey) private var enabled = MeetingQASettings.enabledByDefault
  @FocusedValue(\.meetingQuestion) private var page
  private let isSessionActive: Bool
  private let showCockpit: () -> Void

  public init(isSessionActive: Bool, showCockpit: @escaping () -> Void) {
    self.isSessionActive = isSessionActive
    self.showCockpit = showCockpit
  }

  public var body: some View {
    if enabled {
      Button("问这场会") {
        if let page, page.enabled {
          page.open()
          return
        }
        showCockpit()
        MeetingQAControllerRegistry.shared.requestFocus()
      }
      .keyboardShortcut("j", modifiers: .command)
      .disabled(page?.enabled != true && !isSessionActive)
    }
  }
}
