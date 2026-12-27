import SwiftUI
import UIKit

enum PhotoZoomLevel: Int, CaseIterable, Identifiable {
    case overview11 = 0
    case overview9 = 1
    case compact7 = 2
    case standard5 = 3
    case medium4 = 4
    case medium3 = 5
    case large2 = 6
    case focus1 = 7

    var id: Int { rawValue }

    var columns: Int {
        switch self {
        case .overview11: 11
        case .overview9: 9
        case .compact7: 7
        case .standard5: 5
        case .medium4: 4
        case .medium3: 3
        case .large2: 2
        case .focus1: 1
        }
    }

    var spacing: CGFloat {
        switch self {
        case .overview11: 1.0
        case .overview9, .compact7: 1.5
        case .standard5, .medium4, .medium3: 2.0
        case .large2: 4.0
        case .focus1: 12.0
        }
    }

    var horizontalInset: CGFloat {
        switch self {
        case .overview11, .overview9, .compact7, .standard5, .medium4, .medium3: 0
        case .large2: 6
        case .focus1: 14
        }
    }

    var cornerRadius: CGFloat {
        switch self {
        case .overview11, .overview9, .compact7, .standard5, .medium4, .medium3: 0
        case .large2: 8
        case .focus1: 14
        }
    }

    var usesSmallGridThumbnail: Bool {
        columns >= 5
    }

    var showsBadgeOverlay: Bool {
        columns <= 2
    }

    var label: String {
        switch self {
        case .overview11: "11× Overview"
        case .overview9: "9× Overview"
        case .compact7: "7× Compact"
        case .standard5: "5× Library"
        case .medium4: "4× Grid"
        case .medium3: "3× Grid"
        case .large2: "2× Large"
        case .focus1: "1× Detail"
        }
    }

    var zoomedOut: PhotoZoomLevel {
        PhotoZoomLevel(rawValue: max(0, rawValue - 1)) ?? self
    }

    var zoomedIn: PhotoZoomLevel {
        PhotoZoomLevel(rawValue: min(Self.allCases.count - 1, rawValue + 1)) ?? self
    }
}

enum PhotoSortOrder: String, CaseIterable {
    case newestFirst = "Newest first"
    case oldestFirst = "Oldest first"
}

enum PhotoGroupingMode: String, CaseIterable {
    case continuous = "All Photos"
    case byMonth = "By Month"
}

enum PhotoCropMode: String, CaseIterable {
    case square = "Square Grid"
    case aspectFit = "Aspect Fit"
}

enum PhotoLibraryTab: String, CaseIterable {
    case library = "Library"
    case albums = "Albums"
}

struct PhotoSectionData: Equatable {
    let id: String
    let title: String
    let entries: [Entry]
}

struct PhotoLibraryView: View {
    @ObservedObject var archive: ArchiveStore
    let onJumpToMessage: (Entry) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var activeTab: PhotoLibraryTab = .library
    @State private var zoomLevel: PhotoZoomLevel = .standard5
    @State private var selectedCategory: String? = nil
    @State private var sortOrder: PhotoSortOrder = .newestFirst
    @State private var groupingMode: PhotoGroupingMode = .continuous
    @State private var cropMode: PhotoCropMode = .square
    @State private var showBadges = true
    @State private var showSearch = false
    @State private var searchText = ""
    @State private var headerHeight: CGFloat = 114
    @FocusState private var searchFocused: Bool

    @State private var zoomHUDText: String?
    @State private var zoomHUDTask: Task<Void, Never>?

    @State private var lightboxEntry: Entry?
    @State private var shareItem: ShareItem?
    @State private var pendingDeleteEntry: Entry?
    @State private var deleteError: String?

    private static let monthFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMMM yyyy"
        formatter.timeZone = .current
        formatter.locale = .current
        return formatter
    }()

    private var allPhotos: [Entry] {
        archive.entries.filter { $0.kind == .image && $0.objectPath != nil }
    }

    private var categoryCounts: [(code: String, count: Int, cover: Entry)] {
        var buckets: [String: [Entry]] = [:]
        for entry in allPhotos {
            buckets[entry.category, default: []].append(entry)
        }
        return ArchiveCategories.order.compactMap { code in
            guard let items = buckets[code], let latest = items.last else { return nil }
            return (code: code, count: items.count, cover: latest)
        }
    }

    private var filteredPhotos: [Entry] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = allPhotos.filter { entry in
            (selectedCategory == nil || entry.category == selectedCategory) &&
            (trimmed.isEmpty || entry.matches(trimmed))
        }
        return sortOrder == .newestFirst ? Array(base.reversed()) : base
    }

    private var sections: [PhotoSectionData] {
        let items = filteredPhotos
        guard !items.isEmpty else { return [] }
        if groupingMode == .continuous {
            return [PhotoSectionData(id: "all", title: "", entries: items)]
        }
        var result: [PhotoSectionData] = []
        var currentTitle = ""
        var currentEntries: [Entry] = []
        for entry in items {
            let title = Self.monthFormatter.string(from: entry.date)
            if title != currentTitle {
                if !currentEntries.isEmpty {
                    result.append(PhotoSectionData(id: currentTitle, title: currentTitle, entries: currentEntries))
                }
                currentTitle = title
                currentEntries = [entry]
            } else {
                currentEntries.append(entry)
            }
        }
        if !currentEntries.isEmpty {
            result.append(PhotoSectionData(id: currentTitle, title: currentTitle, entries: currentEntries))
        }
        return result
    }

    private var topContentInset: CGFloat {
        headerHeight + 6
    }

    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()

            if activeTab == .library {
                if filteredPhotos.isEmpty {
                    emptyState
                } else {
                    PhotoLibraryCollectionView(
                        archive: archive,
                        sections: sections,
                        zoomLevel: zoomLevel,
                        cropMode: cropMode,
                        showBadges: showBadges,
                        showSectionHeaders: groupingMode == .byMonth,
                        topInset: topContentInset,
                        bottomInset: 76,
                        onZoomStep: { nextLevel in
                            zoomLevel = nextLevel
                            flashZoomHUD(nextLevel.label)
                        },
                        onSelect: { entry in
                            lightboxEntry = entry
                        },
                        onJumpToChat: { entry in
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                onJumpToMessage(entry)
                            }
                        },
                        onShare: { entry in
                            Task {
                                if let image = try? await archive.image(entry, full: true) {
                                    shareItem = ShareItem(image: image)
                                }
                            }
                        },
                        onDelete: { entry in
                            pendingDeleteEntry = entry
                        }
                    )
                    .ignoresSafeArea()
                }
            } else {
                albumsGrid
            }

            if let hud = zoomHUDText, activeTab == .library {
                Text(hud)
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay { Capsule().strokeBorder(.primary.opacity(0.14), lineWidth: 0.5) }
                    .shadow(color: .black.opacity(0.16), radius: 12, y: 4)
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
                    .allowsHitTesting(false)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            topOverlay
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            bottomOverlay
        }
        .task {
            if !archive.fullHistory {
                await archive.refresh()
            }
        }
        .fullScreenCover(item: $lightboxEntry) { entry in
            PhotoLightboxView(
                archive: archive,
                entries: filteredPhotos,
                initialEntry: entry,
                onJumpToMessage: { target in
                    lightboxEntry = nil
                    dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                        onJumpToMessage(target)
                    }
                },
                onDelete: { target in
                    lightboxEntry = nil
                    pendingDeleteEntry = target
                }
            )
        }
        .sheet(item: $shareItem) {
            ShareSheet(image: $0.image).presentationDetents([.medium, .large])
        }
        .confirmationDialog(
            "Delete photo?",
            isPresented: Binding(get: { pendingDeleteEntry != nil }, set: { if !$0 { pendingDeleteEntry = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let entry = pendingDeleteEntry {
                    pendingDeleteEntry = nil
                    Task {
                        do {
                            try await archive.deleteGroup([entry])
                        } catch ArchiveError.session {
                            archive.signOut()
                            archive.error = "Your session expired. Sign in again."
                            dismiss()
                        } catch {
                            deleteError = error.localizedDescription
                        }
                    }
                }
            }
            Button("Cancel", role: .cancel) { pendingDeleteEntry = nil }
        } message: {
            Text("This permanently removes the photo from your database.")
        }
        .alert("Could not delete photo", isPresented: Binding(get: { deleteError != nil }, set: { if !$0 { deleteError = nil } })) {
            Button("OK") { deleteError = nil }
        } message: {
            Text(deleteError ?? "")
        }
    }

    private func flashZoomHUD(_ text: String) {
        zoomHUDTask?.cancel()
        withAnimation(.easeOut(duration: 0.16)) {
            zoomHUDText = text
        }
        zoomHUDTask = Task {
            try? await Task.sleep(for: .milliseconds(950))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeInOut(duration: 0.25)) {
                    zoomHUDText = nil
                }
            }
        }
    }

    private var emptyState: some View {
        ContentUnavailableView(
            searchText.isEmpty ? "No photos yet" : "No matching photos",
            systemImage: "photo.on.rectangle.angled",
            description: Text(searchText.isEmpty
                              ? "Photos you send to your archive appear here."
                              : "Try clearing the search or choosing another category.")
        )
    }

    private var topOverlay: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(activeTab == .albums ? "Albums" : (selectedCategory.map(ArchiveCategories.name) ?? "Library"))
                        .font(.system(size: 34, weight: .bold))
                        .tracking(-0.6)
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                    Text(activeTab == .albums
                         ? "\(categoryCounts.count) \(categoryCounts.count == 1 ? "Album" : "Albums")"
                         : "\(filteredPhotos.count.formatted()) \(filteredPhotos.count == 1 ? "Photo" : "Photos")" + (archive.fullHistory ? "" : " · Syncing…"))
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.primary.opacity(0.92))
                }
                .padding(.top, 2)

                Spacer(minLength: 8)

                HStack(spacing: 8) {
                    if activeTab == .library {
                        HStack(spacing: 0) {
                            Button {
                                withAnimation(.snappy(duration: 0.22)) {
                                    showSearch.toggle()
                                    if !showSearch {
                                        searchText = ""
                                        searchFocused = false
                                    } else {
                                        searchFocused = true
                                    }
                                }
                            } label: {
                                Image(systemName: showSearch ? "xmark" : "magnifyingglass")
                                    .font(.system(size: 14, weight: .medium))
                                    .frame(width: 36, height: 38)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(showSearch ? "Close photo search" : "Search photos")

                            Rectangle()
                                .fill(.primary.opacity(0.11))
                                .frame(width: 0.5, height: 18)

                            Menu {
                                Picker("Sort", selection: $sortOrder) {
                                    ForEach(PhotoSortOrder.allCases, id: \.self) { order in
                                        Text(order.rawValue).tag(order)
                                    }
                                }
                                Picker("Grouping", selection: $groupingMode) {
                                    ForEach(PhotoGroupingMode.allCases, id: \.self) { mode in
                                        Text(mode.rawValue).tag(mode)
                                    }
                                }
                                Picker("Grid Crop", selection: $cropMode) {
                                    ForEach(PhotoCropMode.allCases, id: \.self) { mode in
                                        Text(mode.rawValue).tag(mode)
                                    }
                                }
                                Picker("Grid Density", selection: $zoomLevel) {
                                    ForEach(PhotoZoomLevel.allCases) { level in
                                        Text(level.label).tag(level)
                                    }
                                }
                                Divider()
                                Toggle("Show Labels in Large View", isOn: $showBadges)
                                if selectedCategory != nil || !searchText.isEmpty {
                                    Divider()
                                    Button("Reset Filters") {
                                        selectedCategory = nil
                                        searchText = ""
                                    }
                                }
                            } label: {
                                Image(systemName: "ellipsis")
                                    .font(.system(size: 15, weight: .medium))
                                    .frame(width: 36, height: 38)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityLabel("Photo library options")
                        }
                        .foregroundStyle(.primary)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay { Capsule().strokeBorder(.primary.opacity(0.13), lineWidth: 0.5) }
                        .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
                    }

                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 38, height: 38)
                            .background(.ultraThinMaterial, in: Circle())
                            .overlay { Circle().strokeBorder(.primary.opacity(0.13), lineWidth: 0.5) }
                            .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Back to chat")
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 14)

            if activeTab == .library && showSearch {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.secondary)
                    TextField("Search captions, categories, IDs…", text: $searchText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($searchFocused)
                        .submitLabel(.search)
                    if !searchText.isEmpty {
                        Button { searchText = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 13)
                .frame(height: 38)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay { Capsule().strokeBorder(.primary.opacity(0.13), lineWidth: 0.5) }
                .shadow(color: .black.opacity(0.10), radius: 8, y: 2)
                .padding(.horizontal, 12)
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            if activeTab == .library {
                HStack(spacing: 6) {
                    // Fixed "All Categories" picker so every filter is always discoverable with counts.
                    Menu {
                        Button {
                            selectedCategory = nil
                        } label: {
                            HStack {
                                Text("All Photos (\(allPhotos.count))")
                                if selectedCategory == nil { Image(systemName: "checkmark") }
                            }
                        }
                        Divider()
                        ForEach(categoryCounts, id: \.code) { item in
                            Button {
                                selectedCategory = (selectedCategory == item.code) ? nil : item.code
                            } label: {
                                HStack {
                                    Text("\(ArchiveCategories.name(item.code)) (\(item.count))")
                                    if selectedCategory == item.code { Image(systemName: "checkmark") }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "line.3.horizontal.decrease")
                                .font(.system(size: 11, weight: .bold))
                            Text("\(categoryCounts.count)")
                                .font(.caption2.weight(.bold))
                        }
                        .foregroundStyle(selectedCategory != nil ? .white : .primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background {
                            if selectedCategory != nil {
                                Capsule().fill(Color(red: 0.0, green: 0.478, blue: 1.0))
                            } else {
                                Capsule().fill(.ultraThinMaterial)
                            }
                        }
                        .overlay {
                            if selectedCategory == nil {
                                Capsule().strokeBorder(.primary.opacity(0.14), lineWidth: 0.5)
                            }
                        }
                    }
                    .accessibilityLabel("Browse all category filters")

                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 7) {
                                categoryChip(
                                    title: "All",
                                    count: allPhotos.count,
                                    active: selectedCategory == nil,
                                    removable: false
                                ) {
                                    selectedCategory = nil
                                }
                                .id("ALL")

                                // Pin the currently active category right after "All" so its highlight is never hidden off-screen.
                                if let activeCode = selectedCategory,
                                   let activeItem = categoryCounts.first(where: { $0.code == activeCode }) {
                                    categoryChip(
                                        title: ArchiveCategories.name(activeItem.code),
                                        count: activeItem.count,
                                        active: true,
                                        removable: true
                                    ) {
                                        selectedCategory = nil
                                    }
                                    .id(activeItem.code)
                                }

                                ForEach(categoryCounts.filter { $0.code != selectedCategory }, id: \.code) { item in
                                    categoryChip(
                                        title: ArchiveCategories.name(item.code),
                                        count: item.count,
                                        active: false,
                                        removable: false
                                    ) {
                                        selectedCategory = item.code
                                    }
                                    .id(item.code)
                                }
                            }
                            .padding(.trailing, 18)
                            .padding(.vertical, 2)
                        }
                        .mask(
                            LinearGradient(
                                stops: [
                                    .init(color: .black, location: 0),
                                    .init(color: .black, location: 0.88),
                                    .init(color: .clear, location: 1.0),
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .onChange(of: selectedCategory) { _, newValue in
                            withAnimation(.snappy(duration: 0.24)) {
                                proxy.scrollTo(newValue ?? "ALL", anchor: .leading)
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
            }
        }
        .padding(.top, 4)
        .padding(.bottom, 6)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { newHeight in
            if abs(headerHeight - newHeight) > 0.5 {
                headerHeight = newHeight
            }
        }
        .background(alignment: .top) {
            LinearGradient(
                colors: [Color(uiColor: .systemBackground).opacity(0.55), .clear],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)
        }
    }

    private func categoryChip(title: String, count: Int, active: Bool, removable: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                    .font(.caption.weight(.semibold))
                Text("\(count)")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(active ? .white.opacity(0.85) : .secondary)
                if removable {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white.opacity(0.9))
                }
            }
            .foregroundStyle(active ? .white : .primary)
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background {
                if active {
                    Capsule().fill(Color(red: 0.0, green: 0.478, blue: 1.0))
                } else {
                    Capsule().fill(.ultraThinMaterial)
                }
            }
            .overlay {
                if !active {
                    Capsule().strokeBorder(.primary.opacity(0.12), lineWidth: 0.5)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var bottomOverlay: some View {
        HStack(spacing: 10) {
            HStack(spacing: 2) {
                ForEach(PhotoLibraryTab.allCases, id: \.self) { tab in
                    Button {
                        withAnimation(.snappy(duration: 0.22)) {
                            activeTab = tab
                            if tab == .albums {
                                showSearch = false
                                searchFocused = false
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: tab == .library ? "photo.fill.on.rectangle.fill" : "rectangle.stack.fill")
                                .font(.system(size: 12, weight: .semibold))
                            Text(tab.rawValue)
                                .font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(activeTab == tab ? .primary : .secondary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background {
                            if activeTab == tab {
                                Capsule().fill(Color.primary.opacity(0.13))
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(4)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay { Capsule().strokeBorder(.primary.opacity(0.14), lineWidth: 0.5) }
            .shadow(color: .black.opacity(0.18), radius: 14, y: 4)

            if activeTab == .library {
                HStack(spacing: 0) {
                    Button {
                        let next = zoomLevel.zoomedOut
                        if next != zoomLevel {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            zoomLevel = next
                            flashZoomHUD(next.label)
                        }
                    } label: {
                        Image(systemName: "minus.magnifyingglass")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(width: 40, height: 42)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(zoomLevel == .overview11)
                    .opacity(zoomLevel == .overview11 ? 0.35 : 1)
                    .accessibilityLabel("Zoom out gallery")

                    Rectangle()
                        .fill(.primary.opacity(0.12))
                        .frame(width: 0.5, height: 18)

                    Button {
                        let next = zoomLevel.zoomedIn
                        if next != zoomLevel {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            zoomLevel = next
                            flashZoomHUD(next.label)
                        }
                    } label: {
                        Image(systemName: "plus.magnifyingglass")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(width: 40, height: 42)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(zoomLevel == .focus1)
                    .opacity(zoomLevel == .focus1 ? 0.35 : 1)
                    .accessibilityLabel("Zoom in gallery")
                }
                .foregroundStyle(.primary)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay { Capsule().strokeBorder(.primary.opacity(0.14), lineWidth: 0.5) }
                .shadow(color: .black.opacity(0.18), radius: 14, y: 4)
            }
        }
        .padding(.bottom, 10)
    }

    private var albumsGrid: some View {
        let columns = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]
        return ScrollView {
            LazyVGrid(columns: columns, spacing: 18) {
                if let latest = allPhotos.last {
                    AlbumCard(
                        archive: archive,
                        title: "All Photos",
                        count: allPhotos.count,
                        cover: latest
                    ) {
                        selectedCategory = nil
                        withAnimation(.snappy(duration: 0.22)) { activeTab = .library }
                    }
                }
                ForEach(categoryCounts, id: \.code) { item in
                    AlbumCard(
                        archive: archive,
                        title: ArchiveCategories.name(item.code),
                        count: item.count,
                        cover: item.cover
                    ) {
                        selectedCategory = item.code
                        withAnimation(.snappy(duration: 0.22)) { activeTab = .library }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 96)
        }
    }
}

private struct AlbumCard: View {
    @ObservedObject var archive: ArchiveStore
    let title: String
    let count: Int
    let cover: Entry
    let onTap: () -> Void
    @State private var image: UIImage?

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 6) {
                Color.primary.opacity(0.08)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        if let resolved = image ?? archive.cachedImage(cover, full: false) ?? archive.cachedGridImage(cover) {
                            Image(uiImage: resolved)
                                .resizable()
                                .scaledToFill()
                        } else {
                            Image(systemName: "photo")
                                .font(.title2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(.primary.opacity(0.08), lineWidth: 0.5)
                    }

                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text("\(count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .task(id: cover.uid) {
            if let cached = archive.cachedImage(cover, full: false) {
                image = cached
                return
            }
            if let loaded = try? await archive.image(cover, full: false) {
                image = loaded
            }
        }
    }
}

// MARK: - High-Performance UIKit Photo Grid (Pinch-to-Zoom + Prefetch + Anchored Layout Transitions)

private struct PhotoLibraryCollectionView: UIViewRepresentable {
    let archive: ArchiveStore
    let sections: [PhotoSectionData]
    let zoomLevel: PhotoZoomLevel
    let cropMode: PhotoCropMode
    let showBadges: Bool
    let showSectionHeaders: Bool
    let topInset: CGFloat
    let bottomInset: CGFloat
    let onZoomStep: (PhotoZoomLevel) -> Void
    let onSelect: (Entry) -> Void
    let onJumpToChat: (Entry) -> Void
    let onShare: (Entry) -> Void
    let onDelete: (Entry) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> UICollectionView {
        let layout = Self.makeLayout(for: zoomLevel, showHeaders: showSectionHeaders)
        let collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = .clear
        collectionView.alwaysBounceVertical = true
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.contentInset = UIEdgeInsets(top: topInset, left: 0, bottom: bottomInset, right: 0)
        collectionView.verticalScrollIndicatorInsets = UIEdgeInsets(top: topInset, left: 0, bottom: bottomInset, right: 0)
        collectionView.dataSource = context.coordinator
        collectionView.delegate = context.coordinator
        collectionView.prefetchDataSource = context.coordinator
        collectionView.register(PhotoGridCell.self, forCellWithReuseIdentifier: PhotoGridCell.reuseID)
        collectionView.register(
            PhotoSectionHeaderView.self,
            forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
            withReuseIdentifier: PhotoSectionHeaderView.reuseID
        )

        let pinch = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePinch(_:)))
        pinch.delegate = context.coordinator
        collectionView.addGestureRecognizer(pinch)

        context.coordinator.collectionView = collectionView
        return collectionView
    }

    func updateUIView(_ collectionView: UICollectionView, context: Context) {
        let coordinator = context.coordinator
        let oldSections = coordinator.parent.sections
        let oldZoom = coordinator.parent.zoomLevel
        let oldHeaders = coordinator.parent.showSectionHeaders
        let oldCrop = coordinator.parent.cropMode
        let oldBadges = coordinator.parent.showBadges

        coordinator.parent = self

        let resolvedTop = topInset + collectionView.safeAreaInsets.top
        let resolvedBottom = bottomInset + collectionView.safeAreaInsets.bottom
        let insets = UIEdgeInsets(top: resolvedTop, left: 0, bottom: resolvedBottom, right: 0)
        if collectionView.contentInset != insets {
            let atTop = collectionView.contentOffset.y <= -collectionView.contentInset.top + 8
            collectionView.contentInset = insets
            collectionView.verticalScrollIndicatorInsets = insets
            if atTop {
                collectionView.contentOffset = CGPoint(x: 0, y: -resolvedTop)
            }
        }

        if oldSections != sections {
            coordinator.cancelAllPrefetches()
            collectionView.reloadData()
            if oldHeaders != showSectionHeaders {
                collectionView.setCollectionViewLayout(
                    Self.makeLayout(for: zoomLevel, showHeaders: showSectionHeaders),
                    animated: false
                )
            }
        } else if oldZoom != zoomLevel || oldHeaders != showSectionHeaders {
            coordinator.transitionLayout(to: zoomLevel, showHeaders: showSectionHeaders, anchorPoint: nil)
        } else if oldCrop != cropMode || oldBadges != showBadges {
            for cell in collectionView.visibleCells {
                if let gridCell = cell as? PhotoGridCell, let indexPath = collectionView.indexPath(for: cell),
                   let entry = coordinator.entry(at: indexPath) {
                    gridCell.applyDisplayStyle(
                        entry: entry,
                        zoomLevel: zoomLevel,
                        cropMode: cropMode,
                        showBadges: showBadges
                    )
                }
            }
        }
    }

    static func makeLayout(for zoomLevel: PhotoZoomLevel, showHeaders: Bool) -> UICollectionViewCompositionalLayout {
        UICollectionViewCompositionalLayout { _, env in
            let cols = zoomLevel.columns
            let spacing = zoomLevel.spacing
            let inset = zoomLevel.horizontalInset
            let contentWidth = max(1, env.container.effectiveContentSize.width - inset * 2)
            let tileWidth = floor((contentWidth - spacing * CGFloat(cols - 1)) / CGFloat(cols))
            let tileHeight: CGFloat = zoomLevel == .focus1 ? floor(tileWidth * 0.92) + 46 : tileWidth

            let itemSize = NSCollectionLayoutSize(
                widthDimension: .fractionalWidth(1.0 / CGFloat(cols)),
                heightDimension: .absolute(tileHeight)
            )
            let item = NSCollectionLayoutItem(layoutSize: itemSize)

            let groupSize = NSCollectionLayoutSize(
                widthDimension: .fractionalWidth(1.0),
                heightDimension: .absolute(tileHeight)
            )
            let group = NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, repeatingSubitem: item, count: cols)
            group.interItemSpacing = .fixed(spacing)

            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = spacing
            section.contentInsets = NSDirectionalEdgeInsets(
                top: showHeaders ? 4 : spacing,
                leading: inset,
                bottom: showHeaders ? 18 : spacing,
                trailing: inset
            )

            if showHeaders {
                let headerSize = NSCollectionLayoutSize(
                    widthDimension: .fractionalWidth(1.0),
                    heightDimension: .estimated(36)
                )
                let header = NSCollectionLayoutBoundarySupplementaryItem(
                    layoutSize: headerSize,
                    elementKind: UICollectionView.elementKindSectionHeader,
                    alignment: .top
                )
                section.boundarySupplementaryItems = [header]
            }
            return section
        }
    }

    final class Coordinator: NSObject, UICollectionViewDataSource, UICollectionViewDelegate, UICollectionViewDataSourcePrefetching, UIGestureRecognizerDelegate {
        var parent: PhotoLibraryCollectionView
        weak var collectionView: UICollectionView?
        private var prefetchTasks: [String: Task<Void, Never>] = [:]
        private let haptic = UIImpactFeedbackGenerator(style: .light)
        private var isTransitioningLayout = false

        init(parent: PhotoLibraryCollectionView) {
            self.parent = parent
        }

        func entry(at indexPath: IndexPath) -> Entry? {
            guard parent.sections.indices.contains(indexPath.section) else { return nil }
            let entries = parent.sections[indexPath.section].entries
            guard entries.indices.contains(indexPath.item) else { return nil }
            return entries[indexPath.item]
        }

        func cancelAllPrefetches() {
            for task in prefetchTasks.values { task.cancel() }
            prefetchTasks.removeAll()
        }

        // MARK: - Pinch-to-Zoom

        @objc func handlePinch(_ gesture: UIPinchGestureRecognizer) {
            guard let collectionView else { return }
            switch gesture.state {
            case .began:
                haptic.prepare()
            case .changed:
                guard !isTransitioningLayout else { return }
                let scale = gesture.scale
                if scale < 0.88 {
                    let next = parent.zoomLevel.zoomedOut
                    if next != parent.zoomLevel {
                        let midpoint = gesture.location(in: collectionView)
                        gesture.scale = 1.0
                        haptic.impactOccurred()
                        transitionLayout(to: next, showHeaders: parent.showSectionHeaders, anchorPoint: midpoint)
                        parent.onZoomStep(next)
                    }
                } else if scale > 1.13 {
                    let next = parent.zoomLevel.zoomedIn
                    if next != parent.zoomLevel {
                        let midpoint = gesture.location(in: collectionView)
                        gesture.scale = 1.0
                        haptic.impactOccurred()
                        transitionLayout(to: next, showHeaders: parent.showSectionHeaders, anchorPoint: midpoint)
                        parent.onZoomStep(next)
                    }
                }
            default:
                break
            }
        }

        func transitionLayout(to nextLevel: PhotoZoomLevel, showHeaders: Bool, anchorPoint: CGPoint?) {
            guard let collectionView else { return }
            isTransitioningLayout = true

            // Pick the focal photo so zooming keeps you centered on what you're looking at.
            let anchorIndexPath: IndexPath? = {
                if let pt = anchorPoint, let hit = collectionView.indexPathForItem(at: pt) {
                    return hit
                }
                let visibleCenter = CGPoint(
                    x: collectionView.bounds.midX,
                    y: collectionView.bounds.midY
                )
                if let centerHit = collectionView.indexPathForItem(at: visibleCenter) {
                    return centerHit
                }
                let sorted = collectionView.indexPathsForVisibleItems.sorted()
                return sorted.isEmpty ? nil : sorted[sorted.count / 2]
            }()

            let newLayout = PhotoLibraryCollectionView.makeLayout(for: nextLevel, showHeaders: showHeaders)
            UIView.animate(
                withDuration: 0.30,
                delay: 0,
                usingSpringWithDamping: 0.86,
                initialSpringVelocity: 0.35,
                options: [.allowUserInteraction, .beginFromCurrentState]
            ) {
                collectionView.setCollectionViewLayout(newLayout, animated: true) { [weak self, weak collectionView] _ in
                    guard let self, let collectionView else { return }
                    for cell in collectionView.visibleCells {
                        if let gridCell = cell as? PhotoGridCell, let indexPath = collectionView.indexPath(for: cell),
                           let entry = self.entry(at: indexPath) {
                            gridCell.configure(
                                archive: self.parent.archive,
                                entry: entry,
                                zoomLevel: nextLevel,
                                cropMode: self.parent.cropMode,
                                showBadges: self.parent.showBadges
                            )
                        }
                    }
                }
                if let anchorIndexPath,
                   anchorIndexPath.section < collectionView.numberOfSections,
                   anchorIndexPath.item < collectionView.numberOfItems(inSection: anchorIndexPath.section) {
                    collectionView.scrollToItem(at: anchorIndexPath, at: .centeredVertically, animated: false)
                }
                collectionView.layoutIfNeeded()
            }

            // Unlock quickly so one smooth continuous pinch can glide across multiple zoom steps.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { [weak self] in
                self?.isTransitioningLayout = false
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            return false
        }

        // MARK: - DataSource

        func numberOfSections(in collectionView: UICollectionView) -> Int {
            parent.sections.count
        }

        func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
            parent.sections[section].entries.count
        }

        func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: PhotoGridCell.reuseID, for: indexPath) as! PhotoGridCell
            if let entry = entry(at: indexPath) {
                cell.configure(
                    archive: parent.archive,
                    entry: entry,
                    zoomLevel: parent.zoomLevel,
                    cropMode: parent.cropMode,
                    showBadges: parent.showBadges
                )
            }
            return cell
        }

        func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath) -> UICollectionReusableView {
            let header = collectionView.dequeueReusableSupplementaryView(
                ofKind: kind,
                withReuseIdentifier: PhotoSectionHeaderView.reuseID,
                for: indexPath
            ) as! PhotoSectionHeaderView
            if parent.sections.indices.contains(indexPath.section) {
                let sec = parent.sections[indexPath.section]
                header.configure(title: sec.title, count: sec.entries.count)
            }
            return header
        }

        // MARK: - Selection & Context Menu

        func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            if let entry = entry(at: indexPath) {
                parent.onSelect(entry)
            }
        }

        func collectionView(
            _ collectionView: UICollectionView,
            contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
            point: CGPoint
        ) -> UIContextMenuConfiguration? {
            guard let indexPath = indexPaths.first, let entry = entry(at: indexPath) else { return nil }
            let archive = parent.archive
            return UIContextMenuConfiguration(identifier: indexPath as NSCopying, previewProvider: {
                PhotoContextPreviewController(archive: archive, entry: entry)
            }) { [weak self] _ in
                let jump = UIAction(title: "Show in Chat", image: UIImage(systemName: "bubble.left.and.bubble.right")) { _ in
                    self?.parent.onJumpToChat(entry)
                }
                let share = UIAction(title: "Share", image: UIImage(systemName: "square.and.arrow.up")) { _ in
                    self?.parent.onShare(entry)
                }
                let delete = UIAction(title: "Delete", image: redTrashImage(), attributes: .destructive) { _ in
                    self?.parent.onDelete(entry)
                }
                return UIMenu(title: ArchiveCategories.name(entry.category), children: [jump, share, delete])
            }
        }

        func collectionView(
            _ collectionView: UICollectionView,
            willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration,
            animator: UIContextMenuInteractionCommitAnimating
        ) {
            guard let indexPath = configuration.identifier as? IndexPath, let entry = entry(at: indexPath) else { return }
            animator.addCompletion { [weak self] in
                self?.parent.onSelect(entry)
            }
        }

        // MARK: - Prefetching

        func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
            let useSmall = parent.zoomLevel.usesSmallGridThumbnail
            let archive = parent.archive
            for indexPath in indexPaths {
                guard let entry = entry(at: indexPath) else { continue }
                if useSmall {
                    if archive.cachedGridImage(entry) != nil { continue }
                } else {
                    if archive.cachedImage(entry, full: false) != nil { continue }
                }
                if prefetchTasks[entry.uid] != nil { continue }
                prefetchTasks[entry.uid] = Task { @MainActor [weak self] in
                    defer { self?.prefetchTasks[entry.uid] = nil }
                    if useSmall {
                        _ = try? await archive.gridImage(entry)
                    } else {
                        _ = try? await archive.image(entry, full: false)
                    }
                }
            }
        }

        func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
            for indexPath in indexPaths {
                guard let entry = entry(at: indexPath) else { continue }
                prefetchTasks[entry.uid]?.cancel()
                prefetchTasks[entry.uid] = nil
            }
        }
    }
}

private final class PhotoGridCell: UICollectionViewCell {
    static let reuseID = "PhotoGridCell"

    private let imageView = UIImageView()
    private let badgeLabel = UILabel()
    private let badgeContainer = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
    private let footerStack = UIStackView()
    private let captionLabel = UILabel()
    private let metaLabel = UILabel()
    private var footerHeightConstraint: NSLayoutConstraint?

    private var representedUID: String?
    private var loadTask: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)

        contentView.backgroundColor = .clear
        contentView.clipsToBounds = true

        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.backgroundColor = UIColor.label.withAlphaComponent(0.07)
        imageView.clipsToBounds = true
        imageView.contentMode = .scaleAspectFill
        contentView.addSubview(imageView)

        badgeContainer.translatesAutoresizingMaskIntoConstraints = false
        badgeContainer.layer.cornerRadius = 9
        badgeContainer.clipsToBounds = true
        badgeContainer.isHidden = true
        contentView.addSubview(badgeContainer)

        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeLabel.font = .systemFont(ofSize: 10, weight: .semibold)
        badgeLabel.textColor = .label
        badgeContainer.contentView.addSubview(badgeLabel)

        footerStack.translatesAutoresizingMaskIntoConstraints = false
        footerStack.axis = .vertical
        footerStack.spacing = 2
        footerStack.isHidden = true
        contentView.addSubview(footerStack)

        captionLabel.font = .systemFont(ofSize: 14, weight: .medium)
        captionLabel.textColor = .label
        captionLabel.numberOfLines = 1
        metaLabel.font = .systemFont(ofSize: 12, weight: .regular)
        metaLabel.textColor = .secondaryLabel
        metaLabel.numberOfLines = 1
        footerStack.addArrangedSubview(captionLabel)
        footerStack.addArrangedSubview(metaLabel)

        let footerHeight = footerStack.heightAnchor.constraint(equalToConstant: 0)
        footerHeightConstraint = footerHeight

        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: contentView.topAnchor),
            imageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: footerStack.topAnchor),

            footerStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 4),
            footerStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -4),
            footerStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            footerHeight,

            badgeContainer.leadingAnchor.constraint(equalTo: imageView.leadingAnchor, constant: 6),
            badgeContainer.bottomAnchor.constraint(equalTo: imageView.bottomAnchor, constant: -6),
            badgeLabel.topAnchor.constraint(equalTo: badgeContainer.contentView.topAnchor, constant: 3),
            badgeLabel.bottomAnchor.constraint(equalTo: badgeContainer.contentView.bottomAnchor, constant: -3),
            badgeLabel.leadingAnchor.constraint(equalTo: badgeContainer.contentView.leadingAnchor, constant: 7),
            badgeLabel.trailingAnchor.constraint(equalTo: badgeContainer.contentView.trailingAnchor, constant: -7),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func prepareForReuse() {
        super.prepareForReuse()
        loadTask?.cancel()
        loadTask = nil
        representedUID = nil
        imageView.image = nil
        badgeContainer.isHidden = true
        footerStack.isHidden = true
    }

    func applyDisplayStyle(entry: Entry, zoomLevel: PhotoZoomLevel, cropMode: PhotoCropMode, showBadges: Bool) {
        imageView.contentMode = cropMode == .square ? .scaleAspectFill : .scaleAspectFit
        imageView.layer.cornerRadius = zoomLevel.cornerRadius

        let isDetail = zoomLevel == .focus1
        footerStack.isHidden = !isDetail
        footerHeightConstraint?.constant = isDetail ? 42 : 0
        if isDetail {
            let trimmed = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
            captionLabel.text = trimmed.isEmpty ? ArchiveCategories.name(entry.category) : trimmed
            metaLabel.text = "\(ArchiveCategories.name(entry.category)) · \(entry.day)"
        }

        let shouldShowBadge = showBadges && zoomLevel == .large2
        badgeContainer.isHidden = !shouldShowBadge
        if shouldShowBadge {
            badgeLabel.text = ArchiveCategories.name(entry.category)
        }
    }

    @MainActor
    func configure(archive: ArchiveStore, entry: Entry, zoomLevel: PhotoZoomLevel, cropMode: PhotoCropMode, showBadges: Bool) {
        loadTask?.cancel()
        loadTask = nil
        representedUID = entry.uid
        applyDisplayStyle(entry: entry, zoomLevel: zoomLevel, cropMode: cropMode, showBadges: showBadges)

        let useSmall = zoomLevel.usesSmallGridThumbnail
        if useSmall {
            if let cached = archive.cachedGridImage(entry) ?? archive.cachedImage(entry, full: false) {
                imageView.image = cached
                return
            }
        } else {
            if let cached = archive.cachedImage(entry, full: false) {
                imageView.image = cached
                return
            }
            if let quick = archive.cachedGridImage(entry) {
                imageView.image = quick
            } else {
                imageView.image = nil
            }
        }

        let targetUID = entry.uid
        loadTask = Task { @MainActor [weak self] in
            let loaded: UIImage?
            if useSmall {
                loaded = try? await archive.gridImage(entry)
            } else {
                loaded = try? await archive.image(entry, full: false)
            }
            guard let self, !Task.isCancelled, self.representedUID == targetUID, let loaded else { return }
            self.imageView.image = loaded
        }
    }
}

private final class PhotoSectionHeaderView: UICollectionReusableView {
    static let reuseID = "PhotoSectionHeaderView"
    private let titleLabel = UILabel()
    private let countLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 16, weight: .bold)
        titleLabel.textColor = .label

        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = .systemFont(ofSize: 12, weight: .medium)
        countLabel.textColor = .secondaryLabel

        addSubview(titleLabel)
        addSubview(countLabel)

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            titleLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            countLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            countLabel.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(title: String, count: Int) {
        titleLabel.text = title
        countLabel.text = "\(count)"
    }
}

private final class PhotoContextPreviewController: UIViewController {
    private let archive: ArchiveStore
    private let entry: Entry
    private let imageView = UIImageView()

    init(archive: ArchiveStore, entry: Entry) {
        self.archive = archive
        self.entry = entry
        super.init(nibName: nil, bundle: nil)
        if let existing = archive.cachedImage(entry, full: false) ?? archive.cachedGridImage(entry) {
            applySize(for: existing)
            imageView.image = existing
        } else {
            preferredContentSize = CGSize(width: 300, height: 300)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .secondarySystemBackground
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.frame = view.bounds
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(imageView)

        Task { @MainActor [weak self] in
            guard let self else { return }
            if let img = try? await archive.image(entry, full: false) {
                self.imageView.image = img
                self.applySize(for: img)
            }
        }
    }

    private func applySize(for image: UIImage) {
        guard image.size.height > 0, image.size.width > 0 else { return }
        let ratio = image.size.width / image.size.height
        let maxW: CGFloat = 340
        let maxH: CGFloat = 500
        let width: CGFloat
        let height: CGFloat
        if ratio >= 1 {
            width = maxW
            height = max(180, min(maxH, maxW / ratio))
        } else {
            height = maxH
            width = max(210, min(maxW, maxH * ratio))
        }
        preferredContentSize = CGSize(width: width, height: height)
    }
}

// MARK: - Swipeable Full-Screen Lightbox

private struct PhotoLightboxView: View {
    @ObservedObject var archive: ArchiveStore
    let entries: [Entry]
    let onJumpToMessage: (Entry) -> Void
    let onDelete: (Entry) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var currentUID: String
    @State private var shareItem: ShareItem?

    init(archive: ArchiveStore, entries: [Entry], initialEntry: Entry,
         onJumpToMessage: @escaping (Entry) -> Void, onDelete: @escaping (Entry) -> Void) {
        self.archive = archive
        self.entries = entries
        self.onJumpToMessage = onJumpToMessage
        self.onDelete = onDelete
        _currentUID = State(initialValue: initialEntry.uid)
    }

    private var currentIndex: Int {
        entries.firstIndex(where: { $0.uid == currentUID }) ?? 0
    }

    private var currentEntry: Entry? {
        entries.indices.contains(currentIndex) ? entries[currentIndex] : nil
    }

    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()

            TabView(selection: $currentUID) {
                ForEach(Array(entries.enumerated()), id: \.element.uid) { index, entry in
                    Group {
                        if abs(index - currentIndex) <= 1 {
                            PhotoLightboxPage(archive: archive, entry: entry, isActive: index == currentIndex, onDismiss: { dismiss() })
                        } else {
                            Color.clear
                        }
                    }
                    .tag(entry.uid)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let entry = currentEntry {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ArchiveCategories.name(entry.category))
                            .font(.subheadline.weight(.semibold))
                        Text("\(entry.day) · \(currentIndex + 1) of \(entries.count)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay { Capsule().strokeBorder(.primary.opacity(0.14), lineWidth: 0.5) }

                    Spacer()

                    HStack(spacing: 0) {
                        Button {
                            onJumpToMessage(entry)
                        } label: {
                            Image(systemName: "bubble.left.and.bubble.right")
                                .font(.system(size: 15, weight: .medium))
                                .frame(width: 40, height: 40)
                        }
                        .accessibilityLabel("Show in chat")

                        Rectangle()
                            .fill(.primary.opacity(0.12))
                            .frame(width: 0.5, height: 18)

                        Button {
                            Task {
                                if let image = try? await archive.image(entry, full: true) {
                                    shareItem = ShareItem(image: image)
                                }
                            }
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 15, weight: .medium))
                                .frame(width: 40, height: 40)
                        }
                        .accessibilityLabel("Share photo")

                        Rectangle()
                            .fill(.primary.opacity(0.12))
                            .frame(width: 0.5, height: 18)

                        Button {
                            onDelete(entry)
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(.red)
                                .frame(width: 40, height: 40)
                        }
                        .accessibilityLabel("Delete photo")
                    }
                    .foregroundStyle(.primary)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay { Capsule().strokeBorder(.primary.opacity(0.14), lineWidth: 0.5) }
                }
                .padding(.horizontal, 14)
                .padding(.top, 8)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(alignment: .bottom, spacing: 12) {
                if let entry = currentEntry, !entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(entry.text)
                        .font(.subheadline)
                        .lineLimit(3)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(.primary.opacity(0.14), lineWidth: 0.5)
                        }
                }
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "checkmark")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 52, height: 52)
                        .background(.ultraThinMaterial, in: Circle())
                        .overlay { Circle().strokeBorder(.primary.opacity(0.16), lineWidth: 0.5) }
                        .shadow(color: .black.opacity(0.24), radius: 14, y: 4)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Done")
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 14)
        }
        .sheet(item: $shareItem) {
            ShareSheet(image: $0.image).presentationDetents([.medium, .large])
        }
    }
}

private struct PhotoLightboxPage: View {
    @ObservedObject var archive: ArchiveStore
    let entry: Entry
    let isActive: Bool
    let onDismiss: () -> Void
    @State private var image: UIImage?
    @State private var error: String?

    var body: some View {
        let initial = image
            ?? archive.cachedImage(entry, full: true)
            ?? archive.cachedImage(entry, full: false)
            ?? archive.cachedGridImage(entry)
        Group {
            if let initial {
                ZoomPhoto(image: initial, onDismiss: onDismiss)
            } else if let error {
                ContentUnavailableView("Photo unavailable", systemImage: "exclamationmark.circle", description: Text(error))
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: "\(entry.uid)|\(isActive)") {
            if let full = archive.cachedImage(entry, full: true) {
                image = full
                return
            }
            if image == nil, let cached = archive.cachedImage(entry, full: false) ?? archive.cachedGridImage(entry) {
                image = cached
            }
            // Only let the active photo hit the network immediately; adjacent neighbors wait briefly.
            if !isActive {
                try? await Task.sleep(for: .milliseconds(250))
                if Task.isCancelled { return }
            }
            do {
                image = try await archive.image(entry, full: true)
            } catch {
                if image == nil && isActive { self.error = error.localizedDescription }
            }
        }
    }
}
