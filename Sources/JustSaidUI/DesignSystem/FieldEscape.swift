import AppKit
import SwiftUI

extension NSWindow {
  /// 输入法正在这个窗口的框里选字。
  var isComposingText: Bool { (firstResponder as? NSTextView)?.hasMarkedText() == true }
}

extension View {
  /// 框里、或框所在的一块里按 Esc。`onKeyPress` 比输入法先收到按键，
  /// 所以输入法正在选字时不接，Esc 只取消选字；`onExitCommand`、`cancelAction` 在输入法之后，不用这一层。
  func onFieldEscape(_ exit: @escaping () -> Void) -> some View {
    onKeyPress(.escape) {
      if NSApp.windows.contains(where: \.isComposingText) { return .ignored }
      exit()
      return .handled
    }
  }
}
