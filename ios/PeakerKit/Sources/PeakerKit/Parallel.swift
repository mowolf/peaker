import Dispatch
import Foundation

/// Splits per-pixel work for the map's textures (millions of pixels per layer) over all cores.
///
/// `body` gets disjoint, ascending ranges of `0..<count` and is called from several threads at once: it may only
/// read shared state and write the parts of an output that belong to its range (see `writeRows`).
enum Parallel {
    /// Less work than this per chunk is not worth a thread.
    static let minimumChunk = 16

    static func forEach(_ count: Int, _ body: (Range<Int>) -> Void) {
        guard count > 0 else { return }
        let cores = max(1, ProcessInfo.processInfo.activeProcessorCount)
        // A few chunks per core, so cores that finish early pick up more.
        let chunks = min(cores * 4, max(1, count / minimumChunk))
        if chunks <= 1 || cores == 1 {
            body(0..<count)
            return
        }
        withoutActuallyEscaping(body) { body in
            nonisolated(unsafe) let body = body
            DispatchQueue.concurrentPerform(iterations: chunks) { k in
                let lo = count * k / chunks, hi = count * (k + 1) / chunks
                if lo < hi { body(lo..<hi) }
            }
        }
    }

    /// A `rows`×`width` row-major array, made by `fill` writing the rows of each range it is given (in parallel).
    static func rows<T>(_ rows: Int, width: Int, initial: T,
                        _ fill: (Range<Int>, UnsafeMutableBufferPointer<T>) -> Void) -> [T] {
        var out = [T](repeating: initial, count: rows * width)
        out.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let buffer = buffer
            forEach(rows) { range in fill(range, buffer) }
        }
        return out
    }

    /// Like `rows`, filling the array in place.
    static func writeRows<T>(_ out: inout [T], rows: Int, _ fill: (Range<Int>, UnsafeMutableBufferPointer<T>) -> Void) {
        out.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let buffer = buffer
            forEach(rows) { range in fill(range, buffer) }
        }
    }
}
