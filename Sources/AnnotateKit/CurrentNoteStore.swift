#if DEBUG && canImport(UIKit)
#if canImport(AnnotateCore) // the CocoaPods build compiles AnnotateCore into this module
import AnnotateCore
#endif
import UIKit

/// Current notes stay outside the `sessions/` directory that the Mac imports.
@MainActor
struct CurrentNoteStore {
    struct Sending: Codable {
        let id: String
        let notes: [Annotation]
        let attachments: [UUID: [UUID]]

        func containsUnchanged(_ note: Annotation, attachmentIDs: [UUID]) -> Bool {
            guard var sent = notes.first(where: { $0.id == note.id }) else { return false }
            sent.index = note.index
            // Screen scanning can fill these in after Send has taken its snapshot.
            sent.element = note.element
            sent.source = note.source
            sent.nearbyText = note.nearbyText
            return sent == note && (attachments[note.id] ?? []) == attachmentIDs
        }
    }

    private struct ScreenRecord: Codable {
        let id: UUID
        let index: Int
        let capturedAt: Date
        let scale: CGFloat
        let thumbnail: [UInt8]?
        let elements: [ScreenElement]?
    }

    private struct Manifest: Codable {
        let notes: [Annotation]
        let screens: [ScreenRecord]
        let attachments: [UUID: [UUID]]
        let sending: Sending?
    }

    let output: URL

    private var directory: URL { output.appendingPathComponent("current", isDirectory: true) }
    private var manifestURL: URL { directory.appendingPathComponent("notes.json") }

    func hasCompletedSend(_ id: String) -> Bool {
        let session = SessionInbox.sessionDirectory(id, in: output)
        return FileManager.default.fileExists(atPath: session.appendingPathComponent(SessionInbox.sessionFile).path)
    }

    func save(
        notes: [Annotation],
        screens: [Int: AnnotateController.CapturedScreen],
        attachments: [UUID: [AnnotateController.AttachedImage]],
        sending: Sending?
    ) throws {
        let files = FileManager.default
        try files.createDirectory(at: output, withIntermediateDirectories: true)
        // Protect drafts in project-local output even before the first session is sent.
        let gitignore = output.appendingPathComponent(".gitignore")
        if !files.fileExists(atPath: gitignore.path) {
            try Data("*\n".utf8).write(to: gitignore, options: .atomic)
        }
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let pinnedScreens = Set(notes.map(\.screen))
        let pinnedNotes = Set(notes.map(\.id))
        let records = try pinnedScreens.sorted().map { index in
            guard let screen = screens[index] else { throw CocoaError(.fileReadNoSuchFile) }
            try saveImage(screen.image, id: screen.id)
            return ScreenRecord(id: screen.id, index: index, capturedAt: screen.capturedAt,
                                scale: screen.image.scale,
                                thumbnail: screen.thumbnail, elements: screen.elements)
        }
        let references = try attachments.filter { pinnedNotes.contains($0.key) }.mapValues { images in
            try images.map { image in
                try saveImage(image.image, id: image.id)
                return image.id
            }
        }
        let manifest = Manifest(notes: notes, screens: records, attachments: references, sending: sending)
        try AnnotationSession.encoder.encode(manifest).write(to: manifestURL, options: .atomic)

        let imageIDs = Set(records.map(\.id) + references.values.flatMap { $0 })
        if let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            for file in files where file.pathExtension == "png" {
                if let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent), !imageIDs.contains(id) {
                    try? FileManager.default.removeItem(at: file)
                }
            }
        }
    }

    func load() throws -> (
        notes: [Annotation], screens: [Int: AnnotateController.CapturedScreen],
        attachments: [UUID: [AnnotateController.AttachedImage]], reconciledSend: Bool
    )? {
        guard FileManager.default.fileExists(atPath: manifestURL.path) else { return nil }
        let manifest = try AnnotationSession.decoder.decode(Manifest.self, from: Data(contentsOf: manifestURL))
        var notes = manifest.notes
        if let sending = manifest.sending, hasCompletedSend(sending.id) {
            notes.removeAll { sending.containsUnchanged($0, attachmentIDs: manifest.attachments[$0.id] ?? []) }
            for index in notes.indices { notes[index].index = index + 1 }
        }
        let pinnedScreens = Set(notes.map(\.screen))
        var screens: [Int: AnnotateController.CapturedScreen] = [:]
        for record in manifest.screens where pinnedScreens.contains(record.index) {
            screens[record.index] = try AnnotateController.CapturedScreen(
                id: record.id, index: record.index, capturedAt: record.capturedAt,
                image: readImage(record.id, scale: record.scale), thumbnail: record.thumbnail,
                elements: record.elements
            )
        }
        let pinnedNotes = Set(notes.map(\.id))
        let attachments = try manifest.attachments.filter { pinnedNotes.contains($0.key) }.mapValues { ids in
            try ids.map { id in
                let image = try readImage(id, scale: 1)
                return AnnotateController.AttachedImage(
                    id: id, image: image, thumbnail: ComposerCard.tileThumbnail(of: image, tilePixels: 192)
                )
            }
        }
        return (notes, screens, attachments, manifest.sending != nil)
    }

    private func imageURL(_ id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).png") }

    private func saveImage(_ image: UIImage, id: UUID) throws {
        let url = imageURL(id)
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        guard let data = image.pngData() else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: url, options: .atomic)
    }

    private func readImage(_ id: UUID, scale: CGFloat) throws -> UIImage {
        let data = try Data(contentsOf: imageURL(id), options: .mappedIfSafe)
        guard let image = UIImage(data: data, scale: scale) else { throw CocoaError(.fileReadCorruptFile) }
        return image
    }
}
#endif
