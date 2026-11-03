import Photos
import PhotosUI
import SwiftUI

/// Picks a video from Photos to analyse. Uses the library directly, not the
/// system picker, because a saved session needs the asset's local
/// identifier to replay it later.
struct SelectVideoView: View {
    var onSelect: (VideoItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var library = VideoLibrary()
    @State private var tab: PickerTab = .recents
    @State private var albums: [AlbumSummary] = []

    enum PickerTab: String, CaseIterable, Identifiable {
        case recents = "Recents"
        case albums = "Albums"
        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
            content
                .background(Palette.background)
                .navigationTitle("Choose a Video")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                    if library.canRead {
                        ToolbarItem(placement: .principal) {
                            SegmentedControl(options: PickerTab.allCases, title: \.rawValue, selection: $tab)
                                .frame(width: 220)
                        }
                    }
                }
                .navigationDestination(for: AlbumSummary.self) { album in
                    AlbumVideosView(album: album, onSelect: onSelect)
                }
        }
        .task { await reload() }
        // Access may have been turned on in Settings while the picker was open.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, library.hasLoaded, !library.canRead {
                Task { await reload() }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if !library.hasLoaded {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !library.canRead {
            PhotosAccessView(status: library.authorization) {
                Task { await reload() }
            }
        } else {
            switch tab {
            case .recents:
                VideoGrid(
                    items: library.items,
                    isLimited: library.authorization == .limited,
                    onSelect: onSelect,
                    onChoseMore: { Task { await reload() } }
                )
            case .albums:
                albumList
            }
        }
    }

    private var albumList: some View {
        List(albums) { album in
            NavigationLink(value: album) {
                LabeledContent(album.title, value: "\(album.count)")
            }
            .accessibilityLabel("\(album.title), \(album.count) \(album.count == 1 ? "video" : "videos")")
        }
        .listStyle(.insetGrouped)
        .overlay {
            if albums.isEmpty {
                ContentUnavailableView(
                    "No Albums with Videos",
                    systemImage: "rectangle.stack",
                    description: Text("Albums that contain a video appear here.")
                )
            }
        }
    }

    private func reload() async {
        await library.load()
        albums = await library.loadAlbums()
    }
}

/// The videos in one album.
private struct AlbumVideosView: View {
    let album: AlbumSummary
    var onSelect: (VideoItem) -> Void
    @State private var library = VideoLibrary()

    var body: some View {
        Group {
            if library.hasLoaded {
                VideoGrid(items: library.items, isLimited: false, onSelect: onSelect, onChoseMore: {})
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Palette.background)
        .navigationTitle(album.title)
        .navigationBarTitleDisplayMode(.inline)
        .task { await library.load(album: album) }
    }
}

/// Thumbnails three across, newest first, with a note when only some of
/// the library is shared with the app.
private struct VideoGrid: View {
    let items: [VideoItem]
    let isLimited: Bool
    var onSelect: (VideoItem) -> Void
    var onChoseMore: () -> Void

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: 3)

    var body: some View {
        ScrollView {
            if isLimited {
                LimitedAccessNote(onChoseMore: onChoseMore)
                    .screenPadding()
                    .padding(.vertical, 12)
            }
            LazyVGrid(columns: columns, spacing: 2) {
                ForEach(items) { item in
                    Button {
                        onSelect(item)
                    } label: {
                        VideoCell(item: item)
                    }
                    .buttonStyle(PressableButtonStyle())
                }
            }
        }
        .overlay {
            if items.isEmpty {
                ContentUnavailableView(
                    "No Videos",
                    systemImage: "video.slash",
                    description: Text(isLimited
                        ? "None of the items you shared with Archerry is a video. Choose more to add one."
                        : "Videos you film with the Camera app appear here.")
                )
                .padding(.top, isLimited ? 120 : 0)
            }
        }
    }
}

/// Says that Archerry sees only the items the archer picked, and lets them
/// pick more.
private struct LimitedAccessNote: View {
    var onChoseMore: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Archerry can see only the photos and videos you chose.")
                .font(.subheadline)
                .foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Choose More Videos") {
                guard let presenter = UIApplication.shared.topViewController else { return }
                PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: presenter) { _ in
                    Task { @MainActor in onChoseMore() }
                }
            }
            .font(.subheadline.weight(.semibold))
            .frame(minHeight: 44)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Shown when the app cannot read Photos: turned off, restricted, or the
/// question was never answered.
private struct PhotosAccessView: View {
    let status: PHAuthorizationStatus
    var onRetry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: "photo.badge.exclamationmark")
        } description: {
            Text(message)
        } actions: {
            switch status {
            case .denied:
                Button("Open Settings") { SystemSettings.open() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .tint(Palette.accent)
            case .notDetermined:
                Button("Try Again", action: onRetry)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .tint(Palette.accent)
            default:
                EmptyView()
            }
        }
    }

    private var title: String {
        status == .notDetermined ? "Photos Access Needed" : "Photos Access Is Off"
    }

    private var message: String {
        switch status {
        case .restricted:
            return "Photo library access is restricted on this phone, so Archerry can't show your videos."
        case .notDetermined:
            return "Archerry needs to read your photo library to analyze a video you filmed."
        default:
            return "To analyze a video you filmed, allow Archerry to read your photo library in Settings."
        }
    }
}

/// One thumbnail in the picker grid.
///
/// The cell's shape comes from the column width alone. The thumbnail is laid
/// over it and cropped: sized by itself, a scaled-to-fill image takes its
/// own aspect ratio, so landscape videos pushed their cells wider than the
/// column and over their neighbours.
struct VideoCell: View {
    let item: VideoItem

    var body: some View {
        Color.clear
            .aspectRatio(0.78, contentMode: .fit)
            .overlay {
                if let thumbnail = item.thumbnail {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                } else {
                    Palette.surfaceElevated
                }
            }
            .clipped()
            .overlay(alignment: .bottomTrailing) {
                Text(item.durationText)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.55), in: Capsule())
                    .padding(5)
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Video, \(item.durationText)")
            .accessibilityAddTraits(.isButton)
    }
}

private extension UIApplication {
    /// The view controller on top, to present the system's limited-library
    /// picker from.
    var topViewController: UIViewController? {
        var top = connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)?
            .rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}

#Preview {
    SelectVideoView { _ in }
}
