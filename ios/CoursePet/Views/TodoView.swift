// MARK: - 事务视图（已由 LifeView 取代，保留此文件仅为兼容旧引用）
//
// 2026-12 结构调整后，底部 tab 从 课表/事务/专注/我的 改为 课表/生活/学校/我的：
//   · 「事务」改名「生活」，内容改为 作业 / 快递 / 专注（记账 UI 删除）
//   · 新实现见 LifeView.swift
//   · 这个文件的 TodoView 已无任何引用，但保留一层薄壳以防外部 deep link 或
//     旧代码路径意外引用 —— 它直接转发到 LifeView，行为一致。
//
// 为什么不清空文件：XcodeGen 按目录收集源文件，删文件本身不影响构建，
// 但如果有遗漏的引用（Widget / Intent / 深链字符串），删掉会变成编译错误；
// 留一个转发壳的成本只有几行。
import SwiftUI

struct TodoView: View {
    var body: some View {
        LifeView()
    }
}

// MARK: - 添加作业（从旧 TodoView 原样搬来，逻辑未改）
//
// 保留在这个文件而不是 LifeView：LifeView 已经很长，而这块是独立表单，
// 挪过去只会让两个文件都更难读。访问级别是 internal（不是 private），
// 因为 LifeView 在另一个文件里要用它。
struct AddHomeworkView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var dataManager: DataManager

    // 表单状态
    @State private var title: String = ""
    // 用索引做选择值，避免课程重名时 Picker tag 冲突；0 固定为「不关联」
    @State private var courseIndex: Int = 0
    @State private var hasDueDate: Bool = false
    @State private var dueDate: Date = Date()
    // 校验错误提示
    @State private var errorMessage: String?

    /// 课程选项：第 0 项固定为「不关联」，其后是课程列表里的课程名
    private var courseOptions: [String] {
        ["不关联"] + dataManager.courses.map { $0.name }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("📝 作业信息") {
                    TextField("作业标题（必填）", text: $title)
                    Picker("关联课程", selection: $courseIndex) {
                        ForEach(courseOptions.indices, id: \.self) { index in
                            Text(courseOptions[index]).tag(index)
                        }
                    }
                }

                Section("⏰ 到期时间") {
                    Toggle("设置到期日期", isOn: $hasDueDate)
                    if hasDueDate {
                        DatePicker("到期日期", selection: $dueDate, displayedComponents: .date)
                    }
                }

                if let message = errorMessage {
                    Section {
                        Text(message)
                            .font(.caption)
                            .foregroundColor(.red)
                    }
                }

                Section {
                    Button {
                        saveHomework()
                    } label: {
                        Text("保存作业")
                            .font(.headline)
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                            .foregroundColor(.indigo)
                    }
                }
            }
            .navigationTitle("添加作业")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }

    // MARK: - 保存
    private func saveHomework() {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "请填写作业标题"
            return
        }
        errorMessage = nil

        let item = HomeworkItem(
            title: trimmed,
            courseName: courseIndex == 0 ? nil : courseOptions[courseIndex],
            dueDate: hasDueDate ? Calendar.current.startOfDay(for: dueDate) : nil
        )
        dataManager.addHomework(item)
        dismiss()
    }
}
