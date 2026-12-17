import SwiftUI
import PhotosUI
import PDFKit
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
        images.totalCostLimit = 36_000_000
        if let saved = try? ArchiveClient.address(defaultAddress), let token = SavedSession.read(server: saved) {
            client = ArchiveClient(base: saved, token: token)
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
        if let client { SavedSession.clear(server: client.base) }
        client = nil
        revision += 1
        entries = []
        error = nil
        fullHistory = false
        loading = false
        images.removeAllObjects()
    }

    func refresh() async {
        guard let client, !loading else { return }
        let startingRevision = revision
        loading = true
        error = nil
        defer { loading = false }
        do {
            if entries.isEmpty, !fullHistory {
                let recent = try await client.entries(recent: true)
                if startingRevision == revision { entries = recent }
            }
            let all = try await client.entries(recent: false)
            guard self.client?.token == client.token else { return }
            if startingRevision == revision { entries = all }
            else {
                let newest = Dictionary(uniqueKeysWithValues: entries.map { ($0.uid, $0) })
                let combined = Dictionary(uniqueKeysWithValues: all.map { ($0.uid, $0) })
                    .merging(newest, uniquingKeysWith: { _, current in current })
                entries = combined.values.sorted {
                    if $0.date != $1.date { return $0.date < $1.date }
                    if $0.sourceOrder != $1.sourceOrder { return ($0.sourceOrder ?? Int.max) < ($1.sourceOrder ?? Int.max) }
                    return $0.uid < $1.uid
                }
            }
            fullHistory = true
        } catch ArchiveError.session {
            guard self.client?.token == client.token else { return }
            signOut()
            error = "Your session expired. Sign in again."
        } catch {
            guard !Task.isCancelled, self.client?.token == client.token else { return }
            self.error = error.localizedDescription
        }
    }

    func image(_ entry: Entry, full: Bool) async throws -> UIImage {
        guard let client else { throw ArchiveError.session }
        let key = (entry.uid + (full ? ":full" : ":thumb")) as NSString
        if let cached = images.object(forKey: key) { return cached }
        let bytes = try await client.media(entry, thumbnail: !full)
        guard let image = UIImage(data: bytes) else { throw ArchiveError.invalidResponse }
        guard self.client?.token == client.token else { throw ArchiveError.session }
        images.setObject(image, forKey: key, cost: Int(image.size.width * image.size.height * 4))
        return image
    }

    func pdf(_ entry: Entry) async throws -> Data {
        guard let client else { throw ArchiveError.session }
        return try await client.media(entry)
    }

    func send(_ draft: ArchiveClient.Draft, photos: [Data]) async throws {
        guard let client else { throw ArchiveError.session }
        for (index, data) in photos.enumerated() { try await client.upload(data, batch: draft.batch, position: index) }
        let added = try await client.send(draft)
        guard self.client?.token == client.token else { return }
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
                    Image(systemName: "lock").font(.title2.weight(.medium)).padding(14)
                        .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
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
    @State private var editing: Entry?
    @State private var lastSent: String?
    @State private var timelineScroll = ScrollPosition(idType: String.self)
    @State private var timelinePosition: TimelinePosition = .latest
    @FocusState private var searching: Bool

    private var filtering: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || kind != nil || category != nil }

    var body: some View {
        VStack(spacing: 0) {
            header
            if filtering && !inTimeline { results }
            else { timeline }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Composer(archive: archive) {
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
        .sheet(item: $editing) { EditEntry(archive: archive, entry: $0) }
        .fullScreenCover(item: $selected) { AttachmentViewer(archive: archive, entry: $0) }
    }

    private var header: some View {
        HStack(spacing: 10) {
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
                Image(systemName: "line.3.horizontal.decrease").frame(width: 34, height: 40)
            }.accessibilityLabel("Browse filters")
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search messages", text: $query)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($searching).submitLabel(.search).accessibilityIdentifier("search")
                if !query.isEmpty {
                    Button { query = ""; inTimeline = false; jump = nil } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }.accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 13).frame(height: 42)
            .background(.primary.opacity(0.08), in: Capsule())
            Menu {
                Picker("Appearance", selection: $appearance) {
                    Text("System").tag("")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
                Button("Refresh archive", systemImage: "arrow.clockwise") { Task { await archive.refresh() } }
                Button("Sign out", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) { archive.signOut() }
            } label: {
                Image(systemName: "ellipsis").frame(width: 34, height: 40)
            }.accessibilityLabel("Archive settings")
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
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
                ForEach(matches) { item in
                    Button {
                        searching = false
                        jump = item.uid
                        inTimeline = true
                    } label: {
                        HStack(spacing: 10) {
                            if item.kind == .image {
                                PhotoView(archive: archive, entry: item).frame(width: 43, height: 43).clipShape(.rect(cornerRadius: 8))
                            } else {
                                Image(systemName: item.kind == .link ? "link" : "doc.text")
                                    .frame(width: 43, height: 43).background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.reference + " · " + ArchiveCategories.name(item.category))
                                    .font(.caption).foregroundStyle(.secondary)
                                Text(item.text.isEmpty ? (item.fileName ?? item.url ?? item.kind.label) : item.text)
                                    .lineLimit(1).font(.subheadline)
                            }
                            Spacer()
                            Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(.secondary)
                        }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                            .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
                    }.buttonStyle(.plain).accessibilityIdentifier("result-" + item.reference)
                }
            }.frame(maxWidth: 720).padding(.horizontal, 14).frame(maxWidth: .infinity)
        }.scrollDismissesKeyboard(.interactively)
    }

    private var timeline: some View {
        let groups = Entry.grouped(archive.entries)
        let target = jump.flatMap { uid in groups.first(where: { $0.contains(where: { $0.uid == uid }) })?.first?.uid }
        return VStack(spacing: 0) {
            if filtering {
                HStack {
                    Button("Back to matches", systemImage: "arrow.left") { inTimeline = false; jump = nil }
                    Spacer()
                }.padding(.horizontal, 14).padding(.vertical, 8).font(.subheadline)
            }
            ScrollView {
                LazyVStack(spacing: 11) {
                    if archive.entries.isEmpty {
                        if let error = archive.error { retry(error) }
                        else if archive.loading || !archive.fullHistory { ProgressView().padding(25) }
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
                    }
                }
                .scrollTargetLayout()
                .frame(maxWidth: 720).padding(.horizontal, 14).padding(.bottom, 12)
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
                        timelineScroll.scrollTo(edge: .bottom)
                    } label: {
                        Image(systemName: "arrow.down").font(.subheadline.weight(.semibold))
                            .frame(width: 44, height: 44)
                            .background(.regularMaterial, in: Circle())
                    }.buttonStyle(.plain).accessibilityLabel("Jump to latest")
                        .padding(.bottom, 10)
                }
            }
            .refreshable { await archive.refresh() }
            .scrollDismissesKeyboard(.interactively)
            .task(id: target) {
                if let target {
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    timelineScroll.scrollTo(id: target, anchor: .center)
                }
            }
            .onChange(of: lastSent) { _, item in
                if item != nil {
                    withAnimation { timelineScroll.scrollTo(edge: .bottom) }
                }
            }
            .onChange(of: groups.count) { count, _ in
                if count == 0, target == nil, !groups.isEmpty { timelineScroll.scrollTo(edge: .bottom) }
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
                                    .aspectRatio(4 / 3, contentMode: .fit).clipShape(.rect(cornerRadius: 9))
                            }.buttonStyle(.plain).accessibilityLabel("Open photo " + entry.reference)
                            if items.count > 1 { metadata(entry) }
                            if !sharedCaption && !entry.text.isEmpty { Text(entry.text).font(.caption) }
                        }
                    }
                }
            case .link:
                if let raw = first.url, let url = URL(string: raw),
                   ["http", "https"].contains(url.scheme ?? ""), url.user == nil, url.password == nil {
                    Link(destination: url) { attachment(icon: "link", title: url.host ?? "Link", detail: raw) }
                }
            case .pdf:
                Button { selected = first } label: { attachment(icon: "doc.text", title: first.fileName ?? "PDF document", detail: "PDF") }
                    .buttonStyle(.plain)
            case .note:
                EmptyView()
            }
            if sharedCaption && !first.text.isEmpty { Text(first.text).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading) }
            if items.count == 1 { metadata(first) }
        }
        .padding(photoOnly ? 0 : 8)
        .frame(maxWidth: first.kind == .image ? (items.count == 1 ? 290 : 460) : 370)
        .background(.primary.opacity(photoOnly ? 0 : 0.065), in: RoundedRectangle(cornerRadius: 16))
        .overlay {
            if highlighted { RoundedRectangle(cornerRadius: 16).stroke(.primary.opacity(0.6), lineWidth: 2) }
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

    private func metadata(_ entry: Entry) -> some View {
        HStack(spacing: 5) {
            if entry.category != "GN" {
                Text(ArchiveCategories.name(entry.category)).font(.caption2).lineLimit(1)
            }
            Spacer(minLength: 2)
            Text(entry.time).font(.caption2).lineLimit(1)
            Button { editing = entry } label: { Image(systemName: "pencil").padding(5) }
                .buttonStyle(.plain).accessibilityLabel("Edit " + entry.reference)
        }.foregroundStyle(.secondary)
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

private struct PhotoView: View {
    @ObservedObject var archive: ArchiveStore
    let entry: Entry
    @State private var image: UIImage?
    var body: some View {
        Color.primary.opacity(0.07).overlay {
            if let image { Image(uiImage: image).resizable().scaledToFill().accessibilityHidden(true) }
            else { Image(systemName: "photo").foregroundStyle(.tertiary).accessibilityHidden(true) }
        }.clipped()
            .task(id: entry.uid) { image = try? await archive.image(entry, full: false) }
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
                if let image { ZoomPhoto(image: image) }
                else if let document { PDFDocumentView(document: document) }
                else if let error { ContentUnavailableView("Attachment unavailable", systemImage: "exclamationmark.circle", description: Text(error)) }
                else { ProgressView() }
            }
            .navigationTitle(entry.reference).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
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
                } else { image = try await archive.image(entry, full: true) }
            } catch { self.error = error.localizedDescription }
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

private struct ZoomPhoto: UIViewRepresentable {
    let image: UIImage
    func makeCoordinator() -> Coordinator { Coordinator() }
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
        return scroll
    }
    func updateUIView(_ uiView: UIScrollView, context: Context) {}
    final class Coordinator: NSObject, UIScrollViewDelegate {
        let imageView = UIImageView()
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }
    }
}
