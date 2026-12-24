import SwiftUI

/// 设值菜单里的一项，当前值前面打勾。勾由系统菜单画：`Label(_, systemImage: "checkmark")` 的图标在 macOS 菜单里不出现。
struct MenuChoice: View {
  private let title: String
  private let isCurrent: Bool
  private let choose: () -> Void

  init(_ title: String, isCurrent: Bool, choose: @escaping () -> Void) {
    self.title = title
    self.isCurrent = isCurrent
    self.choose = choose
  }

  var body: some View { Toggle(title, isOn: Binding(get: { isCurrent }, set: { _ in choose() })) }
}
