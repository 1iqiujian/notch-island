import Foundation

/// Minimal single relocation step on the native macOS right menu bar.
public struct RightBarReorderStep: Equatable, Sendable {
    public let sourceID: StatusEntryID
    public let anchorID: StatusEntryID
    public let placeRight: Bool

    public init(sourceID: StatusEntryID, anchorID: StatusEntryID, placeRight: Bool) {
        self.sourceID = sourceID
        self.anchorID = anchorID
        self.placeRight = placeRight
    }
}

/// Computes the minimum sequence of relative moves needed to transform `currentOrder` into `desiredOrder`
/// while preferring wider items (such as Live Strips) as fixed anchors so narrow icons move around them.
public enum RightBarOrderPlanner {
    public static func planMoves(
        currentOrder: [StatusEntryID],
        desiredOrder: [StatusEntryID],
        widths: [StatusEntryID: Double] = [:]
    ) -> [RightBarReorderStep] {
        let currentSet = Set(currentOrder)
        let target = desiredOrder.filter { currentSet.contains($0) }
        guard target.count >= 2 else { return [] }

        var live = currentOrder.filter { target.contains($0) }
        guard live != target else { return [] }

        // Weighted Longest Increasing Subsequence (LIS) over target positions in `live`:
        // keeps the heaviest already-ordered chain anchored in place.
        let posInLive: [StatusEntryID: Int] = Dictionary(uniqueKeysWithValues: live.enumerated().map { ($1, $0) })
        let n = target.count
        var dpWeight = [Double](repeating: 0, count: n)
        var prevIndex = [Int](repeating: -1, count: n)

        for i in 0..<n {
            let itemWeight = max(24.0, widths[target[i]] ?? 36.0)
            dpWeight[i] = itemWeight
            guard let liveI = posInLive[target[i]] else { continue }
            for j in 0..<i {
                guard let liveJ = posInLive[target[j]], liveJ < liveI else { continue }
                let candidate = dpWeight[j] + itemWeight
                if candidate > dpWeight[i] {
                    dpWeight[i] = candidate
                    prevIndex[i] = j
                }
            }
        }

        var anchored = Set<StatusEntryID>()
        if let bestEnd = dpWeight.indices.max(by: { dpWeight[$0] < dpWeight[$1] }) {
            var cursor = bestEnd
            while cursor >= 0 {
                anchored.insert(target[cursor])
                cursor = prevIndex[cursor]
            }
        }

        // Insert every unanchored item next to its nearest already-placed neighbor in `target`.
        var steps: [RightBarReorderStep] = []
        var placed = anchored

        // Pass 1: items that have a placed neighbor to their right (insert to the left of that anchor).
        for i in (0..<n).reversed() {
            let id = target[i]
            guard !placed.contains(id) else { continue }
            if let rightAnchor = ((i + 1)..<n).first(where: { placed.contains(target[$0]) }).map({ target[$0] }) {
                steps.append(RightBarReorderStep(sourceID: id, anchorID: rightAnchor, placeRight: false))
                placed.insert(id)
                relocate(id, relativeTo: rightAnchor, placeRight: false, in: &live)
            }
        }

        // Pass 2: remaining items (only have placed neighbors to their left -> insert to the right of immediate left neighbor).
        for i in 0..<n {
            let id = target[i]
            guard !placed.contains(id) else { continue }
            if let leftAnchor = (0..<i).reversed().first(where: { placed.contains(target[$0]) }).map({ target[$0] }) {
                steps.append(RightBarReorderStep(sourceID: id, anchorID: leftAnchor, placeRight: true))
                placed.insert(id)
                relocate(id, relativeTo: leftAnchor, placeRight: true, in: &live)
            }
        }

        return steps
    }

    private static func relocate(
        _ source: StatusEntryID,
        relativeTo anchor: StatusEntryID,
        placeRight: Bool,
        in list: inout [StatusEntryID]
    ) {
        guard let from = list.firstIndex(of: source) else { return }
        list.remove(at: from)
        guard let anchorIndex = list.firstIndex(of: anchor) else {
            list.append(source)
            return
        }
        list.insert(source, at: placeRight ? anchorIndex + 1 : anchorIndex)
    }
}
