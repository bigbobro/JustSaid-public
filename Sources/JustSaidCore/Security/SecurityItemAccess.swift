import Foundation
import Security
import Synchronization

/// 验证接缝只替换 Security.framework 的返回状态/结果，不替换凭证存储逻辑。
@_spi(KeychainVerification)
public protocol SecurityItemAccess: Sendable {
  func copyMatching(_ query: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus
  func copyMatchingNonInteractive(
    _ query: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?
  ) -> OSStatus
  func update(_ query: CFDictionary, _ attributes: CFDictionary) -> OSStatus
  func add(_ attributes: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus
  func delete(_ query: CFDictionary) -> OSStatus
}

@_spi(KeychainVerification)
public struct SystemSecurityItemAccess: SecurityItemAccess {
  // 普通调用只在进出时持锁，授权等待期间仅占用一个计数。
  // 只有非交互探测可以独占：从确认计数为零到恢复进程交互开关始终持锁。
  private static let activeInteractiveCalls = Mutex(0)

  private let backend: any SecurityItemAccess

  init() { backend = SecurityFrameworkItemAccess() }

  /// 注入最底层调用，验证时仍走同一进程的交互门。
  public init(backend: any SecurityItemAccess) { self.backend = backend }

  // 仅通知进程交互已空闲，不携带账户、凭证或结果。非交互探测不发，避免自触发。
  static let interactionEnded = Notification.Name("JustSaid.Security.interactionEnded")

  private func withInteractiveAccess(_ access: () -> OSStatus) -> OSStatus {
    Self.activeInteractiveCalls.withLock { $0 += 1 }
    defer {
      let idle = Self.activeInteractiveCalls.withLock { count in
        count -= 1
        return count == 0
      }
      if idle { NotificationCenter.default.post(name: Self.interactionEnded, object: nil) }
    }
    return access()
  }

  public func copyMatching(
    _ query: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?
  ) -> OSStatus {
    withInteractiveAccess { backend.copyMatching(query, result) }
  }

  public func copyMatchingNonInteractive(
    _ query: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?
  ) -> OSStatus {
    // 普通读取可能正在等授权。探测直接回未知，不等用户处理弹窗。
    Self.activeInteractiveCalls.withLockIfAvailable { activeCalls in
      guard activeCalls == 0 else { return errSecInteractionNotAllowed }
      return backend.copyMatchingNonInteractive(query, result)
    } ?? errSecInteractionNotAllowed
  }

  public func update(_ query: CFDictionary, _ attributes: CFDictionary) -> OSStatus {
    withInteractiveAccess { backend.update(query, attributes) }
  }

  public func add(_ attributes: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus {
    withInteractiveAccess { backend.add(attributes, result) }
  }

  public func delete(_ query: CFDictionary) -> OSStatus {
    withInteractiveAccess { backend.delete(query) }
  }
}

private struct SecurityFrameworkItemAccess: SecurityItemAccess {
  func copyMatching(_ query: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus {
    SecItemCopyMatching(query, result)
  }

  func copyMatchingNonInteractive(
    _ query: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?
  ) -> OSStatus {
    // LAContext 保护数据保护钥匙串。文件型实现读取数据时走 SecKeychainItemCopyContent，
    // 不使用 LAContext；只在这次查询期间关闭旧实现的交互。
    var wasAllowed = DarwinBoolean(false)
    let readStatus = SecKeychainGetUserInteractionAllowed(&wasAllowed)
    guard readStatus == errSecSuccess else { return readStatus }
    if wasAllowed.boolValue {
      let disableStatus = SecKeychainSetUserInteractionAllowed(false)
      guard disableStatus == errSecSuccess else { return disableStatus }
    }
    defer {
      if wasAllowed.boolValue { _ = SecKeychainSetUserInteractionAllowed(true) }
    }
    return SecItemCopyMatching(query, result)
  }

  func update(_ query: CFDictionary, _ attributes: CFDictionary) -> OSStatus {
    SecItemUpdate(query, attributes)
  }

  func add(_ attributes: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus {
    SecItemAdd(attributes, result)
  }

  func delete(_ query: CFDictionary) -> OSStatus {
    SecItemDelete(query)
  }
}
