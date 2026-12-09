import AppKit
import JustSaidCore
import SwiftUI
import UniformTypeIdentifiers

/// 行内 A 词汇 chip(2026-08-21 批3):16 高 / Radius.chip / FontSize.badge / 语义软底+同族描边。
struct LibraryRowChip: View {
  let label: String
  let foreground: Color
  let fill: Color
  let stroke: Color
  var weight: Font.Weight = .semibold

  var body: some View {
    Text(label)
      .font(.system(size: Tokens.FontSize.badge, weight: weight))
      .foregroundStyle(foreground)
      .lineLimit(1)
      .padding(.horizontal, Tokens.Spacing.xxs)
      .frame(height: Tokens.Layout.libraryRowChipHeight)
      .background(
        RoundedRectangle(cornerRadius: Tokens.Radius.chip).fill(fill)
      )
      .overlay(
        RoundedRectangle(cornerRadius: Tokens.Radius.chip)
          .stroke(stroke, lineWidth: 1)
      )
  }
}

struct MeetingArtifactProgressMarks: View {
  let transcription: MeetingArtifactProgress
  let minutes: MeetingArtifactProgress

  var body: some View {
    HStack(spacing: Tokens.Spacing.xxs) {
      mark("精", kind: "transcription", progress: transcription)
      mark("纪", kind: "minutes", progress: minutes)
    }
    .runtimeAccessibilityIdentifier(
      "library.row.progress.transcription-\(transcription.rawValue).minutes-\(minutes.rawValue)"
    )
  }

  private func mark(
    _ label: String,
    kind: String,
    progress: MeetingArtifactProgress
  ) -> some View {
    LibraryRowChip(
      label: label,
      foreground: foreground(for: progress),
      fill: fill(for: progress),
      stroke: stroke(for: progress)
    )
    .accessibilityElement(children: .combine)
    .accessibilityLabel("\(label)·\(stateLabel(for: progress))")
    .help("\(label)·\(stateLabel(for: progress))")
    .runtimeAccessibilityIdentifier("library.row.\(kind).\(progress.rawValue)")
  }

  private func foreground(for progress: MeetingArtifactProgress) -> Color {
    switch progress {
    case .completed: Tokens.Color.resolved
    case .inProgress: Tokens.Color.ac
    case .failed: Tokens.Color.warn
    case .notStarted: Tokens.Color.ink4
    }
  }

  private func fill(for progress: MeetingArtifactProgress) -> Color {
    switch progress {
    case .completed: Tokens.Color.resolvedSoft
    case .inProgress: Tokens.Color.acSoft
    case .failed: Tokens.Color.warnSoft
    case .notStarted: Tokens.Color.cardWash
    }
  }

  private func stroke(for progress: MeetingArtifactProgress) -> Color {
    switch progress {
    case .completed: Tokens.Color.resolved
    case .inProgress: Tokens.Color.acLine
    case .failed: Tokens.Color.amberLine
    case .notStarted: Tokens.Color.line
    }
  }

  private func stateLabel(for progress: MeetingArtifactProgress) -> String {
    switch progress {
    case .completed: "完成"
    case .inProgress: "进行中"
    case .failed: "失败"
    case .notStarted: "未做"
    }
  }
}

struct MeetingStatusDot: View {
  let status: MeetingStatus

  var body: some View {
    Group {
      if status == .recording {
        PulsingDot(color: Tokens.Color.rec, size: 6)
      } else {
        Circle()
          .fill(MeetingStatusBadge.color(for: status))
          .frame(width: 6, height: 6)
      }
    }
    .accessibilityLabel(MeetingStatusBadge.label(for: status, finalized: false))
  }
}

/// 「完整转写」页签的认名待办状态点(08-20 naming-first R4 拍板③,方案已评审):
/// 有未决预填建议时在页签标题旁亮一个与库列表状态点同语言的 6pt 圆点——
/// 取 `Tokens.Color.warn`(与「会后处理未完成」同一支警示色,
/// 不自造第二种提醒色),令牌自带浅/深两档,暗色两态随之自适应。不打扰但可发现:
/// 点开页签,命名行与建议横幅就在顶部。
/// 显隐收在本视图内(verification 红线 6):0 条时整点不存在,调用点无条件实例化。
struct TranscriptTabNamingBadge: View {
  let pendingCount: Int

  var body: some View {
    if pendingCount > 0 {
      Circle()
        .fill(Tokens.Color.warn)
        .frame(width: 6, height: 6)
        .accessibilityLabel("有 \(pendingCount) 条认名建议未处理")
        .help("有 \(pendingCount) 条认名建议未处理，先认名可让纪要更准")
        .runtimeAccessibilityIdentifier("library.tab.transcript.badge")
    }
  }
}

struct MeetingStatusBadge: View {
  let status: MeetingStatus
  let finalized: Bool

  static func color(for status: MeetingStatus) -> Color {
    switch status {
    case .recording: return Tokens.Color.rec
    case .processing: return Tokens.Color.ac
    case .completed: return Tokens.Color.ink4
    case .failed, .interrupted: return Tokens.Color.warn
    }
  }

  static func label(for status: MeetingStatus, finalized: Bool) -> String {
    if finalized {
      return "已定稿"
    }
    switch status {
    case .recording: return "录制中"
    case .processing: return "会后处理中"
    case .completed: return "已完成"
    case .failed: return "会后处理未完成"
    case .interrupted: return "上次未正常结束"
    }
  }

  var body: some View {
    // R0(批5):completed 未定稿的常态不再挂「已完成」徽章——状态带已表达;
    // 异常态(录制中/处理中/失败/中断)与「已定稿」照旧。显隐收在组件内。
    if finalized || status != .completed {
      StatusCapsuleBadge(
        label: Self.label(for: status, finalized: finalized),
        color: Self.color(for: status)
      )
    }
  }
}
