import CoreGraphics
import Foundation

struct Tile: Identifiable {
    let id: Int
    let frame: CGRect
}

enum Treemap {
    static func layout(_ sizes: [Int64], in bounds: CGRect) -> [Tile] {
        var prefix: [Double] = [0]
        for size in sizes.prefix(while: { $0 > 0 }) {
            prefix.append(prefix.last! + Double(size))
        }
        var result: [Tile] = []
        func split(_ start: Int, _ end: Int, _ box: CGRect) {
            guard start < end else { return }
            if end - start == 1 {
                result.append(Tile(id: start, frame: box))
                return
            }
            let total = prefix[end] - prefix[start]
            let target = prefix[start] + total / 2
            var mid = start + 1
            while mid < end - 1 && abs(prefix[mid + 1] - target) < abs(prefix[mid] - target) {
                mid += 1
            }
            let horizontal = box.width >= box.height
            let length = horizontal ? box.width : box.height
            let cut = length * ((prefix[mid] - prefix[start]) / total)
            let (left, right) = box.divided(atDistance: cut, from: horizontal ? .minXEdge : .minYEdge)
            split(start, mid, left)
            split(mid, end, right)
        }
        split(0, prefix.count - 1, bounds)
        return result
    }
}
