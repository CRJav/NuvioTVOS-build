import Foundation

extension Sequence {
    /// Sorts and keeps the input order of equal elements, which Swift's own `sorted` does not promise.
    func stablySorted(by isBefore: (Element, Element) -> Bool) -> [Element] {
        enumerated().sorted { lhs, rhs in
            if isBefore(lhs.element, rhs.element) { return true }
            if isBefore(rhs.element, lhs.element) { return false }
            return lhs.offset < rhs.offset
        }
        .map(\.element)
    }
}

extension Sequence where Element == SportsGame {
    /// By start (earliest first, or newest first), then by title, then in input order.
    func sortedByStart(newestFirst: Bool = false) -> [SportsGame] {
        stablySorted { lhs, rhs in
            if lhs.start != rhs.start {
                return newestFirst ? lhs.start > rhs.start : lhs.start < rhs.start
            }
            return lhs.title < rhs.title
        }
    }
}
