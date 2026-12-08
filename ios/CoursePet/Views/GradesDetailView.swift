// MARK: - 成绩详情页
import SwiftUI

struct GradesDetailView: View {
    @ObservedObject private var store = CampusStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop().ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 14) {
                        summaryCard
                        if let g = store.grades, !g.failedCourses.isEmpty {
                            failedSection(g)
                        }
                        if let g = store.grades, !g.terms.isEmpty {
                            termsSection(g)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 6)
                    .padding(.bottom, 24)
                }
            }
            .navigationTitle("成绩绩点")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private var summaryCard: some View {
        let g = store.grades
        return GlassCard(cornerRadius: 20, padding: 16) {
            VStack(spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(g.map { String(format: "%.2f", $0.weightedGradePoint) } ?? "--")
                        .font(.system(size: 40, weight: .bold, design: .rounded))
                        .foregroundColor(.indigo)
                    Text("加权绩点")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                }
                HStack(spacing: 0) {
                    statCell("课程", g.map { "\($0.courseCount)" } ?? "--")
                    divider
                    statCell("学分", g.map { String(format: "%.1f", $0.totalCredits) } ?? "--")
                    divider
                    statCell("挂科", g.map { "\($0.failedCourseCount)" } ?? "--",
                             tint: (g?.failedCourseCount ?? 0) > 0 ? .red : .primary)
                }
            }
        }
    }

    private var divider: some View {
        Rectangle().fill(Color.secondary.opacity(0.15)).frame(width: 0.5, height: 26)
    }

    private func statCell(_ title: String, _ value: String, tint: Color = .primary) -> some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .foregroundColor(tint)
            Text(title)
                .font(.caption2)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func failedSection(_ g: CampusGrades) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("挂科记录")
                .font(.caption.weight(.semibold))
                .foregroundColor(.secondary)
                .padding(.leading, 2)
            ForEach(g.failedCourses) { f in
                GlassCard(cornerRadius: 14, padding: 12) {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(f.courseName)
                                .font(.subheadline.weight(.medium))
                            Text("\(f.term) · \(f.credit) 学分")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Text(f.score)
                            .font(.system(size: 17, weight: .bold, design: .rounded))
                            .foregroundColor(.red)
                    }
                }
            }
        }
    }

    private func termsSection(_ g: CampusGrades) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("分学期")
                .font(.caption.weight(.semibold))
                .foregroundColor(.secondary)
                .padding(.leading, 2)
            ForEach(g.terms) { t in
                GlassCard(cornerRadius: 14, padding: 12) {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t.term).font(.subheadline.weight(.medium))
                            Text("\(t.courseCount) 门 · \(String(format: "%.2f", t.totalCredits)) 学分")
                                .font(.caption2).foregroundColor(.secondary)
                        }
                        Spacer()
                        if t.failedCourseCount > 0 {
                            Text("挂 \(t.failedCourseCount)")
                                .font(.caption2.weight(.semibold))
                                .foregroundColor(.red)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.red.opacity(0.12)))
                        }
                        Text(String(format: "%.2f", t.weightedGradePoint))
                            .font(.system(size: 16, weight: .semibold, design: .rounded))
                            .foregroundColor(t.weightedGradePoint >= 2.5 ? .indigo : .orange)
                    }
                }
            }
        }
    }
}
