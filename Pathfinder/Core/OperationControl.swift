import Foundation

/// 后台文件操作与界面之间的联系：操作在后台报告进度，界面读取进度、发出取消。
/// 界面定时来读，而不是每拷贝一块就通知一次，大量小文件时不会拖慢界面。
final class OperationControl: @unchecked Sendable {
    struct Progress: Sendable {
        /// 总字节数；0 表示无法预计（如压缩）
        var total: Int64 = 0
        var completed: Int64 = 0
        var currentName = ""

        var fraction: Double? { total > 0 ? min(1, Double(completed) / Double(total)) : nil }
    }

    private let lock = NSLock()
    private var state = Progress()
    private var finishedBytes: Int64 = 0
    private var cancelled = false
    private var cancelHandler: (@Sendable () -> Void)?

    var progress: Progress { lock.withLock { state } }
    var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() {
        let handler = lock.withLock {
            cancelled = true
            return cancelHandler
        }
        handler?()
    }

    func checkCancelled() throws {
        if isCancelled { throw CancellationError() }
    }

    /// 执行期间收到取消时调用 handler（例如结束外部工具）；已经取消过则立即调用。
    func withCancelHandler<T>(_ handler: @escaping @Sendable () -> Void, _ body: () throws -> T) rethrows -> T {
        let already = lock.withLock {
            cancelHandler = handler
            return cancelled
        }
        if already { handler() }
        defer { lock.withLock { cancelHandler = nil } }
        return try body()
    }

    // MARK: 由执行操作的线程调用

    func begin(total: Int64) { lock.withLock { state.total = total } }
    func setCurrent(_ name: String) { lock.withLock { state.currentName = name } }

    /// 当前文件已拷贝的字节数
    func reportCurrent(_ bytes: Int64) { lock.withLock { state.completed = finishedBytes + bytes } }

    /// 一个文件拷贝完成
    func finishFile(_ bytes: Int64) {
        lock.withLock {
            finishedBytes += bytes
            state.completed = finishedBytes
        }
    }
}
