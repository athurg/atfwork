import SwiftUI
import ImageIO
import UniformTypeIdentifiers

struct Attachment: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var url: URL { Edition.directory.appending(path: "Images/\(id).png") }

    init(id: UUID) { self.id = id }

    static func png(_ data: Data) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: min(8192, max(width, height))
              ] as CFDictionary),
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { throw CocoaError(.fileReadCorruptFile) }
        return png
    }

    init(data: Data) throws {
        id = UUID()
        let png = try Self.png(data)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try png.write(to: url, options: .atomic)
    }

    var thumbnail: NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let small = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 160
              ] as CFDictionary) else { return nil }
        return NSImage(cgImage: small, size: .zero)
    }

    @MainActor static func sources(_ board: NSPasteboard) -> [NSPasteboardItem] {
        (board.pasteboardItems ?? []).filter { isImage(file: file($0), types: $0.types) }
    }

    static let formats: [NSPasteboard.PasteboardType] = [.png, .tiff, .init("public.jpeg")]

    static func isImage(file: URL?, types: [NSPasteboard.PasteboardType]) -> Bool {
        if let url = file {
            let ext = url.pathExtension.lowercased()
            return ["png", "jpg", "jpeg", "gif", "heic", "webp", "tif", "tiff", "bmp"].contains(ext)
                || UTType(filenameExtension: ext)?.conforms(to: .image) == true
        }
        return formats.contains { types.contains($0) }
    }

    @MainActor static func file(_ item: NSPasteboardItem) -> URL? {
        guard let path = item.string(forType: .fileURL), let url = URL(string: path), url.isFileURL else { return nil }
        return url
    }

    @MainActor init(item: NSPasteboardItem) throws {
        if let url = Self.file(item) {
            try self.init(data: Data(contentsOf: url))
        } else if let type = Self.formats.first(where: { item.types.contains($0) }),
                  let data = item.data(forType: type) {
            try self.init(data: data)
        } else { throw CocoaError(.fileReadCorruptFile) }
    }
}

struct Thumbnails: View {
    let images: [Attachment]
    var remove: ((Attachment) -> Void)?
    var body: some View {
        if !images.isEmpty {
            ScrollView(.horizontal) {
                HStack {
                    ForEach(images) { image in
                        ZStack(alignment: .topTrailing) {
                            Button {
                                NSWorkspace.shared.open(image.url)
                            } label: {
                                if let picture = image.thumbnail {
                                    Image(nsImage: picture).resizable().scaledToFill()
                                        .frame(width: 72, height: 72).clipShape(RoundedRectangle(cornerRadius: 10))
                                } else { Image(systemName: "photo.badge.exclamationmark").frame(width: 72, height: 72) }
                            }.buttonStyle(.plain).hoverBackground().help("打开图片")
                            if let remove {
                                Button { remove(image) } label: {
                                    Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette)
                                        .foregroundStyle(.white, .black.opacity(0.75)).font(.title3)
                                }.buttonStyle(.plain).hoverBackground().padding(3).help("移除图片")
                            }
                        }
                    }
                }
            }.scrollIndicators(.hidden).frame(height: 76)
        }
    }
}
