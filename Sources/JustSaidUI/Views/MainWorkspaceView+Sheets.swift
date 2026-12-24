import AppKit
import JustSaidCore
import SwiftUI

// 2026-08-21 批0 拆分:自 MainWorkspaceView.swift 按 MARK 边界机械迁出,零行为变更.
extension MainWorkspaceView {

  func applyWorkspaceSheets<Content: View>(_ content: Content) -> some View {
    content
      // 设置的弹窗 2026-09-20 退役:它现在是壳里的一页(WorkspaceMode.settings)。
      // owner:「点击设置之后,不应该再弹出一个框来做配置,而是直接在原本的应用里
      // 进入设置页面。」F2 的 settings-models.html 左边就是图标轨,说明它在壳里。
      // 废弃是不可逆的，删掉的是真录音。必须明说删什么、且默认按钮不是「废弃」。
      .confirmationDialog(
        "废弃这场会议？",
        isPresented: $isConfirmingDiscard,
        titleVisibility: .visible
      ) {
        Button("废弃并删除", role: .destructive) {
          // 只废弃正在录的这一场;框留在已结束的会议上时点它什么都不做(与结束选择同一守卫)。
          guard recordingSession.phase == .recording else { return }
          dismissMeetingConfirmations()
          discardMeeting()
        }
        Button("继续录", role: .cancel) {}
      } message: {
        Text(
          "会停止录音，且不做会后精转、不生成纪要（不产生云端费用）。"
            + "本场的录音、速记与补充记录会一并删除，无法恢复。"
        )
      }
      // 结束选择(end-meeting-choice prd,owner 2026-12-04):「结束会议」不立刻结束,先让人选。
      // 点结束时才想起这一场不想留,在这里就能废弃:框里写明会删什么、默认动作是结束,
      // 所以这个框本身就是废弃的那道确认(owner:「一步：框里写明会删什么，点了就删」)。
      // 有未封口闲聊时封口的选择并进同一个框(按钮按结果命名:闲聊进不进纪要),不再连着弹「还有一段闲聊没有结束」。
      // 框开着时录音照常;录制在框外结束了(胶囊、录音失败)就收起,按钮也不再动作。
      // 选了结束或废弃,先把胶囊在框开着时排进来的旧确认一并撤掉,不让它们弹在已结束的会议上。
      .confirmationDialog(
        "结束这场会议？",
        isPresented: $isChoosingEndMeeting,
        titleVisibility: .visible
      ) {
        if openChatRange != nil {
          Button("结束会议，闲聊不进纪要") {
            guard recordingSession.phase == .recording else { return }
            dismissMeetingConfirmations()
            closeChatExclusion()
            endMeeting()
          }
          .keyboardShortcut(.defaultAction)
          Button("结束会议，闲聊进纪要") {
            guard recordingSession.phase == .recording else { return }
            dismissMeetingConfirmations()
            if let range = openChatRange {
              removeExclusion(id: range.id)
            }
            endMeeting()
          }
        } else {
          Button("结束会议") {
            guard recordingSession.phase == .recording else { return }
            dismissMeetingConfirmations()
            // 框开着之后才开的闲聊(⌥⌘X、App 菜单),框里的按钮不会刷新:此刻有未封口的就先封口,
            // 与有闲聊时的默认动作同向(开区间忘封口 = 此后整场不进纪要)。
            if openChatRange != nil { closeChatExclusion() }
            endMeeting()
          }
          .keyboardShortcut(.defaultAction)
        }
        Button("废弃并删除", role: .destructive) {
          guard recordingSession.phase == .recording else { return }
          dismissMeetingConfirmations()
          discardMeeting()
        }
        Button("继续录", role: .cancel) {}
      } message: {
        Text(endMeetingChoiceMessage)
      }
      // 这三个框问的都是「正在录的这一场」。录制一离开录制相位(结束、废弃、录音失败)就全部收起:
      // 留到下一场的框,按钮只认相位不认场次,点「废弃并删除」会删掉下一场。
      .onChange(of: recordingSession.phase) { _, phase in
        if phase != .recording { dismissMeetingConfirmations() }
      }
      // 暂停提问点「结束记录」遇到未封口闲聊先问封口;这个框没结束会议就收起(「返回继续录」),
      // 会议仍在暂停,暂停提问回到胶囊(合盖暂停还有提示条)。
      .onChange(of: isConfirmingChatClose) { _, isConfirming in
        guard !isConfirming, recordingSession.phase == .recording,
          recordingSession.sleepPause != nil
        else { return }
        appCoordinator.restorePausePromptIfStillPaused()
      }
      // 散会兜底(PRD 硬要求):开区间忘封口 = start 之后整场不进纪要。
      // 「封口并结束」是默认动作;「撤销」留给误触开关的情况。
      // 2026-12-04 起只有会议提醒胶囊的「结束记录」走到这里;顶栏与菜单的「结束会议」用上面的结束选择。
      .confirmationDialog(
        "还有一段闲聊没有结束",
        isPresented: $isConfirmingChatClose,
        titleVisibility: .visible
      ) {
        Button("封口并结束会议") {
          guard recordingSession.phase == .recording else { return }
          dismissMeetingConfirmations()
          closeChatExclusion()
          endMeeting()
        }
        .keyboardShortcut(.defaultAction)
        Button("撤销这段排除并结束", role: .destructive) {
          guard recordingSession.phase == .recording else { return }
          dismissMeetingConfirmations()
          if let range = openChatRange {
            removeExclusion(id: range.id)
          }
          endMeeting()
        }
        Button("返回继续录", role: .cancel) {}
      } message: {
        Text(
          "不封口的话，从 \(openChatRange.map { MeetingClock.label(seconds: $0.start) } ?? "标记处") 起到会议结束的内容都不会进纪要。"
        )
      }
      .alert(item: issueBinding) { issue in
        if let destination = issue.settingsDestination {
          Alert(
            title: Text(issue.title),
            message: Text(issue.message),
            primaryButton: .default(Text("打开系统设置")) {
              openSystemSettings(destination)
            },
            secondaryButton: .cancel(Text("知道了"))
          )
        } else {
          Alert(
            title: Text(issue.title),
            message: Text(issue.message),
            dismissButton: .default(Text("知道了"))
          )
        }
      }

  }

  /// 撤掉所有问「这一场」的确认框:结束选择、闲聊封口、废弃确认。
  func dismissMeetingConfirmations() {
    isChoosingEndMeeting = false
    isConfirmingChatClose = false
    isConfirmingDiscard = false
  }

  /// 结束选择的说明(owner 2026-12-04 两次改稿,定为最简):只留废弃的后果,必须写明删什么、
  /// 无法恢复(这个框就是废弃的确认);有未封口闲聊时前面加一句闲聊从哪里开始。
  var endMeetingChoiceMessage: String {
    let discard = "废弃会删除本场的录音、速记和补充记录，无法恢复。"
    guard let range = openChatRange else { return discard }
    let from = MeetingClock.label(seconds: range.start)
    return "从 \(from) 开始的那段闲聊还没结束。" + discard
  }

  private var issueBinding: Binding<RecordingSessionIssue?> {
    Binding(
      get: {
        // 录音异常是唯一允许打断用户的情况（ui-spec §6）；速记引擎异常改走
        // 转写区的降级细带，不弹出会打断当前操作的对话框。
        // 点过「知道了」不再弹，红条留着。
        recordingSession.phase == .failed && !recordingSession.isIssueAcknowledged
          ? recordingSession.issue : nil
      },
      set: { issue in
        if issue == nil {
          recordingSession.dismissIssue()
        }
      }
    )
  }

  private func openSystemSettings(
    _ destination: RecordingSettingsDestination
  ) {
    let anchor =
      switch destination {
      case .microphone:
        "Privacy_Microphone"
      case .systemAudio:
        "Privacy_ScreenCapture"
      }
    guard
      let url = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)"
      )
    else {
      return
    }
    NSWorkspace.shared.open(url)
  }
}
