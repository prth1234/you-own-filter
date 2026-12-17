import SwiftUI
import PhotosUI
import ImageIO
import UniformTypeIdentifiers

struct Composer: View {
    @ObservedObject var archive: ArchiveStore
    let onSend: () -> Void
    @State private var text = ""
    @State private var link = ""
    @State private var showLink = false
    @State private var category: String?
    @State private var picking: [PhotosPickerItem] = []
    @State private var showPhotoLibrary = false
    @State private var photos: [Data] = []
    @State private var showCamera = false
    @State private var busy = false
    @State private var preparing = false
    @State private var error: String?
    @State private var batch = UUID().uuidString
    @State private var keyboardDismissals = 0
    private var suggested: String { ArchiveCategories.suggested(text + " " + link) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !photos.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 7) {
                        ForEach(photos.indices, id: \.self) { index in
                            if let image = UIImage(data: photos[index]) {
                                Image(uiImage: image).resizable().scaledToFill()
                                    .frame(width: 53, height: 53).clipShape(.rect(cornerRadius: 8))
                                    .overlay(alignment: .topTrailing) {
                                        Button { photos.remove(at: index); batch = UUID().uuidString } label: {
                                            Image(systemName: "xmark.circle.fill").foregroundStyle(.white, .black)
                                        }.buttonStyle(.plain).accessibilityLabel("Remove photo \(index + 1)")
                                    }
                            }
                        }
                    }
                }.scrollIndicators(.hidden).disabled(busy)
            }
            if showLink {
                HStack {
                    Image(systemName: "link").foregroundStyle(.secondary)
                    TextField("https://", text: $link)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("link")
                    Button { link = ""; showLink = false } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Clear link attachment")
                }
                .padding(10).background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
                .disabled(busy)
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            if busy || preparing { ProgressView(preparing ? "Preparing photos…" : "Sending…").font(.caption) }
            HStack(alignment: .bottom, spacing: 9) {
                Menu {
                    Button("Photo library", systemImage: "photo.on.rectangle") { showPhotoLibrary = true }
                        .disabled(preparing)
                    if UIImagePickerController.isSourceTypeAvailable(.camera) {
                        Button("Take a photo", systemImage: "camera") { showCamera = true }
                    }
                    Button("Attach a link", systemImage: "link") { showLink = true }
                    Picker("Category", selection: $category) {
                        Text("Auto · " + ArchiveCategories.name(suggested)).tag(nil as String?)
                        ForEach(ArchiveCategories.order, id: \.self) { Text(ArchiveCategories.name($0)).tag(Optional($0)) }
                    }
                } label: {
                    Image(systemName: "plus").font(.headline).frame(width: 34, height: 36)
                }.accessibilityLabel("Add attachment or category")
                Button { showPhotoLibrary = true } label: {
                    Image(systemName: "photo.on.rectangle").font(.headline).frame(width: 34, height: 36)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Choose photos")
                .disabled(preparing)
                ComposerInput(text: $text, keyboardDismissals: keyboardDismissals, onPastePhotos: pastePhotos)
                    .overlay(alignment: .topLeading) {
                        if text.isEmpty {
                            Text(photos.isEmpty ? "Write a note or paste a link…" : "Add a tag or caption…")
                                .font(.body).lineLimit(1)
                                .foregroundStyle(Color(uiColor: .placeholderText))
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                    .padding(.vertical, 7)
                Button(action: send) {
                    Image(systemName: "arrow.up").font(.headline.weight(.semibold))
                        .frame(width: 34, height: 34).foregroundStyle(Color(uiColor: .systemBackground))
                        .background(.primary, in: Circle())
                }
                .buttonStyle(.plain).accessibilityLabel("Send message")
                .disabled(busy || preparing || (text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && link.isEmpty && photos.isEmpty))
            }
            .padding(5).background(.primary.opacity(0.075), in: RoundedRectangle(cornerRadius: 23))
            .disabled(busy)
        }
        .padding(.horizontal, 10).padding(.vertical, 5).frame(maxWidth: 720)
        .frame(maxWidth: .infinity).background(Color(uiColor: .systemBackground))
        .onChange(of: text) { _, _ in batch = UUID().uuidString }
        .onChange(of: link) { _, _ in batch = UUID().uuidString }
        .onChange(of: category) { _, _ in batch = UUID().uuidString }
        .onChange(of: picking) { _, items in prepare(items) }
        .photosPicker(isPresented: $showPhotoLibrary, selection: $picking, maxSelectionCount: 12, matching: .images)
        .sheet(isPresented: $showCamera) {
            Camera { image in
                showCamera = false
                if let image, let bytes = image.jpegData(compressionQuality: 0.84), let photo = resizedPhoto(bytes) {
                    photos = Array((photos + [photo]).prefix(12))
                    batch = UUID().uuidString
                }
            }.ignoresSafeArea()
        }
    }

    private func pastePhotos(_ images: [UIImage]) {
        guard !busy, !preparing else { return }
        let remaining = 12 - photos.count
        guard remaining > 0 else { error = "Attach up to 12 photos."; return }
        let pasted = images.prefix(remaining).compactMap { image in
            image.jpegData(compressionQuality: 0.84).flatMap(resizedPhoto)
        }
        photos.append(contentsOf: pasted)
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
        Task {
            var selected: [Data] = []
            for item in items {
                if let bytes = try? await item.loadTransferable(type: Data.self), let photo = resizedPhoto(bytes) {
                    selected.append(photo)
                }
            }
            photos = Array((photos + selected).prefix(12))
            if selected.count < items.count { error = "Some photos could not be opened." }
            batch = UUID().uuidString
            picking = []
            preparing = false
        }
    }

    private func send() {
        guard !busy else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var caption = trimmed
        var url: String? = link.trimmingCharacters(in: .whitespacesAndNewlines)
        if url?.isEmpty == true { url = nil }
        if url == nil && photos.isEmpty, let first = trimmed.split(whereSeparator: \.isWhitespace).first,
           let candidate = URL(string: String(first)), ["http", "https"].contains(candidate.scheme ?? "") {
            url = String(first)
            caption = String(trimmed.dropFirst(first.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if url != nil && !photos.isEmpty { error = "Send links and photos separately."; return }
        if caption.count > 8000 { error = "Keep notes under 8,000 characters."; return }
        let draft = ArchiveClient.Draft(batch: batch, text: caption, category: category ?? suggested, link: url,
                                        files: photos.indices.map { "Photo \($0 + 1).jpg" })
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                try await archive.send(draft, photos: photos)
                text = ""; link = ""; showLink = false; photos = []; category = nil
                batch = UUID().uuidString
                keyboardDismissals += 1
                onSend()
            } catch ArchiveError.session {
                archive.signOut()
                archive.error = "Your session expired. Sign in again."
            } catch { self.error = error.localizedDescription }
        }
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
