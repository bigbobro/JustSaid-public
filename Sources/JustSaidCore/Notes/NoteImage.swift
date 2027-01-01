import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// 详情和本机检索只读这份小记录。放大、删除、导出和给出地址时才复核原图。
package struct NoteImage: Codable, Equatable, Sendable, Identifiable {
  package let id: UUID
  package let meetingID: UUID
  package let elapsed: TimeInterval
  package let pastedAt: Date
  package var caption: String
  package let thumbnail: Data
  package enum Format: String, Codable, Sendable { case png, tiff, jpeg }
  package let format: Format
  package let digest: String
  package var recognizedText: String?

  // 按当前会议权限加载的本机投影。原件、撤销和普通导出不把它当作手写记录。
  package var summary: String?
  private enum CodingKeys: CodingKey {
    case id, meetingID, elapsed, pastedAt, caption, thumbnail, format, digest, recognizedText
  }
  var originalRecord: Self {
    var copy = self
    copy.summary = nil
    return copy
  }

  fileprivate var filename: String { "original." + format.rawValue }
  package var timestamp: String { NotesWriter.formatTimestamp(elapsed) }

  package func matches(_ query: String) -> Bool {
    caption.localizedStandardContains(query) || summary?.localizedStandardContains(query) == true
      || recognizedText?.localizedStandardContains(query) == true
  }

  /// 唯一进入普通补充记录的字段是手写配文。保留旧文件全部字节。
  private static func appendingCaptions(_ images: [Self], to original: Data) -> Data {
    var data = original
    for image in images where !image.caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      if !data.isEmpty, data.last != 10 { data.append(10) }
      let line = NotesWriter.line(elapsed: image.elapsed, text: image.caption, suffix: nil)
      data.append(contentsOf: (line + "\n").utf8)
    }
    return data
  }

  package static func text(_ notes: String?, images: [Self]) -> String? {
    let data = appendingCaptions(images, to: Data((notes ?? "").utf8))
    return data.isEmpty ? nil : String(decoding: data, as: UTF8.self)
  }

  package struct Snapshot: Sendable {
    package var record: NoteImage
    package let original: Data

    package init(original: Data, meetingID: UUID, elapsed: TimeInterval, pastedAt: Date) throws {
      guard original.count <= 64 * 1024 * 1024,
        let source = CGImageSourceCreateWithData(original as CFData, nil),
        let type = CGImageSourceGetType(source) as String?,
        let format = [UTType.png.identifier: Format.png, UTType.tiff.identifier: .tiff, UTType.jpeg.identifier: .jpeg][type],
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
        let width = properties[kCGImagePropertyPixelWidth] as? Int,
        let height = properties[kCGImagePropertyPixelHeight] as? Int,
        width > 0, height > 0, width <= 64_000_000 / height,
        let preview = CGImageSourceCreateThumbnailAtIndex(source, 0, [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: 256
        ] as CFDictionary)
      else { throw CocoaError(.fileReadCorruptFile) }
      let png = NSMutableData()
      guard let destination = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil)
      else { throw CocoaError(.fileWriteUnknown) }
      CGImageDestinationAddImage(destination, preview, nil)
      guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
      self.original = original
      record = NoteImage(
        id: UUID(), meetingID: meetingID, elapsed: elapsed, pastedAt: pastedAt, caption: "",
        thumbnail: png as Data, format: format, digest: MinutesFingerprint.hex(of: original))
    }

    fileprivate init(record: NoteImage, original: Data) {
      self.record = record
      self.original = original
    }

    package mutating func recognize() {
      let request = VNRecognizeTextRequest()
      request.automaticallyDetectsLanguage = true
      request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
      do {
        try VNImageRequestHandler(data: original, options: [:]).perform([request])
        record.recognizedText = request.results?.compactMap { $0.topCandidates(1).first?.string }
          .joined(separator: "\n")
      } catch {
        record.recognizedText = nil
      }
    }
  }

  fileprivate var name: String { "note-image-" + id.uuidString }

  fileprivate static func read(_ directory: URL, meetingID: UUID) throws -> Self {
    let file = directory.appendingPathComponent("record.plist")
    guard (try directory.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink == false,
      try regular(file, limit: 4 * 1024 * 1024)
    else { throw NoteChanged() }
    let record = try PropertyListDecoder().decode(Self.self, from: Data(contentsOf: file))
    guard record.meetingID == meetingID, record.name == directory.lastPathComponent,
      record.elapsed.isFinite, (0...Double(Int32.max)).contains(record.elapsed)
    else { throw NoteChanged() }
    return record
  }

  fileprivate static func regular(_ url: URL, limit: Int) throws -> Bool {
    let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
    guard try FileManager.default.attributesOfItem(atPath: url.path)[.referenceCount] as? Int == 1 else { return false }
    return values.isSymbolicLink == false && values.isRegularFile == true && (values.fileSize ?? Int.max) <= limit
  }
}

extension MeetingStore {
  package func noteImages(at paths: MeetingPaths, meetingID: UUID) -> [NoteImage] {
    synchronized {
      guard let names = try? FileManager.default.contentsOfDirectory(atPath: paths.directory.path),
        names.contains(where: { $0.hasPrefix("note-image-") }),
        (try? MeetingIdentity.verify(directory: paths.directory, expected: meetingID)) != nil,
        fileOfAnotherMeeting(at: paths) == nil else { return [] }
      return names.filter { $0.hasPrefix("note-image-") }.compactMap {
        try? NoteImage.read(paths.directory.appendingPathComponent($0), meetingID: meetingID)
      }.sorted { ($0.elapsed, $0.pastedAt, $0.id.uuidString) < ($1.elapsed, $1.pastedAt, $1.id.uuidString) }
    }
  }

  /// 普通浏览可以跳过坏项，导出不能把缺图的包当成完整包交付。
  func imagesForExport(at paths: MeetingPaths, meetingID: UUID) throws -> [NoteImage] {
    try synchronized {
      try MeetingIdentity.verify(directory: paths.directory, expected: meetingID)
      let names = try FileManager.default.contentsOfDirectory(atPath: paths.directory.path)
        .filter { $0.hasPrefix("note-image-") && UUID(uuidString: String($0.dropFirst("note-image-".count))) != nil }
      let images = noteImages(at: paths, meetingID: meetingID)
      guard images.count == names.count else { throw NoteChanged() }
      return images
    }
  }

  /// 只有显式取补充记录时才给 Agent 地址。地址来自本场固定文件名，绝不信任元数据里的路径。
  package func imageAddress(_ image: NoteImage, at paths: MeetingPaths) throws -> URL {
    _ = try noteImage(image, at: paths)
    return paths.directory.appendingPathComponent(image.name).appendingPathComponent(image.filename)
  }

  package func saveNoteImage(_ snapshot: NoteImage.Snapshot, at paths: MeetingPaths) throws {
    let image = snapshot.record
    let encoded = try PropertyListEncoder().encode(image)
    guard encoded.count <= 4 * 1024 * 1024 else { throw CocoaError(.fileWriteUnknown) }
    try synchronized {
      try MeetingIdentity.verify(directory: paths.directory, expected: image.meetingID)
      try requireSingleMeeting(at: paths)
      let fm = FileManager.default
      let stage = paths.directory.appendingPathComponent(".staging-" + UUID().uuidString)
      try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      defer { try? fm.removeItem(at: stage) }
      try snapshot.original.write(to: stage.appendingPathComponent(image.filename), options: .withoutOverwriting)
      try encoded.write(to: stage.appendingPathComponent("record.plist"), options: .withoutOverwriting)
      try fm.moveItem(at: stage, to: paths.directory.appendingPathComponent(image.name))
    }
  }

  package func noteImage(_ image: NoteImage, at paths: MeetingPaths, removing: Bool = false) throws -> NoteImage.Snapshot {
    try synchronized {
      try MeetingIdentity.verify(directory: paths.directory, expected: image.meetingID)
      try requireSingleMeeting(at: paths)
      let directory = paths.directory.appendingPathComponent(image.name)
      let file = directory.appendingPathComponent(image.filename)
      guard try NoteImage.read(directory, meetingID: image.meetingID) == image.originalRecord,
        try NoteImage.regular(file, limit: 64 * 1024 * 1024)
      else { throw NoteChanged() }
      let data = try Data(contentsOf: file)
      guard MinutesFingerprint.hex(of: data) == image.digest else { throw NoteChanged() }
      if removing {
        let fm = FileManager.default
        guard try Set(fm.contentsOfDirectory(atPath: directory.path)) == [image.filename, "record.plist"]
        else { throw NoteChanged() }
        let removed = paths.directory.appendingPathComponent(".removed-" + UUID().uuidString)
        imageReads.invalidate(paths, image: image.id)
        try fm.moveItem(at: directory, to: removed)
        do { try fm.removeItem(at: removed) } catch {
          try? fm.moveItem(at: removed, to: directory)
          throw error
        }
      }
      return NoteImage.Snapshot(record: image, original: data)
    }
  }
}
