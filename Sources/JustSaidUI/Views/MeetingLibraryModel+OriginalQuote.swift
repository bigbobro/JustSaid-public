import JustSaidCore

// 「原话」（meeting-recap 票 03）：用会议库已读好的同一份转写行、时长与排除记录定位，跳转沿用完整转写的回程。
extension MeetingLibraryModel {
  func originalQuoteTimeline(for item: MeetingLibraryItem) -> OriginalQuoteTimeline {
    let metadata = artifactCache[item.id]?.transcript.metadata
    return OriginalQuoteTimeline(
      rows: transcriptPresentation(for: item).rows,
      duration: metadata?.recordedDuration,
      exclusions: metadata.map(ExclusionPolicy.init(metadata:)) ?? .none,
      transcriptVersion: item.transcriptFingerprint)
  }

  func originalQuoteImportedFormat(for item: MeetingLibraryItem) -> String? {
    artifactCache[item.id]?.transcript.metadata.importedAudioFormat
  }

  func openOriginalQuote(_ location: OriginalQuoteLocation) {
    jumpToTranscript(location.seconds, lineKey: location.lineKey)
  }
}
