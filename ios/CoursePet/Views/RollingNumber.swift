// MARK: - 数字滚动动画（电费等数值变化时滚动到新值）
// iOS 16.1 兼容：不用 iOS 17 的 contentTransition(.numericText()) / phaseAnimator。
// 两种效果：
//   ① 入场：从 0 滚到目标值（"点进去后数字从较小的值变到现在的数字值"）
//   ② 变化：数值变了闪一下 + 缩放，强调"数据刷新了"
import SwiftUI

struct RollingNumber: View {
    let value: Double
    let unit: String
    var tint: Color = .primary
    var fontSize: CGFloat = 24
    /// 入场是否从 0 滚动上来
    var animateIn: Bool = true

    @State private var displayed: Double = 0
    @State private var hasAppeared = false
    @State private var flash: Bool = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text(String(format: "%.2f", displayed))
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
        .onAppear {
            guard !hasAppeared else { return }
            hasAppeared = true
            if animateIn {
                // 从 0 弹到目标值：0.6 秒的弹性滚动
                withAnimation(.spring(response: 0.7, dampingFraction: 0.75)) {
                    displayed = value
                }
            } else {
                displayed = value
            }
        }
        .onChange(of: value) { newValue in
            withAnimation(.spring(response: 0.5, dampingFraction: 0.85)) {
                displayed = newValue
            }
            flash = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                withAnimation(.easeOut(duration: 0.3)) { flash = false }
            }
        }
    }
}
