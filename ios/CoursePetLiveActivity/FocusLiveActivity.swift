// MARK: - 专注计时灵动岛 Widget（正计时：显示已专注多久，暂停时停住）
import ActivityKit
import SwiftUI
import WidgetKit

struct FocusLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: FocusActivityAttributes.self) { context in
            // ── 锁屏横幅 ──
            // 这里曾经是 .padding(15) 直接贴内容：iOS 会把 Activity 卡片的外边距
            // 用系统默认底色（灰）填满，于是胶囊外面多出一圈"长方形灰框"。
            // 正确姿势是给内容套 containerBackground —— 系统据此把整块背景接管，
            // 外边距不再单独上色，露出来的就是内容自己的形状。
            //
            // 注意：containerBackground(for: .activity) 是 iOS 16.2+ 的 API，
            // 而本项目 deploymentTarget 是 16.1，直接调会编译失败，故做可用性分支。
            bannerContent(context)
        } dynamicIsland: { context in
            DynamicIsland {
                // ── 展开区：宠物 + 任务名 + 正计时 ──
                DynamicIslandExpandedRegion(.leading) {
                    LiveActivitySafePet(
                        action: context.state.petAction,
                        charId: context.state.charId,
                        size: 40,
                        swing: true
                    )
                }
                DynamicIslandExpandedRegion(.center) {
                    Text("\(context.state.paused ? "已暂停" : "专注中") · \(context.attributes.taskName)")
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .padding(.horizontal, 2)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    elapsedText(context)
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(context.state.paused ? .orange : .green)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: 110)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    // 宠物语录 + 控制按钮：让宠物在专注时"说话"还能直接被操作
                    VStack(spacing: 8) {
                        Text("🐾 \(islandStory(context))")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                        controls(context)
                    }
                }
            } compactLeading: {
                // 收起区显示真宠物（扩展专用极简组件，低内存单帧 + 上下轻晃）
                LiveActivitySafePet(
                    action: context.state.petAction,
                    charId: context.state.charId,
                    size: 22,
                    swing: true
                )
            } compactTrailing: {
                elapsedText(context)
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundColor(context.state.paused ? .orange : .green)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: 56)
            } minimal: {
                LiveActivitySafePet(
                    action: context.state.petAction,
                    charId: context.state.charId,
                    size: 18,
                    swing: true
                )
            }
        }
    }

    /// 锁屏横幅内容。
    ///
    /// 灰框成因：Live Activity 卡片自带一层系统底色（默认深灰），
    /// 内容用 padding 留白后，留白区域露出那层底色，看上去就像胶囊外套了个矩形框。
    ///
    /// 解法：给内容套 .activityBackgroundTint(.clear) 清掉卡片底色。
    ///     这是 ActivityKit 里 16.1 就有的 View 修饰符（不是 ActivityConfiguration 的方法）。
    ///
    /// 为什么不能用 .containerBackground(for: .activity)：
    ///     那个 .activity case 只存在于 iOS 16.2+ 的 SDK，本项目 deploymentTarget 是 16.1，
    ///     编译器直接报 "type 'ContainerBackgroundPlacement' has no member 'activity'"。
    @ViewBuilder
    private func bannerContent(_ context: ActivityViewContext<FocusActivityAttributes>) -> some View {
        // 消除系统默认灰框，只留内容自己的胶囊形状。
        // iOS 17+ 用 containerBackground 接管整块背景（activityBackgroundTint 在这一层不生效）；
        // iOS 16.1-16.3 退回 activityBackgroundTint(.clear)。
        if #available(iOS 17.0, *) {
            bannerBody(context)
                .containerBackground(for: .widget) { Color.clear }
        } else {
            bannerBody(context)
                .activityBackgroundTint(Color.clear)
        }
    }

    @ViewBuilder
    private func bannerBody(_ context: ActivityViewContext<FocusActivityAttributes>) -> some View {
        VStack(spacing: 10) {
            focusBanner(context)
            controls(context)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        // 自己画一层半透明胶囊：系统灰框被清掉后，只剩这一圈圆角胶囊。
        .background(Capsule().fill(Color.black.opacity(0.32)))
    }

    /// 正计时文本：系统驱动，暂停时用 pauseTime 停住
    @ViewBuilder
    private func elapsedText(_ context: ActivityViewContext<FocusActivityAttributes>) -> some View {
        Text(timerInterval: context.state.start...context.state.end,
             pauseTime: context.state.paused ? context.state.pauseTime : nil,
             countsDown: false)
    }

    /// 锁屏界面横幅
    @ViewBuilder
    private func focusBanner(_ context: ActivityViewContext<FocusActivityAttributes>) -> some View {
        HStack(spacing: 12) {
            LiveActivitySafePet(
                action: context.state.petAction,
                charId: context.state.charId,
                size: 44,
                swing: true
            )

            VStack(alignment: .leading, spacing: 4) {
                Text("\(context.state.paused ? "已暂停" : "专注中") · \(context.attributes.taskName)")
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
                elapsedText(context)
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(context.state.paused ? .orange : .green)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text("🐾 \(islandStory(context))")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Spacer()
        }
    }

    // MARK: - 岛上控制按钮（iOS 17 交互式 Live Activity）
    // iOS 16 不渲染（点岛进 App 操作）；运行中只有暂停，暂停中才有继续+结束，
    // 与 App 内「暂停后才能离开本页」的行为一致。只支持系统按钮样式。
    @ViewBuilder
    private func controls(_ context: ActivityViewContext<FocusActivityAttributes>) -> some View {
        if #available(iOS 17.0, *) {
            if context.state.paused {
                HStack(spacing: 10) {
                    Button(intent: ResumeFocusIntent()) {
                        Label("继续", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .tint(.indigo)
                    Button(intent: EndFocusIntent()) {
                        Label("结束", systemImage: "checkmark.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .tint(.red)
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button(intent: PauseFocusIntent()) {
                    Label("暂停", systemImage: "pause.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.indigo)
            }
        }
    }

    /// 岛上文案：有剧情（本地里程碑 / 服务器任务结果）显示剧情，否则回落内置语录
    private func islandStory(_ context: ActivityViewContext<FocusActivityAttributes>) -> String {
        if let story = context.state.storyText?.trimmingCharacters(in: .whitespacesAndNewlines),
           !story.isEmpty {
            return story
        }
        return focusQuote(context)
    }

    /// 专注语录：按任务名与暂停状态组句，用开始时间做种子确定性选句（重渲染不突变）
    private func focusQuote(_ context: ActivityViewContext<FocusActivityAttributes>) -> String {
        let task = context.attributes.taskName
        let pool: [String] = context.state.paused ? [
            "歇会儿，回来继续",
            "休息一下也没关系，我在",
        ] : [
            "专注\(task)中，我陪你",
            "静下心来，一件一件做",
            "手机放远点，我来帮你守时间",
        ]
        let seed = abs(Int(context.state.start.timeIntervalSince1970) % pool.count)
        return pool[seed]
    }
}
