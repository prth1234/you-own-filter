import ImageIO
import PDFKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

@main
struct YourOwnFilterApp: App {
    @StateObject private var archive = ArchiveStore()
    @AppStorage("appearance") private var appearance = ""
    var body: some Scene {
        WindowGroup {
            Group {
                if archive.client != nil { Inbox(archive: archive, appearance: $appearance) }
                else { Login(archive: archive) }
            }
            .preferredColorScheme(appearance == "dark" ? .dark : appearance == "light" ? .light : nil)
            .tint(.primary)
        }
    }
}

@MainActor
final class ArchiveStore: ObservableObject {
    @Published private(set) var client: ArchiveClient?
    @Published private(set) var entries: [Entry] = []
    @Published private(set) var fullHistory = false
    @Published private(set) var loading = false
    @Published var error: String?
    private let images = NSCache<NSString, UIImage>()
    private let gridImages = NSCache<NSString, UIImage>()
    private var inflightImages: [String: Task<UIImage, Error>] = [:]
    private var inflightGridImages: [String: Task<UIImage, Error>] = [:]
    private var prefetchGeneration = 0
    private var prefetchTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var revision = 0
    private static let serverKey = "archive-server"

    var defaultAddress: String {
        let saved = UserDefaults.standard.string(forKey: Self.serverKey)
        #if targetEnvironment(simulator)
        return saved ?? "http://127.0.0.1:3000"
        #else
        return saved ?? ""
        #endif
    }

    init() {
        images.totalCostLimit = 180_000_000
        images.countLimit = 450
        gridImages.totalCostLimit = 90_000_000
        gridImages.countLimit = 1400
        if let saved = try? ArchiveClient.address(defaultAddress), let token = SavedSession.read(server: saved) {
            client = ArchiveClient(base: saved, token: token)
            if let cached = EntriesDiskCache.read(for: saved), !cached.isEmpty {
                entries = cached
            }
        }
    }

    func signIn(address: String, password: String) async throws {
        let server = try ArchiveClient.address(address)
        let token = try await ArchiveClient(base: server).signIn(password)
        try SavedSession.set(token, server: server)
        UserDefaults.standard.set(server.absoluteString, forKey: Self.serverKey)
        error = nil
        fullHistory = false
        client = ArchiveClient(base: server, token: token)
    }

    func signOut() {
        if let client {
            SavedSession.clear(server: client.base)
            EntriesDiskCache.clear(for: client.base)
        }
        prefetchTask?.cancel()
        prefetchTask = nil
        refreshTask?.cancel()
        refreshTask = nil
        for task in inflightImages.values { task.cancel() }
        inflightImages.removeAll()
        for task in inflightGridImages.values { task.cancel() }
        inflightGridImages.removeAll()
        client = nil
        revision += 1
        entries = []
        error = nil
        fullHistory = false
        loading = false
        images.removeAllObjects()
        gridImages.removeAllObjects()
        MediaDiskCache.clear()
    }

    func refresh() async {
        guard let client else { return }
        if let existing = refreshTask {
            await existing.value
            return
        }
        let expectedToken = client.token
        let startingRevision = revision
        loading = true
        error = nil
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.loading = false
                self.refreshTask = nil
            }
            do {
                if self.entries.isEmpty && !self.fullHistory {
                    let recent = try await client.entries(recent: true)
                    guard self.client?.token == expectedToken else { return }
                    if startingRevision == self.revision && self.entries.isEmpty {
                        self.entries = recent
                    }
                }
                // Fetch the full index BEFORE kicking off thumbnail prefetch so images never starve it.
                var loadedAll: [Entry]?
                var lastError: Error?
                for attempt in 0..<3 {
                    do {
                        loadedAll = try await client.entries(recent: false)
                        break
                    } catch ArchiveError.session {
                        throw ArchiveError.session
                    } catch {
                        lastError = error
                        if attempt < 2 {
                            try? await Task.sleep(for: .milliseconds(700 * (attempt + 1)))
                            guard self.client?.token == expectedToken else { return }
                        }
                    }
                }
                guard let all = loadedAll else {
                    if let lastError { throw lastError }
                    return
                }
                guard self.client?.token == expectedToken else { return }
                let resolvedEntries: [Entry]
                if startingRevision == self.revision {
                    resolvedEntries = all
                } else {
                    let newest = Dictionary(uniqueKeysWithValues: self.entries.map { ($0.uid, $0) })
                    let combined = Dictionary(uniqueKeysWithValues: all.map { ($0.uid, $0) })
                        .merging(newest, uniquingKeysWith: { _, current in current })
                    resolvedEntries = combined.values.sorted {
                        if $0.date != $1.date { return $0.date < $1.date }
                        if $0.sourceOrder != $1.sourceOrder { return ($0.sourceOrder ?? Int.max) < ($1.sourceOrder ?? Int.max) }
                        return $0.uid < $1.uid
                    }
                }
                self.entries = resolvedEntries
                self.fullHistory = true
                let base = client.base
                Task.detached(priority: .utility) {
                    EntriesDiskCache.write(resolvedEntries, for: base)
                }
                self.warmRecentThumbnails(from: resolvedEntries, count: 52)
            } catch ArchiveError.session {
                guard self.client?.token == expectedToken else { return }
                self.signOut()
                self.error = "Your session expired. Sign in again."
            } catch {
                guard self.client?.token == expectedToken else { return }
                self.error = error.localizedDescription
            }
        }
        refreshTask = task
        await task.value
    }

    private func cacheKey(for entry: Entry, full: Bool) -> String {
        entry.uid + (full ? ":full" : ":thumb")
    }

    private func diskKey(for entry: Entry, full: Bool, base: URL) -> String {
        base.absoluteString + "|" + (entry.objectPath ?? entry.uid) + (full ? ":full" : ":thumb")
    }

    func cachedImage(_ entry: Entry, full: Bool = false) -> UIImage? {
        images.object(forKey: cacheKey(for: entry, full: full) as NSString)
    }

    func cachedGridImage(_ entry: Entry) -> UIImage? {
        gridImages.object(forKey: entry.uid as NSString)
    }

    func gridImage(_ entry: Entry) async throws -> UIImage {
        guard let client else { throw ArchiveError.session }
        if let cached = gridImages.object(forKey: entry.uid as NSString) { return cached }
        if let existing = inflightGridImages[entry.uid] { return try await existing.value }

        let expectedToken = client.token
        let diskIdentifier = diskKey(for: entry, full: false, base: client.base)
        let task = Task<UIImage, Error> {
            let bytes: Data
            if let cachedBytes = await Task.detached(priority: .userInitiated, operation: {
                MediaDiskCache.read(diskIdentifier)
            }).value {
                bytes = cachedBytes
            } else {
                let fetched = try await client.media(entry, thumbnail: true)
                Task.detached(priority: .utility) {
                    MediaDiskCache.write(fetched, for: diskIdentifier)
                }
                bytes = fetched
            }
            return try await Task.detached(priority: .userInitiated) {
                guard let image = decodeMediaImage(bytes, thumbnail: true, maxPixelSize: 260) else {
                    throw ArchiveError.invalidResponse
                }
                return image
            }.value
        }
        inflightGridImages[entry.uid] = task
        defer { inflightGridImages[entry.uid] = nil }
        let loaded = try await task.value
        guard self.client?.token == expectedToken else { throw ArchiveError.session }
        let scale = max(1, loaded.scale)
        let pixelCost = Int(loaded.size.width * scale * loaded.size.height * scale * 4)
        gridImages.setObject(loaded, forKey: entry.uid as NSString, cost: max(1, pixelCost))
        return loaded
    }

    func image(_ entry: Entry, full: Bool) async throws -> UIImage {
        guard let client else { throw ArchiveError.session }
        let memKey = cacheKey(for: entry, full: full)
        if let cached = images.object(forKey: memKey as NSString) { return cached }
        if let existing = inflightImages[memKey] { return try await existing.value }

        let expectedToken = client.token
        let diskIdentifier = diskKey(for: entry, full: full, base: client.base)
        let task = Task<UIImage, Error> {
            let bytes: Data
            if let cachedBytes = await Task.detached(priority: .userInitiated, operation: {
                MediaDiskCache.read(diskIdentifier)
            }).value {
                bytes = cachedBytes
            } else {
                let fetched = try await client.media(entry, thumbnail: !full)
                Task.detached(priority: .utility) {
                    MediaDiskCache.write(fetched, for: diskIdentifier)
                }
                bytes = fetched
            }
            let decoded = try await Task.detached(priority: .userInitiated) {
                guard let image = decodeMediaImage(bytes, thumbnail: !full) else {
                    throw ArchiveError.invalidResponse
                }
                return image
            }.value
            return decoded
        }
        inflightImages[memKey] = task
        defer { inflightImages[memKey] = nil }
        let loaded = try await task.value
        guard self.client?.token == expectedToken else { throw ArchiveError.session }
        storeInMemory(loaded, key: memKey)
        return loaded
    }

    private func storeInMemory(_ image: UIImage, key: String) {
        let scale = max(1, image.scale)
        let pixelCost = Int(image.size.width * scale * image.size.height * scale * 4)
        images.setObject(image, forKey: key as NSString, cost: max(1, pixelCost))
    }

    func warmRecentThumbnails(from source: [Entry], count: Int) {
        let candidates = source.lazy.reversed().filter { $0.kind == .image && $0.objectPath != nil }.prefix(count)
        enqueuePrefetch(Array(candidates))
    }

    func prefetchAround(groupIndex: Int, groups: [[Entry]]) {
        guard !groups.isEmpty else { return }
        var ordered: [Entry] = []
        let upperLookback = max(0, groupIndex - 26)
        if groupIndex > upperLookback {
            for idx in stride(from: groupIndex - 1, through: upperLookback, by: -1) {
                for item in groups[idx] where item.kind == .image && item.objectPath != nil {
                    ordered.append(item)
                }
            }
        }
        let lowerLookahead = min(groups.count - 1, groupIndex + 10)
        if groupIndex <= lowerLookahead {
            for idx in groupIndex...lowerLookahead {
                for item in groups[idx] where item.kind == .image && item.objectPath != nil {
                    ordered.append(item)
                }
            }
        }
        enqueuePrefetch(ordered)
    }

    func prefetchEntries(_ list: [Entry]) {
        enqueuePrefetch(list.filter { $0.kind == .image && $0.objectPath != nil })
    }

    private func enqueuePrefetch(_ candidates: [Entry]) {
        let uncached = candidates.filter { cachedImage($0, full: false) == nil }
        guard !uncached.isEmpty else { return }
        prefetchGeneration += 1
        let generation = prefetchGeneration
        prefetchTask?.cancel()
        prefetchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await withTaskGroup(of: Void.self) { group in
                var active = 0
                for item in uncached {
                    if Task.isCancelled || self.prefetchGeneration != generation { break }
                    if self.cachedImage(item, full: false) != nil { continue }
                    if active >= 6 {
                        await group.next()
                        active -= 1
                    }
                    active += 1
                    group.addTask { [weak self] in
                        _ = try? await self?.image(item, full: false)
                    }
                }
            }
        }
    }

    func pdf(_ entry: Entry) async throws -> Data {
        guard let client else { throw ArchiveError.session }
        return try await client.media(entry)
    }

    func send(_ draft: ArchiveClient.Draft, photos: [Data],
              onProgress: (@MainActor (Double) -> Void)? = nil) async throws {
        guard let client else { throw ArchiveError.session }
        var bgTask = UIBackgroundTaskIdentifier.invalid
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "HouseUpload") {
            if bgTask != .invalid {
                UIApplication.shared.endBackgroundTask(bgTask)
                bgTask = .invalid
            }
        }
        defer {
            if bgTask != .invalid {
                UIApplication.shared.endBackgroundTask(bgTask)
                bgTask = .invalid
            }
        }
        if !photos.isEmpty {
            let tracker = UploadBatchTracker(total: photos.count)
            try await withThrowingTaskGroup(of: Void.self) { group in
                var submitted = 0
                for (index, data) in photos.enumerated() {
                    if submitted >= 3 {
                        try await group.next()
                    }
                    submitted += 1
                    group.addTask {
                        try await client.upload(data, batch: draft.batch, position: index) { sent, expected in
                            let fraction = expected > 0 ? min(1.0, Double(sent) / Double(expected)) : 0.5
                            Task { @MainActor in
                                let overall = tracker.update(index: index, value: fraction)
                                onProgress?(0.08 + overall * 0.78)
                            }
                        }
                        await MainActor.run {
                            let overall = tracker.update(index: index, value: 1.0)
                            onProgress?(0.08 + overall * 0.78)
                        }
                    }
                }
                try await group.waitForAll()
            }
        }
        onProgress?(0.89)
        let added = try await client.send(draft)
        guard self.client?.token == client.token else { return }
        if !photos.isEmpty {
            for (index, entry) in added.enumerated() where index < photos.count {
                let bytes = photos[index]
                let base = client.base
                if let thumb = decodeMediaImage(bytes, thumbnail: true) {
                    storeInMemory(thumb, key: cacheKey(for: entry, full: false))
                }
                if let full = decodeMediaImage(bytes, thumbnail: false) {
                    storeInMemory(full, key: cacheKey(for: entry, full: true))
                }
                let thumbDisk = diskKey(for: entry, full: false, base: base)
                let fullDisk = diskKey(for: entry, full: true, base: base)
                Task.detached(priority: .utility) {
                    MediaDiskCache.write(bytes, for: thumbDisk)
                    MediaDiskCache.write(bytes, for: fullDisk)
                }
            }
        }
        onProgress?(1.0)
        revision += 1
        let addedIDs = Set(added.map(\.uid))
        entries = entries.filter { !addedIDs.contains($0.uid) } + added
    }

    func edit(_ entry: Entry, text: String, category: String) async throws {
        guard let client else { throw ArchiveError.session }
        let updated = try await client.edit(entry, text: text, category: category)
        guard self.client?.token == client.token else { return }
        revision += 1
        entries = entries.map { $0.uid == updated.uid ? updated : $0 }
    }

    func delete(_ entry: Entry) async throws {
        guard let client else { throw ArchiveError.session }
        try await client.delete(entry)
        guard self.client?.token == client.token else { return }
        revision += 1
        entries.removeAll { $0.uid == entry.uid }
        images.removeObject(forKey: cacheKey(for: entry, full: false) as NSString)
        images.removeObject(forKey: cacheKey(for: entry, full: true) as NSString)
    }

    func deleteGroup(_ group: [Entry]) async throws {
        guard let client else { throw ArchiveError.session }
        let removed = Set(group.map(\.uid))
        let previousEntries = entries
        revision += 1
        entries.removeAll { removed.contains($0.uid) }
        do {
            try await withThrowingTaskGroup(of: Void.self) { taskGroup in
                for entry in group {
                    taskGroup.addTask {
                        try await client.delete(entry)
                    }
                }
                try await taskGroup.waitForAll()
            }
        } catch {
            if self.client?.token == client.token {
                revision += 1
                entries = previousEntries
            }
            throw error
        }
        guard self.client?.token == client.token else { return }
        for entry in group {
            images.removeObject(forKey: cacheKey(for: entry, full: false) as NSString)
            images.removeObject(forKey: cacheKey(for: entry, full: true) as NSString)
            gridImages.removeObject(forKey: entry.uid as NSString)
        }
    }

    func editGroup(original: [Entry], kept: [Entry], newPhotos: [Data], text: String, category: String,
                   link: String?, batch: String, onProgress: (@MainActor (Double) -> Void)? = nil) async throws {
        guard let client else { throw ArchiveError.session }
        var bgTask = UIBackgroundTaskIdentifier.invalid
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "HouseEditUpload") {
            if bgTask != .invalid {
                UIApplication.shared.endBackgroundTask(bgTask)
                bgTask = .invalid
            }
        }
        defer {
            if bgTask != .invalid {
                UIApplication.shared.endBackgroundTask(bgTask)
                bgTask = .invalid
            }
        }
        let keptIds = Set(kept.map(\.uid))
        let removed = original.filter { !keptIds.contains($0.uid) }

        // 1. Actually delete removed entries in the database (in parallel).
        if !removed.isEmpty {
            try await withThrowingTaskGroup(of: Void.self) { taskGroup in
                for entry in removed {
                    taskGroup.addTask {
                        try await client.delete(entry)
                    }
                }
                try await taskGroup.waitForAll()
            }
        }
        onProgress?(0.25)

        // 2. Update caption & category on all kept entries in the database (in parallel).
        var updatedMap: [String: Entry] = [:]
        let toEdit = kept.filter { $0.text != text || $0.category != category }
        for entry in kept where entry.text == text && entry.category == category {
            updatedMap[entry.uid] = entry
        }
        if !toEdit.isEmpty {
            try await withThrowingTaskGroup(of: Entry.self) { taskGroup in
                for entry in toEdit {
                    taskGroup.addTask {
                        try await client.edit(entry, text: text, category: category)
                    }
                }
                for try await updated in taskGroup {
                    updatedMap[updated.uid] = updated
                }
            }
        }
        onProgress?(0.45)

        // 3. Upload & save any newly added photos (keeping album id when available).
        var addedEntries: [Entry] = []
        if !newPhotos.isEmpty {
            let tracker = UploadBatchTracker(total: newPhotos.count)
            try await withThrowingTaskGroup(of: Void.self) { group in
                var submitted = 0
                for (index, data) in newPhotos.enumerated() {
                    if submitted >= 3 { try await group.next() }
                    submitted += 1
                    group.addTask {
                        try await client.upload(data, batch: batch, position: index) { sent, expected in
                            let fraction = expected > 0 ? min(1.0, Double(sent) / Double(expected)) : 0.5
                            Task { @MainActor in
                                let overall = tracker.update(index: index, value: fraction)
                                onProgress?(0.45 + overall * 0.42)
                            }
                        }
                        await MainActor.run {
                            let overall = tracker.update(index: index, value: 1.0)
                            onProgress?(0.45 + overall * 0.42)
                        }
                    }
                }
                try await group.waitForAll()
            }
            let sharedAlbum = original.first?.album
            let draft = ArchiveClient.Draft(batch: batch, text: text, category: category, link: nil,
                                            files: newPhotos.indices.map { "Photo \($0 + 1).jpg" },
                                            album: sharedAlbum)
            addedEntries = try await client.send(draft)
            for (index, entry) in addedEntries.enumerated() where index < newPhotos.count {
                let bytes = newPhotos[index]
                let base = client.base
                if let thumb = decodeMediaImage(bytes, thumbnail: true) {
                    storeInMemory(thumb, key: cacheKey(for: entry, full: false))
                }
                if let full = decodeMediaImage(bytes, thumbnail: false) {
                    storeInMemory(full, key: cacheKey(for: entry, full: true))
                }
                let thumbDisk = diskKey(for: entry, full: false, base: base)
                let fullDisk = diskKey(for: entry, full: true, base: base)
                Task.detached(priority: .utility) {
                    MediaDiskCache.write(bytes, for: thumbDisk)
                    MediaDiskCache.write(bytes, for: fullDisk)
                }
            }
        }
        onProgress?(1.0)
        guard self.client?.token == client.token else { return }

        let removedIds = Set(removed.map(\.uid))
        revision += 1
        var next = entries.compactMap { entry -> Entry? in
            if removedIds.contains(entry.uid) { return nil }
            return updatedMap[entry.uid] ?? entry
        }
        if !addedEntries.isEmpty {
            let addedIds = Set(addedEntries.map(\.uid))
            next.removeAll { addedIds.contains($0.uid) }
            next.append(contentsOf: addedEntries)
        }
        entries = next
        for entry in removed {
            images.removeObject(forKey: cacheKey(for: entry, full: false) as NSString)
            images.removeObject(forKey: cacheKey(for: entry, full: true) as NSString)
        }
    }
}

@MainActor
private final class UploadBatchTracker {
    private var fractions: [Double]
    init(total: Int) {
        self.fractions = Array(repeating: 0, count: max(1, total))
    }
    func update(index: Int, value: Double) -> Double {
        guard fractions.indices.contains(index) else { return 0 }
        fractions[index] = max(fractions[index], min(1.0, value))
        return fractions.reduce(0, +) / Double(fractions.count)
    }
}

private func decodeMediaImage(_ data: Data, thumbnail: Bool, maxPixelSize: Int = 720) -> UIImage? {
    if thumbnail, let source = CGImageSourceCreateWithData(data as CFData, nil) {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            let image = UIImage(cgImage: cgImage)
            return image.preparingForDisplay() ?? image
        }
    }
    guard let image = UIImage(data: data) else { return nil }
    return image.preparingForDisplay() ?? image
}

private struct BrandLogo: View {
    let size: CGFloat
    var body: some View {
        Image("AppLogo")
            .renderingMode(.template)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .foregroundStyle(.primary)
            .frame(width: size, height: size)
    }
}

private struct Login: View {
    @ObservedObject var archive: ArchiveStore
    @State private var address = ""
    @State private var password = ""
    @State private var busy = false
    @State private var error: String?
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    BrandLogo(size: 36)
                        .padding(10)
                        .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Your Own Filter").font(.largeTitle.bold())
                        Text("Sign in to your private archive.").foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Archive website").font(.subheadline.weight(.semibold))
                        TextField("https://your-archive.example", text: $address)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .keyboardType(.URL).textContentType(.URL).padding(12)
                            .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 11))
                            .accessibilityIdentifier("server")
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Password").font(.subheadline.weight(.semibold))
                        SecureField("Archive password", text: $password)
                            .textContentType(.password).padding(12)
                            .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 11))
                            .accessibilityIdentifier("password")
                            .onSubmit(open)
                    }
                    if let error = error ?? archive.error { Text(error).font(.footnote).foregroundStyle(.red) }
                    Button(action: open) {
                        if busy { ProgressView().frame(maxWidth: .infinity) }
                        else { Text("Open archive").frame(maxWidth: .infinity) }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.secondary).controlSize(.large)
                    .disabled(busy || address.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty)
                }
                .frame(maxWidth: 430).padding(28)
                .padding(.top, 24).frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .onAppear { address = archive.defaultAddress }
    }
    private func open() {
        guard !busy, !password.isEmpty else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do { try await archive.signIn(address: address, password: password); password = "" }
            catch { self.error = error.localizedDescription }
        }
    }
}

private struct Inbox: View {
    private enum TimelinePosition { case latest, history, farFromLatest }
    private struct TimelineViewport: Equatable {
        let height: CGFloat
        let position: TimelinePosition
    }

    @ObservedObject var archive: ArchiveStore
    @Binding var appearance: String
    @Environment(\.scenePhase) private var scene
    @State private var query = ""
    @State private var kind: Entry.Kind?
    @State private var category: String?
    @State private var inTimeline = false
    @State private var jump: String?
    @State private var selected: Entry?
    @State private var editingGroup: [Entry]?
    @State private var pendingDeleteGroup: [Entry]?
    @State private var deleteError: String?
    @State private var shareItem: ShareItem?
    @State private var showSettingsMenu = false
    @State private var showPhotoLibrary = false
    @State private var lastSent: String?
    @State private var timelineScroll = ScrollPosition(idType: String.self)
    @State private var timelinePosition: TimelinePosition = .latest
    @FocusState private var searching: Bool

    private var filtering: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || kind != nil || category != nil }
    private var hasActiveFacet: Bool { kind != nil || category != nil }

    var body: some View {
        ZStack {
            // The timeline stays mounted so the header (and search focus/keyboard) is never rebuilt while typing.
            let showingResults = filtering && !inTimeline
            timeline
                .opacity(showingResults ? 0 : 1)
                .allowsHitTesting(!showingResults)
                .accessibilityHidden(showingResults)
            if showingResults { results.background(Color(uiColor: .systemBackground)) }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            headerOverlay
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Composer(archive: archive, editingGroup: $editingGroup) {
                resetSearch()
                lastSent = archive.entries.last?.uid
            }
        }
        .task {
            await archive.refresh()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(45)) } catch { break }
                if scene == .active { await archive.refresh() }
            }
        }
        .onChange(of: scene) { _, phase in
            if phase == .active { Task { await archive.refresh() } }
        }
        .sheet(item: $shareItem) { ShareSheet(image: $0.image).presentationDetents([.medium, .large]) }
        .fullScreenCover(item: $selected) { AttachmentViewer(archive: archive, entry: $0) }
        .fullScreenCover(isPresented: $showPhotoLibrary) {
            PhotoLibraryView(archive: archive) { target in
                searching = false
                resetSearch()
                jump = target.uid
            }
        }
        .confirmationDialog(
            (pendingDeleteGroup?.count ?? 0) > 1 ? "Delete \(pendingDeleteGroup?.count ?? 0) photos?" : "Delete message?",
            isPresented: Binding(get: { pendingDeleteGroup != nil }, set: { if !$0 { pendingDeleteGroup = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let group = pendingDeleteGroup {
                    pendingDeleteGroup = nil
                    Task {
                        do {
                            try await archive.deleteGroup(group)
                            if let activeEdit = editingGroup, activeEdit.contains(where: { entry in group.contains(where: { $0.uid == entry.uid }) }) {
                                editingGroup = nil
                            }
                        } catch ArchiveError.session {
                            archive.signOut()
                            archive.error = "Your session expired. Sign in again."
                        } catch { deleteError = error.localizedDescription }
                    }
                }
            }
            Button("Cancel", role: .cancel) { pendingDeleteGroup = nil }
        } message: {
            Text("This permanently removes the message from your database.")
        }
        .alert("Could not delete message", isPresented: Binding(get: { deleteError != nil }, set: { if !$0 { deleteError = nil } })) {
            Button("OK") { deleteError = nil }
        } message: { Text(deleteError ?? "") }
    }

    private var headerOverlay: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                BrandLogo(size: 32)
                    .frame(width: 36, height: 40)
                    .accessibilityHidden(true)

                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.secondary)
                    TextField("Search messages", text: $query)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .focused($searching).submitLabel(.search).accessibilityIdentifier("search")
                    if !query.isEmpty {
                        Button { query = ""; inTimeline = false; jump = nil } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }.accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, 13)
                .frame(height: 40)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay { Capsule().strokeBorder(.primary.opacity(0.13), lineWidth: 0.5) }
                .shadow(color: .black.opacity(0.12), radius: 10, y: 3)

                HStack(spacing: 0) {
                    Button {
                        searching = false
                        showPhotoLibrary = true
                    } label: {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.system(size: 14, weight: .medium))
                            .frame(width: 34, height: 40)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Photo library")

                    Rectangle()
                        .fill(.primary.opacity(0.11))
                        .frame(width: 0.5, height: 18)

                    Menu {
                        Picker("Type", selection: $kind) {
                            Text("All messages").tag(nil as Entry.Kind?)
                            ForEach(Entry.Kind.allCases, id: \.self) { Text($0.label).tag(Optional($0)) }
                        }
                        Picker("Category", selection: $category) {
                            Text("All categories").tag(nil as String?)
                            ForEach(ArchiveCategories.order, id: \.self) { Text(ArchiveCategories.name($0)).tag(Optional($0)) }
                        }
                        if filtering { Button("Clear filters", action: resetSearch) }
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease")
                            .font(.system(size: 15, weight: .medium))
                            .frame(width: 34, height: 40)
                            .overlay(alignment: .topTrailing) {
                                if hasActiveFacet {
                                    Circle()
                                        .fill(Color(red: 0.0, green: 0.478, blue: 1.0))
                                        .frame(width: 7, height: 7)
                                        .offset(x: -6, y: 9)
                                }
                            }
                    }.accessibilityLabel("Browse filters")

                    Rectangle()
                        .fill(.primary.opacity(0.11))
                        .frame(width: 0.5, height: 18)

                    Button { showSettingsMenu = true } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 15, weight: .medium))
                            .frame(width: 34, height: 40)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Archive settings")
                    .popover(isPresented: $showSettingsMenu, arrowEdge: .top) {
                        SettingsPopover(
                            appearance: $appearance,
                            onRefresh: {
                                showSettingsMenu = false
                                Task { await archive.refresh() }
                            },
                            onSignOut: {
                                showSettingsMenu = false
                                archive.signOut()
                            }
                        )
                        .presentationCompactAdaptation(.popover)
                    }
                }
                .foregroundStyle(.primary)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay { Capsule().strokeBorder(.primary.opacity(0.13), lineWidth: 0.5) }
                .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
            }

            if filtering && inTimeline {
                HStack {
                    Button {
                        inTimeline = false
                        jump = nil
                    } label: {
                        Label("Back to matches", systemImage: "arrow.left")
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay { Capsule().strokeBorder(.primary.opacity(0.13), lineWidth: 0.5) }
                            .shadow(color: .black.opacity(0.10), radius: 8, y: 2)
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 5)
        .padding(.bottom, 6)
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
        .background(alignment: .top) {
            LinearGradient(
                colors: [Color(uiColor: .systemBackground).opacity(0.32), .clear],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)
        }
        .onChange(of: query) { _, _ in inTimeline = false; jump = nil }
        .onChange(of: kind) { _, _ in inTimeline = false; jump = nil }
        .onChange(of: category) { _, _ in inTimeline = false; jump = nil }
    }

    private var results: some View {
        let matches = archive.entries.reversed().filter {
            (kind == nil || $0.kind == kind) && (category == nil || $0.category == category) && $0.matches(query)
        }
        return ScrollView {
            LazyVStack(spacing: 7) {
                HStack {
                    Text(archive.fullHistory ? "\(matches.count) \(matches.count == 1 ? "match" : "matches")" : "Searching archive…")
                        .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Clear", action: resetSearch).font(.subheadline)
                }.padding(.vertical, 5)
                if archive.fullHistory && matches.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
                if let error = archive.error { retry(error) }
                ForEach(Array(matches.enumerated()), id: \.element.uid) { index, item in
                    Button {
                        searching = false
                        jump = item.uid
                        inTimeline = true
                    } label: {
                        BookmarkResultRow(archive: archive, entry: item)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("result-" + item.reference)
                    .onAppear {
                        if index % 6 == 0 {
                            let slice = Array(matches.dropFirst(index).prefix(20))
                            archive.prefetchEntries(slice)
                        }
                    }
                }
            }
            .frame(maxWidth: 720)
            .padding(.horizontal, 14)
            .padding(.top, 4)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .task(id: query + "|" + (kind?.rawValue ?? "") + "|" + (category ?? "")) {
            archive.prefetchEntries(Array(matches.prefix(28)))
        }
    }

    private var timeline: some View {
        let groups = Entry.grouped(archive.entries)
        let target = jump.flatMap { uid in groups.first(where: { $0.contains(where: { $0.uid == uid }) })?.first?.uid }
        return ScrollView {
            LazyVStack(spacing: 11) {
                if archive.entries.isEmpty {
                    if let error = archive.error { retry(error) }
                    else if archive.loading || !archive.fullHistory {
                        SpinningTextLoader(text: "filter • loading • archive • ")
                            .frame(maxWidth: .infinity)
                            .padding(.top, 210)
                    }
                    else { ContentUnavailableView("Start your archive", systemImage: "bubble", description: Text("Send a photo, link, or note to yourself.")) }
                }
                ForEach(Array(groups.enumerated()), id: \.element[0].uid) { index, group in
                    let first = group[0]
                    VStack(spacing: 11) {
                        if index == 0 || groups[index - 1][0].day != first.day {
                            Text(first.day).font(.caption).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity).padding(.vertical, 7)
                        }
                        bubble(group, highlighted: group.contains(where: { $0.uid == jump }))
                    }
                    .id(first.uid)
                    .onAppear {
                        archive.prefetchAround(groupIndex: index, groups: groups)
                    }
                }
            }
            .scrollTargetLayout()
            .frame(maxWidth: 720)
            .padding(.horizontal, 14)
            .padding(.top, 4)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .scrollPosition($timelineScroll)
        .onScrollGeometryChange(for: TimelineViewport.self) { geometry in
            let height = geometry.containerSize.height
            let distance = geometry.contentSize.height + geometry.contentInsets.bottom - geometry.contentOffset.y - height
            let position: TimelinePosition
            if distance > 450 { position = .farFromLatest }
            else if distance > 24 { position = .history }
            else { position = .latest }
            return TimelineViewport(height: height, position: position)
        } action: { previous, current in
            timelinePosition = current.position
            if searching, jump == nil, previous.position == .latest,
               current.height < previous.height, current.position != .latest, !groups.isEmpty {
                timelineScroll.scrollTo(edge: .bottom)
            }
        }
        .overlay(alignment: .bottom) {
            if timelinePosition == .farFromLatest, !groups.isEmpty {
                Button {
                    jump = nil
                    withAnimation(.smooth(duration: 0.75)) { timelineScroll.scrollTo(edge: .bottom) }
                } label: {
                    Image(systemName: "arrow.down").font(.subheadline.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .background(.ultraThinMaterial, in: Circle())
                        .overlay { Circle().strokeBorder(.primary.opacity(0.14), lineWidth: 0.5) }
                        .shadow(color: .black.opacity(0.16), radius: 10, y: 3)
                }.buttonStyle(.plain).accessibilityLabel("Jump to latest")
                    .padding(.bottom, 10)
            }
        }
        .refreshable { await archive.refresh() }
        .scrollDismissesKeyboard(.interactively)
        .task(id: target) {
            if let target {
                if let targetIndex = groups.firstIndex(where: { $0[0].uid == target }) {
                    archive.prefetchAround(groupIndex: targetIndex, groups: groups)
                }
                await Task.yield()
                guard !Task.isCancelled else { return }
                timelineScroll.scrollTo(id: target, anchor: .center)
            }
        }
        .onChange(of: lastSent) { _, item in
            if item != nil {
                withAnimation(.smooth(duration: 0.6)) { timelineScroll.scrollTo(edge: .bottom) }
            }
        }
        .onChange(of: groups.count) { oldCount, newCount in
            if oldCount == 0, target == nil, newCount > 0, let lastID = groups.last?.first?.uid {
                Task { @MainActor in
                    await Task.yield()
                    timelineScroll.scrollTo(id: lastID, anchor: .bottom)
                }
            }
        }
    }

    private func bubble(_ items: [Entry], highlighted: Bool) -> some View {
        let first = items[0]
        let sharedCaption = items.allSatisfy { $0.text == first.text }
        let photoOnly = first.kind == .image && items.allSatisfy {
            $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return VStack(alignment: .leading, spacing: 7) {
            switch first.kind {
            case .image:
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: items.count == 1 ? 1 : 2), spacing: 5) {
                    ForEach(items) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            Button { selected = entry } label: {
                                PhotoView(archive: archive, entry: entry)
                                    .aspectRatio(4 / 3, contentMode: .fit)
                                    .clipShape(.rect(cornerRadius: 9))
                                    .contentShape(RoundedRectangle(cornerRadius: 9))
                            }
                            .buttonStyle(.plain)
                            .clipped()
                            .contentShape(.interaction, RoundedRectangle(cornerRadius: 9))
                            .accessibilityLabel("Open photo " + entry.reference)
                            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .contextMenu {
                                Button("Open", systemImage: "arrow.up.left.and.arrow.down.right") { selected = entry }
                                Button("Copy", systemImage: "doc.on.doc") {
                                    Task { if let image = try? await archive.image(entry, full: true) { UIPasteboard.general.image = image } }
                                }
                                Button("Share / Save…", systemImage: "square.and.arrow.up") {
                                    Task { if let image = try? await archive.image(entry, full: true) { shareItem = ShareItem(image: image) } }
                                }
                                Divider()
                                Button("Edit message", systemImage: "pencil") { editingGroup = items }
                                Button(role: .destructive) { pendingDeleteGroup = items } label: {
                                    Label {
                                        Text("Delete message")
                                    } icon: {
                                        Image(uiImage: redTrashImage())
                                    }
                                }
                            } preview: {
                                ImagePreview(archive: archive, entry: entry)
                            }
                            if !sharedCaption && !entry.text.isEmpty { Text(entry.text).font(.caption) }
                        }
                    }
                }
            case .link:
                if let raw = first.url, let url = URL(string: raw),
                   ["http", "https"].contains(url.scheme ?? ""), url.user == nil, url.password == nil {
                    let meta = LinkMeta.from(urlString: raw)
                    Link(destination: url) {
                        HStack(spacing: 11) {
                            LinkIconBadge(meta: meta, size: 38)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(meta.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(meta.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(8)
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(meta.tint.opacity(0.45), lineWidth: 1)
                        }
                    }
                }
            case .pdf:
                Button { selected = first } label: { attachment(icon: "doc.text", title: first.fileName ?? "PDF document", detail: "PDF") }
                    .buttonStyle(.plain)
            case .note:
                EmptyView()
            }
            if sharedCaption && !first.text.isEmpty { Text(first.text).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading) }
            groupFooter(items)
                .zIndex(2)
        }
        .padding(photoOnly ? 8 : 8)
        .frame(maxWidth: first.kind == .image ? (items.count == 1 ? 290 : 460) : 370)
        .background(.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 16))
        .overlay {
            if highlighted { RoundedRectangle(cornerRadius: 16).stroke(.primary.opacity(0.6), lineWidth: 2) }
        }
        .contextMenu {
            if first.kind != .image {
                if !first.text.isEmpty {
                    Button("Copy text", systemImage: "doc.on.doc") { UIPasteboard.general.string = first.text }
                }
                Button("Edit message", systemImage: "pencil") { editingGroup = items }
                Button(role: .destructive) { pendingDeleteGroup = items } label: {
                                    Label {
                                        Text("Delete message")
                                    } icon: {
                                        Image(uiImage: redTrashImage())
                                    }
                                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func attachment(icon: String, title: String, detail: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: icon).frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            Image(systemName: "arrow.up.right").font(.caption)
        }.padding(5)
    }

    private func groupFooter(_ items: [Entry]) -> some View {
        let first = items[0]
        return HStack(spacing: 6) {
            if first.category != "GN" {
                Text(ArchiveCategories.name(first.category)).font(.caption2).lineLimit(1)
            }
            if items.count > 1 {
                Text("\(items.count) photos").font(.caption2).lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(first.time).font(.caption2).lineLimit(1)
            MessageMenuButton(
                onEdit: { editingGroup = items },
                onDelete: { pendingDeleteGroup = items }
            )
        }
        .foregroundStyle(.secondary)
    }

    private func retry(_ error: String) -> some View {
        VStack(spacing: 8) {
            Text(error).font(.footnote).foregroundStyle(.secondary)
            Button("Retry") { Task { await archive.refresh() } }.buttonStyle(.bordered)
        }.padding(14).frame(maxWidth: .infinity)
    }

    private func resetSearch() {
        query = ""; kind = nil; category = nil; jump = nil; inTimeline = false; searching = false
    }
}

private struct SpinningTextLoader: View {
    let text: String
    var radius: CGFloat = 42
    @State private var spinning = false

    var body: some View {
        let chars = Array(text)
        let step = 360.0 / Double(max(1, chars.count))
        ZStack {
            ForEach(Array(chars.enumerated()), id: \.offset) { index, ch in
                Text(String(ch))
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                    .offset(y: -radius)
                    .rotationEffect(.degrees(Double(index) * step))
            }
        }
        .frame(width: radius * 2 + 24, height: radius * 2 + 24)
        .rotationEffect(.degrees(spinning ? 360 : 0))
        .onAppear {
            withAnimation(.linear(duration: 9).repeatForever(autoreverses: false)) {
                spinning = true
            }
        }
        .accessibilityLabel("Loading archive")
    }
}

private struct LinkMeta {
    let title: String
    let subtitle: String
    let host: String
    let symbol: String
    let tint: Color

    static func from(urlString: String) -> LinkMeta {
        guard let url = URL(string: urlString), let rawHost = url.host else {
            return LinkMeta(title: "Link", subtitle: urlString, host: "Link", symbol: "link", tint: .secondary)
        }
        let host = rawHost.replacingOccurrences(of: #"^www\."#, with: "", options: .regularExpression).lowercased()
        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if host.contains("instagram.com") {
            let isReel = path.lowercased().hasPrefix("reel")
            return LinkMeta(
                title: isReel ? "Instagram Reel" : "Instagram",
                subtitle: host,
                host: host,
                symbol: "instagram",
                tint: Color(red: 0.89, green: 0.25, blue: 0.45)
            )
        }
        if host.contains("youtube.com") || host == "youtu.be" {
            return LinkMeta(title: "YouTube", subtitle: host, host: host, symbol: "play.fill", tint: Color(red: 0.96, green: 0.20, blue: 0.20))
        }
        if host.contains("pinterest.") || host == "pin.it" {
            return LinkMeta(title: "Pinterest", subtitle: host, host: host, symbol: "pin.fill", tint: Color(red: 0.90, green: 0.14, blue: 0.24))
        }
        if host.contains("flipkart.") || host.contains("amazon.") {
            let brand = host.contains("flipkart") ? "Flipkart" : "Amazon"
            return LinkMeta(title: brand, subtitle: path.isEmpty ? host : path, host: host, symbol: "bag.fill", tint: Color(red: 0.16, green: 0.56, blue: 0.95))
        }
        return LinkMeta(
            title: host,
            subtitle: path.isEmpty ? host : path,
            host: host,
            symbol: "globe",
            tint: Color(red: 0.02, green: 0.72, blue: 0.30)
        )
    }
}

private struct InstagramOutlineIcon: View {
    let size: CGFloat
    let color: Color

    var body: some View {
        let stroke = max(1.4, size * 0.095)
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                .strokeBorder(color, lineWidth: stroke)
            Circle()
                .strokeBorder(color, lineWidth: stroke)
                .frame(width: size * 0.44, height: size * 0.44)
            Circle()
                .fill(color)
                .frame(width: stroke * 1.15, height: stroke * 1.15)
                .offset(x: size * 0.24, y: -size * 0.24)
        }
        .frame(width: size, height: size)
    }
}

private struct LinkIconBadge: View {
    let meta: LinkMeta
    var size: CGFloat = 38

    var body: some View {
        if meta.symbol == "instagram" {
            InstagramOutlineIcon(size: size * 0.56, color: meta.tint)
                .frame(width: size * 0.85, height: size * 0.85)
        } else {
            Image(systemName: meta.symbol)
                .font(.system(size: size * 0.44, weight: .semibold))
                .foregroundStyle(meta.tint)
                .frame(width: size * 0.85, height: size * 0.85)
        }
    }
}

private struct BookmarkResultRow: View {
    @ObservedObject var archive: ArchiveStore
    let entry: Entry

    private var linkMeta: LinkMeta? {
        guard entry.kind == .link, let url = entry.url else { return nil }
        return LinkMeta.from(urlString: url)
    }

    private var titleText: String {
        let trimmed = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if let meta = linkMeta { return meta.title }
        return entry.fileName ?? entry.kind.label
    }

    private var subtitleText: String {
        var parts: [String] = []
        if let meta = linkMeta {
            parts.append(entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? meta.subtitle : meta.host)
        }
        if entry.category != "GN" {
            parts.append(ArchiveCategories.name(entry.category))
        }
        parts.append(entry.day)
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 12) {
            if entry.kind == .image {
                PhotoView(archive: archive, entry: entry)
                    .frame(width: 42, height: 42)
                    .clipShape(.rect(cornerRadius: 10, style: .continuous))
            } else if let meta = linkMeta {
                LinkIconBadge(meta: meta, size: 40)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(0.07))
                    Image(systemName: entry.kind == .pdf ? "doc.text.fill" : "note.text")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .frame(width: 40, height: 40)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(titleText)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(subtitleText)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            Image(systemName: entry.kind == .link ? "arrow.up.right" : "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder((linkMeta?.tint ?? .primary).opacity(linkMeta != nil ? 0.45 : 0.14), lineWidth: 1)
        }
    }
}

private struct SettingsPopover: View {
    @Binding var appearance: String
    let onRefresh: () -> Void
    let onSignOut: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Theme", selection: $appearance) {
                Text("System").tag("")
                Text("Light").tag("light")
                Text("Dark").tag("dark")
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 10)
            .padding(.top, 10)
            .padding(.bottom, 4)

            Divider().padding(.horizontal, 8)

            Button(action: onRefresh) {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(width: 18)
                    Text("Refresh archive")
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Divider().padding(.horizontal, 8)

            Button(action: onSignOut) {
                HStack(spacing: 10) {
                    Image(systemName: "rectangle.portrait.and.arrow.right")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.red)
                        .frame(width: 18)
                    Text("Sign out")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.red)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.top, 6)
                .padding(.bottom, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .frame(width: 210)
    }
}

private struct MessageMenuButton: View {
    let onEdit: () -> Void
    let onDelete: () -> Void
    @State private var open = false

    var body: some View {
        Button {
            open = true
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 42, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Message options")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    open = false
                    onEdit()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "pencil")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.primary)
                            .frame(width: 18)
                        Text("Edit")
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                        Spacer()
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Divider().padding(.horizontal, 10)

                Button {
                    open = false
                    onDelete()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "trash")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.red)
                            .frame(width: 18)
                        Text("Delete")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.red)
                        Spacer()
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .frame(width: 148)
            .presentationCompactAdaptation(.popover)
        }
    }
}

func redTrashImage() -> UIImage {
    let config = UIImage.SymbolConfiguration(weight: .regular)
    let image = UIImage(systemName: "trash", withConfiguration: config) ?? UIImage()
    return image.withTintColor(.systemRed, renderingMode: .alwaysOriginal)
}

struct ShareItem: Identifiable {
    let id = UUID()
    let image: UIImage
}

struct ShareSheet: UIViewControllerRepresentable {
    let image: UIImage
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [image], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private struct ImagePreview: View {
    @ObservedObject var archive: ArchiveStore
    let entry: Entry
    @State private var image: UIImage?

    private var previewSize: CGSize {
        let maxW: CGFloat = 340
        let maxH: CGFloat = 520
        guard let image, image.size.width > 0, image.size.height > 0 else {
            return CGSize(width: 300, height: 225)
        }
        let aspect = image.size.width / image.size.height
        let scale = min(maxW / image.size.width, maxH / image.size.height)
        let w = max(210, image.size.width * scale)
        let h = min(maxH, w / max(aspect, 0.01))
        return CGSize(width: min(maxW, w), height: max(140, h))
    }

    var body: some View {
        let size = previewSize
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size.width, height: size.height)
                    .background(Color.black)
            } else {
                Color.primary.opacity(0.08)
                    .frame(width: size.width, height: size.height)
                    .overlay { ProgressView() }
            }
        }
        .clipShape(.rect(cornerRadius: 14, style: .continuous))
        .task {
            image = archive.cachedImage(entry, full: true) ?? archive.cachedImage(entry, full: false)
            if let full = try? await archive.image(entry, full: true) { image = full }
        }
    }
}

private struct PhotoView: View {
    @ObservedObject var archive: ArchiveStore
    let entry: Entry
    @State private var loadedImage: UIImage?

    var body: some View {
        let resolved = loadedImage ?? archive.cachedImage(entry, full: false)
        Color.primary.opacity(0.06)
            .overlay {
                if let resolved {
                    Image(uiImage: resolved)
                        .resizable()
                        .scaledToFill()
                        .transition(.opacity)
                        .accessibilityHidden(true)
                } else {
                    PhotoShimmerPlaceholder()
                        .accessibilityHidden(true)
                }
            }
            .clipped()
            .task(id: entry.uid) {
                if let existing = archive.cachedImage(entry, full: false) {
                    if loadedImage == nil { loadedImage = existing }
                    return
                }
                if let fetched = try? await archive.image(entry, full: false) {
                    withAnimation(.easeOut(duration: 0.16)) {
                        loadedImage = fetched
                    }
                }
            }
    }
}

private func bayer8(_ x: Int, _ y: Int) -> Double {
    var v = 0
    for i in 0..<3 { v = (v << 2) | ((((x >> i) & 1) ^ ((y >> i) & 1)) << 1) | ((y >> i) & 1) }
    return (Double(v) + 0.5) / 64.0
}

/// Animated Bayer-dithered dot field (Magic UI "Dither" style) used as the image loading skeleton.
private struct PhotoShimmerPlaceholder: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20.0)) { timeline in
            Canvas { context, size in
                let t = timeline.date.timeIntervalSinceReferenceDate
                let cell: CGFloat = 5
                let cols = Int(size.width / cell) + 1
                let rows = Int(size.height / cell) + 1
                var path = Path()
                for r in 0..<rows {
                    let ny = Double(r) / Double(max(rows, 1))
                    for c in 0..<cols {
                        let nx = Double(c) / Double(max(cols, 1))
                        let field = 0.5 + 0.25 * sin(nx * 6 + t * 1.5) + 0.25 * sin(ny * 5 - t * 1.1 + nx * 2)
                        if field * 0.72 > bayer8(c, r) {
                            path.addRect(CGRect(x: CGFloat(c) * cell, y: CGFloat(r) * cell, width: cell - 1.3, height: cell - 1.3))
                        }
                    }
                }
                context.fill(path, with: .color(.primary.opacity(0.26)))
            }
        }
    }
}

private struct EditEntry: View {
    @ObservedObject var archive: ArchiveStore
    let entry: Entry
    @Environment(\.dismiss) private var dismiss
    @State private var category = "GN"
    @State private var text = ""
    @State private var busy = false
    @State private var error: String?
    var body: some View {
        NavigationStack {
            Form {
                Picker("Category", selection: $category) {
                    ForEach(ArchiveCategories.order, id: \.self) { Text(ArchiveCategories.name($0)).tag($0) }
                }
                Section("Tag or note") { TextEditor(text: $text).frame(minHeight: 110) }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle(entry.reference)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        busy = true
                        Task {
                            defer { busy = false }
                            do { try await archive.edit(entry, text: text, category: category); dismiss() }
                            catch { self.error = error.localizedDescription }
                        }
                    }.disabled(busy || text.count > 8000)
                }
            }
        }
        .interactiveDismissDisabled(busy)
        .onAppear { text = entry.text; category = entry.category }
    }
}

private struct AttachmentViewer: View {
    @ObservedObject var archive: ArchiveStore
    let entry: Entry
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var document: PDFDocument?
    @State private var export: PDFExport?
    @State private var exporting = false
    @State private var exportError: String?
    @State private var error: String?
    var body: some View {
        NavigationStack {
            Group {
                if let image { ZoomPhoto(image: image, onDismiss: { dismiss() }) }
                else if let document { PDFDocumentView(document: document) }
                else if let error { ContentUnavailableView("Attachment unavailable", systemImage: "exclamationmark.circle", description: Text(error)) }
                else { ProgressView() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(entry.reference).navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                HStack {
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "checkmark")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 52, height: 52)
                            .background(.ultraThinMaterial, in: Circle())
                            .overlay { Circle().strokeBorder(.primary.opacity(0.18), lineWidth: 0.5) }
                            .shadow(color: .black.opacity(0.28), radius: 12, y: 4)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Done")
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 10)
            }
            .toolbar {
                if export != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Save PDF", systemImage: "square.and.arrow.down") { exporting = true }
                    }
                }
            }
        }
        .fileExporter(isPresented: $exporting, document: export, contentType: .pdf,
                      defaultFilename: entry.fileName ?? entry.reference + ".pdf") { result in
            if case .failure(let error) = result { exportError = error.localizedDescription }
        }
        .alert("Could not save PDF", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button("OK") { exportError = nil }
        } message: { Text(exportError ?? "") }
        .task {
            do {
                if entry.kind == .pdf {
                    let bytes = try await archive.pdf(entry)
                    guard let pdf = PDFDocument(data: bytes) else { throw ArchiveError.invalidResponse }
                    document = pdf
                    export = PDFExport(bytes: bytes)
                } else {
                    if let cachedFull = archive.cachedImage(entry, full: true) {
                        image = cachedFull
                    } else {
                        if let cachedThumb = archive.cachedImage(entry, full: false) {
                            image = cachedThumb
                        }
                        let full = try await archive.image(entry, full: true)
                        image = full
                    }
                }
            } catch {
                if image == nil { self.error = error.localizedDescription }
            }
        }
    }
}

private struct PDFExport: FileDocument {
    static let readableContentTypes: [UTType] = [.pdf]
    let bytes: Data
    init(bytes: Data) { self.bytes = bytes }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw ArchiveError.invalidResponse }
        bytes = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: bytes)
    }
}

private struct PDFDocumentView: UIViewRepresentable {
    let document: PDFDocument
    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.document = document
        view.autoScales = true
        return view
    }
    func updateUIView(_ uiView: PDFView, context: Context) {}
}

struct ZoomPhoto: UIViewRepresentable {
    let image: UIImage
    var onDismiss: (() -> Void)? = nil
    func makeCoordinator() -> Coordinator { Coordinator(onDismiss: onDismiss) }
    func makeUIView(context: Context) -> UIScrollView {
        let scroll = UIScrollView()
        let imageView = context.coordinator.imageView
        imageView.image = image
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(imageView)
        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            imageView.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            imageView.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            imageView.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
        ])
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 4
        scroll.delegate = context.coordinator
        context.coordinator.scrollView = scroll

        let dismissPan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDismissPan(_:)))
        dismissPan.delegate = context.coordinator
        scroll.addGestureRecognizer(dismissPan)
        return scroll
    }
    func updateUIView(_ uiView: UIScrollView, context: Context) {
        context.coordinator.onDismiss = onDismiss
        if context.coordinator.imageView.image !== image {
            context.coordinator.imageView.image = image
        }
    }
    final class Coordinator: NSObject, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        let imageView = UIImageView()
        weak var scrollView: UIScrollView?
        var onDismiss: (() -> Void)?
        init(onDismiss: (() -> Void)?) { self.onDismiss = onDismiss }
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard onDismiss != nil,
                  let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let scroll = scrollView,
                  scroll.zoomScale <= 1.01 else { return false }
            let v = pan.velocity(in: scroll)
            return v.y > 0 && abs(v.y) > abs(v.x) * 1.15
        }

        @objc func handleDismissPan(_ pan: UIPanGestureRecognizer) {
            guard let scroll = scrollView else { return }
            let translation = pan.translation(in: scroll)
            let velocity = pan.velocity(in: scroll)
            switch pan.state {
            case .changed:
                let dy = max(0, translation.y)
                let progress = min(1, dy / 320)
                let scale = 1 - progress * 0.14
                imageView.transform = CGAffineTransform(translationX: translation.x * 0.35, y: dy).scaledBy(x: scale, y: scale)
                scroll.alpha = 1 - progress * 0.35
            case .ended, .cancelled:
                let shouldDismiss = translation.y > 90 || velocity.y > 700
                if shouldDismiss, let onDismiss {
                    UIView.animate(withDuration: 0.18, delay: 0, options: .curveEaseIn) {
                        self.imageView.transform = CGAffineTransform(translationX: translation.x * 0.35, y: scroll.bounds.height * 0.65).scaledBy(x: 0.84, y: 0.84)
                        scroll.alpha = 0
                    } completion: { _ in
                        onDismiss()
                    }
                } else {
                    UIView.animate(withDuration: 0.28, delay: 0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0.2) {
                        self.imageView.transform = .identity
                        scroll.alpha = 1
                    }
                }
            default:
                break
            }
        }
    }
}
