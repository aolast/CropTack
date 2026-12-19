import AppKit
import UniformTypeIdentifiers
import ImageIO

@MainActor
func copyImage(_ image: CGImage, to board: NSPasteboard = .general) {
    board.clearContents()
    // Bridge at the pasteboard call so we don't copy a second full TIFF.
    if let bytes = clipboardTIFF(image), board.setData(bytes as Data, forType: .tiff) { return }
    board.writeObjects([NSImage(cgImage: image, size: .zero)])
}

// Growing the TIFF destination incrementally can keep a full image's worth
// of allocations alive after each copy. Bound the reservation to the same
// pixel budget as scrolling captures. Leave other formats to AppKit.
func clipboardTIFF(_ image: CGImage) -> NSMutableData? {
    guard image.bitsPerComponent == 8, image.bitsPerPixel == 32,
          image.colorSpace?.name == CGColorSpace.sRGB,
          image.height > 0, image.width <= 20_000_000 / image.height,
          let bytes = NSMutableData(capacity: image.width * image.height * 4 + 65536),
          let target = CGImageDestinationCreateWithData(bytes, UTType.tiff.identifier as CFString, 1, nil)
    else { return nil }
    let options = [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 1]]
    CGImageDestinationAddImage(target, image, options as CFDictionary)
    guard CGImageDestinationFinalize(target) else { return nil }
    return bytes
}

enum PNG {
    @MainActor private static var pending = 0
    @MainActor static var isSaving: Bool { pending > 0 }
    static func data(_ image: CGImage) throws -> Data {
        let bytes = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(target, image, nil)
        guard CGImageDestinationFinalize(target) else { throw CocoaError(.fileWriteUnknown) }
        return bytes as Data
    }

    // Segments use exclusive creation, even if a different process writes the
    // same number between choosing the folder and encoding the image.
    static func writeSegment(_ image: CGImage, folder: URL, startingAt number: Int) throws -> Int {
        let bytes = try data(image)
        var index = number
        while true {
            let name = String(format: "CropTack-%03d.png", index)
            do {
                try bytes.write(to: folder.appendingPathComponent(name), options: .withoutOverwriting)
                return index
            } catch CocoaError.fileWriteFileExists { index += 1 }
        }
    }

    @MainActor static func save(_ image: CGImage, on owner: NSWindow? = nil,
                                completion: @escaping (Bool) -> Void = { _ in }) {
        guard owner?.attachedSheet == nil else { completion(false); return }
        pending += 1
        let complete: (Bool) -> Void = { saved in
            pending -= 1
            completion(saved)
        }
        let dialog = NSSavePanel()
        dialog.allowedContentTypes = [.png]
        dialog.nameFieldStringValue = "CropTack.png"
        NSApp.activate()
        let finish: (NSApplication.ModalResponse) -> Void = { [weak owner] answer in
            guard answer == .OK, let url = dialog.url else { complete(false); return }
            Task {
                do {
                    try await Task.detached(priority: .userInitiated) {
                        try data(image).write(to: url, options: .atomic)
                    }.value
                    complete(true)
                } catch {
                    recover(image, error: error, on: owner, completion: complete)
                }
            }
        }
        if let owner, owner.isVisible { dialog.beginSheetModal(for: owner, completionHandler: finish) }
        else { dialog.level = .modalPanel; dialog.begin(completionHandler: finish) }
    }

    @MainActor static func recover(_ image: CGImage, error: Error, on owner: NSWindow?,
                                   completion: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = L10n.saveError
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: L10n.retrySave)
        alert.addButton(withTitle: L10n.copyResult)
        alert.addButton(withTitle: L10n.cancel)
        let answer: (NSApplication.ModalResponse) -> Void = { [weak owner] result in
            switch result {
            case .alertFirstButtonReturn: save(image, on: owner, completion: completion)
            case .alertSecondButtonReturn: copyImage(image); completion(false)
            default: completion(false)
            }
        }
        if let owner, owner.isVisible, owner.attachedSheet == nil {
            alert.beginSheetModal(for: owner, completionHandler: answer)
        } else { answer(alert.runModal()) }
    }

}

final class ImagePromise: NSFilePromiseProvider, NSFilePromiseProviderDelegate {
    private let bitmap: CGImage
    init(_ image: CGImage) {
        bitmap = image
        super.init()
        delegate = self
        fileType = UTType.png.identifier
    }
    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType type: String) -> String { "CropTack.png" }
    func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL,
                             completionHandler: @escaping ((any Error)?) -> Void) {
        do { try PNG.data(bitmap).write(to: url); completionHandler(nil) }
        catch { completionHandler(error) }
    }
    func operationQueue(for provider: NSFilePromiseProvider) -> OperationQueue { OperationQueue() }
    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        super.writableTypes(for: pasteboard) + [.png]
    }
    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        if type == .png { return try? PNG.data(bitmap) }
        return super.pasteboardPropertyList(forType: type)
    }
}

extension PinView: NSDraggingSource {
    func dragOut(_ event: NSEvent, text: String?) {
        guard let pin = window as? Pin else { return }
        let item: NSDraggingItem
        let icon: NSImage
        if let text {
            item = NSDraggingItem(pasteboardWriter: text as NSString)
            let line = String(text.prefix(32)).replacingOccurrences(of: "\n", with: " ")
            let label = NSAttributedString(string: line, attributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.labelColor])
            icon = NSImage(size: CGSize(width: label.size().width + 12, height: 28), flipped: false) { rect in
                NSColor.windowBackgroundColor.setFill()
                rect.fill()
                label.draw(at: CGPoint(x: 6, y: 4))
                return true
            }
        } else {
            let image = pin.bitmap
            item = NSDraggingItem(pasteboardWriter: ImagePromise(image))
            let scale = min(160 / bounds.width, 110 / bounds.height, 1)
            icon = NSImage(cgImage: image, size: CGSize(width: bounds.width * scale, height: bounds.height * scale))
        }
        let point = convert(event.locationInWindow, from: nil)
        item.setDraggingFrame(CGRect(origin: point, size: icon.size), contents: icon)
        beginDraggingSession(with: [item], event: event, source: self)
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
}

@MainActor
final class Recovery {
    private var expiry: Task<Void, Never>?
    private(set) var last: (CaptureCrop, CGRect)?
    func keep(_ image: CGImage, _ frame: CGRect, mask: CGPath? = nil, duration: Duration = .seconds(60)) {
        clear()
        guard image.bytesPerRow * image.height <= 32 * 1024 * 1024 else { return }
        last = (CaptureCrop(image:image,mask:mask), frame)
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: duration) } catch { return }
            self?.clear()
        }
    }
    func clear() {
        expiry?.cancel()
        expiry = nil
        last = nil
    }
}
