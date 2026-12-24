import AppKit
import SwiftUI

extension View {
  /// 默认按钮是「取消」的系统确认框用，加在 `confirmationDialog` 外面。
  /// 一颗按钮只能有一个快捷键：「取消」接了回车，系统就不再把 Esc 给它。框开着时由这里接 Esc 收起。
  func escapeDismissesDialog(_ isPresented: Binding<Bool>) -> some View {
    modifier(EscapeDismissesDialog(isPresented: isPresented))
  }
}

extension EscapeKeyMonitor {
  /// 第一颗按钮就是「取消」的 `NSAlert` 用：它已经占了回车，Esc 由这里接，等于点它。框关掉后要 `remove()`。
  func clickFirstButton(of alert: NSAlert) {
    install { [weak alert] in alert?.buttons.first?.performClick(nil) }
  }
}

private struct EscapeDismissesDialog: ViewModifier {
  @Binding var isPresented: Bool
  @State private var escape = EscapeKeyMonitor()

  func body(content: Content) -> some View {
    content
      .onChange(of: isPresented) { _, presented in
        if presented { escape.install { isPresented = false } } else { escape.remove() }
      }
      .onDisappear { escape.remove() }
  }
}
