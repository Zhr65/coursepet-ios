// MARK: - 数字滚动动画（电费等数值变化时滚动到新值）
// iOS 16.1 兼容：不用 iOS 17 的 contentTransition(.numericText()) / phaseAnimator。
// 思路：用纵向滚轮列，靠 offset 滑到当前值（弹簧缓动）。
import SwiftUI

struct RollingNumber: View {
    let value: Double
    let unit: String
    var tint: Color = .primary
    var fontSize: CGFloat = 24
    /// 变化时短暂高亮（从橙/绿闪一下），强化"数据刷新了"的感知
    @State private var flash: Bool = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text(String(format: "%.2f", value))
                .font(.system(size: fontSize, weight: .bold, design: .rounded))
                .foregroundColor(flash ? .orange : tint)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .scaleEffect(flash ? 1.06 : 1)
                .animation(.spring(response: 0.45, dampingFraction: 0.8), value: flash)
            if !unit.isEmpty {
                Text(unit)
                    .font(.system(size: fontSize * 0.45))
                    .foregroundColor(.secondary)
            }
        }
        .onChange(of: value) { _ in
            flash = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                withAnimation(.easeOut(duration: 0.3)) { flash = false }
            }
        }
    }
}
