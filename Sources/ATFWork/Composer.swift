import SwiftUI

struct Composer: NSViewRepresentable {
    @Binding var text: String
    @Binding var images: [Attachment]?
    @Binding var error: String?
    @Binding var suggestion: String?
    var insertImmediately: (() -> Void)? = nil
    let submit: () -> Void

    final class Editor: NSTextView {
        var parent: Composer?

        override func didChangeText() {
            super.didChangeText()
            parent?.text = string
        }

        private var availableSuggestion: String? {
            guard string.isEmpty, !hasMarkedText(), let parent, parent.text.isEmpty,
                  parent.images?.isEmpty != false else { return nil }
            return parent.suggestion
        }

        override func insertTab(_ sender: Any?) {
            guard let prompt = availableSuggestion else { return super.insertTab(sender) }
            insertText(prompt, replacementRange: selectedRange())
        }

        override func cancelOperation(_ sender: Any?) {
            guard availableSuggestion != nil else { return super.cancelOperation(sender) }
            parent?.suggestion = nil
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard window?.firstResponder === self,
                  event.keyCode == 36 || event.keyCode == 76, // Return or keypad Enter
                  event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
                  let insert = parent?.insertImmediately else {
                return super.performKeyEquivalent(with: event)
            }
            if !hasMarkedText() && !event.isARepeat { insert() }
            return true
        }

        override func insertNewline(_ sender: Any?) {
            guard !hasMarkedText() else { return super.insertNewline(sender) }
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                super.insertNewline(sender)
            } else { parent?.submit() }
        }

        private func attach(_ board: NSPasteboard) -> Bool {
            let items = Attachment.sources(board)
            guard !items.isEmpty, let parent else { return false }
            var result = parent.images ?? []
            for item in items {
                do { result.append(try Attachment(item: item)) }
                catch { parent.error = "无法添加图片：\(error.localizedDescription)" }
            }
            parent.images = result
            window?.makeFirstResponder(self)
            return true
        }

        override func paste(_ sender: Any?) {
            if !attach(.general) { super.paste(sender) }
        }

        override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
            if item.action == #selector(paste(_:)), !Attachment.sources(.general).isEmpty { return true }
            return super.validateUserInterfaceItem(item)
        }

        private func acceptsDrop(_ sender: NSDraggingInfo) -> Bool {
            sender.draggingPasteboard.types?.contains(.fileURL) == true ||
                !Attachment.sources(sender.draggingPasteboard).isEmpty
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            acceptsDrop(sender) ? .copy : super.draggingEntered(sender)
        }

        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
            acceptsDrop(sender) ? .copy : super.draggingUpdated(sender)
        }

        override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
            acceptsDrop(sender) || super.prepareForDragOperation(sender)
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            if let parent, let urls = sender.draggingPasteboard.pasteboardItems?.compactMap(Attachment.file),
               !urls.isEmpty {
                var input = DroppedInput()
                for url in urls { input.add(url) }
                input.apply(text: &parent.text, attachments: &parent.images)
                if !input.errors.isEmpty { parent.error = input.errors.joined(separator: "\n") }
                return true
            }
            return attach(sender.draggingPasteboard) || super.performDragOperation(sender)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { window.makeFirstResponder(self) }
        }
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let editor = Editor(frame: .zero)
        editor.isRichText = false
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.drawsBackground = false
        editor.font = .systemFont(ofSize: 15)
        editor.textColor = .labelColor
        editor.textContainerInset = NSSize(width: 0, height: 7)
        editor.autoresizingMask = [.width]
        editor.isVerticallyResizable = true
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.widthTracksTextView = true
        scroll.documentView = editor
        editor.registerForDraggedTypes(editor.registeredDraggedTypes + [.fileURL, .png, .tiff, .init("public.jpeg")])
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? Editor else { return }
        editor.parent = self
        if editor.string != text && !editor.hasMarkedText() {
            editor.string = text
            editor.undoManager?.removeAllActions(withTarget: editor)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        let size = (text + " ").boundingRect(with: CGSize(width: max(1, width - 10), height: 1000),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: NSFont.systemFont(ofSize: 15)])
        return CGSize(width: width, height: min(200, max(34, ceil(size.height) + 16)))
    }
}
