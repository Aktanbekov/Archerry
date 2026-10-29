import Foundation
import Observation
import Photos
import UIKit

/// One entry in the video grid. Backed by a `PHAsset` when the library is
/// readable, and by a generated placeholder otherwise so the grid still works.
struct VideoItem: Identifiable, Hashable {
    let id: String
    let duration: TimeInterval
    let assetIdentifier: String?
    var thumbnail: UIImage?

    var isPlaceholder: Bool { assetIdentifier == nil }

    var durationText: String {
        let total = Int(duration.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

@Observable
@MainActor
final class VideoLibrary {
    private(set) var items: [VideoItem] = []
    private(set) var authorization: PHAuthorizationStatus = .notDetermined
    private(set) var isLoading = false

    private let imageManager = PHCachingImageManager()

    var usesPlaceholders: Bool { items.first?.isPlaceholder ?? true }

    func load(limit: Int = 60) async {
        // Show something immediately: the grid should never sit on a spinner
        // while the system decides whether to ask about photo access.
        if items.isEmpty {
            items = Self.placeholderItems()
        }
        isLoading = true
        defer { isLoading = false }

        authorization = await Self.resolveAuthorization()

        guard authorization == .authorized || authorization == .limited else { return }

        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = limit
        let result = PHAsset.fetchAssets(with: .video, options: options)

        guard result.count > 0 else { return }

        var fetched: [VideoItem] = []
        result.enumerateObjects { asset, _, _ in
            fetched.append(
                VideoItem(
                    id: asset.localIdentifier,
                    duration: asset.duration,
                    assetIdentifier: asset.localIdentifier,
                    thumbnail: nil
                )
            )
        }
        items = fetched
        await loadThumbnails(for: result)
    }

    /// The authorization prompt can hang (notably on a simulator whose TCC
    /// daemon never answers), so give up after a few seconds and carry on
    /// with sample clips rather than leaving the picker stuck.
    private static func resolveAuthorization(timeout: TimeInterval = 4) async -> PHAuthorizationStatus {
        let current = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard current == .notDetermined else { return current }

        return await withTaskGroup(of: PHAuthorizationStatus?.self) { group in
            group.addTask {
                await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? .notDetermined
        }
    }

    fileprivate func loadThumbnails(for result: PHFetchResult<PHAsset>) async {
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        let size = CGSize(width: 320, height: 320)

        result.enumerateObjects { [weak self] asset, _, _ in
            guard let self else { return }
            self.imageManager.requestImage(
                for: asset,
                targetSize: size,
                contentMode: .aspectFill,
                options: options
            ) { image, _ in
                guard let image else { return }
                // Thumbnails arrive one at a time, so each hop back to the
                // main actor updates just its own row.
                Task { @MainActor in
                    guard let index = self.items.firstIndex(where: { $0.id == asset.localIdentifier })
                    else { return }
                    self.items[index].thumbnail = image
                }
            }
        }
    }

    /// Stand-ins so the picker is demonstrable without a photo library.
    fileprivate static func placeholderItems(count: Int = 18) -> [VideoItem] {
        (0..<count).map { index in
            VideoItem(
                id: "placeholder-\(index)",
                duration: [8, 13, 18, 24].map(Double.init)[index % 4],
                assetIdentifier: nil,
                thumbnail: nil
            )
        }
    }
}

// MARK: - Albums

struct AlbumSummary: Identifiable, Hashable {
    let id: String
    let title: String
    let count: Int
}

extension VideoLibrary {
    /// User albums that contain at least one video.
    func loadAlbums() async -> [AlbumSummary] {
        guard authorization == .authorized || authorization == .limited else {
            return [
                AlbumSummary(id: "placeholder-recents", title: "Recents", count: 18),
                AlbumSummary(id: "placeholder-training", title: "Training", count: 9),
                AlbumSummary(id: "placeholder-comps", title: "Competitions", count: 4)
            ]
        }

        let options = PHFetchOptions()
        let userAlbums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: options)
        let smartAlbums = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .any, options: options)

        var summaries: [AlbumSummary] = []
        for collections in [smartAlbums, userAlbums] {
            collections.enumerateObjects { collection, _, _ in
                let videoOptions = PHFetchOptions()
                videoOptions.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.video.rawValue)
                let count = PHAsset.fetchAssets(in: collection, options: videoOptions).count
                guard count > 0, let title = collection.localizedTitle else { return }
                summaries.append(
                    AlbumSummary(id: collection.localIdentifier, title: title, count: count)
                )
            }
        }
        return summaries
    }

    /// Replaces the grid contents with the videos in one album.
    func load(album: AlbumSummary) async {
        guard authorization == .authorized || authorization == .limited else {
            items = Self.placeholderItems()
            return
        }

        let collections = PHAssetCollection.fetchAssetCollections(
            withLocalIdentifiers: [album.id],
            options: nil
        )
        guard let collection = collections.firstObject else {
            items = Self.placeholderItems()
            return
        }

        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.video.rawValue)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let result = PHAsset.fetchAssets(in: collection, options: options)

        var fetched: [VideoItem] = []
        result.enumerateObjects { asset, _, _ in
            fetched.append(
                VideoItem(
                    id: asset.localIdentifier,
                    duration: asset.duration,
                    assetIdentifier: asset.localIdentifier,
                    thumbnail: nil
                )
            )
        }
        items = fetched.isEmpty ? Self.placeholderItems() : fetched
        await loadThumbnails(for: result)
    }
}
