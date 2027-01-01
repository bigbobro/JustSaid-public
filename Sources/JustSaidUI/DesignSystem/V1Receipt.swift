import SwiftUI

/// 回执：已复制、已导出、已加入待办、待办撤销、会中右键排除共用一种。可带安静的「撤销」「查看待办」。
struct V1Receipt<Actions: View>: View {
  let message: String
  @ViewBuilder var actions: () -> Actions

  var body: some View {
    HStack(spacing: Tokens.V1.Space.sm) {
      Text(message)
        .font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.ink)
        .lineLimit(1)
      // 没有动作时不放这一格，否则右边会多出一段间距。
      if Actions.self != EmptyView.self {
        HStack(spacing: Tokens.V1.Space.s2xs) { actions() }
          .buttonStyle(.v1Quiet)
          .fixedSize()
      }
    }
    .padding(.horizontal, Tokens.V1.Space.sm)
    .padding(.vertical, Tokens.V1.Space.s2xs)
    .frame(minHeight: V1ReceiptMetrics.minHeight)
    .background(Tokens.V1.Color.raised, in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.md))
    .overlay {
      RoundedRectangle(cornerRadius: Tokens.V1.Radius.md)
        .strokeBorder(Tokens.V1.Color.rule, lineWidth: Tokens.V1.Size.controlRuleWidth)
    }
  }
}

/// 回执占的地方。会出回执的列表在最后一行下面留这么高，滚到底时最后一行整行看得到。
enum V1ReceiptMetrics {
  static let minHeight = Tokens.V1.Size.control + Tokens.V1.Space.xs
  static let listBottomRoom = minHeight + 2 * Tokens.V1.Space.md
}

/// 会议库最后一场下面的空行，给回执留地方。
/// 不用滚动视图的 `contentInsets.bottom`：那一条里照样画着会议行，鼠标却点不到，强行转过去表格又会自己滚。
/// 不用一整行 72：没画过的行，表格先按 `libraryRow` 估高，停在底部再回来会短一截。所以按整行凑够。
package enum LibraryListTail {
  package static let rows = Int((V1ReceiptMetrics.listBottomRoom / Tokens.V1.Size.libraryRow).rounded(.up))
}

extension View {
  /// 把回执贴在这一列的右下角，内缩 `space-md`。挂在正文列（或待办中栏）上，不挂整页，
  /// 就不会压住右侧栏。显示多久由 `receipt` 的内容自己决定。
  func receiptCorner<Receipt: View>(@ViewBuilder _ receipt: () -> Receipt) -> some View {
    overlay(alignment: .bottomTrailing) { receipt().padding(Tokens.V1.Space.md) }
  }

  /// 只有一句话的回执：`message` 从无到有时出现，停 `dur-receipt` 后自己收起，新的替换旧的。
  /// 来源提前清空那句话也照样停满。来源不清空、又可能连着两次说同一句时，每次给一个新的 `event`。
  func receipt(_ message: String?, event: AnyHashable? = nil, identifier: String) -> some View {
    modifier(HeldReceipt(source: .init(message: message, event: event), identifier: identifier))
  }
}

private struct HeldReceipt: ViewModifier {
  struct Source: Equatable {
    let message: String?
    let event: AnyHashable?
  }

  struct Held: Equatable {
    let id = UUID()
    let message: String
  }

  let source: Source
  let identifier: String
  @State private var held: Held?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func body(content: Content) -> some View {
    content
      .receiptCorner {
        if let held {
          V1Receipt(message: held.message) {}
            .runtimeAccessibilityIdentifier(identifier)
            .transition(reduceMotion ? .identity : .asymmetric(
              insertion: .offset(y: Tokens.V1.Space.s2xs), removal: .opacity))
        }
      }
      .onChange(of: source, initial: true) { _, source in
        if let message = source.message {
          withAnimation(reduceMotion ? nil : .easeOut(duration: Tokens.V1.Motion.fast)) {
            held = Held(message: message)
          }
        }
      }
      .task(id: held?.id) {
        guard held != nil else { return }
        do { try await Task.sleep(for: .seconds(Tokens.V1.Motion.receipt)) } catch { return }
        held = nil
      }
  }
}
