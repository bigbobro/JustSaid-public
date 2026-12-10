import JustSaidCore
import SwiftUI

/// App 菜单「会议 › 暂停记录」/「继续记录」(manual-pause 方案 C,排在「暂停麦克风」之后,不设快捷键)。
/// 放在 JustSaidUI 里,验证程序能挂同一颗按钮点它。只在录音相位可用,暂停或继续的那一下不可点、文字不变。
public struct RecordingPauseMenuItem: View {
  @ObservedObject var appCoordinator: AppCoordinator
  @ObservedObject var recordingSession: RecordingSession

  public init(appCoordinator: AppCoordinator, recordingSession: RecordingSession) {
    self.appCoordinator = appCoordinator
    self.recordingSession = recordingSession
  }

  private var isPaused: Bool {
    recordingSession.phase == .recording && recordingSession.sleepPause != nil
  }

  public var body: some View {
    Button(isPaused ? "继续记录" : "暂停记录") {
      appCoordinator.toggleRecordingPause(origin: .appMenu)
    }
    .disabled(
      recordingSession.phase != .recording || appCoordinator.isRecordingPauseTransitioning)
    .runtimeAccessibilityIdentifier("app-menu.recording-pause")
  }
}
