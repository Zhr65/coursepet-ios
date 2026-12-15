// MARK: - 全局键盘收起
// 任何视图经 .dismissKeyboardOnTap() 修饰后，点击非输入区域即收起键盘。
// 用法：在表单/输入页最外层 ScrollView 或 ZStack 上加这个 modifier。
import SwiftUI

private struct DismissKeyboardOnTap: ViewModifier {
    func body(content: Content) -> some View {
        content
            .scrollDismissesKeyboard(.interactively)
            .contentShape(Rectangle())
            .onTapGesture {
                UIApplication.shared.sendAction(
                    #selector(UIResponder.resignFirstResponder),
                    to: nil, from: nil, for: nil)
            }
    }
}

extension View {
    /// 点击非键盘区域收起键盘（全局统一入口）
    func dismissKeyboardOnTap() -> some View {
        modifier(DismissKeyboardOnTap())
    }
}
