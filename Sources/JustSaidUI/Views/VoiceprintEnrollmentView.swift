import JustSaidCore
import SwiftUI

package struct VoiceprintReadingControls: View {
  package enum Phase { case idle, ready, preparing, recording, saving }
  let phase: Phase
  let replacing: Bool
  let busy: Bool
  let advance: () -> Void
  let cancel: () -> Void

  package init(phase: Phase, replacing: Bool, busy: Bool = false,
    advance: @escaping () -> Void, cancel: @escaping () -> Void) {
    self.phase = phase
    self.replacing = replacing
    self.busy = busy
    self.advance = advance
    self.cancel = cancel
  }

  package var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
      Text("声音只用于本机识别，不保存录音，不上传。")
        .font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.ink2)
      if phase == .idle {
        Button("记住我的声音", action: advance).buttonStyle(.v1Outline)
          .disabled(busy)
          .runtimeAccessibilityIdentifier("voiceprint.open")
      } else {
        if replacing {
          Text("登记成功后会替换原来的声音。").font(Tokens.V1.Text.meta.font)
        }
        if phase == .ready || phase == .recording {
          Text(phase == .recording ? "正在录音，请独自朗读" : "开始录音后，请独自朗读")
            .font(Tokens.V1.Text.label.font)
          Text("今天上午，我们一起确认了项目进度。明天下午，我会把新的计划发给大家。")
            .fixedSize(horizontal: false, vertical: true)
        }
        HStack {
          switch phase {
          case .ready:
            Button("开始录音", action: advance).buttonStyle(.v1Primary)
              .disabled(busy)
              .runtimeAccessibilityIdentifier("voiceprint.start")
          case .recording:
            Button("完成", action: advance).buttonStyle(.v1Primary)
              .runtimeAccessibilityIdentifier("voiceprint.finish")
          case .preparing: Text("正在准备…")
          case .saving: Text("正在登记…")
          case .idle: EmptyView()
          }
          Button("取消", action: cancel).buttonStyle(.v1Quiet)
            .runtimeAccessibilityIdentifier("voiceprint.reading.cancel")
        }
      }
    }
  }
}
