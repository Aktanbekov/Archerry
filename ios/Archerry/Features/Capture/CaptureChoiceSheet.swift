import SwiftUI

/// What the centre + button offers: film a session now, or analyse a video
/// that already exists.
struct CaptureChoiceSheet: View {
    var onRecord: () -> Void
    var onUpload: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New analysis")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(Palette.textPrimary)
                .padding(.top, 26)

            option(
                icon: "record.circle",
                title: "Record",
                subtitle: "Set up the camera, shoot your end, and get a highlight of every arrow.",
                prominent: true,
                action: onRecord
            )

            option(
                icon: "square.and.arrow.up",
                title: "Upload",
                subtitle: "Analyze a video from your library.",
                prominent: false,
                action: onUpload
            )

            Spacer(minLength: 0)
        }
        .screenPadding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.background)
    }

    private func option(
        icon: String,
        title: String,
        subtitle: String,
        prominent: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(prominent ? Palette.accent : Palette.surfaceElevated)
                        .frame(width: 52, height: 52)
                    Image(systemName: icon)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(prominent ? Palette.onAccent : Palette.textPrimary)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.cardTitle)
                        .foregroundStyle(Palette.textPrimary)
                    Text(subtitle)
                        .font(.cardSubtitle)
                        .foregroundStyle(Palette.textSecondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.textTertiary)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .card()
        }
        .buttonStyle(PressableButtonStyle())
    }
}

#Preview {
    Palette.background
        .sheet(isPresented: .constant(true)) {
            CaptureChoiceSheet(onRecord: {}, onUpload: {})
                .presentationDetents([.height(320)])
        }
}
