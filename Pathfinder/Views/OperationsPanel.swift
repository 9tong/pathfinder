import SwiftUI

/// 正在进行的文件操作：浮在窗口右下角，显示进度并可取消。
struct OperationsPanel: View {
    private let center = FileOperationCenter.shared

    var body: some View {
        let operations = center.visibleOperations
        Group {
            if !operations.isEmpty {
                VStack(spacing: 12) {
                    ForEach(operations) { OperationRow(operation: $0) }
                }
                .padding(14)
                .frame(width: 320)
                .glassEffect(.regular, in: .rect(cornerRadius: 18, style: .continuous))
                .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
                .transition(.scale(scale: 0.95, anchor: .bottomTrailing).combined(with: .opacity))
            }
        }
        .animation(.smooth(duration: 0.25), value: operations.map(\.id))
    }
}

private struct OperationRow: View {
    let operation: FileOperation

    private var progress: OperationControl.Progress { operation.progress }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(operation.title)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                Button { operation.cancel() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(operation.isCancelling)
                .help("停止")
                .accessibilityLabel("停止")
            }
            // 不知道总量时（如压缩）显示不确定的进度条
            ProgressView(value: progress.fraction)
                .progressViewStyle(.linear)
                .controlSize(.small)
            HStack(spacing: 8) {
                Text(operation.isCancelling ? String(localized: "正在停止…") : progress.currentName)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                if progress.total > 0 {
                    Text("\(Formatters.size(progress.completed)) / \(Formatters.size(progress.total))" as String)
                        .monospacedDigit()
                        .layoutPriority(1)
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
        }
    }
}
