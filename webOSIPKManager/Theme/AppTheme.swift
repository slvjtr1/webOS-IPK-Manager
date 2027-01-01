import SwiftUI

/// Adaptive Dark & Light visual system featuring LG-inspired magenta-crimson accent
/// paired cleanly with authentic iOS 26 Liquid Glass materials.
enum AppTheme {
    static let accent = Color(red: 0.855, green: 0.145, blue: 0.490)
    static let accentSoft = accent.opacity(0.16)
    static let success = Color.green
    static let warning = Color.orange
    static let danger = Color.red

    static func cardBackground(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(.secondarySystemGroupedBackground) : Color(.systemBackground)
    }
}

extension View {
    /// Applies native iOS 26 Liquid Glass capsule styling to prominent pills and status chips.
    @ViewBuilder
    func glassBadge(tint: Color? = nil) -> some View {
        if #available(iOS 26.0, *) {
            if let tint {
                self.glassEffect(.regular.tint(tint.opacity(0.22)), in: .capsule)
            } else {
                self.glassEffect(.regular, in: .capsule)
            }
        } else {
            self.background(.thinMaterial, in: Capsule())
        }
    }
}
