import SwiftUI

/// 「完整转写」页签的认名待办状态点(08-20 naming-first R4 拍板③,方案已评审):
/// 有未决预填建议时在页签标题旁亮一个与库列表状态点同语言的 6pt 圆点——
/// 取 `Tokens.Color.warn`(与「会后处理未完成」同一支警示色,
/// 不自造第二种提醒色),令牌自带浅/深两档,暗色两态随之自适应。不打扰但可发现:
/// 点开页签,命名行与建议横幅就在顶部。
/// 显隐收在本视图内(verification 红线 6):0 条时整点不存在,调用点无条件实例化。
struct TranscriptTabNamingBadge: View {
  let pendingCount: Int

  var body: some View {
    if pendingCount > 0 {
      Circle()
        .fill(Tokens.Color.warn)
        .frame(width: 6, height: 6)
        .accessibilityLabel("有 \(pendingCount) 条认名建议未处理")
        .help("有 \(pendingCount) 条认名建议未处理，先认名可让纪要更准")
        .runtimeAccessibilityIdentifier("library.tab.transcript.badge")
    }
  }
}
