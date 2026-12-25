import Foundation
import UIKit

/// File downloads that keep going while the app is in the background, suspended or even terminated by iOS:
/// a background `URLSession` hands the transfers to the system, which runs them out of process.
///
/// Each transfer carries its destination and checksum (`taskDescription`), so a finished file is verified and
/// moved into place by whichever app process receives it, also one iOS launched in the background just for
/// this. Callers wait with `download(_:sha256:to:group:priority:)`; a call for a URL that is already being
/// transferred (e.g. started before the app was terminated) waits for that transfer instead of starting another.
///
/// Background sessions wait for a suitable network instead of failing: a Wi-Fi-only download pauses on mobile
/// data and continues when Wi-Fi is back.
final class BackgroundDownloader: NSObject, @unchecked Sendable {
    static let anyNetwork = BackgroundDownloader(identifier: "com.moritzwolf.peaker.packs.any", allowsMobileData: true)
    static let wifiOnly = BackgroundDownloader(identifier: "com.moritzwolf.peaker.packs.wifi", allowsMobileData: false)

    static func shared(allowsMobileData: Bool) -> BackgroundDownloader {
        allowsMobileData ? anyNetwork : wifiOnly
    }

    static func shared(identifier: String) -> BackgroundDownloader? {
        [anyNetwork, wifiOnly].first { $0.identifier == identifier }
    }

    /// Create both sessions, so transfers that finished while the app was not running are delivered.
    static func reconnect() {
        _ = anyNetwork
        _ = wifiOnly
    }

    /// What to do with a finished transfer; stored on the task.
    private struct Job: Codable {
        /// Destination, relative to the app's home directory (its absolute path can change between launches).
        var destination: String
        var sha256: String
        /// Pack code, to cancel all transfers of a pack.
        var group: String

        var destinationURL: URL {
            destination.hasPrefix("/") ? URL(fileURLWithPath: destination)
                : URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(destination)
        }

        static func relativePath(_ url: URL) -> String {
            let home = NSHomeDirectory().hasSuffix("/") ? NSHomeDirectory() : NSHomeDirectory() + "/"
            let path = url.standardizedFileURL.path
            return path.hasPrefix(home) ? String(path.dropFirst(home.count)) : path
        }
    }

    let identifier: String
    private var session: URLSession!
    private let lock = NSLock()
    private struct Waiter {
        var id: UUID
        var group: String
        var continuation: CheckedContinuation<Void, any Error>
    }
    /// Callers waiting for a URL: neighbouring countries share the tiles on their border.
    private var waiters: [String: [Waiter]] = [:]
    /// Result of verifying and moving each finished file, by task ID, until the task completes.
    private var placed: [Int: Result<Void, any Error>] = [:]
    /// From `application(_:handleEventsForBackgroundURLSession:completionHandler:)`.
    private var eventsCompletion: (@Sendable () -> Void)?

    private init(identifier: String, allowsMobileData: Bool) {
        self.identifier = identifier
        super.init()
        let config = URLSessionConfiguration.background(withIdentifier: identifier)
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        config.allowsExpensiveNetworkAccess = allowsMobileData
        config.allowsConstrainedNetworkAccess = allowsMobileData
        config.httpMaximumConnectionsPerHost = 4
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = identifier
        session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
    }

    /// iOS woke the app for this session's events; call `completion` once they are delivered.
    func handleEvents(completion: @escaping @Sendable () -> Void) {
        lock.withLock { eventsCompletion = completion }
    }

    /// Download `url` to `destination`, verified against `sha256`. Returns once the file is in place.
    /// - Parameter priority: 0…1, higher is fetched first (`URLSessionTask.priority`).
    func download(_ url: URL, sha256: String, to destination: URL, group: String, priority: Float) async throws {
        do {
            try await wait(for: url, sha256: sha256, to: destination, group: group, priority: priority)
        } catch let error as URLError where error.code == .cancelled && !Task.isCancelled {
            // Cancelled for another country just as this one began to wait for it.
            try await wait(for: url, sha256: sha256, to: destination, group: group, priority: priority)
        }
    }

    private func wait(for url: URL, sha256: String, to destination: URL, group: String, priority: Float) async throws {
        let key = url.absoluteString
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                lock.withLock { waiters[key, default: []].append(Waiter(id: id, group: group, continuation: continuation)) }
                if Task.isCancelled {
                    giveUp(id, key)
                    return
                }
                let job = Job(destination: Job.relativePath(destination), sha256: sha256, group: group)
                session.getAllTasks { [self] tasks in
                    let running = tasks.contains {
                        $0.originalRequest?.url == url && ($0.state == .running || $0.state == .suspended)
                    }
                    // Not if the caller was cancelled meanwhile.
                    guard !running, lock.withLock({ waiters[key]?.contains { $0.id == id } == true }) else { return }
                    let task = session.downloadTask(with: url)
                    task.taskDescription = (try? JSONEncoder().encode(job)).flatMap { String(data: $0, encoding: .utf8) }
                    task.priority = priority
                    task.resume()
                }
            }
        } onCancel: {
            giveUp(id, key)
            session.getAllTasks { [self] tasks in
                guard !isAwaited(key) else { return }
                for task in tasks where task.originalRequest?.url == url { task.cancel() }
            }
        }
    }

    /// Cancel every transfer of a pack, also ones started by an earlier run of the app, but none another pack waits for.
    func cancel(group: String) {
        session.getAllTasks { [self] tasks in
            for task in tasks where Self.job(of: task)?.group == group {
                if let key = task.originalRequest?.url?.absoluteString, isAwaited(key, exceptBy: group) { continue }
                task.cancel()
            }
        }
    }

    private func isAwaited(_ key: String, exceptBy group: String? = nil) -> Bool {
        lock.withLock { waiters[key]?.contains { $0.group != group } == true }
    }

    /// One caller was cancelled; others waiting for the same file go on.
    private func giveUp(_ id: UUID, _ key: String) {
        let waiter = lock.withLock { () -> Waiter? in
            guard let i = waiters[key]?.firstIndex(where: { $0.id == id }) else { return nil }
            let waiter = waiters[key]?.remove(at: i)
            if waiters[key]?.isEmpty == true { waiters[key] = nil }
            return waiter
        }
        waiter?.continuation.resume(throwing: CancellationError())
    }

    private func resume(_ key: String, with result: Result<Void, any Error>) {
        let waiting = lock.withLock { waiters.removeValue(forKey: key) ?? [] }
        for waiter in waiting { waiter.continuation.resume(with: result) }
    }

    private static func job(of task: URLSessionTask) -> Job? {
        task.taskDescription.flatMap { $0.data(using: .utf8) }.flatMap { try? JSONDecoder().decode(Job.self, from: $0) }
    }

    /// Check the finished file and move it into place. Must happen before the delegate call returns: the system
    /// deletes `location` afterwards.
    private static func place(_ location: URL, task: URLSessionDownloadTask) throws {
        guard let job = job(of: task) else { throw URLError(.unknown) }
        if let http = task.response as? HTTPURLResponse, http.statusCode != 200 {
            throw PackError.badResponse(http.statusCode)
        }
        let destination = job.destinationURL
        let data = try Data(contentsOf: location, options: .mappedIfSafe)
        guard PackDownloader.sha256(data) == job.sha256 else {
            throw PackError.checksumMismatch(task.originalRequest?.url?.lastPathComponent ?? destination.lastPathComponent)
        }
        let fm = FileManager.default
        try? fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: destination)
        try fm.moveItem(at: location, to: destination)
    }
}

extension BackgroundDownloader: URLSessionDownloadDelegate {
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let result = Result { try Self.place(location, task: downloadTask) }
        lock.withLock { placed[downloadTask.taskIdentifier] = result }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let outcome = lock.withLock { placed.removeValue(forKey: task.taskIdentifier) }
        let result: Result<Void, any Error>
        if let error {
            result = .failure(error)
        } else {
            result = outcome ?? .failure(URLError(.unknown))
        }
        guard let key = task.originalRequest?.url?.absoluteString else { return }
        resume(key, with: result)
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let completion = lock.withLock {
            let handler = eventsCompletion
            eventsCompletion = nil
            return handler
        }
        guard let completion else { return }
        Task { @MainActor in
            // Give the app a moment to finish the install (bookkeeping, unpacking the peak database) before iOS
            // suspends it again.
            let time = BackgroundTime(name: "Finish downloads") {}
            completion()
            try? await Task.sleep(for: .seconds(15))
            time.end()
        }
    }
}
