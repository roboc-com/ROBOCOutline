import Foundation

enum OutlineCloudFileState: Equatable, Sendable {
    case available, notDownloaded, waiting, downloading
    case failed(String), delayed(String)

    var isAvailable: Bool { self == .available }
    var isInProgress: Bool { self == .waiting || self == .downloading }
    var label: String {
        switch self {
        case .available: return ""
        case .notDownloaded: return String(localized: "Download to Open")
        case .waiting: return String(localized: "Waiting for Download")
        case .downloading: return String(localized: "Downloading…")
        case .failed: return String(localized: "Download Failed — Click to Retry")
        case .delayed: return String(localized: "Download Is Taking Longer — Click to Retry")
        }
    }
    var detail: String {
        switch self {
        case .failed(let reason), .delayed(let reason): return reason
        default: return label
        }
    }

    static let resourceKeys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey,
        .ubiquitousItemIsDownloadingKey, .ubiquitousItemDownloadRequestedKey, .ubiquitousItemDownloadingErrorKey]

    static func read(_ url: URL) throws -> Self {
        var fresh = url
        fresh.removeAllCachedResourceValues()
        return from(try fresh.resourceValues(forKeys: resourceKeys))
    }

    static func from(_ values: URLResourceValues) -> Self {
        guard values.isUbiquitousItem == true else { return .available }
        // A downloaded (possibly stale) local copy can be read. Missing/unknown
        // cloud status must never be interpreted as a completed download.
        if values.ubiquitousItemDownloadingStatus == .current || values.ubiquitousItemDownloadingStatus == .downloaded { return .available }
        if let error = values.ubiquitousItemDownloadingError { return .failed(error.localizedDescription) }
        if values.ubiquitousItemIsDownloading == true { return .downloading }
        if values.ubiquitousItemDownloadRequested == true { return .waiting }
        return .notDownloaded
    }
}

struct OutlineCloudDownloadError: LocalizedError {
    let url: URL
    let reason: String
    var isTimeout = false
    var fileState: OutlineCloudFileState { isTimeout ? .delayed(reason) : .failed(reason) }
    var errorDescription: String? { String(localized: "Could not download “\(url.lastPathComponent)”.") }
    var failureReason: String? { reason }
}

/// One start request per URL, with independently cancellable waiters. Cancelling
/// a waiter stops the app's wait; iCloud may continue the transfer in the system.
actor OutlineCloudFileAccess {
    typealias Progress = @Sendable (OutlineCloudFileState) async -> Void
    private let inspect: @Sendable (URL) throws -> OutlineCloudFileState
    private let start: @Sendable (URL) throws -> Void
    private let pollInterval: UInt64
    private let attempts: Int
    private var waiters: [URL: Int] = [:]

    init(inspect: @escaping @Sendable (URL) throws -> OutlineCloudFileState = { try OutlineCloudFileState.read($0) },
         start: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.startDownloadingUbiquitousItem(at: $0) },
         pollInterval: UInt64 = 250_000_000, attempts: Int = 120) {
        self.inspect = inspect; self.start = start
        self.pollInterval = pollInterval; self.attempts = attempts
    }

    nonisolated func state(_ url: URL) throws -> OutlineCloudFileState { try inspect(url) }

    func download(_ url: URL, progress: Progress = { _ in }) async throws {
        let key = url.standardizedFileURL.resolvingSymlinksInPath()
        do {
            try Task.checkCancellation()
            if try inspect(url).isAvailable { return }
            if waiters[key] == nil { try start(url) }
            waiters[key, default: 0] += 1
            defer {
                if let count = waiters[key], count > 1 { waiters[key] = count - 1 }
                else { waiters[key] = nil }
            }
            for _ in 0..<attempts {
                try Task.checkCancellation()
                let state = try inspect(url)
                if state.isAvailable { return }
                if case .failed(let reason) = state { throw OutlineCloudDownloadError(url: url, reason: reason) }
                await progress(state == .notDownloaded ? .waiting : state)
                try await Task.sleep(nanoseconds: pollInterval)
            }
            throw OutlineCloudDownloadError(url: url, reason: String(localized: "The download is taking longer than expected. Check iCloud Drive in Finder, then try again."), isTimeout: true)
        } catch is CancellationError { throw CancellationError() }
        catch let error as OutlineCloudDownloadError { throw error }
        catch { throw OutlineCloudDownloadError(url: url, reason: error.localizedDescription) }
    }
}

@MainActor
final class OutlinePendingFileOpen {
    let id: UUID
    let url: URL
    var preview: Bool
    var task: Task<Void, Never>?
    init(id: UUID, url: URL, preview: Bool) { self.id = id; self.url = url; self.preview = preview }
}

extension OutlineWorkspaceController {
    func downloadState(for entry: OutlineWorkspaceEntry, workspace: OutlineWorkspaceSession) -> OutlineCloudFileState {
        let url = workspace.root.appendingPathComponent(entry.relativePath).standardizedFileURL
        return downloadStates[url] ?? entry.cloudState
    }

    func readFile(_ url: URL, downloadMissing: Bool) async throws -> Data {
        do {
            let data = try await repository.read(url)
            try Task.checkCancellation()
            recordAvailableFile(url)
            return data
        }
        catch OutlineWorkspaceStorageError.notDownloaded {
            guard downloadMissing else { throw OutlineWorkspaceStorageError.notDownloaded }
            try await downloadFile(url)
            do { return try await repository.read(url) }
            catch OutlineWorkspaceStorageError.notDownloaded {
                let error = OutlineCloudDownloadError(url: url, reason: String(localized: "The file became unavailable. Try downloading it again."))
                downloadStates[url.standardizedFileURL] = .failed(error.reason)
                throw error
            }
        }
    }

    func prepareFileForExternalOpen(_ url: URL) async throws {
        if try await !repository.cloudState(url).isAvailable { try await downloadFile(url) }
        try Task.checkCancellation()
        recordAvailableFile(url)
    }

    private func downloadFile(_ url: URL) async throws {
        let key = url.standardizedFileURL
        downloadWaiters[key, default: 0] += 1
        downloadStates[key] = .waiting
        defer {
            if let count = downloadWaiters[key], count > 1 { downloadWaiters[key] = count - 1 }
            else {
                downloadWaiters[key] = nil
                if downloadStates[key]?.isInProgress == true { downloadStates[key] = nil }
            }
        }
        do {
            try await repository.download(url) { [weak self] state in
                await self?.setDownloadProgress(state, url: key)
            }
            try Task.checkCancellation()
            recordAvailableFile(url)
        } catch is CancellationError { throw CancellationError() }
        catch {
            downloadStates[key] = (error as? OutlineCloudDownloadError)?.fileState ?? .failed(error.localizedDescription)
            throw error
        }
    }

    private func setDownloadProgress(_ state: OutlineCloudFileState, url: URL) {
        if downloadStates[url] != state { downloadStates[url] = state }
    }

    private func recordAvailableFile(_ url: URL) {
        for workspace in workspaces.values {
            if let path = try? OutlineWorkspaceStorage(root: workspace.root, machineID: "").relativePath(for: url),
               let entry = workspace.tree.entry(at: path), !entry.isDownloaded {
                workspace.tree.updateCloudState(.available, at: path)
            }
        }
        let key = url.standardizedFileURL
        if downloadStates[key] != nil { downloadStates[key] = nil }
    }

    /// The View only dispatches intent. Repeated presses reuse the request and a
    /// double press upgrades it to a pinned tab even while the file is in flight.
    @discardableResult
    func openFileEntry(_ entry: OutlineWorkspaceEntry, workspace: OutlineWorkspaceSession,
                       in window: OutlineWorkspaceWindow, preview: Bool) -> Task<Void, Never>? {
        guard !window.isClosed, !isTerminating else { return nil }
        let url = workspace.root.appendingPathComponent(entry.relativePath).standardizedFileURL
        var preview = preview
        if let pending = window.pendingFileOpen, pending.url == url, pending.id == window.openRequestID {
            if !preview { pending.preview = false }
            if let task = pending.task { return task }
            preview = pending.preview
        }
        selectFileEntry(entry, in: window)
        guard !entry.isDirectory else { return nil }
        if focusOpenDocument(at: url, preview: preview) != nil { return nil }
        let request = OutlinePendingFileOpen(id: window.openRequestID, url: url, preview: preview)
        window.pendingFileOpen = request
        request.task = Task { [weak self, weak window, weak request] in
            guard let self, let window, let request else { return }
            var waitForAvailability = false
            defer {
                request.task = nil
                if !waitForAvailability, window.pendingFileOpen === request { window.pendingFileOpen = nil }
            }
            guard !Task.isCancelled, window.openRequestID == request.id else { return }
            do {
                let document = try await self.openDocument(url, in: window, preview: true, openingRequestID: request.id)
                if !request.preview, let document { self.pin(document.id) }
            } catch is CancellationError { }
            catch {
                guard !window.isClosed, window.openRequestID == request.id else { return }
                if let error = error as? OutlineCloudDownloadError {
                    self.downloadStates[url] = error.fileState
                    waitForAvailability = error.url.standardizedFileURL == url
                } else { self.report(error) }
            }
        }
        return request.task
    }

    func reconcileDownloads(in workspace: OutlineWorkspaceSession) {
        for (url, state) in downloadStates where !state.isInProgress && downloadWaiters[url] == nil {
            if let path = try? OutlineWorkspaceStorage(root: workspace.root, machineID: "").relativePath(for: url),
               workspace.tree.entry(at: path)?.isDownloaded == true { downloadStates[url] = nil }
        }
        // A system download may finish after our bounded wait timed out, or be
        // completed in Finder. Preserve the selected open intent until it changes.
        for window in windows.values where window.workspaceID == workspace.id && !window.isClosed {
            guard let request = window.pendingFileOpen, request.task == nil, request.id == window.openRequestID,
                  let path = window.selectedPath, let entry = workspace.tree.entry(at: path), entry.isDownloaded,
                  request.url == workspace.root.appendingPathComponent(path).standardizedFileURL else { continue }
            openFileEntry(entry, workspace: workspace, in: window, preview: request.preview)
        }
    }
}
