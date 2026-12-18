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
