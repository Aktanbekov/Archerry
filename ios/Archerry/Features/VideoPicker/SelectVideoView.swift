import SwiftUI

struct SelectVideoView: View {
    var onSelect: (VideoItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var library = VideoLibrary()
    @State private var tab: PickerTab = .recents
    @State private var albums: [AlbumSummary] = []
    @State private var activeAlbum: AlbumSummary?

    enum PickerTab: String, CaseIterable, Identifiable {
        case recents = "Recents"
        case albums = "Albums"
        var id: String { rawValue }
    }

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 3), count: 3)

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                SegmentedControl(options: PickerTab.allCases, title: \.rawValue, selection: $tab)
                    .screenPadding()
                    .padding(.top, 8)

                if let activeAlbum, tab == .recents {
                    HStack(spacing: 6) {
                        Button {
                            self.activeAlbum = nil
                            Task { await library.load() }
                        } label: {
                            Label("All videos", systemImage: "chevron.left")
                                .font(.system(size: 13, weight: .medium))
                        }
                        Spacer()
                        Text(activeAlbum.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Palette.textSecondary)
                    }
                    .screenPadding()
                }

                Group {
                    switch tab {
                    case .recents: grid
                    case .albums: albumList
                    }
                }
            }
            .background(Palette.background)
            .navigationTitle("Select Video")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .foregroundStyle(Palette.textPrimary)
                }
            }
        }
        .task {
            await library.load()
            albums = await library.loadAlbums()
        }
    }

    private var grid: some View {
        ScrollView {
            if library.isLoading && library.items.isEmpty {
                ProgressView()
                    .tint(Palette.accent)
                    .padding(.top, 60)
            } else {
                LazyVGrid(columns: columns, spacing: 3) {
                    ForEach(library.items) { item in
                        Button {
                            onSelect(item)
                        } label: {
                            VideoCell(item: item)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 3)
            }

            if library.usesPlaceholders {
                Text("Showing sample clips — allow photo access to pick your own videos.")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.textTertiary)
                    .multilineTextAlignment(.center)
                    .screenPadding()
                    .padding(.vertical, 16)
            }
        }
        .scrollIndicators(.hidden)
    }

    private var albumList: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                ForEach(albums) { album in
                    Button {
                        activeAlbum = album
                        tab = .recents
                        Task { await library.load(album: album) }
                    } label: {
                        HStack(spacing: 14) {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Palette.surfaceElevated)
                                .frame(width: 52, height: 52)
                                .overlay(
                                    Image(systemName: "rectangle.stack.fill")
                                        .foregroundStyle(Palette.textSecondary)
                                )
                            VStack(alignment: .leading, spacing: 2) {
                                Text(album.title)
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(Palette.textPrimary)
                                Text("\(album.count) videos")
                                    .font(.system(size: 13))
                                    .foregroundStyle(Palette.textSecondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Palette.textTertiary)
                        }
                        .padding(12)
                        .card()
                    }
                    .buttonStyle(PressableButtonStyle())
                }
            }
            .screenPadding()
        }
        .scrollIndicators(.hidden)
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
                    PlaceholderThumbnail(seed: item.id.hashValue)
                }
            }
            .clipped()
            .overlay(alignment: .bottomTrailing) {
                HStack(spacing: 3) {
                    Image(systemName: "video.fill")
                        .font(.system(size: 9, weight: .semibold))
                    Text(item.durationText)
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color.black.opacity(0.5), in: Capsule())
                .padding(5)
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Video, \(item.durationText)")
    }
}

/// Stand-in artwork so the grid reads correctly without photo access.
struct PlaceholderThumbnail: View {
    let seed: Int

    var body: some View {
        let hue = Double(abs(seed) % 60) / 360 + 0.22
        ZStack {
            LinearGradient(
                colors: [
                    Color(hue: hue, saturation: 0.25, brightness: 0.42),
                    Color(hue: hue, saturation: 0.3, brightness: 0.16)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            ArcherSilhouette()
                .fill(Color.black.opacity(0.55))
                .padding(.horizontal, 18)
                .padding(.top, 22)
            TargetFaceView(hit: nil, showsCrosshair: false, showsArrowShaft: false)
                .frame(width: 26, height: 26)
                .offset(x: 30, y: -6)
                .opacity(0.9)
        }
    }
}

#Preview {
    SelectVideoView { _ in }
}
