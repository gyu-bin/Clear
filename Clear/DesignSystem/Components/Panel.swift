import SwiftUI

/// Row hover background.
struct HoverHighlight: ViewModifier {
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: Radius.m, style: .continuous).fill(hovering ? ClearColor.hover : .clear))
            .onHover { hovering = $0 }
    }
}

extension View {
    func hoverHighlight() -> some View { modifier(HoverHighlight()) }
}

/// Hairline divider inset to align with row text.
struct RowDivider: View {
    var leading: CGFloat = 0
    var body: some View {
        Rectangle().fill(ClearColor.separator).frame(height: 0.5).padding(.leading, leading)
    }
}
