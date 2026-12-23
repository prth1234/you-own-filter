import SwiftUI
import PhotosUI
import ImageIO
import UniformTypeIdentifiers

private struct DraftPhoto: Identifiable {
    let id = UUID()
    let data: Data
    let preview: UIImage

    init?(data: Data) {
        guard let image = UIImage(data: data) else { return nil }
        self.data = data
        self.preview = image
    }
}

struct Composer: View {
    @ObservedObject var archive: ArchiveStore
    @Binding var editingGroup: [Entry]?
    let onSend: () -> Void
    @State private var text = ""
    @State private var link = ""
    @State private var showLink = false
    @State private var category: String?
    @State private var picking: [PhotosPickerItem] = []
    @State private var showPhotoLibrary = false
    @State private var existingEntries: [Entry] = []
    @State private var photos: [DraftPhoto] = []
    @State private var showCamera = false
    @State private var busy = false
    @State private var preparing = false
    @State private var progress: Double = 0
    @State private var showProgress = false
    @State private var error: String?
    @State private var batch = UUID().uuidString
    @State private var keyboardDismissals = 0
    private var suggested: String { ArchiveCategories.suggested(text + " " + link) }

    private var isEditing: Bool { editingGroup != nil }
    private var totalPhotoCount: Int { existingEntries.count + photos.count }

    private var canSend: Bool {
        if busy || preparing { return false }
        let hasText = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasLink = !link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return hasText || hasLink || totalPhotoCount > 0
    }

    private var hasTrayContent: Bool {
        isEditing || totalPhotoCount > 0 || showLink || showProgress || error != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if hasTrayContent {
                VStack(alignment: .leading, spacing: 9) {
                    if isEditing {
                        HStack(spacing: 6) {
                            Image(systemName: "pencil")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text("Editing message")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                            Spacer()
                            Button {
                                cancelEdit()
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .disabled(busy)
                            .accessibilityLabel("Cancel editing")
                        }
                    }

                    if totalPhotoCount > 0 {
                        ScrollView(.horizontal) {
                            HStack(spacing: 8) {
                                ForEach(existingEntries) { entry in
                                    ExistingPhotoThumb(archive: archive, entry: entry)
                                        .frame(width: 56, height: 56)
                                        .clipShape(.rect(cornerRadius: 10, style: .continuous))
                                        .overlay {
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .strokeBorder(.primary.opacity(0.1), lineWidth: 0.5)
                                        }
                                        .overlay(alignment: .topTrailing) {
                                            Button {
                                                withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                                                    existingEntries.removeAll { $0.uid == entry.uid }
                                                }
                                            } label: {
                                                Image(systemName: "xmark")
                                                    .font(.system(size: 9, weight: .bold))
                                                    .foregroundStyle(.white)
                                                    .frame(width: 20, height: 20)
                                                    .background(.black.opacity(0.68), in: Circle())
                                                    .padding(3)
                                            }
                                            .buttonStyle(.plain)
                                            .accessibilityLabel("Remove existing photo")
                                        }
                                }
                                ForEach(Array(photos.enumerated()), id: \.element.id) { index, photo in
                                    Image(uiImage: photo.preview).resizable().scaledToFill()
                                        .frame(width: 56, height: 56)
                                        .clipShape(.rect(cornerRadius: 10, style: .continuous))
                                        .overlay {
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .strokeBorder(.primary.opacity(0.1), lineWidth: 0.5)
                                        }
                                        .overlay(alignment: .topTrailing) {
                                            Button {
                                                withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                                                    photos.removeAll { $0.id == photo.id }
                                                    batch = UUID().uuidString
                                                }
                                            } label: {
                                                Image(systemName: "xmark")
                                                    .font(.system(size: 9, weight: .bold))
                                                    .foregroundStyle(.white)
                                                    .frame(width: 20, height: 20)
                                                    .background(.black.opacity(0.68), in: Circle())
                                                    .padding(3)
                                            }
                                            .buttonStyle(.plain)
                                            .accessibilityLabel("Remove photo \(index + 1)")
                                        }
                                }
                            }
                        }
                        .scrollIndicators(.hidden)
                        .disabled(busy)
                    }
                    if showLink {
                        HStack(spacing: 8) {
                            Image(systemName: "link").font(.subheadline).foregroundStyle(.secondary)
                            TextField("https://", text: $link)
                                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                                .accessibilityIdentifier("link")
                            Button {
                                withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                                    link = ""
                                    showLink = false
                                }
                            } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Clear link attachment")
                        }
                        .padding(.horizontal, 11).padding(.vertical, 8)
                        .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .disabled(busy)
                    }
                    if showProgress {
                        SendProgressBar(progress: progress, active: busy || preparing)
                            .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .leading)))
                    }
                    if let error {
                        Text(error).font(.caption).foregroundStyle(.red)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(.primary.opacity(0.12), lineWidth: 0.5)
                }
                .shadow(color: .black.opacity(0.14), radius: 14, y: 4)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            HStack(alignment: .bottom, spacing: 8) {
                Menu {
                    Button("Photo library", systemImage: "photo.on.rectangle") { showPhotoLibrary = true }
                        .disabled(preparing)
                    if UIImagePickerController.isSourceTypeAvailable(.camera) {
                        Button("Take a photo", systemImage: "camera") { showCamera = true }
                    }
                    Button("Attach a link", systemImage: "link") {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) { showLink = true }
                    }
                    Picker("Category", selection: $category) {
                        Text("Auto · " + ArchiveCategories.name(suggested)).tag(nil as String?)
                        ForEach(ArchiveCategories.order, id: \.self) { Text(ArchiveCategories.name($0)).tag(Optional($0)) }
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(width: 40, height: 40)
                        .background(.ultraThinMaterial, in: Circle())
                        .overlay { Circle().strokeBorder(.primary.opacity(0.14), lineWidth: 0.5) }
                        .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
                }
                .accessibilityLabel("Add attachment or category")
                .disabled(busy)

                HStack(alignment: .bottom, spacing: 7) {
                    Button { showPhotoLibrary = true } label: {
                        Image(systemName: "photo.on.rectangle")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 32, height: 32)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Choose photos")
                    .disabled(preparing || busy)

                    ComposerInput(text: $text, keyboardDismissals: keyboardDismissals, onPastePhotos: pastePhotos)
                        .overlay(alignment: .topLeading) {
                            if text.isEmpty {
                                Text(totalPhotoCount == 0 ? "Write a note or paste a link…" : "Add a tag or caption…")
                                    .font(.body).lineLimit(1)
                                    .foregroundStyle(Color(uiColor: .placeholderText))
                                    .allowsHitTesting(false).accessibilityHidden(true)
                            }
                        }
                        .padding(.vertical, 6)

                    Button(action: send) {
                        iMessageSendPill(enabled: canSend, isEditing: isEditing)
                    }
                    .buttonStyle(SendPressStyle())
                    .accessibilityLabel(isEditing ? "Save changes" : "Send message")
                    .disabled(!canSend)
                    .animation(.spring(response: 0.26, dampingFraction: 0.78), value: canSend)
                }
                .padding(.leading, 8)
                .padding(.trailing, 5)
                .padding(.vertical, 4)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(.primary.opacity(0.14), lineWidth: 0.5)
                }
                .shadow(color: .black.opacity(0.14), radius: 12, y: 4)
                .disabled(busy)
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 6)
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
        .background(alignment: .bottom) {
            LinearGradient(
                colors: [.clear, Color(uiColor: .systemBackground).opacity(0.28)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.85), value: hasTrayContent)
        .onChange(of: editingGroup) { _, group in
            guard let group, let first = group.first else { return }
            withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                text = first.text
                category = first.category
                if first.kind == .image {
                    existingEntries = group.filter { $0.kind == .image }
                    link = ""
                    showLink = false
                } else {
                    existingEntries = []
                    if let url = first.url, !url.isEmpty {
                        link = url
                        showLink = true
                    } else {
                        link = ""
                        showLink = false
                    }
                }
                photos = []
                error = nil
                batch = UUID().uuidString
            }
        }
        .onChange(of: text) { _, _ in batch = UUID().uuidString }
        .onChange(of: link) { _, _ in batch = UUID().uuidString }
        .onChange(of: category) { _, _ in batch = UUID().uuidString }
        .onChange(of: picking) { _, items in prepare(items) }
        .photosPicker(isPresented: $showPhotoLibrary, selection: $picking, maxSelectionCount: max(1, 12 - totalPhotoCount), matching: .images)
        .sheet(isPresented: $showCamera) {
            Camera { image in
                showCamera = false
                if let image, let bytes = image.jpegData(compressionQuality: 0.84),
                   let data = resizedPhoto(bytes), let draft = DraftPhoto(data: data) {
                    let allowed = max(0, 12 - existingEntries.count)
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                        photos = Array((photos + [draft]).prefix(allowed))
                    }
                    batch = UUID().uuidString
                }
            }.ignoresSafeArea()
        }
    }

    private func cancelEdit() {
        withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
            editingGroup = nil
            existingEntries = []
            photos = []
            text = ""
            link = ""
            showLink = false
            category = nil
            error = nil
            batch = UUID().uuidString
        }
        keyboardDismissals += 1
    }

    private func pastePhotos(_ images: [UIImage]) {
        guard !busy, !preparing else { return }
        let remaining = 12 - totalPhotoCount
        guard remaining > 0 else { error = "Attach up to 12 photos."; return }
        let pasted: [DraftPhoto] = images.prefix(remaining).compactMap { image in
            image.jpegData(compressionQuality: 0.84).flatMap(resizedPhoto).flatMap(DraftPhoto.init)
        }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
            photos.append(contentsOf: pasted)
        }
        if !pasted.isEmpty { batch = UUID().uuidString }
        if pasted.count < min(remaining, images.count) || images.isEmpty {
            error = "Some pasted photos could not be opened."
        } else {
            error = images.count > remaining ? "Attach up to 12 photos." : nil
        }
    }

    private func prepare(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty, !preparing else { return }
        preparing = true
        error = nil
        withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
            progress = 0.08
            showProgress = true
        }
        Task {
            var selected: [DraftPhoto] = []
            for (offset, item) in items.enumerated() {
                if let bytes = try? await item.loadTransferable(type: Data.self),
                   let data = resizedPhoto(bytes), let draft = DraftPhoto(data: data) {
                    selected.append(draft)
                }
                let step = Double(offset + 1) / Double(max(1, items.count))
                withAnimation(.interactiveSpring(response: 0.28, dampingFraction: 0.86)) {
                    progress = 0.08 + step * 0.92
                }
            }
            let allowed = max(0, 12 - existingEntries.count)
            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                photos = Array((photos + selected).prefix(allowed))
                showProgress = false
            }
            if selected.count < items.count { error = "Some photos could not be opened." }
            batch = UUID().uuidString
            picking = []
            preparing = false
            progress = 0
        }
    }

    private func send() {
        guard !busy else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var caption = trimmed
        var url: String? = link.trimmingCharacters(in: .whitespacesAndNewlines)
        if url?.isEmpty == true { url = nil }
        if url == nil && totalPhotoCount == 0, let first = trimmed.split(whereSeparator: \.isWhitespace).first,
           let candidate = URL(string: String(first)), ["http", "https"].contains(candidate.scheme ?? "") {
            url = String(first)
            caption = String(trimmed.dropFirst(first.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if url != nil && totalPhotoCount > 0 { error = "Send links and photos separately."; return }
        if caption.count > 8000 { error = "Keep notes under 8,000 characters."; return }

        busy = true
        error = nil
        let startAt = ContinuousClock.now
        let expectedMs: Double = photos.isEmpty ? 1600 : Double(max(2400, photos.count * 2200))
        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
            progress = 0.08
            showProgress = true
        }
        let driftTask = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(70))
                guard !Task.isCancelled, busy else { break }
                let elapsed = startAt.duration(to: .now)
                let ms = Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
                let simulated = simulatedCurve(maxMs: expectedMs, elapsedMs: ms)
                let target = max(progress, simulated)
                if target > progress {
                    withAnimation(.linear(duration: 0.09)) {
                        progress = min(0.975, target)
                    }
                }
            }
        }

        let currentEdit = editingGroup
        let keptEntries = existingEntries
        let newPhotoData = photos.map(\.data)
        let chosenCategory = category ?? suggested
        let currentBatch = batch

        Task {
            do {
                if let currentEdit {
                    try await archive.editGroup(
                        original: currentEdit,
                        kept: keptEntries,
                        newPhotos: newPhotoData,
                        text: caption,
                        category: chosenCategory,
                        link: url,
                        batch: currentBatch
                    ) { liveProgress in
                        if liveProgress > progress {
                            withAnimation(.interactiveSpring(response: 0.30, dampingFraction: 0.86)) {
                                progress = min(0.985, liveProgress)
                            }
                        }
                    }
                } else {
                    let draft = ArchiveClient.Draft(batch: currentBatch, text: caption, category: chosenCategory, link: url,
                                                    files: newPhotoData.indices.map { "Photo \($0 + 1).jpg" })
                    try await archive.send(draft, photos: newPhotoData) { liveProgress in
                        if liveProgress > progress {
                            withAnimation(.interactiveSpring(response: 0.30, dampingFraction: 0.86)) {
                                progress = min(0.985, liveProgress)
                            }
                        }
                    }
                }
                driftTask.cancel()
                withAnimation(.easeOut(duration: 0.14)) {
                    progress = 1.0
                }
                busy = false
                let wasEditing = currentEdit != nil
                editingGroup = nil
                existingEntries = []
                text = ""; link = ""; showLink = false; photos = []; category = nil
                batch = UUID().uuidString
                keyboardDismissals += 1
                if !wasEditing { onSend() }
                try? await Task.sleep(for: .milliseconds(150))
                if !busy && !preparing {
                    withAnimation(.easeOut(duration: 0.2)) {
                        showProgress = false
                    }
                    progress = 0
                }
            } catch ArchiveError.session {
                driftTask.cancel()
                busy = false
                showProgress = false
                progress = 0
                archive.signOut()
                archive.error = "Your session expired. Sign in again."
            } catch {
                driftTask.cancel()
                busy = false
                withAnimation(.easeOut(duration: 0.18)) {
                    showProgress = false
                }
                progress = 0
                self.error = error.localizedDescription
            }
        }
    }
}

private struct ExistingPhotoThumb: View {
    @ObservedObject var archive: ArchiveStore
    let entry: Entry
    @State private var image: UIImage?

    var body: some View {
        let resolved = image ?? archive.cachedImage(entry, full: false)
        Color.primary.opacity(0.08)
            .overlay {
                if let resolved {
                    Image(uiImage: resolved).resizable().scaledToFill()
                } else {
                    ProgressView().scaleEffect(0.75)
                }
            }
            .clipped()
            .task(id: entry.uid) {
                if let existing = archive.cachedImage(entry, full: false) {
                    image = existing
                    return
                }
                if let fetched = try? await archive.image(entry, full: false) {
                    image = fetched
                }
            }
    }
}

private func simulatedCurve(maxMs: Double, elapsedMs: Double) -> Double {
    let pMax = 0.965
    let p1 = 0.35
    let initialRate = 3.0 / maxMs
    let t1 = p1 / initialRate
    if elapsedMs <= t1 {
        return max(0.08, initialRate * elapsedMs)
    }
    let remaining = max(1, maxMs - t1)
    let exponent = -4.0 * ((elapsedMs - t1) / remaining)
    return min(pMax, p1 + (pMax - p1) * (1.0 - exp(exponent)))
}

private struct SendProgressBar: View {
    let progress: Double
    let active: Bool

    private static let emeraldStart = Color(red: 0.02, green: 0.72, blue: 0.30)
    private static let emeraldEnd = Color(red: 0.16, green: 0.83, blue: 0.43)

    var body: some View {
        GeometryReader { proxy in
            let clamped = min(max(progress, 0.04), 1.0)
            let fillWidth = max(12, proxy.size.width * clamped)
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(Color.primary.opacity(0.12))
                Capsule(style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Self.emeraldStart, Self.emeraldEnd],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: fillWidth)
                    .overlay {
                        if active {
                            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                                let phase = (timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.25)) / 1.25
                                LinearGradient(
                                    colors: [.clear, .white.opacity(0.28), .clear],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                                .frame(width: max(36, fillWidth * 0.48))
                                .offset(x: (phase * 2.0 - 1.0) * fillWidth)
                            }
                            .clipShape(Capsule(style: .continuous))
                        }
                    }
                    .shadow(color: Self.emeraldStart.opacity(0.32), radius: 5, y: 1)
            }
        }
        .frame(height: 6.5)
        .accessibilityElement()
        .accessibilityLabel("Upload progress")
        .accessibilityValue("\(Int((min(max(progress, 0), 1) * 100).rounded())) percent")
    }
}

private struct iMessageSendPill: View {
    let enabled: Bool
    var isEditing: Bool = false
    private static let iMessageBlueTop = Color(red: 0.08, green: 0.56, blue: 1.0)
    private static let iMessageBlueBottom = Color(red: 0.0, green: 0.478, blue: 1.0)

    var body: some View {
        Image(systemName: isEditing ? "checkmark" : "arrow.up")
            .font(.system(size: 15, weight: .bold))
            .foregroundStyle(enabled ? Color.white : Color.secondary.opacity(0.6))
            .frame(width: 39, height: 31)
            .background {
                if enabled {
                    Capsule(style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Self.iMessageBlueTop, Self.iMessageBlueBottom],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .shadow(color: Self.iMessageBlueBottom.opacity(0.34), radius: 6, y: 2)
                } else {
                    Capsule(style: .continuous)
                        .fill(Color.primary.opacity(0.10))
                }
            }
    }
}

private struct SendPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.90 : 1.0)
            .animation(.spring(response: 0.22, dampingFraction: 0.72), value: configuration.isPressed)
    }
}

private struct ComposerInput: UIViewRepresentable {
    @Binding var text: String
    let keyboardDismissals: Int
    let onPastePhotos: ([UIImage]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeUIView(context: Context) -> PasteTextView {
        let view = PasteTextView()
        view.delegate = context.coordinator
        view.backgroundColor = .clear
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.accessibilityIdentifier = "composer"
        view.accessibilityLabel = "Message"
        return view
    }

    func updateUIView(_ view: PasteTextView, context: Context) {
        if view.text != text { view.text = text }
        view.isEditable = context.environment.isEnabled
        view.onPastePhotos = onPastePhotos
        if view.keyboardDismissals != keyboardDismissals {
            view.keyboardDismissals = keyboardDismissals
            view.resignFirstResponder()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: PasteTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, let lineHeight = uiView.font?.lineHeight else { return nil }
        let naturalHeight = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: ceil(min(max(naturalHeight, lineHeight), lineHeight * 4)))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        private let text: Binding<String>
        init(text: Binding<String>) { self.text = text }
        func textViewDidChange(_ textView: UITextView) { text.wrappedValue = textView.text }
    }

    final class PasteTextView: UITextView {
        var onPastePhotos: (([UIImage]) -> Void)?
        var keyboardDismissals = 0

        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            if action == #selector(paste(_:)), isEditable, UIPasteboard.general.hasImages { return true }
            return super.canPerformAction(action, withSender: sender)
        }

        override func paste(_ sender: Any?) {
            if UIPasteboard.general.hasImages {
                onPastePhotos?(UIPasteboard.general.images ?? [])
            } else {
                super.paste(sender)
            }
        }
    }
}

private func resizedPhoto(_ data: Data) -> Data? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2300,
          ] as CFDictionary),
          let jpeg = UIImage(cgImage: image).jpegData(compressionQuality: 0.84), jpeg.count < 4_000_000 else { return nil }
    return jpeg
}

private struct Camera: UIViewControllerRepresentable {
    let completion: (UIImage?) -> Void
    func makeCoordinator() -> Delegate { Delegate(completion: completion) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let controller = UIImagePickerController()
        controller.sourceType = .camera
        controller.delegate = context.coordinator
        return controller
    }
    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}
    final class Delegate: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let completion: (UIImage?) -> Void
        init(completion: @escaping (UIImage?) -> Void) { self.completion = completion }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { completion(nil) }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            completion(info[.originalImage] as? UIImage)
        }
    }
}
