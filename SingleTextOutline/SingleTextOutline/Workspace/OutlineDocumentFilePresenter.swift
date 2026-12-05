import Foundation

/// Presenter callbacks never wait for the main actor or save an unsaved document.
/// A separate serial queue avoids blocking a coordinated write in the repository.
final class OutlineDocumentFilePresenter: NSObject, NSFilePresenter {
    private let lock = NSLock()
    private var location: URL
    let presentedItemOperationQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        return queue
    }()
    let onMove: (URL) -> Void
    let onChange: () -> Void
    var presentedItemURL: URL? { lock.lock(); defer { lock.unlock() }; return location }
    let primaryPresentedItemURL: URL?

    init(url: URL, primaryURL: URL? = nil, onMove: @escaping (URL) -> Void, onChange: @escaping () -> Void) {
        location = url; self.onMove = onMove; self.onChange = onChange
        primaryPresentedItemURL = primaryURL
        super.init()
    }
    func presentedItemDidMove(to newURL: URL) {
        lock.lock(); location = newURL; lock.unlock()
        onMove(newURL)
    }
    func presentedItemDidChange() { onChange() }
}
