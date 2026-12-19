import JustSaidCore
import SwiftUI

/// The native drag image is also a standalone presentation component, without session simulation.
public struct TodoDragPreview: View {
  public let item: TodoItem
  public let now: Date
  public var query: String
  public var width: CGFloat
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  public init(item: TodoItem, now: Date, query: String = "", width: CGFloat) {
    self.item = item
    self.now = now
    self.query = query
    self.width = width
  }

  public var body: some View {
    HStack(alignment: .top, spacing: Tokens.V1.Space.sm) {
      Image(systemName: "circle")
        .font(.system(size: Tokens.V1.Size.checkBox))
        .foregroundStyle(Tokens.V1.Color.controlRule)
        .frame(width: Tokens.V1.Size.checkBox, height: Tokens.V1.Size.checkBox)
        .padding(.top, Tokens.V1.Space.s2xs)
      VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
        HStack(alignment: .top, spacing: Tokens.V1.Space.xs) {
          TodoHighlightedText(text: item.title, query: query)
            .font(Tokens.V1.Text.body.font).foregroundStyle(Tokens.V1.Color.ink)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
          if item.pinnedAt != nil {
            Image(systemName: "pin.fill").foregroundStyle(Tokens.V1.Color.accent)
              .frame(width: Tokens.V1.Size.controlSm, height: Tokens.V1.Size.controlSm)
          }
          Image(systemName: "ellipsis").foregroundStyle(Tokens.V1.Color.ink3)
            .frame(width: Tokens.V1.Size.controlSm, height: Tokens.V1.Size.controlSm)
        }
        metadata
      }
    }
    .padding(.vertical, Tokens.V1.Space.sm)
    .padding(.horizontal, Tokens.V1.Space.xs)
    .frame(width: width, alignment: .leading)
    // 深色下纸面和拖影同色、阴影看不出，靠 raised 底加一圈细线看出浮起（ui-polish C-14）。
    .background(Tokens.V1.Color.raised, in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm))
    .overlay(
      RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm)
        .strokeBorder(Tokens.V1.Color.rule, lineWidth: Tokens.V1.Size.controlRuleWidth)
    )
    .tokenShadow(Tokens.V1.Shadow.popNear)
    .tokenShadow(Tokens.V1.Shadow.popFar)
    .scaleEffect(reduceMotion ? 1 : Tokens.V1.Size.dragPreviewScale)
    .allowsHitTesting(false)
    .runtimeAccessibilityIdentifier("todos.drag.preview.\(item.id.uuidString)")
  }

  private var metadata: some View {
    TodoRowMetadata(
      item: item, now: now, assignee: TodoText.assignee(item.assignee), query: query,
      source: TodoRowSource.displayed(of: item, query: query)
    ) { $0.foregroundStyle(Tokens.V1.Color.accent) }
  }
}

struct TodoNativeDragSource: ViewModifier {
  @ObservedObject var model: TodoPageModel
  let item: TodoItem
  let width: CGFloat

  @ViewBuilder
  func body(content: Content) -> some View {
    if item.status == .open && item.removedAt == nil && model.canMutate {
      if #available(macOS 26.0, *) {
        source(content)
          .onDragSessionUpdated { session in
            switch session.phase {
            case .active: model.setActiveDragging(item.id)
            case .ended, .dataTransferCompleted: model.endDragging(item.id)
            case .initial: break
            @unknown default: break
            }
          }
      } else {
        // Earlier systems have no reliable cancellation callback. Source identity supports
        // isTargeted feedback, but never drives a placeholder or a dimmed pending shelf.
        source(content)
      }
    } else {
      content
    }
  }

  private var previewItem: TodoItem {
    var copy = item
    copy.title = model.displayTitle(item)
    if case .named = item.assignee { copy.assignee = .named(model.displayAssignee(item)) }
    return copy
  }

  private func source(_ content: Content) -> some View {
    content.onDrag {
      _ = model.recordDragSource(item.id)
      return NSItemProvider(object: item.id.uuidString as NSString)
    } preview: {
      TodoDragPreview(
        item: previewItem, now: model.now, query: model.query, width: width)
    }
  }
}
