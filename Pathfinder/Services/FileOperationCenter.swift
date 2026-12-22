import AppKit
import Observation

/// 一个正在进行的文件操作。
@MainActor
@Observable
final class FileOperation: Identifiable {
    nonisolated let id = UUID()
    let title: String
    private(set) var progress = OperationControl.Progress()
    private(set) var isCancelling = false
    /// 很快就能做完的操作不显示进度，免得一闪而过
    fileprivate(set) var isVisible = false
    @ObservationIgnored let control = OperationControl()

    init(title: String) { self.title = title }

    func cancel() {
        isCancelling = true
        control.cancel()
    }

    fileprivate func refresh() { progress = control.progress }
}

/// 所有正在进行的文件操作：提供进度显示、取消，以及退出前的检查。
@MainActor
@Observable
final class FileOperationCenter {
    static let shared = FileOperationCenter()

    private(set) var operations: [FileOperation] = []
    var visibleOperations: [FileOperation] { operations.filter(\.isVisible) }
    var isBusy: Bool { !operations.isEmpty }

    /// 所有操作都结束时调用一次（用于“做完再退出”）
    @ObservationIgnored private var idleHandlers: [@MainActor () -> Void] = []

    func run(_ title: String, _ work: @escaping @Sendable (OperationControl) -> BatchOutcome) async -> BatchOutcome {
        let operation = FileOperation(title: title)
        operations.append(operation)
        let ticker = Task { [weak operation] in
            try? await Task.sleep(for: .milliseconds(500))
            while !Task.isCancelled, let operation {
                operation.refresh()
                operation.isVisible = true
                try? await Task.sleep(for: .milliseconds(120))
            }
        }
        let control = operation.control
        let outcome = await Task.detached(priority: .userInitiated) { work(control) }.value
        ticker.cancel()
        operations.removeAll { $0.id == operation.id }
        if operations.isEmpty {
            // 让调用方先处理完结果（登记撤销、提示出错）
            DispatchQueue.main.async { [self] in
                guard !isBusy else { return }
                let handlers = idleHandlers
                idleHandlers = []
                handlers.forEach { $0() }
            }
        }
        return outcome
    }

    func cancelAll() { operations.forEach { $0.cancel() } }

    func whenIdle(_ handler: @escaping @MainActor () -> Void) {
        if isBusy { idleHandlers.append(handler) } else { handler() }
    }
}
