import BackgroundAssets
import ExtensionFoundation
import StoreKit

/// Apple-hosted Managed Background Assets downloader extension.
/// Enforces a strict on-demand policy: no language pack is ever downloaded automatically at
/// install or update time; packs download only when the user taps Download in Settings → Languages.
@main
struct CursiveAssetDownloader: StoreDownloaderExtension {
    func shouldDownload(_: AssetPack) -> Bool {
        false
    }
}
