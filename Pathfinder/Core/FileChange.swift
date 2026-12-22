import Foundation

/// 一次文件操作造成的变化，按发生的先后顺序记录；撤销时倒着还原。
struct FileChange: Sendable {
    enum Step: Sendable, Equatable {
        /// 移动，含重命名、移到废纸篓
        case moved(from: URL, to: URL)
        /// 新建，含拷贝、复制副本、新建文件夹、压缩
        case created(URL)
        /// 为了给新来的项目让位，原有的同名项目被移到了废纸篓
        case replaced(original: URL, trashed: URL)
    }

    var steps: [Step] = []

    var isEmpty: Bool { steps.isEmpty }

    /// 操作后新出现的项目（用于粘贴后选中它们）
    var placed: [URL] {
        steps.compactMap {
            switch $0 {
            case .moved(_, let to): to
            case .created(let url): url
            case .replaced: nil
            }
        }
    }
}

struct ItemFailure: Sendable {
    let url: URL
    let error: any Error
}

/// 一批文件操作的结果：某一项失败不影响其余各项。
struct BatchOutcome: Sendable {
    var change = FileChange()
    var failures: [ItemFailure] = []
    var isCancelled = false
}

enum FileEngineError: LocalizedError, Equatable {
    case folderIntoItself(String)
    case copiedButSourceKept(String, reason: String)
    case toolFailed(code: Int, message: String)

    var errorDescription: String? {
        switch self {
        case .folderIntoItself(let name):
            String(localized: "不能把“\(name)”放进它自己里面。")
        case .copiedButSourceKept(let name, let reason):
            String(localized: "“\(name)”已拷贝到新位置，但无法移除原来的那份：\(reason)")
        case .toolFailed(let code, let message):
            message.isEmpty ? String(localized: "操作失败（\(code)）") : message
        }
    }
}
