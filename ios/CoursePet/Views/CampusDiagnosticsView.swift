// MARK: - 校园功能诊断日志查看页（临时，功能验证完会移除）
//
// 用途：真机上学校 tab 出问题时，用户从这里把日志导出来发给我。
// 导出走"写进 Documents/Exports + 文件 App 自取"——项目里已有约定：
// iOS 26 上 UIActivityViewController 有闪退案例，统一不用系统分享面板。
//
// 日志已脱敏：没有学号、手机号、验证码、密码、token。用户可随时清空。
import SwiftUI

struct CampusDiagnosticsView: View {
    @ObservedObject private var logger = CampusLogger.shared
    @Environment(\.dismiss) private var dismiss

    @State private var exportTip: String?
    @State private var showClearConfirm = false

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop().ignoresSafeArea()

                VStack(spacing: 0) {
                    // 顶部说明
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: "hand.raised.fill")
                                .font(.caption)
                                .foregroundColor(.green)
                            Text("已脱敏：不含学号、手机号、验证码、密码")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        Text("学校功能出问题时，点右上角导出，把文件发给我即可定位。日志只存在本机。")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let tip = exportTip {
                            Text(tip)
                                .font(.caption2)
                                .foregroundColor(.green)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)

                    // 日志列表
                    if logger.entries.isEmpty {
                        VStack(spacing: 10) {
                            Spacer()
                            Image(systemName: "doc.text.magnifyingglass")
                                .font(.system(size: 38, weight: .light))
                                .foregroundColor(.secondary.opacity(0.4))
                            Text("暂无日志")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                            Text("去「学校」页用一下功能，再回来看")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            Spacer()
                        }
                    } else {
                        List {
                            ForEach(logger.entries) { e in
                                logRow(e)
                                    .glassListRow()
                            }
                        }
                        .listStyle(.plain)
                        .scrollContentBackground(.hidden)
                    }
                }
            }
            .navigationTitle("诊断日志")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button {
                            exportLog()
                        } label: {
                            Label("导出到文件 App", systemImage: "square.and.arrow.up")
                        }
                        Button(role: .destructive) {
                            showClearConfirm = true
                        } label: {
                            Label("清空日志", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .confirmationDialog("清空日志", isPresented: $showClearConfirm, titleVisibility: .visible) {
                Button("清空", role: .destructive) {
                    logger.clear()
                    exportTip = "已清空"
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将删除本机保存的全部校园诊断日志。")
            }
        }
    }

    private func logRow(_ e: CampusLogger.Entry) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                // 级别圆点
                Circle()
                    .fill(levelColor(e.level))
                    .frame(width: 6, height: 6)
                Text(e.module)
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(.indigo)
                Text(e.time)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)
                Spacer()
            }
            Text(e.event)
                .font(.caption)
                .foregroundColor(.primary)
                .lineLimit(1)
            if !e.detail.isEmpty {
                Text(e.detail)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
    }

    private func levelColor(_ level: String) -> Color {
        switch level {
        case "error": return .red
        case "warn":  return .orange
        default:      return .green
        }
    }

    /// 走项目既有的"文件 App"通道（不用 UIActivityViewController，iOS 26 有闪退案例）
    private func exportLog() {
        let fm = FileManager.default
        let dir = fm.urls(for: .documentDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Exports", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmm"
        let file = dir.appendingPathComponent("校园诊断日志-\(f.string(from: Date())).txt")
        do {
            try logger.exportText().write(to: file, atomically: true, encoding: .utf8)
            exportTip = "已导出到 文件 App → 我的 iPhone → CoursePet → Exports → \(file.lastPathComponent)"
        } catch {
            exportTip = "导出失败：\(error.localizedDescription)"
        }
    }
}
