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
        reload()
    }

    func requestPoster(_ id: String) {
        guard requestedPosters.insert(id).inserted else { return }
        fetchPoster(id)
    }
}

// FrameStep's default video-card geometry, without clip duration or tags.
private enum CardGeometry {
    static let cover = CGRect(x: 16, y: 16, width: 144, height: 81)
    static let title = CGRect(x: 172, y: 16, width: 202, height: 21)
    static let author = CGRect(x: 172, y: 41, width: 202, height: 18)
    static let referenceWidth: CGFloat = 390
    static let rowGap: CGFloat = 12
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
            .frame(width: CardGeometry.cover.width, height: CardGeometry.cover.height)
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
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int(ceil(CardGeometry.cover.width * displayScale))),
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
        let labelsLeft = max(CardGeometry.cover.maxX, CardGeometry.title.minX)
        let rowTop = min(CardGeometry.cover.minY, CardGeometry.title.minY)
        HStack(alignment: .top, spacing: labelsLeft - CardGeometry.cover.maxX) {
            Cover(row: row, request: requestPoster)
                .padding(.top, CardGeometry.cover.minY - rowTop)
            VStack(alignment: .leading, spacing: max(0, CardGeometry.author.minY - CardGeometry.title.maxY)) {
                Text(row.title)
                    .font(.system(size: 15, weight: .regular))
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, max(0, CardGeometry.title.minX - labelsLeft))
                    .padding(.trailing, trailing(for: CardGeometry.title))
                if !row.author.isEmpty {
                    Text(row.author)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .padding(.leading, max(0, CardGeometry.author.minX - labelsLeft))
                        .padding(.trailing, trailing(for: CardGeometry.author))
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(.top, CardGeometry.title.minY - rowTop)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func trailing(for box: CGRect) -> CGFloat {
        min(CardGeometry.referenceWidth / 2, max(0, CardGeometry.referenceWidth - box.maxX))
    }
}

private struct CardRow: ViewModifier {
    func body(content: Content) -> some View {
        content
            .listRowInsets(EdgeInsets(top: CardGeometry.rowGap / 2, leading: CardGeometry.cover.minX,
                                      bottom: CardGeometry.rowGap / 2, trailing: CardGeometry.cover.minX))
            .listRowSeparator(.hidden)
    }
}

private final class MemoryLibraryNavigation {
    let swipeRows = NSHashTable<MemorySwipeRowView>.weakObjects()

    func hasRevealedRow(at point: CGPoint, in container: UIView) -> Bool {
        swipeRows.allObjects.contains { $0.isRevealed(at: point, in: container) }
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
    let navigation: MemoryLibraryNavigation
    let close: () -> Void

    var body: some View {
        NavigationStack {
            LibraryScreen(store: store, navigation: navigation, close: close)
        }
    }
}

private struct LibraryScreen: View {
    @ObservedObject var store: MemoryLibraryStore
    let navigation: MemoryLibraryNavigation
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
                    .background {
                        if !selecting {
                            MemorySwipeRowGeometry(navigation: navigation, inset: CardGeometry.cover.minX)
                        }
                    }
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

private final class MemorySwipeRowView: UIView {
    var inset: CGFloat = 16

    func isRevealed(at point: CGPoint, in container: UIView) -> Bool {
        guard window != nil, window === container.window, bounds.width > 1 else { return false }
        var ancestor = superview
        var list: UIScrollView?
        while let current = ancestor {
            if current.isHidden || current.alpha < 0.05 { return false }
            if let scroll = current as? UIScrollView {
                list = scroll
                break
            }
            ancestor = current.superview
        }
        guard let list, list.isDescendant(of: container) else { return false }
        let touch = container.convert(point, to: list)
        let row = convert(bounds, to: list)
        let visible = list.bounds
        guard visible.contains(touch), row.minY <= touch.y, touch.y <= row.maxY,
              row.maxY > visible.minY, row.minY < visible.maxY else { return false }
        let left = visible.minX + list.adjustedContentInset.left
        let right = visible.maxX - list.adjustedContentInset.right
        let rtl = list.effectiveUserInterfaceLayoutDirection == .rightToLeft
        // A revealed native row shifts beyond its normal leading inset.
        // Also cover layouts in which native List shrinks its content width.
        if rtl {
            return row.maxX > right + 6 || row.minX - left > inset + 45
        }
        return row.minX < left - 6 || right - row.maxX > inset + 45
    }
}

private struct MemorySwipeRowGeometry: UIViewRepresentable {
    let navigation: MemoryLibraryNavigation
    let inset: CGFloat

    func makeUIView(context: Context) -> MemorySwipeRowView {
        let view = MemorySwipeRowView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        updateUIView(view, context: context)
        return view
    }

    func updateUIView(_ view: MemorySwipeRowView, context: Context) {
        view.inset = inset
        navigation.swipeRows.add(view)
    }
}


@MainActor
private final class MemoryLibraryController: UIViewController, UIGestureRecognizerDelegate {
    private let store: MemoryLibraryStore
    private let navigation = MemoryLibraryNavigation()
    private let onWillExit: () -> Void
    private let onExit: () -> Void
    private var host: UIHostingController<MemoryLibraryRoot>?
    private var closing = false
    private var didNotifyExit = false
    private var edgeSwipe: UIScreenEdgePanGestureRecognizer?
    private weak var activeCloseSwipe: UIPanGestureRecognizer?
    private weak var swipeScrollView: UIScrollView?
    private var contentSwipeNearEdge = false
    private var closeSwipeMovementAnchor: CGFloat = 0
    private var lastCloseSwipeAdvance: TimeInterval = 0

    init(store: MemoryLibraryStore, onWillExit: @escaping () -> Void, onExit: @escaping () -> Void) {
        self.store = store
        self.onWillExit = onWillExit
        self.onExit = onExit
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
        modalTransitionStyle = .coverVertical
    }

    required init?(coder: NSCoder) { return nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let child = UIHostingController(rootView: MemoryLibraryRoot(store: store, navigation: navigation, close: { [weak self] in
            self?.closePage()
        }))
        host = child
        addChild(child)
        child.view.frame = view.bounds
        child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(child.view)
        child.didMove(toParent: self)

        let edge = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleCloseSwipe(_:)))
        edge.edges = direction > 0 ? .left : .right
        edge.maximumNumberOfTouches = 1
        edge.cancelsTouchesInView = true
        edge.delegate = self
        view.addGestureRecognizer(edge)
        edgeSwipe = edge

        let swipe = UIPanGestureRecognizer(target: self, action: #selector(handleCloseSwipe(_:)))
        swipe.maximumNumberOfTouches = 1
        swipe.cancelsTouchesInView = true
        swipe.delegate = self
        view.addGestureRecognizer(swipe)
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .portrait }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .portrait }

    private var direction: CGFloat { view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1 }
    private var canClose: Bool {
        !closing && !isBeingPresented && !isBeingDismissed &&
            presentingViewController != nil && viewIfLoaded?.window != nil && presentedViewController == nil
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard canClose else { return false }
        let point = touch.location(in: view)
        let edgeDistance = direction > 0 ? point.x - view.bounds.minX : view.bounds.maxX - point.x
        if gestureRecognizer === edgeSwipe { return edgeDistance <= 24 }
        guard edgeDistance > 12 else { return false }
        // FrameStep: right swipe on a revealed row closes that row first.
        if edgeDistance > 24, navigation.hasRevealedRow(at: point, in: view) { return false }
        contentSwipeNearEdge = edgeDistance <= 24
        swipeScrollView = nil
        var candidate = touch.view
        while let current = candidate, current !== view {
            if current is UITextInput { return false }
            if let scroll = current as? UIScrollView {
                let inset = scroll.adjustedContentInset
                let horizontal = scroll.contentSize.width + inset.left + inset.right > scroll.bounds.width + 1
                let vertical = scroll.contentSize.height + inset.top + inset.bottom > scroll.bounds.height + 1
                if scroll.alwaysBounceHorizontal || (horizontal && !scroll.alwaysBounceVertical && !vertical) {
                    return false
                }
                if swipeScrollView == nil { swipeScrollView = scroll }
            }
            candidate = current.superview
        }
        return swipeScrollView != nil ||
            (point.y >= view.safeAreaInsets.top + 88 && point.y <= view.bounds.maxY - view.safeAreaInsets.bottom - 52)
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard canClose, let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
        let velocity = pan.velocity(in: view)
        let displacement = pan.translation(in: view)
        let motion = velocity == .zero ? displacement : velocity
        return direction * motion.x > 1.25 * abs(motion.y)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        if canClose, let edge = edgeSwipe, otherGestureRecognizer === edge, gestureRecognizer !== edge {
            return false
        }
        if canClose, let edge = edgeSwipe, gestureRecognizer === edge,
           let otherView = otherGestureRecognizer.view,
           otherView === view || otherView.isDescendant(of: view) || view.isDescendant(of: otherView) {
            return otherGestureRecognizer is UIPanGestureRecognizer || otherGestureRecognizer is UISwipeGestureRecognizer
        }
        guard canClose, let scroll = swipeScrollView, let other = otherGestureRecognizer.view,
              other === scroll || other.isDescendant(of: scroll) else { return false }
        return otherGestureRecognizer is UIPanGestureRecognizer || otherGestureRecognizer is UISwipeGestureRecognizer
    }

    private func notifyExit() {
        guard !didNotifyExit else { return }
        didNotifyExit = true
        onExit()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // A dismissal other than our close button/gesture also releases the
        // entrance state. Showing another modal is not exit.
        if !closing && (isBeingDismissed || presentingViewController == nil) {
            notifyExit()
        }
    }

    private func closePage() {
        guard canClose else { return }
        closing = true
        view.endEditing(true)
        // All confirmed close actions enter here. Deselect the entry and
        // start the modal dismissal within the same user-action callback.
        onWillExit()
        dismiss(animated: true) { [self] in notifyExit() }
    }

    @objc private func handleCloseSwipe(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began:
            guard canClose, activeCloseSwipe == nil else { return }
            activeCloseSwipe = gesture
            closeSwipeMovementAnchor = direction * gesture.translation(in: view).x
            lastCloseSwipeAdvance = ProcessInfo.processInfo.systemUptime
        case .changed:
            guard activeCloseSwipe === gesture else { return }
            let position = direction * gesture.translation(in: view).x
            let movement = position - closeSwipeMovementAnchor
            if abs(movement) >= 3 {
                closeSwipeMovementAnchor = position
                if movement > 0 { lastCloseSwipeAdvance = ProcessInfo.processInfo.systemUptime }
            }
        case .ended, .cancelled, .failed:
            guard activeCloseSwipe === gesture else { return }
            activeCloseSwipe = nil
            guard gesture.state == .ended, canClose else { return }
            let translation = direction * gesture.translation(in: view).x
            let speed = direction * gesture.velocity(in: view).x
            let fromEdge = gesture === edgeSwipe || contentSwipeNearEdge
            let minDistance: CGFloat = fromEdge ? 36 : 64
            let quickDistance: CGFloat = fromEdge ? 18 : 34
            let quickSpeed: CGFloat = fromEdge ? 360 : 500
            let stationary = ProcessInfo.processInfo.systemUptime - lastCloseSwipeAdvance
            if stationary < 0.25 && speed > -280 &&
                (translation >= minDistance || (translation >= quickDistance && speed >= quickSpeed)) {
                closePage()
            }
        default:
            break
        }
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
