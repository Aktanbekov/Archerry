import Foundation
import Observation
import Photos
import UIKit

/// One entry in the video grid, backed by a `PHAsset`.
struct VideoItem: Identifiable, Hashable {
    let id: String
    let duration: TimeInterval
    let assetIdentifier: String?
    var thumbnail: UIImage?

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
    /// Set once the first load has finished, so an empty grid can say there
    /// are no videos rather than look like it is still loading.
    private(set) var hasLoaded = false

    var canRead: Bool { authorization == .authorized || authorization == .limited }

    private let imageManager = PHCachingImageManager()

    func load(limit: Int = 60) async {
        isLoading = true
        defer {
            isLoading = false
            hasLoaded = true
        }

        authorization = await Self.resolveAuthorization()

        guard canRead else {
            items = []
            return
        }

        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = limit
        let result = PHAsset.fetchAssets(with: .video, options: options)

        guard result.count > 0 else {
            items = []
            return
        }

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
    /// daemon never answers), so give up after a few seconds and say access
    /// was not given rather than leave the picker stuck.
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
        guard canRead else { return [] }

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
        isLoading = true
        defer {
            isLoading = false
            hasLoaded = true
        }
        authorization = await Self.resolveAuthorization()
        guard canRead else {
            items = []
            return
        }

        let collections = PHAssetCollection.fetchAssetCollections(
            withLocalIdentifiers: [album.id],
            options: nil
        )
        guard let collection = collections.firstObject else {
            items = []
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
        items = fetched
        await loadThumbnails(for: result)
    }
}
