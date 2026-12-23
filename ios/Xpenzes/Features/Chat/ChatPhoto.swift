import SwiftUI
import UIKit

/// Where a message's photo is stored and its pixel size (specs/chat-photos.md, Data).
struct ChatPhotoRef: Equatable, Sendable {
    let path: String
    let width: Int
    let height: Int
}

/// A picked photo, already scaled and re-encoded, waiting to be sent.
struct ChatPhotoDraft: Identifiable, Equatable, Sendable {
    let id = UUID()
    let jpeg: Data
    let width: Int
    let height: Int

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
}

/// Pure rules for chat photos: sizes (rules 2 and 4) and the storage path.
enum ChatPhoto {
    static let bucket = "chat-photos"
    static let maxUploadSide = 1600.0

    struct Size: Equatable, Sendable { let width: Int; let height: Int }

    /// Pixels to send: long side at most 1600, never upscaled.
    static func uploadSize(width: Int, height: Int) -> Size {
        let factor = min(1, maxUploadSide / Double(max(width, height, 1)))
        return Size(width: max(1, Int((Double(width) * factor).rounded())), height: max(1, Int((Double(height) * factor).rounded())))
    }

    /// Points in the chat: fitted into 240 x 300, each side at least 80.
    static func displaySize(width: Int, height: Int) -> Size {
        let w = Double(max(width, 1)), h = Double(max(height, 1))
        let scale = min(240 / w, 300 / h)
        return Size(width: max(80, Int((w * scale).rounded())), height: max(80, Int((h * scale).rounded())))
    }

    /// `<group_id>/<author_id>/<uuid>.jpg`, lowercase (the server checks it).
    static func newPath(groupID: UUID, authorID: UUID) -> String {
        [groupID, authorID, UUID()].map { $0.uuidString.lowercased() }.joined(separator: "/") + ".jpg"
    }

    /// Upright, scaled and re-encoded off the main thread (rule 2); nil when it isn't an image.
    static func prepare(_ data: Data) async -> ChatPhotoDraft? {
        await Task.detached(priority: .userInitiated) { UIImage(data: data).flatMap(draft) }.value
    }

    static func prepare(_ image: UIImage) async -> ChatPhotoDraft? {
        await Task.detached(priority: .userInitiated) { draft(image) }.value
    }

    private static func draft(_ image: UIImage) -> ChatPhotoDraft? {
        let width = Int((image.size.width * image.scale).rounded()), height = Int((image.size.height * image.scale).rounded())
        guard width > 0, height > 0 else { return nil }
        let size = uploadSize(width: width, height: height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1 // pixels, not points
        format.opaque = true
        let bounds = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        let jpeg = UIGraphicsImageRenderer(size: bounds.size, format: format).image { context in
            UIColor.white.setFill() // a transparent PNG would turn black
            context.fill(bounds)
            image.draw(in: bounds)
        }.jpegData(compressionQuality: 0.7)
        return jpeg.map { ChatPhotoDraft(jpeg: $0, width: size.width, height: size.height) }
    }
}

/// Downloaded chat photos, in memory for the session (rule 10). One download per photo at a time.
@MainActor
final class ChatPhotoStore {
    struct NotAnImage: Error {}
    static let shared = ChatPhotoStore()

    private let download: @Sendable (String) async throws -> Data
    private let cache = NSCache<NSString, UIImage>()
    private var running: [String: Task<UIImage, Error>] = [:]

    init(download: @escaping @Sendable (String) async throws -> Data = { try await ChatAPI.downloadPhoto(path: $0) }) {
        self.download = download
        cache.totalCostLimit = 64 * 1024 * 1024
    }

    func cached(_ path: String) -> UIImage? { cache.object(forKey: path as NSString) }

    /// My own photo, once uploaded: no need to download it again.
    func seed(_ path: String, jpeg: Data) {
        if let image = UIImage(data: jpeg) { store(image, path) }
    }

    func image(_ path: String) async throws -> UIImage {
        if let image = cached(path) { return image }
        if let task = running[path] { return try await task.value }
        let task = Task { [download] in
            let data = try await download(path)
            let decoded = await Task.detached(priority: .userInitiated) { UIImage(data: data)?.preparingForDisplay() }.value
            guard let decoded else { throw NotAnImage() }
            return decoded
        }
        running[path] = task
        defer { running[path] = nil }
        let image = try await task.value
        store(image, path)
        return image
    }

    private func store(_ image: UIImage, _ path: String) {
        let pixels = image.size.width * image.scale * image.size.height * image.scale
        cache.setObject(image, forKey: path as NSString, cost: Int(pixels) * 4)
    }
}

// MARK: Views

/// A message's photo at its final size: spinner, picture, or a tap-to-retry error.
struct ChatPhotoView: View {
    let ref: ChatPhotoRef
    let id: String
    let onOpen: (UIImage) -> Void
    @State private var image: UIImage?
    @State private var failed = false
    @State private var visible = false
    @State private var attempt = 0

    init(ref: ChatPhotoRef, id: String, onOpen: @escaping (UIImage) -> Void) {
        self.ref = ref
        self.id = id
        self.onOpen = onOpen
        _image = State(initialValue: ChatPhotoStore.shared.cached(ref.path))
    }

    private struct LoadKey: Equatable { let visible: Bool; let attempt: Int }

    var body: some View {
        let size = ChatPhoto.displaySize(width: ref.width, height: ref.height)
        ZStack {
            Theme.Colors.surface
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else if failed {
                Text("Couldn't load the photo. Tap to retry.")
                    .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.danger)
                    .multilineTextAlignment(.center).padding(8)
            } else {
                ProgressView().tint(Theme.Colors.accent)
            }
        }
        .frame(width: CGFloat(size.width), height: CGFloat(size.height))
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md))
        .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.md))
        .onTapGesture {
            if let image { onOpen(image) } else if failed { failed = false; attempt += 1 }
        }
        // The list isn't lazy, so load when the photo scrolls into view, not when the row is built.
        .onScrollVisibilityChange(threshold: 0.01) { if $0 { visible = true } }
        .task(id: LoadKey(visible: visible, attempt: attempt)) {
            guard visible, image == nil else { return }
            do { image = try await ChatPhotoStore.shared.image(ref.path) } catch { if !Task.isCancelled { failed = true } }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(failed ? Text("Couldn't load the photo. Tap to retry.") : Text("Photo"))
        .accessibilityAddTraits([.isImage, .isButton])
        .accessibilityIdentifier(id)
    }
}

/// A photo that is still only on this device (composer preview, pending message).
struct LocalPhotoView: View {
    let draft: ChatPhotoDraft
    let width: CGFloat
    let height: CGFloat
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Theme.Colors.surface
            if let image { Image(uiImage: image).resizable().scaledToFill() }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md))
        .task(id: draft.id) { image = UIImage(data: draft.jpeg) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Photo")
    }
}

/// The photo opened from the chat.
struct OpenedPhoto: Identifiable {
    let id = UUID()
    let image: UIImage
}

/// Full size with pinch to zoom.
struct ChatPhotoViewer: View {
    let image: UIImage
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            ZoomableImage(image: image).ignoresSafeArea()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Photo")
                .accessibilityAddTraits(.isImage)
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.headline).foregroundStyle(.white)
                    .frame(width: 44, height: 44).background(.black.opacity(0.5), in: Circle())
            }
            .padding(12)
            .accessibilityLabel("Close")
            .accessibilityIdentifier("chat_photo_close")
        }
        .screenIdentifier("chat_photo_viewer")
    }
}

private struct ZoomableImage: UIViewRepresentable {
    let image: UIImage
    func makeUIView(context: Context) -> ZoomingImageView { ZoomingImageView(image: image) }
    func updateUIView(_ view: ZoomingImageView, context: Context) {}
}

private final class ZoomingImageView: UIScrollView, UIScrollViewDelegate {
    private let imageView: UIImageView

    init(image: UIImage) {
        imageView = UIImageView(image: image)
        super.init(frame: .zero)
        imageView.contentMode = .scaleAspectFit
        addSubview(imageView)
        delegate = self
        maximumZoomScale = 5
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Only while not zoomed: zooming scales the image view's frame itself.
        if zoomScale == 1, imageView.frame.size != bounds.size {
            imageView.frame = CGRect(origin: .zero, size: bounds.size)
            contentSize = bounds.size
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    @objc private func toggleZoom() { setZoomScale(zoomScale > 1 ? 1 : 2.5, animated: true) }
}
