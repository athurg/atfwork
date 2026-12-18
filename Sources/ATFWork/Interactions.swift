import SwiftUI
import UniformTypeIdentifiers

private struct HoverBackground: ViewModifier {
    @Environment(\.isEnabled) private var enabled
    @State private var inside = false
    let inset: CGFloat

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(inside && enabled ? 0.09 : 0))
                    .padding(-inset)
                    .allowsHitTesting(false)
            }
            .onHover { inside = $0 }
            .animation(.easeOut(duration: 0.12), value: inside)
    }
}

extension View {
    func hoverBackground(_ inset: CGFloat = 3) -> some View {
        modifier(HoverBackground(inset: inset))
    }
}

struct DroppedInput {
    var paths: [String] = []
    var images: [Attachment] = []
    var errors: [String] = []

    mutating func add(_ url: URL) {
        guard url.isFileURL else { return }
        guard !url.hasDirectoryPath, Attachment.isImage(file: url, types: []) else {
            paths.append(url.path)
            return
        }
        do { images.append(try Attachment(data: Data(contentsOf: url))) }
        catch { errors.append(url.lastPathComponent + " " + error.localizedDescription) }
    }

    func apply(text: inout String, attachments: inout [Attachment]?) {
        if !paths.isEmpty {
            if !text.isEmpty && !text.hasSuffix("\n") { text += "\n" }
            text += paths.joined(separator: "\n")
        }
        if !images.isEmpty { attachments = (attachments ?? []) + images }
    }

    @MainActor static func read(_ providers: [NSItemProvider]) async -> Self {
        var input = Self()
        for provider in providers {
            do {
                if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                    let url: URL = try await withCheckedThrowingContinuation { continuation in
                        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, error in
                            let url: URL?
                            switch item {
                            case let file as URL: url = file
                            case let data as Data: url = URL(dataRepresentation: data, relativeTo: nil)
                            case let string as String: url = URL(string: string)
                            default: url = nil
                            }
                            if let url, url.isFileURL { continuation.resume(returning: url) }
                            else { continuation.resume(throwing: error ?? CocoaError(.fileReadCorruptFile)) }
                        }
                    }
                    input.add(url)
                } else {
                    let data: Data = try await withCheckedThrowingContinuation { continuation in
                        provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, error in
                            if let data { continuation.resume(returning: data) }
                            else { continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
                        }
                    }
                    input.images.append(try Attachment(data: data))
                }
            } catch { input.errors.append(error.localizedDescription) }
        }
        return input
    }
}

extension Store {
    func acceptDrop(_ input: DroppedInput, target: UUID?) {
        if let target {
            guard let index = chats.firstIndex(where: { $0.id == target }) else {
                for image in input.images { discardIfUnused(image) }
                return
            }
            var chat = chats[index]
            input.apply(text: &chat.draft, attachments: &chat.draftImages)
            chats[index] = chat
            scheduleSave()
        } else {
            var draft = pending
            input.apply(text: &draft.text, attachments: &draft.images)
            pending = draft
        }
        if !input.errors.isEmpty { issue = input.errors.joined(separator: "\n") }
    }
}
