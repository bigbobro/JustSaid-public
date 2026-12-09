import Foundation

/// 把系统框架回调交给主 actor。用于没有写明在哪个线程调用的回调(不带 queue 的通知、面板的完成回调等)。
///
/// 在主线程上就地同步执行，时序与直接在回调里执行一样；在别的线程则异步切到主 actor。
/// 回调闭包本身要写成 `@Sendable`(不继承外层的主 actor 隔离):否则 Swift 6 会在闭包入口插主线程检查，
/// 回调不在主线程到达时直接崩，走不到这里。
enum MainActorDelivery {
  nonisolated static func run(_ body: @escaping @MainActor @Sendable () -> Void) {
    if Thread.isMainThread {
      // Safety invariant: 上一行已确认在主线程；主线程就是主 actor 的执行器。
      MainActor.assumeIsolated(body)
    } else {
      Task { @MainActor in body() }
    }
  }
}
