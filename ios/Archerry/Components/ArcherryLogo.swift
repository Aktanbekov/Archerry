import SwiftUI

/// The official Archerry logo artwork.
struct ArcherryLogo: View {
    var size: CGFloat = 120

    var body: some View {
        Image("ArcherryLogo")
            .resizable()
            .scaledToFit()
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

#Preview {
    ZStack {
        Palette.background.ignoresSafeArea()
        ArcherryLogo(size: 200)
    }
}
