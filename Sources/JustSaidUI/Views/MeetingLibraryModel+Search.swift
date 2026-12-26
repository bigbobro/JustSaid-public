import AppKit
import Foundation
import JustSaidCore
import SwiftUI

// 2026-08-20 批3 拆分:自 MeetingLibraryModel.swift 按 MARK 边界机械迁出,零行为变更;
// 存储属性依 Swift 约束全部留在主文件(恰好锁死零行为)。
extension MeetingLibraryModel {
  // MARK: - 全库搜索(08-17 #1「谁说过 X」)

  /// 「N 场 · M 条」计数的 M;流式追加中会逐场增长。public:探针断言计数口径。
  public var librarySearchTotalHitCount: Int {
    librarySearchResults.reduce(0) { $0 + $1.hits.count }
  }

  /// 后台扫描一场会议所需的全部输入,在主线程一次取齐(值拷贝),扫描不回头碰 model。
  private struct LibrarySearchScanInput: Sendable {
    let meetingID: String
    let paths: MeetingPaths
  }

  /// query 变更(防抖 250ms)与 reload 重扫(不防抖)共用的唯一入口。
  /// 取消要真取消:新一轮先 cancel 上一轮,扫描循环在**会议之间**检查取消,
  /// 连续快速输入不会堆积全库扫。零索引、只读:结果每轮从磁盘现算。
  func scheduleLibrarySearch(debounce: Bool) {
    librarySearchTask?.cancel()
    let query = librarySearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else {
      librarySearchTask = nil
      librarySearchResults = []
      isLibrarySearching = false
      return
    }
    isLibrarySearching = true
    let inputs = meetings.map { item in
      LibrarySearchScanInput(
        meetingID: item.id,
        paths: item.paths
      )
    }
    let store = meetingStore
    librarySearchTask = Task { [weak self] in
      if debounce {
        try? await Task.sleep(for: .milliseconds(250))
      }
      guard !Task.isCancelled else { return }
      self?.librarySearchResults = []
      let clock = ContinuousClock()
      let scanStart = clock.now
      var hitLineCount = 0
      var pending: [LibrarySearchResult] = []
      var nextUpdate = scanStart
      for input in inputs {
        // 会议间取消检查:上一轮被新输入取消后,不再多读一份文件。
        guard !Task.isCancelled else { return }
        let hits = await Self.scanTranscript(input, query: query, store: store)
        guard let self, !Task.isCancelled else { return }
        if !hits.isEmpty {
          hitLineCount += hits.count
          pending.append(LibrarySearchResult(meetingID: input.meetingID, hits: hits))
        }
        // 首场立即显示。之后合并短时间内的命中，避免常见词每场都重绘整份结果。
        if !pending.isEmpty, clock.now >= nextUpdate {
          librarySearchResults.append(contentsOf: pending)
          pending.removeAll(keepingCapacity: true)
          nextUpdate = clock.now.advanced(by: .milliseconds(50))
        }
      }
      guard let self, !Task.isCancelled else { return }
      if !pending.isEmpty { librarySearchResults.append(contentsOf: pending) }
      isLibrarySearching = false
      let elapsed = scanStart.duration(to: clock.now)
      let elapsedMilliseconds =
        Double(elapsed.components.seconds) * 1_000
        + Double(elapsed.components.attoseconds) / 1e15
      // 性能打点只记结构性信息(场数/命中数/耗时),不落 query 与转写正文。
      let summary =
        "全库搜索扫描完成：\(inputs.count) 场，"
        + "命中 \(librarySearchResults.count) 场 \(hitLineCount) 条，"
        + String(format: "耗时 %.0f ms", elapsedMilliseconds)
      librarySearchLogger.info("\(summary, privacy: .public)")
    }
  }

  /// 后台逐场扫描:读 `transcript.md`(与详情页同一份文件、同一非空判定)→
  /// `TranscriptSpeakerNaming.rows` 结算改名 → `LibrarySearchScanner.matches`。
  /// 不写第二个解析器——命中行显示的说话人名与用户点进详情看到的一致。
  /// nonisolated async:落在全局并发执行器上执行,不占主线程。
  private nonisolated static func scanTranscript(
    _ input: LibrarySearchScanInput,
    query: String,
    store: MeetingStore
  ) async -> [LibrarySearchHit] {
    guard
      let snapshot = try? store.readNamedTranscript(at: input.paths),
      let transcript = snapshot.transcript,
      !Task.isCancelled
    else {
      return []
    }
    // 基本汉字没有大小写。先规范化兼容汉字再整稿排除，避免漏掉规范等价的原话。
    // 时间戳和人名也可能命中整稿，最终仍只按结算后的发言正文判定。
    if query.unicodeScalars.allSatisfy({ (0x4E00...0x9FFF).contains($0.value) }),
      transcript.precomposedStringWithCanonicalMapping.range(of: query, options: .literal) == nil
    {
      return []
    }
    let rows = TranscriptSpeakerNaming.rows(
      in: transcript,
      names: snapshot.metadata.speakerNames ?? [:],
      overrides: snapshot.metadata.speakerOverrides ?? [:]
    )
    return LibrarySearchScanner.matches(rows: rows, query: query)
  }

  /// 点全库搜索命中行:走既有 select(会议) → 切转写页签 → TranscriptJumpRequest 链,
  /// 不新造跳转;**不预置**场内 ⌘F 过滤(过滤会藏上下文,要过滤用户自己开)。
  /// 搜索 query 与结果都不清——回到列表态搜索现场还在(G3)。
  /// public:探针驱动「点命中 → 定位请求 + 搜索态保持」断言。
  public func openLibrarySearchHit(meetingID: String, hit: LibrarySearchHit) {
    guard meetings.contains(where: { $0.id == meetingID }) else { return }
    select(meetingID)
    if let seconds = TranscriptAnchor(timecode: hit.timestamp).seconds {
      let key = TranscriptSpeakerNaming.overrideKey(timestamp: hit.timestamp, index: hit.lineIndex)
      jumpToTranscript(seconds, lineKey: key, isLibrarySearchHit: true)
    } else {
      // 时间戳词面解析不出秒数时不发明定位,只落到转写页。
      tab = .transcript
    }
  }

  @discardableResult
  func rename(_ item: MeetingLibraryItem, to title: String) -> String {
    guard let index = meetings.firstIndex(where: { $0.id == item.id && $0.meetingID == item.meetingID }) else {
      return item.title
    }
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      titleError = MeetingStoreError.emptyTitle.localizedDescription
      return item.title
    }
    guard trimmed != meetings[index].title else {
      titleError = nil
      return trimmed
    }

    if recordingSession?.currentMeetingDirectory?.standardizedFileURL
      == item.paths.directory.standardizedFileURL
    {
      guard recordingSession?.renameCurrentMeeting(to: trimmed) == true else {
        titleError = "会议名称没能保存，录制仍在继续。"
        return item.title
      }
      applySavedTitle(recordingSession?.currentTitle ?? trimmed, at: index)
      titleError = nil
      return meetings[index].title
    }

    do {
      let metadata = try meetingStore.renameMeeting(to: trimmed, at: item.paths)
      applySavedTitle(metadata.title, at: index)
      titleError = nil
      return metadata.title
    } catch {
      titleError = "会议名称没能保存："
        + FailureReason.text(of: error, what: "改会议名", other: "无法写入会议信息")
      return item.title
    }
  }

  /// 客户/项目标签编辑(08-17 R-b):trim 与空归 nil 收在 Store;成功后就地更新条目,
  /// 不整表 reload(与 `speakerNames` 同理:填个标签不该赔上页签与滚动位置)。
  /// 同一个目录可能已经换成另一场会,和改名一样核对会议身份,对不上就不写。
  /// 空值提交即清除标签。public:探针驱动断言写盘与就地更新。
  public func updateTag(
    _ kind: MeetingTagKind,
    to value: String,
    of item: MeetingLibraryItem
  ) {
    guard let current = meetings.first(where: { $0.id == item.id && $0.meetingID == item.meetingID }) else {
      return
    }
    updateTags(
      client: kind == .client ? value : current.client ?? "",
      project: kind == .project ? value : current.project ?? "", of: current)
  }

  func selectTag(
    _ kind: MeetingTagKind, value: String, of item: MeetingLibraryItem,
    directory: ClientProjectDirectory
  ) {
    guard let current = meetings.first(where: { $0.id == item.id && $0.meetingID == item.meetingID }) else {
      return
    }
    let pair =
      kind == .client
      ? directory.selectingClient(value, project: current.project ?? "")
      : directory.selectingProject(value, client: current.client ?? "")
    updateTags(client: pair.client, project: pair.project, of: current)
    if tagError == nil { directory.remember(client: pair.client, project: pair.project) }
  }

  private func updateTags(client: String, project: String, of item: MeetingLibraryItem) {
    guard let index = meetings.firstIndex(where: { $0.id == item.id }) else { return }
    do {
      // 只写变了的那个：列表里另一个可能已经过时（正在改名、别处刚改过），一起写会把旧名写回去。
      let metadata = try meetingStore.updateTags(
        client: client == item.client ?? "" ? nil : client, project: project == item.project ?? "" ? nil : project,
        at: item.paths)
      meetings[index].client = metadata.client
      meetings[index].project = metadata.project
      tagDirectory.replaceMeetings(meetings)
      onSnapshotApplied?(meetings)
      tagError = nil
    } catch {
      tagError = .tags(error, of: item.title)
    }
  }

  func syncActiveMeetingTitle(_ title: String?) {
    guard
      let title,
      let directory = recordingSession?.currentMeetingDirectory?.standardizedFileURL,
      let index = meetings.firstIndex(where: {
        $0.paths.directory.standardizedFileURL == directory
      })
    else {
      return
    }
    applySavedTitle(title, at: index)
  }

  func canExport(_ item: MeetingLibraryItem) -> Bool {
    guard !isExporting else { return false }
    guard item.hasAuthoritativeTranscript, item.hasChineseMinutes else { return false }
    guard let artifacts = artifactCache[item.id]?.artifacts else {
      scheduleArtifactLoad(for: item)
      return false
    }
    return MeetingArtifactProjection.onePager(from: artifacts) != nil
  }

  func exportDisabledReason(for item: MeetingLibraryItem) -> String? {
    if isExporting {
      return exportProgressText ?? "正在导出"
    }
    var missing: [String] = []
    if !item.hasAuthoritativeTranscript {
      missing.append("完整转写")
    }
    if !item.hasChineseMinutes {
      missing.append("中文版纪要")
    }
    if !missing.isEmpty {
      return "暂不能导出，还缺：\(missing.joined(separator: "、"))"
    }
    guard let artifacts = artifactCache[item.id]?.artifacts else {
      scheduleArtifactLoad(for: item)
      return "正在读取会议内容…"
    }
    if MeetingArtifactProjection.onePager(from: artifacts) == nil {
      return "暂不能导出，还缺：这场会的结构"
    }
    return nil
  }

  public func exportMeetingPackage(
    for item: MeetingLibraryItem,
    to destinationDirectory: URL
  ) {
    copyNoticeTask?.cancel()
    exportGeneration &+= 1
    let generation = exportGeneration
    exportTask?.cancel()
    isExporting = true
    exportProgressText = "正在导出会议包…"
    exportNotice = nil
    exportError = nil

    let request = MeetingPackageExportRequest(
      title: item.title,
      startedAt: item.startedAt,
      endedAt: item.endedAt,
      meetingStore: meetingStore,
      transcriptionStatus: transcriptionStatusLabel(for: item),
      paths: item.paths,
      destinationDirectory: destinationDirectory
    )
    exportTask = Task { [weak self] in
      do {
        guard let service = self?.exportService else { return }
        let directory = try await service.exportPackage(request)
        guard
          !Task.isCancelled,
          let self,
          self.exportGeneration == generation
        else { return }
        self.recentExportDestinations = self.destinationHistory.record(destinationDirectory)
        self.exportNotice = "已导出到 \(directory.lastPathComponent)"
        self.exportError = nil
        self.finishExport(generation: generation)
      } catch is CancellationError {
        guard let self, self.exportGeneration == generation else { return }
        self.finishExport(generation: generation)
      } catch {
        guard let self, self.exportGeneration == generation else { return }
        self.exportNotice = nil
        self.exportError = .package(error, of: item.title)
        self.finishExport(generation: generation)
      }
    }
  }

  public func exportMeetingDiagnostics(
    for item: MeetingLibraryItem,
    to destinationDirectory: URL
  ) {
    copyNoticeTask?.cancel()
    exportGeneration &+= 1
    let generation = exportGeneration
    exportTask?.cancel()
    isExporting = true
    exportProgressText = "正在导出本场诊断包…"
    exportNotice = nil
    exportError = nil
    let paths = item.paths

    exportTask = Task { [weak self] in
      do {
        guard let service = self?.exportService else { return }
        let archive = try await service.exportDiagnostics(
          paths: paths,
          to: destinationDirectory
        )
        guard
          !Task.isCancelled,
          let self,
          self.exportGeneration == generation
        else { return }
        self.recentDiagnosticsDestinations =
          self.diagnosticsDestinationHistory.record(destinationDirectory)
        self.exportNotice = "已导出本场诊断包到 " + archive.lastPathComponent
        self.exportError = nil
        self.finishExport(generation: generation)
      } catch is CancellationError {
        guard let self, self.exportGeneration == generation else { return }
        self.finishExport(generation: generation)
      } catch {
        guard let self, self.exportGeneration == generation else { return }
        self.exportNotice = nil
        self.exportError = .diagnostics(error, of: item.title)
        self.finishExport(generation: generation)
      }
    }
  }

  public func cancelExport() {
    exportGeneration &+= 1
    exportTask?.cancel()
    exportTask = nil
    isExporting = false
    exportProgressText = nil
  }

  public func waitForExport() async {
    let task = exportTask
    await task?.value
  }

  private func finishExport(generation: UInt) {
    guard exportGeneration == generation else { return }
    exportTask = nil
    isExporting = false
    exportProgressText = nil
  }

  /// 点说话人名字:同一个人再点一次就取消筛选。
  /// 与高亮互斥:进「只看」时把高亮清掉(语义统一——正文里点名字也是这条路径,
  /// 高亮随之退出是设计,不是副作用)。
  /// 把一个人加进/移出「只看」。多选:看 1 和 3 就点两次,不用来回切。
  ///
  /// 换筛选会把可见行整组换掉,滚动偏移在新内容里指向别处,画面直接弹走
  /// (owner 2026-09-20「根本不知道看到哪里去了」)。所以换之前记下视口最上面
  /// 那一句的时间,换完发一次跳转落回同一处——那一句被筛掉了就落到最近的一句。
  public func toggleSpeakerFilter(_ speaker: String) {
    cancelTranscriptBatch()
    let anchor = transcriptViewportSeconds
    if speakerFilters.contains(speaker) {
      speakerFilters.remove(speaker)
    } else {
      speakerFilters.insert(speaker)
      speakerHighlight = nil
      speakerHighlightIndex = 0
    }
    if let anchor {
      transcriptJumpRequest = TranscriptJumpRequest(seconds: anchor)
    }
  }

  /// 全部看回来,同样落回原处。
  public func clearSpeakerFilters() {
    cancelTranscriptBatch()
    guard !speakerFilters.isEmpty else { return }
    let anchor = transcriptViewportSeconds
    speakerFilters = []
    if let anchor {
      transcriptJumpRequest = TranscriptJumpRequest(seconds: anchor)
    }
  }
}
