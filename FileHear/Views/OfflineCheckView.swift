import SwiftUI

// MARK: - 离线自检

struct OfflineCheckView: View {
    @StateObject private var audit = OfflineAudit()
    @EnvironmentObject private var settings: AppSettings
    @State private var hasStarted = false

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Image(systemName: audit.allPassed ? "checkmark.seal.fill" : "airplane.circle")
                            .font(.system(size: 34))
                            .foregroundColor(audit.allPassed ? .green : AppTheme.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(audit.allPassed ? L("offline.verified") : L("offline.title"))
                                .font(.headline)
                            Text(L("offline.subtitle"))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    if let date = settings.offlineVerifiedAt {
                        Text(L("offline.lastVerified", dateText(date)))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }

            Section {
                ForEach(audit.items) { item in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: item.symbolName)
                            .foregroundColor(color(for: item.status))
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(.subheadline.weight(.medium))
                            Text(item.detail)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            Section {
                Button {
                    Task { await audit.run() }
                } label: {
                    HStack {
                        if audit.isRunning { ProgressView().padding(.trailing, 4) }
                        Text(audit.isRunning ? L("offline.running") : L("offline.run"))
                    }
                    .frame(maxWidth: .infinity)
                }
                .disabled(audit.isRunning)
            } footer: {
                Text(L("offline.footer"))
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(L("settings.offlineCheck"))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard !hasStarted else { return }
            hasStarted = true
            audit.reset()
            await audit.run()
        }
    }

    private func color(for status: OfflineCheckItem.Status) -> Color {
        switch status {
        case .passed: return .green
        case .failed: return .red
        case .running: return AppTheme.accent
        case .pending: return .secondary
        }
    }

    private func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}