import Foundation

/// 一个面板的前进 / 后退记录。
struct NavigationHistory {
    private(set) var back: [Location] = []
    private(set) var forward: [Location] = []
    private let limit = 100

    /// 离开 `location` 去别处
    mutating func leave(_ location: Location) {
        back.append(location)
        if back.count > limit { back.removeFirst() }
        forward.removeAll()
    }

    mutating func goBack(from location: Location) -> Location? {
        guard let previous = back.popLast() else { return nil }
        forward.append(location)
        return previous
    }

    mutating func goForward(from location: Location) -> Location? {
        guard let next = forward.popLast() else { return nil }
        back.append(location)
        return next
    }
}
