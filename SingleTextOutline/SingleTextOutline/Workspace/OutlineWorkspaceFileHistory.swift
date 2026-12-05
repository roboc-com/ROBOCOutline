import Foundation

@MainActor
final class OutlineWorkspaceFileHistory {
    struct Entry {
        var undo: () async throws -> Void
        var redo: () async throws -> Void
    }
    private var entries: [Entry] = []
    private var index = 0
    private(set) var isBusy = false
    private var isClosed = false
    var canUndo: Bool { !isClosed && !isBusy && index > 0 }
    var canRedo: Bool { !isClosed && !isBusy && index < entries.count }
    func perform(_ entry: Entry) async throws {
        while isBusy { try await Task.sleep(nanoseconds: 10_000_000); try Task.checkCancellation() }
        guard !isClosed else { throw CancellationError() }
        isBusy = true; defer { isBusy = false }
        try await entry.redo()
        guard !isClosed else { return }
        entries = Array(entries.prefix(index)) + [entry]
        index = entries.count
    }
    func undo() async throws {
        guard canUndo else { return }
        isBusy = true; defer { isBusy = false }
        try await entries[index - 1].undo()
        if !isClosed { index -= 1 }
    }
    func redo() async throws {
        guard canRedo else { return }
        isBusy = true; defer { isBusy = false }
        try await entries[index].redo()
        if !isClosed { index += 1 }
    }
    func clear() { isClosed = true; entries.removeAll(); index = 0 }
}
