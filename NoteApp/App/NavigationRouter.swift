import Foundation
import SwiftUI
import SwiftData
import Observation

public struct PageBackHistoryEntry: Identifiable, Equatable, Sendable {
    public let id: UUID = UUID()
    public let notebookID: UUID
    public let pageID: UUID
    public let label: String
}

/// Global navigation coordinator managing Library <-> Notebook Workspace routing,
/// internal `noteapp://page/<notebookID>/<pageID>` cross-notebook & intra-notebook jumps,
/// back-jump history, external web preview URLs, and transient workspace toast banners.
@MainActor
@Observable
public final class NavigationRouter {
    public var activeNotebookID: UUID?
    public var activePageID: UUID?
    public var backHistory: [PageBackHistoryEntry] = []
    public var externalPreviewURL: URL?
    public var toastMessage: String?

    private var toastClearTask: Task<Void, Never>?

    public init() {}

    // MARK: - Library & Notebook Routing

    public func openNotebook(_ notebook: Notebook, pageID: UUID? = nil) {
        let sorted = notebook.sortedPages
        let resolvedPageID: UUID?
        if let pageID, sorted.contains(where: { $0.id == pageID }) {
            resolvedPageID = pageID
        } else if notebook.lastOpenedPageIndex >= 0 && notebook.lastOpenedPageIndex < sorted.count {
            resolvedPageID = sorted[notebook.lastOpenedPageIndex].id
        } else {
            resolvedPageID = sorted.first?.id
        }

        notebook.lastOpenedAt = Date()
        activeNotebookID = notebook.id
        activePageID = resolvedPageID
    }

    public func returnToLibrary() {
        AudioPlayerManager.shared.stop()
        activeNotebookID = nil
        activePageID = nil
        backHistory.removeAll()
    }

    // MARK: - Internal Hyperlink Jumping & Deep Links

    public func navigateToInternalLink(
        _ link: InternalPageLink,
        currentNotebookTitle: String?,
        currentPageLabel: String?,
        in context: ModelContext
    ) {
        // Record origin page so user can tap "返回原页面" cleanly
        if let fromNotebookID = activeNotebookID, let fromPageID = activePageID {
            if fromNotebookID != link.notebookID || fromPageID != link.pageID {
                let prefix = currentNotebookTitle.map { "《\($0)》" } ?? ""
                let suffix = currentPageLabel ?? ""
                let entry = PageBackHistoryEntry(
                    notebookID: fromNotebookID,
                    pageID: fromPageID,
                    label: "\(prefix)\(suffix)"
                )
                backHistory.append(entry)
                if backHistory.count > 20 {
                    backHistory.removeFirst()
                }
            }
        }

        let targetNotebookID = link.notebookID
        let descriptor = FetchDescriptor<Notebook>(
            predicate: #Predicate<Notebook> { nb in
                nb.id == targetNotebookID
            }
        )

        guard let targetNotebook = (try? context.fetch(descriptor))?.first,
              targetNotebook.deletedAt == nil else {
            showToast("目标笔记本不存在或已移入回收站")
            return
        }

        guard let targetPage = targetNotebook.sortedPages.first(where: { $0.id == link.pageID }) else {
            openNotebook(targetNotebook)
            showToast("目标页面已被移除，已打开《\(targetNotebook.title)》")
            return
        }

        targetNotebook.lastOpenedAt = Date()
        targetNotebook.lastOpenedPageIndex = targetPage.pageIndex
        try? context.save()

        activeNotebookID = targetNotebook.id
        activePageID = targetPage.id
        HapticFeedbackEngine.shared.toolSelected()
        showToast("已跳转至《\(targetNotebook.title)》· \(targetPage.displayTitle)")
    }

    public func navigateBackFromLink(in context: ModelContext) {
        guard let previous = backHistory.popLast() else { return }

        let targetNotebookID = previous.notebookID
        let descriptor = FetchDescriptor<Notebook>(
            predicate: #Predicate<Notebook> { nb in
                nb.id == targetNotebookID
            }
        )

        guard let targetNotebook = (try? context.fetch(descriptor))?.first,
              targetNotebook.deletedAt == nil else {
            showToast("原笔记本已不存在或已移入回收站")
            return
        }

        if let targetPage = targetNotebook.sortedPages.first(where: { $0.id == previous.pageID }) {
            activeNotebookID = targetNotebook.id
            activePageID = targetPage.id
            targetNotebook.lastOpenedPageIndex = targetPage.pageIndex
            try? context.save()
            HapticFeedbackEngine.shared.toolSelected()
            showToast("已返回 \(previous.label)")
        } else {
            openNotebook(targetNotebook)
        }
    }

    public func handleIncomingURL(_ url: URL, in context: ModelContext) {
        if let internalLink = InternalPageLink.parse(from: url) {
            navigateToInternalLink(
                internalLink,
                currentNotebookTitle: nil,
                currentPageLabel: nil,
                in: context
            )
        } else if let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) {
            externalPreviewURL = url
        }
    }

    // MARK: - Transient Toast Banner

    public func showToast(_ message: String) {
        toastClearTask?.cancel()
        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
            toastMessage = message
        }
        toastClearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.8))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeInOut(duration: 0.22)) {
                    self?.toastMessage = nil
                }
            }
        }
    }
}
