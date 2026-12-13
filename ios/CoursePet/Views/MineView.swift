// MARK: - 「我的」页：AI 入口 + 设置入口的统一容器
//
// 设计动机（用户反馈）：底部 5 个 tab 太挤，而且「设置」和「聊聊」是两个彼此无关
// 却又都"低频"的入口，各占一个 tab 性价比低。合并成「我的」后：
//   · 底部回到 4 个 tab（课表 / 事务 / 专注 / 我的），图标更大更好点
//   · 设置没有消失——它在「我的」的第一屏，只是不再占一个 tab 位
//   · AI 对话仍然一点就到（顶部大卡），不需要翻二级页
//
// 极简模式（intelligent.mode = false）时把 AI 卡整块隐藏，页面退化成纯设置入口，
// 与"关掉所有 AI 能力"的承诺一致。
import SwiftUI

struct MineView: View {
    @EnvironmentObject var dataManager: DataManager
    /// 订阅 FocusStore：概览条要显示「今日专注分钟」，不订阅的话
    /// 专注结束后回到本页数字还是旧的（body 里的计算属性不会自己重算）。
    @ObservedObject private var focusStore = FocusStore.shared
    /// 极简模式：隐藏 AI 相关入口
    let intelligentMode: Bool
    /// 跳去设置（父级负责切 tab）
    let onOpenSettings: () -> Void

    @State private var showChat = false

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop().ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        profileHeader
                        statStrip
                        if intelligentMode {
                            aiEntryCard
                        }
                        quickEntries
                        Spacer(minLength: 24)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                }
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .fullScreenCover(isPresented: $showChat) {
                AgentChatView()
                    .environmentObject(dataManager)
            }
        }
    }

    // MARK: ① 头部：宠物 + 当前账号

    private var profileHeader: some View {
        HStack(spacing: 14) {
            // 宠物形象：复用设置页那套（Bundle 内的 AppPetAssets/<charId>/pet_idle_0.png），
            // 缺图时用 emoji 兜底
            Group {
                if let img = SettingsView.shopPreviewImage(dataManager.charId) {
                    Image(uiImage: img).resizable().scaledToFit()
                } else {
                    Text("🐾").font(.system(size: 34))
                }
            }
            .frame(width: 64, height: 64)
            .background(Circle().fill(.ultraThinMaterial))

            VStack(alignment: .leading, spacing: 3) {
                Text(dataManager.petName)
                    .font(.title3.weight(.bold))
                HStack(spacing: 6) {
                    Text("Lv.\(dataManager.petLevel)")
                        .font(.caption.weight(.medium))
                    Text("·")
                    Text("连续 \(dataManager.getCheckInStreak()) 天")
                        .font(.caption)
                }
                .foregroundColor(.secondary)
            }
            Spacer()
        }
        .padding(.vertical, 8)
    }

    // MARK: ①·b 概览条
    //
    // 用户反馈「这一页看起来好空」——原布局只有头像 + 一张 AI 卡 + 一行设置，
    // 上滑之后下面是大片空白。这里补一排真正有意义的数据，让首屏信息密度立起来：
    // 本周课程数、今日专注时长、宠物亲密度。
    private var statStrip: some View {
        let today = focusStore.todaySummary()
        let weekCourses = dataManager.courses.count
        return HStack(spacing: 10) {
            statCell(value: "\(weekCourses)", unit: "门",
                     label: "课程", icon: "books.vertical.fill", tint: .blue)
            statCell(value: "\(today.minutes)", unit: "分",
                     label: "今日专注", icon: "timer", tint: .orange)
            statCell(value: "\(dataManager.petAffection)", unit: "",
                     label: "亲密度", icon: "heart.fill", tint: .pink)
        }
    }

    private func statCell(value: String, unit: String, label: String,
                          icon: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(tint)
                Text(label)
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(size: 22, weight: .semibold, design: .rounded))
                    .foregroundColor(.primary)
                if !unit.isEmpty {
                    Text(unit)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(GlassSurface(cornerRadius: 16, cheap: true))
    }

    // MARK: ② AI 入口（智能模式才有）

    /// 一张大卡直达对话。用大卡而不是列表行：
    /// 「聊聊」原本是独立 tab，是最高频入口之一，合并进「我的」后不能降级成一行小字。
    private var aiEntryCard: some View {
        Button {
            showChat = true
        } label: {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(LinearGradient(colors: [.indigo, .purple],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                    Image(systemName: "sparkles")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundColor(.white)
                }
                .frame(width: 48, height: 48)

                VStack(alignment: .leading, spacing: 2) {
                    Text("和\(dataManager.petName)聊聊")
                        .font(.headline)
                        .foregroundColor(.primary)
                    Text("问课表、记待办、查快递、聊心事")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .padding(16)
            .background(GlassSurface(cornerRadius: 20, cheap: true))
            // 同上：整卡可点，不能只有图标和文字能点中
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: ③ 快捷入口

    private var quickEntries: some View {
        VStack(spacing: 0) {
            entryRow(icon: "gearshape.fill", tint: .gray, title: "设置",
                     subtitle: "课表 · 提醒 · 外观 · 数据") {
                onOpenSettings()
            }
        }
        .padding(.vertical, 4)
        .background(GlassSurface(cornerRadius: 18, cheap: true))
    }
    private func entryRow(icon: String, tint: Color, title: String,
                          subtitle: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 28, height: 28)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(LinearGradient(colors: [tint, tint.opacity(0.72)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline).foregroundColor(.primary)
                    Text(subtitle).font(.caption2).foregroundColor(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            // 关键：Spacer 撑开的中间区域是透明的，SwiftUI 默认不把它算进点击范围，
            // 结果只有图标和文字能点中，行里大片留白点了没反应。
            // contentShape(Rectangle()) 把整行声明为命中区域。
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: 工具
}
