import AppKit
import Combine
import JustSaidCore
import Observation
import os

/// 一场会刚被补上客户、项目。只换这一行，筛选、草稿、待办都不跟着动，所以不用 `MeetingTagSwap`。
struct MeetingTagFill {
  /// `MeetingLibraryItem.id`。目录可能已经换成另一场，还要核对编号。
  let itemID: String
  let meetingID: UUID
  let tags: MeetingTags

  func apply(to items: [MeetingLibraryItem]) -> [MeetingLibraryItem] {
    items.map { item in
      guard item.id == itemID, item.meetingID == meetingID else { return item }
      var item = item
      (item.client, item.project) = (tags.client, tags.project)
      return item
    }
  }
}

/// 收外面递来的「补客户、项目」请求。只有正式 App 调 `start()`，验证程序默认不收。
@MainActor @Observable
final class MeetingTagInbox {
  @ObservationIgnored let fills = PassthroughSubject<MeetingTagFill, Never>()
  @ObservationIgnored var onFill: (MeetingTagFill) -> Void = { _ in }
  @ObservationIgnored private let store: MeetingStore
  @ObservationIgnored private var handler: MeetingTagRequestHandler?
  @ObservationIgnored private var hasOtherInstance: @MainActor () -> Bool = { false }
  @ObservationIgnored private var watcher: (any DispatchSourceFileSystemObject)?
  @ObservationIgnored private var retries: Set<AnyCancellable> = []
  /// 上次因为还开着别的 JustSaid 没处理。
  @ObservationIgnored private var isWaitingForOther = false
  @ObservationIgnored private var isTidied = false
  @ObservationIgnored private var isRunning = false
  /// 处理途中又有动静，做完再扫一遍。
  @ObservationIgnored private var needsAnotherPass = false
  private nonisolated static let logger = Logger(subsystem: "com.justsaid.app", category: "library-actions")

  init(store: MeetingStore) { self.store = store }

  /// 两个通知中心只有验证程序换掉：往默认的中心发激活通知，会被当成真的占了前台。
  func start(
    directory: URL, notifications: NotificationCenter = .default,
    workspace: NotificationCenter = NSWorkspace.shared.notificationCenter, hasOtherInstance: @escaping @MainActor () -> Bool
  ) {
    guard handler == nil else { return }
    handler = MeetingTagRequestHandler(store: store, mailbox: MeetingTagMailbox(directory: directory))
    self.hasOtherInstance = hasOtherInstance
    // 盘没接上、写不进去时留下的，回到前台再试。
    notifications.publisher(for: NSApplication.didBecomeActiveNotification)
      .sink { [weak self] _ in
        self?.handler?.retryUnsaved()
        self?.scan()
      }.store(in: &retries)
    // 通知发来时，退出的那个已经不在运行列表里。
    workspace.publisher(for: NSWorkspace.didTerminateApplicationNotification)
      .sink { [weak self] _ in
        guard let self, isWaitingForOther else { return }
        scan()
      }.store(in: &retries)
    scan()
  }

  /// 先装监视再扫，两步之间放进来的也不会漏。
  private func scan() {
    guard let handler else { return }
    watch(handler.mailbox)
    guard !isRunning else {
      needsAnotherPass = true
      return
    }
    isRunning = true
    Task {
      repeat {
        needsAnotherPass = false
        await process()
      } while needsAnotherPass
      isRunning = false
    }
  }

  private func process() async {
    // 两个 JustSaid 各有各的锁，一起写会互相覆盖。
    isWaitingForOther = hasOtherInstance()
    guard !isWaitingForOther, let handler else { return }
    let tidies = !isTidied
    isTidied = true
    let tasks = await Task.detached(priority: .utility) {
      if tidies {
        do { try handler.mailbox.tidy() } catch { Self.log(error, "清理补标签回执") }
      }
      return handler.survey()
    }.value
    var written = 0
    for task in tasks {
      do {
        // 写入和换显示在主线程同一步里做完，中间插不进用户的改动。
        switch try self.handler?.settle(task) {
        case .written(let directory, let meetingID, let tags):
          let fill = MeetingTagFill(itemID: directory.standardizedFileURL.path, meetingID: meetingID, tags: tags)
          onFill(fill)
          fills.send(fill)
          written += 1
        case .unchanged, nil: break
        case .failed(let error): Self.log(error, "按请求读会议标签")
        case .unsaved(let error): Self.log(error, "按请求写会议标签")
        case .deferred: return
        }
      } catch { Self.log(error, "存补标签回执") }
      await Task.yield()
    }
    if written > 0 { Self.logger.info("按请求补了客户、项目 会议=\(written)") }
  }

  private func watch(_ mailbox: MeetingTagMailbox) {
    guard watcher == nil else { return }
    do { try mailbox.prepareRequests() } catch {
      Self.log(error, "建补标签请求文件夹")
      return
    }
    let descriptor = open(mailbox.requests.path, O_EVTONLY)
    guard descriptor >= 0 else { return }
    let source = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: descriptor, eventMask: [.write, .delete, .rename], queue: .main)
    source.setEventHandler { [weak self, weak source] in
      guard let self, let source else { return }
      // 文件夹被删掉或挪走，换一个新的看着。
      if !source.data.isDisjoint(with: [.delete, .rename]) {
        source.cancel()
        watcher = nil
      }
      scan()
    }
    source.setCancelHandler { close(descriptor) }
    source.activate()
    watcher = source
  }

  private nonisolated static func log(_ error: any Error, _ what: String) {
    let system = error as NSError
    logger.error("\(what, privacy: .public)失败 \(system.domain, privacy: .public) \(system.code)")
  }
}
