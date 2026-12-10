import AppKit

/// Turns what's on the clipboard into files the wheel can act on: copied Finder files as they are,
/// or a copied image (a screenshot, an image from a web page) saved as "Pasted Image.png".
enum ClipboardImporter {
    static func files(from pasteboard: NSPasteboard, savingImagesIn folder: URL) throws -> [URL] {
        let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !files.isEmpty { return files }
        let png = pasteboard.data(forType: .png)
            ?? pasteboard.data(forType: .tiff).flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }
            ?? NSImage(pasteboard: pasteboard)?.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }
        guard let png else { throw ConversionError.failed("The clipboard has no image or files") }
        let output = OutputNamer.uniqueURL(for: folder.appendingPathComponent("Pasted Image.png"), extension: "png")
        try png.write(to: output, options: .withoutOverwriting)
        return [output]
    }
}
