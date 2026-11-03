import SwiftUI

/// The Archerry mark on its dark tile, as on the app icon. The mark itself
/// is white, so it always sits on the tile to stay visible in light mode.
struct ArcherryLogo: View {
    var size: CGFloat = 120

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
            .fill(Color(hex: 0x1B1D1F))
            .overlay {
                Image("ArcherryLogo")
                    .resizable()
                    .scaledToFit()
                    .padding(size * 0.16)
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

#Preview {
    ArcherryLogo(size: 200)
}
