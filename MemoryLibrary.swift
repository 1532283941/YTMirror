import SwiftUI
import UIKit
import ImageIO
import Combine

private struct MemoryRow: Identifiable, Equatable {
    let id: String
    let title: String
    let author: String
    let posterPath: String
    let posterVersion: String

    // Same compact-query matching as FrameStep, restricted to title/author.
    func matches(_ input: String) -> Bool {
        func compact(_ value: String) -> String {
            value.lowercased().filter { !$0.isWhitespace }
        }
        let query = Array(compact(input))
        if query.isEmpty { return true }
        guard query.count <= 160 else { return false }
        let fields = [title, author].map(compact).filter { !$0.isEmpty }
        if fields.contains(where: { $0.contains(String(query)) }) { return true }
        var reachable = Set([0])
        for start in query.indices where reachable.contains(start) {
            for end in (start + 1)...query.count {
                let part = String(query[start..<end])
                if fields.contains(where: { $0 == part || (part.count > 1 && $0.contains(part)) }) {
                    reachable.insert(end)
                }
            }
        }
        return reachable.contains(query.count)
    }
}

// The existing Objective-C store is the single source of truth.
@MainActor
private final class MemoryLibraryStore: ObservableObject {
    @Published private(set) var rows: [MemoryRow] = []
    private let snapshot: () -> NSArray
    private let forget: (NSArray) -> Void
    private let fetchPoster: (String) -> Void
    private var requestedPosters = Set<String>()

    init(snapshot: @escaping () -> NSArray, forget: @escaping (NSArray) -> Void,
         fetchPoster: @escaping (String) -> Void) {
        self.snapshot = snapshot
        self.forget = forget
        self.fetchPoster = fetchPoster
        reload()
    }

    func reload() {
        let next = snapshot().compactMap { value -> MemoryRow? in
            guard let row = value as? [String: String], let id = row["id"],
                  let title = row["title"] else { return nil }
            return MemoryRow(id: id, title: title, author: row["author"] ?? "",
                             posterPath: row["posterPath"] ?? "", posterVersion: row["posterVersion"] ?? "")
        }
        if rows != next { rows = next }
        requestedPosters.formIntersection(Set(next.map(\.id)))
    }

    func clear(_ ids: Set<String>) {
        let current = rows.map(\.id).filter { ids.contains($0) }
        guard !current.isEmpty else { return }
        forget(current as NSArray)
        // The store notification may already have refreshed the rows
        // synchronously. Keep the fallback for a delayed/missing delivery.
        if rows.contains(where: { ids.contains($0.id) }) { reload() }
    }

    func requestPoster(_ id: String) {
        guard requestedPosters.insert(id).inserted else { return }
        fetchPoster(id)
    }
}

// FrameStep's default video-card geometry, without clip duration or tags.
private enum CardGeometry {
    static let coverWidth: CGFloat = 144
    static let coverHeight: CGFloat = 81
    static let rowInset: CGFloat = 16
    static let rowVerticalInset: CGFloat = 6
    static let contentGap: CGFloat = 12
    static let labelGap: CGFloat = 4
    static let labelTrailing: CGFloat = 16
    static let radius: CGFloat = 8
}

private struct Cover: View {
    let row: MemoryRow
    let request: () -> Void
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?

    var body: some View {
        Rectangle()
            .fill(Color(uiColor: .secondarySystemBackground))
            .frame(width: CardGeometry.coverWidth, height: CardGeometry.coverHeight)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "play.rectangle").foregroundStyle(.secondary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: CardGeometry.radius, style: .continuous))
            .accessibilityHidden(true)
            .task(id: row.posterVersion + row.posterPath) {
                request()
                image = thumbnail()
            }
    }

    private func thumbnail() -> UIImage? {
        guard !row.posterPath.isEmpty,
              let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: row.posterPath) as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int(ceil(CardGeometry.coverWidth * displayScale))),
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cgImage, scale: displayScale, orientation: .up)
    }
}

private struct LibraryCard: View {
    let row: MemoryRow
    let requestPoster: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: CardGeometry.contentGap) {
            Cover(row: row, request: requestPoster)
            VStack(alignment: .leading, spacing: CardGeometry.labelGap) {
                Text(row.title)
                    .font(.system(size: 15, weight: .regular))
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, CardGeometry.labelTrailing)
                if !row.author.isEmpty {
                    Text(row.author)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .padding(.trailing, CardGeometry.labelTrailing)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

private struct CardRow: ViewModifier {
    func body(content: Content) -> some View {
        content
            .listRowInsets(EdgeInsets(top: CardGeometry.rowVerticalInset, leading: CardGeometry.rowInset,
                                      bottom: CardGeometry.rowVerticalInset, trailing: CardGeometry.rowInset))
            .listRowSeparator(.hidden)
    }
}

private enum MemoryRemovalScope {
    case selected, searchResults, all

    var title: String {
        switch self {
        case .selected: return "清除选中的镜像记忆？"
        case .searchResults: return "清除搜索结果？"
        case .all: return "清除全部镜像记忆？"
        }
    }
}

private struct MemoryRemoval: Identifiable {
    let id = UUID()
    let ids: Set<String>
    let scope: MemoryRemovalScope
    let query: String
}

private struct MemoryLibraryRoot: View {
    @ObservedObject var store: MemoryLibraryStore
    let close: () -> Void

    var body: some View {
        NavigationStack {
            LibraryScreen(store: store, close: close)
        }
    }
}

private struct LibraryScreen: View {
    @ObservedObject var store: MemoryLibraryStore
    let close: () -> Void
    @State private var query = ""
    @State private var searchPresented = false
    @FocusState private var searchFocused: Bool
    @State private var editMode: EditMode = .inactive
    @State private var selection = Set<String>()
    @State private var removal: MemoryRemoval?
    private var selecting: Bool { editMode.isEditing }
    private var visible: [MemoryRow] { store.rows.filter { $0.matches(query) } }
    private var filtering: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        let rows = visible
        searchablePage(fixedHeader(list(rows: rows)))
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if selecting {
                        Button(role: .destructive) {
                            requestRemoval(selection, scope: .selected)
                        } label: {
                            Image(systemName: "trash.fill")
                        }
                        .accessibilityLabel("清除所选镜像记忆")
                        .disabled(selection.isEmpty)
                    } else {
                        Button("关闭", systemImage: "xmark", action: close)
                            .labelStyle(.iconOnly)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if selecting {
                        EditButton()
                            .environment(\.editMode, $editMode)
                    } else { moreMenu(rows) }
                }
                ToolbarItem(placement: .principal) {
                    Text(selecting ? "已选 \(selection.count)" : "Mirror Memory")
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .accessibilityAddTraits(.isHeader)
                }
            }
            .navigationTitle("Mirror Memory")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
            .environment(\.editMode, $editMode)
            .onChange(of: rows.map(\.id)) { _, ids in selection.formIntersection(ids) }
            .onChange(of: selecting) { _, active in
                if !active { selection.removeAll() }
            }
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("YTMirror.MemoryChanged"))) { _ in store.reload() }
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("YTMirror.PosterChanged"))) { _ in store.reload() }
            .alert(item: $removal) { prompt in
                Alert(title: Text(prompt.scope.title),
                      message: Text("将清除 \(prompt.ids.count) 条镜像记忆，不会改变当前视频的镜像状态。"),
                      primaryButton: .cancel(Text("取消")),
                      secondaryButton: .destructive(Text("清除")) {
                          withAnimation {
                              clearMemories(prompt.ids, searchQuery: prompt.query)
                          }
                      })
            }
    }

    @ViewBuilder
    private func searchablePage<Content: View>(_ content: Content) -> some View {
        let prompt = Text("在 \(store.rows.count) 条视频中搜索")
        // The search item stays structurally identical in ordinary and edit
        // modes. The selection actions live in the top toolbar instead.
        if #available(iOS 26, *) {
            content
                .searchable(text: $query, isPresented: $searchPresented, prompt: prompt)
                .searchFocused($searchFocused)
                .searchPresentationToolbarBehavior(.avoidHidingContent)
                .toolbar {
                    DefaultToolbarItem(kind: .search, placement: .bottomBar)
                }
                .toolbar(.visible, for: .bottomBar)
        } else {
            content
                .searchable(text: $query, isPresented: $searchPresented, prompt: prompt)
                .toolbar(.hidden, for: .bottomBar)
        }
    }

    private func list(rows: [MemoryRow]) -> some View {
        List(selection: selecting ? $selection : nil) {
            ForEach(rows) { row in
                card(row)
                    .modifier(CardRow())
                    .tag(row.id)
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        if !selecting {
                            Button(role: .destructive) {
                                withAnimation { clearMemories([row.id]) }
                            } label: {
                                Image(systemName: "trash")
                            }
                            .accessibilityLabel("清除")
                            .tint(.red)
                        }
                    }
            }
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 0)
        .scrollDismissesKeyboard(.interactively)
        .overlay {
            if rows.isEmpty {
                if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ContentUnavailableView("暂无镜像记忆", systemImage: "brain.head.profile")
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
    }

    @ViewBuilder
    private func fixedHeader<Content: View>(_ content: Content) -> some View {
        // FrameStep's top scroll-edge gradient, with no tag/filter header.
        if #available(iOS 26, *) {
            content.scrollEdgeEffectStyle(.soft, for: .top)
        } else { content }
    }

    private func card(_ row: MemoryRow) -> some View {
        LibraryCard(row: row, requestPoster: { store.requestPoster(row.id) })
    }

    private func moreMenu(_ rows: [MemoryRow]) -> some View {
        Menu {
            Button("选择", systemImage: "checkmark.circle") {
                selection.removeAll()
                searchFocused = false
                editMode = .active
            }
            .disabled(rows.isEmpty)
            Button(role: .destructive) {
                requestRemoval(Set(rows.map(\.id)), scope: filtering ? .searchResults : .all)
            } label: {
                Label(filtering ? "清除搜索结果" : "全部清除", systemImage: "trash")
            }
            .disabled(rows.isEmpty)
        } label: {
            Label("更多", systemImage: "ellipsis").labelStyle(.iconOnly)
        }
        .menuOrder(.fixed)
    }

    private func requestRemoval(_ ids: Set<String>, scope: MemoryRemovalScope) {
        // Capture only currently visible IDs. The confirmation cannot expand
        // to other rows even if the query or store changes before confirmation.
        let current = ids.intersection(Set(visible.map(\.id)))
        guard !current.isEmpty else { return }
        removal = MemoryRemoval(ids: current, scope: scope, query: query)
    }

    private func resetSearch() {
        searchFocused = false
        searchPresented = false
        query = ""
    }

    private func clearMemories(_ ids: Set<String>, searchQuery: String? = nil) {
        let previousQuery = searchQuery ?? query
        let hadMatches = !previousQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            store.rows.contains { $0.matches(previousQuery) }
        store.clear(ids)
        // Only a deletion that actually exhausts matching rows ends search.
        let exhausted = hadMatches && !store.rows.contains { $0.matches(previousQuery) }
        if exhausted { resetSearch() }
        if selecting { editMode = .inactive }
    }
}

@MainActor
private final class MemoryLibraryActionTarget {
    weak var controller: MemoryLibraryController?
}

@MainActor
private final class MemoryLibraryController: UIHostingController<MemoryLibraryRoot>, UISheetPresentationControllerDelegate {
    private let onWillExit: () -> Void
    private let onExit: () -> Void
    private var closing = false
    private var didNotifyExit = false

    init(store: MemoryLibraryStore, onWillExit: @escaping () -> Void, onExit: @escaping () -> Void) {
        self.onWillExit = onWillExit
        self.onExit = onExit
        // The SwiftUI root owns this relay; the relay references its controller
        // weakly so the close action never creates a retain cycle.
        let target = MemoryLibraryActionTarget()
        super.init(rootView: MemoryLibraryRoot(store: store, close: {
            target.controller?.closePage()
        }))
        target.controller = self
        modalPresentationStyle = .pageSheet
        modalTransitionStyle = .coverVertical
        if let sheet = sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
            sheet.delegate = self
        }
    }

    required dynamic init?(coder: NSCoder) { return nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        presentationController?.delegate = self
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .portrait }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .portrait }

    private func notifyExit() {
        guard !didNotifyExit else { return }
        didNotifyExit = true
        onExit()
    }

    // UIKit may cancel a drag. Only a completed dismissal releases the entry.
    func presentationControllerWillDismiss(_ presentationController: UIPresentationController) {
        onWillExit()
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        notifyExit()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // Programmatic or external dismissal fallback, not a temporary modal.
        if !closing && (isBeingDismissed || presentingViewController == nil) {
            notifyExit()
        }
    }

    private func closePage() {
        guard !closing, !isBeingPresented, !isBeingDismissed,
              presentingViewController != nil, viewIfLoaded?.window != nil,
              presentedViewController == nil else { return }
        closing = true
        view.endEditing(true)
        onWillExit()
        dismiss(animated: true) { [self] in notifyExit() }
    }
}


@MainActor
@objc(YTMirrorMemoryLibraryFactory)
final class MemoryLibraryFactory: NSObject {
    @objc(makeWithSnapshot:forget:fetchPoster:onWillExit:onExit:)
    static func make(snapshot: @escaping () -> NSArray, forget: @escaping (NSArray) -> Void,
                     fetchPoster: @escaping (String) -> Void,
                     onWillExit: @escaping () -> Void, onExit: @escaping () -> Void) -> UIViewController {
        let store = MemoryLibraryStore(snapshot: snapshot, forget: forget, fetchPoster: fetchPoster)
        return MemoryLibraryController(store: store, onWillExit: onWillExit, onExit: onExit)
    }
}
