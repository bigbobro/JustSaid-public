import Foundation
import os
import Synchronization

extension MeetingPaths {
  package static var voiceprintFile: URL {
    URL.applicationSupportDirectory.appendingPathComponent("JustSaid/Voiceprints/profiles.json")
  }
}

package struct VoiceprintMeeting: Codable, Sendable {
  package enum Track: String, Codable, Sendable { case microphone, system, reading }
  package let meetingID: UUID
  package let date: Date
  package let track: Track
  package let ranges: [Range<Double>]
  let vector: [Float]
}

package struct VoiceprintProfile: Codable, Sendable, Identifiable {
  static let currentModel = "campplus-zh-en-advanced/2026-11-19"
  static let preprocessing = VoiceprintQuality.uncalibratedV1.version
  package let id: UUID
  package internal(set) var nickname: String
  package internal(set) var isSelf: Bool
  // 旧档案的 enabled=false 不区分停用原因，保守地保持暂停，直到用户明确恢复。
  fileprivate var recognitionRequested: Bool
  package var manuallyPaused: Bool { !recognitionRequested && !deletionPending }
  package var enabled: Bool { recognitionRequested && sufficient && !deletionPending }

  private enum CodingKeys: String, CodingKey {
    case id, nickname, isSelf, meetings, fused, modelVersion, preprocessingVersion, created, registered, deletionPending
    case recognitionRequested = "enabled"
  }
  package internal(set) var meetings: [VoiceprintMeeting]
  package internal(set) var fused: [Float]
  package let modelVersion: String
  package let preprocessingVersion: String
  package let created: Date
  package internal(set) var registered: Date
  package internal(set) var deletionPending = false

  package var compatible: Bool {
    modelVersion == Self.currentModel && preprocessingVersion == Self.preprocessing
  }

  var participates: Bool { enabled && compatible }

  package var sufficient: Bool {
    if !isSelf { return !meetings.isEmpty }
    if meetings.contains(where: { $0.track == .reading }) { return true }
    // 旧版会议来源仍按原来的天数判断。
    return Set(meetings.map { Calendar.current.startOfDay(for: $0.date) }).count
      >= VoiceprintQuality.uncalibratedV1.minimumDays
  }

  mutating func recompute() throws {
    fused = meetings.isEmpty ? [] : try VoiceprintFusion.fuse(meetings: meetings.map { [$0.vector] })
  }
}

package struct VoiceprintSnapshot: Codable, Sendable {
  var schema = 1
  package internal(set) var generation = 0
  package internal(set) var profiles: [VoiceprintProfile] = []

  package var active: [VoiceprintProfile] {
    profiles.filter(\.participates)
  }

  func validate() throws {
    guard schema == 1, generation >= 0, generation < Int.max - 1,
      Set(profiles.map(\.id)).count == profiles.count,
      profiles.count(where: \.isSelf) <= 1 else { throw VoiceprintStore.Error.invalid }
    for profile in profiles {
      let meetings = profile.meetings
      guard !profile.nickname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        !profile.modelVersion.isEmpty, !profile.preprocessingVersion.isEmpty,
        !profile.recognitionRequested || !profile.deletionPending,
        Set(meetings.map(\.meetingID)).count == meetings.count,
        meetings.allSatisfy({ meeting in
          !meeting.ranges.isEmpty && meeting.ranges.allSatisfy { $0.lowerBound >= 0 && !$0.isEmpty }
            && (!profile.compatible || meeting.vector.count == 192)
        }) else { throw VoiceprintStore.Error.invalid }
      var copy = profile
      try copy.recompute()
      guard copy.fused == profile.fused else { throw VoiceprintStore.Error.invalid }
    }
  }
}

/// 单一写入者。署名提交和删除回调在同一个 actor 内同步完成，不能跨 await 检查代次。
package actor VoiceprintStore {
  package enum Error: Swift.Error { case invalid, stale, insufficient }
  package static let didChange = Notification.Name("JustSaid.voiceprintProfilesDidChange")
  package static let shared = VoiceprintStore(file: MeetingPaths.voiceprintFile)
  private let file: URL
  // 清空会删除文件。进程内仍可能有等待提交的旧任务，不能从零重新计数。
  private var lastGeneration = 0
  package init(file: URL) { self.file = file }

  // 统一日志自带时间、进程名和 PID。只记录观察点，不把读取进程当成删除者。
  private static let reportedMissing = Atomic(false)
  private static let logger = Logger(subsystem: "com.justsaid.app", category: "VoiceprintStore")

  package func snapshot(source: StaticString = #fileID, line: UInt = #line) throws -> VoiceprintSnapshot {
    var info = stat()
    guard lstat(file.path, &info) == 0 else {
      if errno == ENOENT {
        if Self.reportedMissing.exchange(true, ordering: .relaxed) {
          return VoiceprintSnapshot(generation: lastGeneration)
        }
        let directoryMissing = lstat(file.deletingLastPathComponent().path, &info) != 0 && errno == ENOENT
        let missing = directoryMissing ? "directory" : "file"
        Self.logger.notice("load missing=\(missing, privacy: .public) source=\(source, privacy: .public):\(line)")
        return VoiceprintSnapshot(generation: lastGeneration)
      }
      throw Error.invalid
    }
    guard info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFREG,
      info.st_mode & 0o777 == 0o600 else { throw Error.invalid }
    let value = try JSONDecoder().decode(VoiceprintSnapshot.self, from: Data(contentsOf: file))
    try value.validate()
    Self.reportedMissing.store(false, ordering: .relaxed)
    lastGeneration = max(lastGeneration, value.generation)
    return value
  }

  package func withCurrentGeneration<T: Sendable>(
    _ generation: Int, source: StaticString = #fileID, line: UInt = #line, perform: @Sendable () throws -> T
  ) throws -> T {
    guard try snapshot(source: source, line: line).generation == generation else { throw Error.stale }
    try Task.checkCancellation()
    return try perform()
  }

  private func update(
    source: StaticString, line: UInt,
    _ change: (inout VoiceprintSnapshot) throws -> Void
  ) throws {
    var next = try snapshot(source: source, line: line)
    let previousProfiles = next.profiles.count
    try change(&next)
    next.generation += 1
    try next.validate()
    let directory = file.deletingLastPathComponent()
    let fm = FileManager.default
    try fm.createDirectory(at: directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let attributes = try fm.attributesOfItem(atPath: directory.path)
    guard attributes[.type] as? FileAttributeType == .typeDirectory,
      attributes[.ownerAccountID] as? UInt32 == geteuid(),
      attributes[.posixPermissions] as? Int == 0o700 else { throw Error.invalid }
    // 不计本次原子替换的临时文件。诊断取数失败不能影响保存。
    func fileCount() -> Int? {
      try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey])
        .count { try $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true }
    }
    let before = fileCount()
    let temp = directory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: temp) }
    guard fm.createFile(atPath: temp.path, contents: try JSONEncoder().encode(next),
      attributes: [.posixPermissions: 0o600]) else { throw Error.invalid }
    try Task.checkCancellation()
    guard rename(temp.path, file.path) == 0 else { throw Error.invalid }
    Self.reportedMissing.store(false, ordering: .relaxed)
    if let before, let after = fileCount(), after < before {
      Self.logger.notice("save files=\(before)->\(after) source=\(source, privacy: .public):\(line)")
    } else if next.profiles.count < previousProfiles {
      Self.logger.notice("save profiles=\(previousProfiles)->\(next.profiles.count) source=\(source, privacy: .public):\(line)")
    }
    lastGeneration = next.generation
    NotificationCenter.default.post(name: Self.didChange, object: nil)
  }

  @discardableResult
  package func register(
    _ meetings: [VoiceprintMeeting], nickname: String, isSelf: Bool,
    replacing id: UUID? = nil, append: Bool = false, generation: Int,
    source: StaticString = #fileID, line: UInt = #line
  ) throws -> UUID {
    let target = id ?? UUID()
    try update(source: source, line: line) { state in
      guard generation == state.generation else { throw Error.stale }
      let old = state.profiles.first { $0.id == target }
      guard !meetings.isEmpty, id == nil || old != nil, old?.deletionPending != true,
        !append || old?.compatible == true else { throw Error.invalid }
      let now = Date()
      var saved = append ? old?.meetings ?? [] : []
      saved.removeAll { existing in meetings.contains { $0.meetingID == existing.meetingID } }
      var profile = VoiceprintProfile(
        id: target, nickname: nickname, isSelf: isSelf, recognitionRequested: old?.recognitionRequested ?? true,
        meetings: saved + meetings, fused: [], modelVersion: VoiceprintProfile.currentModel,
        preprocessingVersion: VoiceprintProfile.preprocessing, created: old?.created ?? now,
        registered: now)
      try profile.recompute()
      guard profile.sufficient || append else { throw Error.insufficient }
      state.profiles.removeAll { $0.id == target }
      state.profiles.append(profile)
    }
    return target
  }

  package enum Edit: Sendable {
    case nickname(String), enabled(Bool), isSelf(Bool), removeMeeting(UUID)
  }

  package func edit(_ id: UUID, _ edit: Edit, source: StaticString = #fileID, line: UInt = #line) throws {
    try update(source: source, line: line) { state in
      guard let index = state.profiles.firstIndex(where: { $0.id == id && !$0.deletionPending })
      else { throw Error.invalid }
      var profile = state.profiles[index]
      switch edit {
      case .nickname(let name): profile.nickname = name
      case .enabled(let enabled):
        guard !enabled || (profile.sufficient && profile.compatible) else { throw Error.insufficient }
        profile.recognitionRequested = enabled
      case .isSelf(let value):
        if value {
          for i in state.profiles.indices { state.profiles[i].isSelf = false }
        }
        profile.isSelf = value
      case .removeMeeting(let meeting):
        profile.meetings.removeAll { $0.meetingID == meeting }
        try profile.recompute()
      }
      state.profiles[index] = profile
    }
  }

  /// nil 表示全部清空。先持久化停用，署名清理失败或中断时可重试。
  package func forget(
    _ id: UUID?, source: StaticString = #fileID, line: UInt = #line,
    purge: @Sendable (Set<UUID>) throws -> Void
  ) throws {
    let current: VoiceprintSnapshot
    do {
      current = try snapshot(source: source, line: line)
    } catch {
      guard id == nil else { throw error }
      // 仅明确要求全清时允许绕过损坏内容，仍需核对受控文件和父目录。
      try clearFile(source: source, line: line) { try purge([]) }
      return
    }
    let ids = Set(current.profiles.filter { id == nil || $0.id == id }.map(\.id))
    if !ids.isEmpty {
      try update(source: source, line: line) { state in
        for i in state.profiles.indices where ids.contains(state.profiles[i].id) {
          state.profiles[i].recognitionRequested = false
          state.profiles[i].deletionPending = true
        }
      }
    }
    if id == nil {
      try clearFile(source: source, line: line) { try purge(ids) }
    } else if !ids.isEmpty {
      try purge(ids)
      try update(source: source, line: line) { $0.profiles.removeAll { ids.contains($0.id) } }
    }
  }

  private func clearFile(source: StaticString, line: UInt, purge: () throws -> Void) throws {
    var info = stat()
    let exists = lstat(file.path, &info) == 0
    if exists {
      guard info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFREG,
        lstat(file.deletingLastPathComponent().path, &info) == 0,
        info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFDIR,
        info.st_mode & 0o777 == 0o700 else { throw Error.invalid }
    } else if errno != ENOENT { throw Error.invalid }
    try purge()
    if exists {
      guard unlink(file.path) == 0 else { throw Error.invalid }
      Self.logger.notice("clear unlinked=1 source=\(source, privacy: .public):\(line)")
    }
    lastGeneration += 1
    NotificationCenter.default.post(name: Self.didChange, object: nil)
  }
}

package enum VoiceprintMode: Sendable {
  case disabled, selfOnly, all

  // 本人和熟人均需主动登记。没有运行时覆盖入口。
  package static let current: Self = .all
  package var includesSelf: Bool { self != .disabled }
  package var includesAcquaintances: Bool { self == .all }

  private func includes(_ profile: VoiceprintProfile) -> Bool {
    profile.isSelf ? includesSelf : includesAcquaintances
  }

  // 只在导入任务的值副本上暂停范围外的档案，沿用同稿重算保留旧绑定的规则。
  // 不改库、代次或用户选择。提取准入和最终排名必须使用同一份快照。
  func importSnapshot(_ library: VoiceprintSnapshot) -> VoiceprintSnapshot {
    var result = library
    for i in result.profiles.indices where !includes(result.profiles[i]) {
      result.profiles[i].recognitionRequested = false
    }
    return result
  }

  package func displayNames(_ library: VoiceprintSnapshot) -> [UUID: String] {
    var result = library
    result.profiles.removeAll { !includes($0) }
    return result.displayNames
  }
}
