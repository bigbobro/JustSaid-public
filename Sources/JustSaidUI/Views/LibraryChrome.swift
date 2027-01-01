import AppKit
import JustSaidCore
import SwiftUI
import UniformTypeIdentifiers

// 2026-08-20 批3 拆分:自 MeetingLibraryView.swift 按 MARK 边界机械迁出,零行为变更。
/// 跨页签 ⏱ 跳转后的临时回程。调用点无条件实例化,`trail == nil` 整条不存在。
public struct LibraryReturnTrailBanner: View {
  let backTitle: String?
  public let onBack: () -> Void
  public let onDismiss: () -> Void

  public init(
    trail: LibraryReturnTrail?,
    onBack: @escaping () -> Void,
    onDismiss: @escaping () -> Void
  ) {
    self.init(backTitle: trail.map { "回到\($0.sourceTab.title)" }, onBack: onBack, onDismiss: onDismiss)
  }

  init(backTitle: String?, onBack: @escaping () -> Void, onDismiss: @escaping () -> Void) {
    self.backTitle = backTitle
    self.onBack = onBack
    self.onDismiss = onDismiss
  }

  /// 导航用安静按钮，不画底、不用墨青(ui-polish B-21):原来整宽墨青条读着像提醒。
  /// 不自带外边距：放在页签行里还是单独成行，由调用处给。
  @ViewBuilder
  public var body: some View {
    if let backTitle {
      HStack(spacing: Tokens.V1.Space.s2xs) {
        Button(action: onBack) {
          HStack(spacing: Tokens.V1.Space.s2xs) {
            Image(systemName: "chevron.left")
              .accessibilityHidden(true)
            Text(backTitle)
          }
        }
        .buttonStyle(.v1Quiet)
        .runtimeAccessibilityIdentifier("library.return-trail.back")
        Button(action: onDismiss) {
          Image(systemName: "xmark")
            .font(.system(size: Tokens.V1.Text.micro.size, weight: .semibold))
        }
        .buttonStyle(.v1Icon)
        .accessibilityLabel("关闭回程提示")
        .runtimeAccessibilityIdentifier("library.return-trail.dismiss")
        Spacer(minLength: 0)
      }
      .runtimeAccessibilityIdentifier("library.return-trail")
    }
  }
}

// MARK: - 导入录音表单

struct ImportRecordingForm: View {
  let suggestedTitle: String
  let probe: ExternalRecordingImport.ProbeResult
  /// 默认方式与云端就绪(import-local-transcription 第 1 节):决定「转写」一行的默认值和置灰。
  let transcriptionSettings: PostMeetingTranscriptionSettings
  let onCancel: () -> Void
  let onConfirm: (String?, Date, MeetingLanguage, ExternalRecordingImport.Transcription) -> Void

  /// 聚焦时 TextField 会回写预填值。nil 表示仍用预填，空串表示主动清空。
  @State private var editedTitle: String?
  @State private var startedAt: Date = Date()
  @State private var language: MeetingLanguage = .chinese
  @State private var transcription: ExternalRecordingImport.Transcription = .localOffline

  /// I6:云端没配好或凭证读不出时「云端精转」置灰的原因，沿用会议页 M8 的说法。
  private var cloudBlock: TranscriptionActionBlock? {
    switch transcriptionSettings.cloud {
    case .ready: nil
    case .missing: .missing(transcriptionSettings.cloud.missingItemsText ?? "会后精转")
    case .credentialsUnconfirmed: .credentialsUnconfirmed
    }
  }

  private func isAvailable(_ choice: ExternalRecordingImport.Transcription) -> Bool {
    switch choice {
    case .localOffline: probe.hasReadableAudioTrack && transcriptionSettings.localModelsReady
    case .cloud: cloudBlock == nil
    }
  }

  /// 默认跟「默认方式」:会中速记 → 本机，云端精转 → 云端精转;默认那项不可用时落到另一项。
  private var defaultTranscription: ExternalRecordingImport.Transcription {
    let preferred: ExternalRecordingImport.Transcription =
      transcriptionSettings.mode == .liveTranscript ? .localOffline : .cloud
    let other: ExternalRecordingImport.Transcription = preferred == .localOffline ? .cloud : .localOffline
    return isAvailable(preferred) || !isAvailable(other) ? preferred : other
  }

  /// 弹窗表单(README「弹窗和表单的排法」):标签一列、控件左缘对齐，控件同高 `control-h`;
  /// 说明贴着它解释的控件，总能放下所以头尾不钉。
  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.md) {
      Text("导入录音")
        .font(Tokens.V1.Text.title.font)
        .foregroundStyle(Tokens.V1.Color.readInk)

      VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
        formRow {
          formLabel("标题")
          V1TextField(
            placeholder: "留空则用「会议」（转写后可自动命名）",
            text: Binding(
              get: { editedTitle ?? suggestedTitle },
              set: { editedTitle = $0 == suggestedTitle ? nil : $0 }),
            identifier: "import.title")
        }
        formRow {
          formLabel("开始时间")
          ImportStartTimeField(startedAt: $startedAt)
        }
        formRow {
          formLabel("会议语言")
          // 用词和首页一样。导入的「自动」交给火山判语种,
          // 日语等中英以外的录音选它(2026-11-29)。
          V1SegmentedPicker(
            "会议语言", selection: $language,
            options: MeetingLanguage.allCases.map { .init($0, $0.displayName) }
          )
          .fixedSize()
        }
        VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
          formRow {
            formLabel("转写")
            V1SegmentedPicker(
              "转写", selection: $transcription,
              options: [
                .init(ExternalRecordingImport.Transcription.localOffline, "本机"),
                .init(ExternalRecordingImport.Transcription.cloud, "云端精转"),
              ],
              optionIdentifier: { "import.transcription.\($0.rawValue)" },
              optionEnabled: isAvailable
            )
            .fixedSize()
            .runtimeAccessibilityIdentifier("import.transcription")
          }
          formNote {
            VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
              ForEach(transcriptionNotes, id: \.self) { note in
                Text(note).fixedSize(horizontal: false, vertical: true)
              }
            }
            .runtimeAccessibilityIdentifier("import.transcription.notes")
          }
        }
        formNote {
          Text(fileSummary)
            .runtimeAccessibilityIdentifier("import.file-summary")
        }
      }

      // 与确认弹窗同一条件:超过体积闸门且本机压不了。能压的不论多大都会先压再传,不提示。
      if transcription == .cloud, probe.needsDirectUploadConfirmation {
        NoticeShell(
          level: .warn, systemImage: "exclamationmark.triangle",
          text: "文件较大，直接上传",
          density: .compact
        ) { EmptyView() }
        .runtimeAccessibilityIdentifier("import.direct-upload-risk")
      }

      HStack(spacing: Tokens.V1.Space.xs) {
        Spacer()
        Button("取消", action: onCancel)
          .buttonStyle(.v1Outline)
          .keyboardShortcut(.cancelAction)
        Button("导入") {
          onConfirm(editedTitle, startedAt, language, transcription)
        }
        .keyboardShortcut(.defaultAction)
        .buttonStyle(.v1Primary)
        .disabled(!isAvailable(transcription))
        .runtimeAccessibilityIdentifier("import.confirm")
      }
    }
    .padding(Tokens.V1.Space.lg)
    .frame(width: Tokens.V1.Size.meetingEditorWidth)
    .background(Tokens.V1.Color.raised)
    .onAppear {
      // Q4:默认取录音自己的时间，读不出才用此刻;用户仍可改。
      startedAt = probe.recordedAt ?? Date()
      transcription = defaultTranscription
    }
  }

  private func formRow<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    HStack(alignment: .center, spacing: Tokens.V1.Space.sm) { content() }
  }

  /// 控件列里的一段小字，没有标签。
  private func formNote<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    formRow {
      formLabel("")
      content()
        .readingText(Tokens.V1.Text.meta)
        .foregroundStyle(Tokens.V1.Color.quietInk)
    }
  }

  /// 标签列固定四个字宽(按最长的「会议语言」量),控件左缘一条线。
  private func formLabel(_ text: String) -> some View {
    ZStack(alignment: .leading) {
      Text("会议语言").hidden()
      Text(text)
    }
    .font(Tokens.V1.Text.label.font)
    .foregroundStyle(Tokens.V1.Color.ink)
    .fixedSize()
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(text)
    .accessibilityHidden(text.isEmpty)
  }

  /// 「时长约 65 分钟 · 17.5 MB · m4a」(B-27):按分钟写，不让人自己换算秒。
  private var fileSummary: String {
    let size = String(format: "%.1f MB", Double(probe.fileSizeBytes) / (1_024 * 1_024))
    guard let duration = probe.durationSeconds else {
      return "读不出时长 · \(size) · \(probe.audioFormat)"
    }
    let minutes = max(1, Int((duration / 60).rounded()))
    return "时长约 \(minutes) 分钟 · \(size) · \(probe.audioFormat)"
  }

  /// 选项下的小字:先说选中那项会怎样(I4、I5),再说置灰的那项为什么不能选(I6、I7)。
  private var transcriptionNotes: [String] {
    var notes: [String] = []
    if isAvailable(transcription) {
      switch transcription {
      case .localOffline:
        notes.append("不上传录音。")
      case .cloud:
        let automatic = ExternalRecordingImport.batchLanguage(from: language) == .autoLang
        notes.append(automatic ? "上传录音，要转两遍，按时长计费两遍。" : "上传录音，按时长计费。")
      }
    }
    if !probe.hasReadableAudioTrack {
      notes.append("本机读不了这个文件。")
    } else if !transcriptionSettings.localModelsReady {
      notes.append("本机模型还没装好。")
    }
    if let cloudBlock { notes.append("云端精转\(cloudBlock.text)。") }
    return notes
  }
}

/// 导入表单的开始时间(B-27):框里按 `ChineseDateText` 写「7月28日 17:30」,和 App 别处一致;
/// 点开在弹层里改日期和钟点。同一表面与焦点规则(README「表单控件」),时区跟显示时区。
private struct ImportStartTimeField: View {
  @Binding var startedAt: Date
  @State private var isPresented = false
  @State private var hovering = false
  @FocusState private var focused: Bool

  var body: some View {
    Button {
      isPresented = true
    } label: {
      V1PopupLabel(value: ChineseDateText.dayAndTime(startedAt), symbol: "calendar")
        .modifier(V1FormSurface(focused: isPresented || focused, hovered: hovering))
    }
    .buttonStyle(.plain)
    .focused($focused)
    .onHover { hovering = $0 }
    .fixedSize()
    .accessibilityLabel("开始时间")
    .accessibilityValue(ChineseDateText.dayAndTime(startedAt))
    .runtimeAccessibilityIdentifier("import.started-at")
    .popover(isPresented: $isPresented, arrowEdge: .bottom) {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
        DatePicker("", selection: $startedAt, displayedComponents: .date)
          .datePickerStyle(.graphical)
          .labelsHidden()
        DatePicker("", selection: $startedAt, displayedComponents: .hourAndMinute)
          .datePickerStyle(.field)
          .labelsHidden()
      }
      .environment(\.locale, Locale(identifier: "zh_Hans"))
      .environment(\.timeZone, SystemTimeZone.current)
      .environment(\.calendar, SystemTimeZone.calendar)
      .padding(Tokens.V1.Space.md)
    }
  }
}
