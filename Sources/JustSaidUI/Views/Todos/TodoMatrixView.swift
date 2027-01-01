import JustSaidCore
import SwiftUI

struct TodoMatrixView: View {
  @ObservedObject var model: TodoPageModel
  var onOpenSource: (URL, TimeInterval?) -> Void
  @Environment(\.workspaceTopHeight) private var topHeight
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var shelfContentHeight = Tokens.V1.Size.controlLg + Tokens.V1.Space.md * 2

  var body: some View {
    GeometryReader { geometry in
      let narrow = TodoRowView.isNarrow(
        geometry.size.width / 2 - Tokens.V1.Size.pagePad - Tokens.V1.Space.lg)
      // 弹层的箭头要落在整个四格的右缘外：左列的行还差半幅宽，两列的外内边距不同，再减掉差值。
      let leadingOffset = geometry.size.width / 2 - (Tokens.V1.Size.pagePad - Tokens.V1.Space.lg)
      VStack(spacing: 0) {
        VStack(spacing: 0) {
          HStack(spacing: 0) {
            cell(
              .importantUrgent, items: model.board.importantUrgent, narrow: narrow, rule: .both,
              popoverOffset: leadingOffset)
            cell(
              .importantNotUrgent, items: model.board.importantNotUrgent, narrow: narrow, rule: .bottom)
          }.frame(maxHeight: .infinity)
          HStack(spacing: 0) {
            cell(
              .urgentNotImportant, items: model.board.urgentNotImportant, narrow: narrow,
              rule: .trailing, popoverOffset: leadingOffset)
            cell(.neither, items: model.board.neither, narrow: narrow, rule: .none)
          }.frame(maxHeight: .infinity)
        }
        .frame(maxHeight: .infinity)
        shelf(maxHeight: geometry.size.height / 3)
      }
    }
    .runtimeAccessibilityIdentifier("todos.matrix")
  }

  private enum CellRule: Equatable { case both, bottom, trailing, none }

  private var cellPadding: CGFloat {
    topHeight == Tokens.V1.Size.barHeight ? Tokens.V1.Space.md : Tokens.V1.Space.lg
  }

  private func cell(
    _ quadrant: TodoQuadrant, items: [TodoItem], narrow: Bool, rule: CellRule,
    popoverOffset: CGFloat = 0
  ) -> some View {
    let hovering = model.dragHoverTarget == quadrant && model.canTargetDrag(quadrant)
    let confirming = model.move?.target == quadrant
    let leadingColumn = quadrant == .importantUrgent || quadrant == .urgentNotImportant
    let important = quadrant == .importantUrgent || quadrant == .importantNotUrgent
    let surface = important ? Tokens.V1.Color.warmPaper : Tokens.V1.Color.paper
    return VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
      HStack(spacing: Tokens.V1.Space.xs) {
        Text(TodoText.quadrantTitle(quadrant))
          .font(Tokens.V1.Text.title.font)
          .foregroundStyle(Tokens.V1.Color.readInk)
        V1CountText(items.count)
        Spacer(minLength: 0)
        if hovering {
          Text("松手后确认要改的字段")
            .font(Tokens.V1.Text.micro.font).foregroundStyle(Tokens.V1.Color.accent)
            .runtimeAccessibilityIdentifier("todos.drag.target-hint.\(quadrant.rawValue)")
        }
      }
      .frame(minHeight: Tokens.V1.Text.title.lineHeight)
      .help(TodoText.quadrantHint(quadrant))
      .modifier(TodoMovePopoverAnchor(model: model, anchor: .quadrant(quadrant)))
      if items.isEmpty {
        Text(model.filtering ? TodoText.quadrantFiltered : TodoText.quadrantEmpty)
          .font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.quietInk)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
          .runtimeAccessibilityIdentifier("todos.quadrant.\(quadrant.rawValue).empty")
      } else {
        ScrollView {
          VStack(spacing: 0) {
            ForEach(items) { item in
              TodoRowView(
                model: model, item: item, narrow: narrow, inMatrix: true, showsPriority: false,
                popoverTrailingOffset: popoverOffset, onOpenSource: onOpenSource
              )
              .runtimeAccessibilityIdentifier(
                "todos.cell.\(quadrant.rawValue).\(item.id.uuidString)")
            }
          }
        }
      }
    }
    // 外侧和页边对齐，中线两侧收窄。
    .padding(.vertical, cellPadding)
    .padding(.leading, leadingColumn ? Tokens.V1.Size.pagePad : Tokens.V1.Space.lg)
    .padding(.trailing, leadingColumn ? Tokens.V1.Space.lg : Tokens.V1.Size.pagePad)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(hovering ? Tokens.V1.Color.accentSoft : surface)
    .contentShape(Rectangle())
    .overlay(alignment: .trailing) {
      if rule == .both || rule == .trailing {
        Rectangle().fill(Tokens.V1.Color.matrix).frame(width: Tokens.V1.Size.controlRuleWidth)
      }
    }
    .overlay(alignment: .bottom) {
      if rule == .both || rule == .bottom {
        Rectangle().fill(Tokens.V1.Color.matrix).frame(height: Tokens.V1.Size.controlRuleWidth)
      }
    }
    .overlay {
      if hovering {
        Rectangle().strokeBorder(Tokens.V1.Color.accent, lineWidth: Tokens.V1.Size.controlRuleWidth)
          .allowsHitTesting(false)
          .runtimeAccessibilityIdentifier("todos.drag.target.\(quadrant.rawValue)")
      } else if confirming {
        Rectangle().strokeBorder(Tokens.V1.Color.accent, lineWidth: Tokens.V1.Size.controlRuleWidth)
          .allowsHitTesting(false)
          .runtimeAccessibilityIdentifier("todos.move.target.\(quadrant.rawValue)")
      }
    }
    .animation(reduceMotion ? nil : .easeOut(duration: Tokens.V1.Motion.fast), value: hovering)
    .animation(reduceMotion ? nil : .easeOut(duration: Tokens.V1.Motion.base), value: confirming)
    .dropDestination(for: String.self) { values, _ in
      guard let raw = values.first, let id = UUID(uuidString: raw) else { return false }
      defer { model.endDragging(id) }
      return model.beginQuadrantMove(id, to: quadrant)
    } isTargeted: { targeted in
      model.updateDragHover(quadrant, isTargeted: targeted)
    }
    .runtimeAccessibilityIdentifier("todos.quadrant.\(quadrant.rawValue)")
  }

  private func shelf(maxHeight: CGFloat) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
        HStack(spacing: Tokens.V1.Space.xs) {
          Text(TodoText.quadrantTitle(.duePending))
            .font(Tokens.V1.Text.title.font)
            .foregroundStyle(Tokens.V1.Color.warn)
          V1CountText(model.board.duePending.count)
        }
        .frame(minHeight: Tokens.V1.Text.title.lineHeight)
        .runtimeAccessibilityIdentifier("todos.quadrant.duePending")
        .modifier(TodoMovePopoverAnchor(model: model, anchor: .quadrant(.duePending)))
        if model.board.duePending.isEmpty {
          Text(TodoText.quadrantEmpty).font(Tokens.V1.Text.meta.font).foregroundStyle(
            Tokens.V1.Color.quietInk)
        } else {
          VStack(spacing: 0) {
            ForEach(model.board.duePending) { item in
              TodoRowView(
                model: model, item: item, inMatrix: true, showsPendingDue: false,
                onOpenSource: onOpenSource)
                .runtimeAccessibilityIdentifier("todos.cell.duePending.\(item.id.uuidString)")
            }
          }
        }
      }
      .padding(.vertical, Tokens.V1.Space.md)
      .padding(.horizontal, Tokens.V1.Size.pagePad)
      .frame(maxWidth: .infinity, alignment: .leading)
      .onGeometryChange(for: CGFloat.self) {
        $0.size.height
      } action: {
        shelfContentHeight = $0
      }
    }
    .frame(height: min(maxHeight, shelfContentHeight))
    .contentShape(Rectangle())
    .overlay(alignment: .top) {
      Rectangle().fill(Tokens.V1.Color.matrix).frame(height: Tokens.V1.Size.controlRuleWidth)
    }
    .overlay {
      if model.move?.target == .duePending {
        Rectangle().strokeBorder(Tokens.V1.Color.accent, lineWidth: Tokens.V1.Size.controlRuleWidth)
          .allowsHitTesting(false)
          .runtimeAccessibilityIdentifier("todos.move.target.duePending")
      }
    }
    .opacity(model.activeDraggingID == nil ? 1 : Tokens.V1.Feedback.disabledOpacity)
    .overlay {
      if model.activeDraggingID != nil {
        Color.clear.allowsHitTesting(false)
          .runtimeAccessibilityIdentifier("todos.drag.pending-dim")
      }
    }
    .animation(
      reduceMotion ? nil : .easeOut(duration: Tokens.V1.Motion.fast),
      value: model.activeDraggingID)
  }
}
