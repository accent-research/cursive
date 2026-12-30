import CursiveKeyboardKit
import UIKit
import UniformTypeIdentifiers

/// Share-sheet Action extension (`Copy Clean Link`) that strips tracking parameters offline
/// and copies the cleaned link to the system pasteboard before pasting into apps like Messages.
final class CleanLinkActionViewController: UIViewController {
    private let cardView = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    private var hasProcessed = false
    private var hasFinished = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        setUpCard()
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        view.addGestureRecognizer(tap)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !hasProcessed else { return }
        hasProcessed = true
        Task { @MainActor in
            await processSharedItems()
        }
    }

    private func setUpCard() {
        cardView.layer.cornerRadius = 20
        cardView.layer.cornerCurve = .continuous
        cardView.clipsToBounds = true
        cardView.alpha = 0
        cardView.translatesAutoresizingMaskIntoConstraints = false

        iconView.contentMode = .scaleAspectFit
        iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 28, weight: .semibold)
        iconView.tintColor = .label

        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .label
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 2

        detailLabel.font = .preferredFont(forTextStyle: .footnote)
        detailLabel.adjustsFontForContentSizeCategory = true
        detailLabel.textColor = .secondaryLabel
        detailLabel.textAlignment = .center
        detailLabel.lineBreakMode = .byTruncatingMiddle
        detailLabel.numberOfLines = 2

        let stack = UIStackView(arrangedSubviews: [iconView, titleLabel, detailLabel])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false

        cardView.contentView.addSubview(stack)
        view.addSubview(cardView)
        NSLayoutConstraint.activate([
            cardView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            cardView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            cardView.widthAnchor.constraint(lessThanOrEqualToConstant: 300),
            cardView.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
            cardView.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: cardView.contentView.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: cardView.contentView.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: cardView.contentView.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: cardView.contentView.trailingAnchor, constant: -22),
        ])
    }

    private func processSharedItems() async {
        let payload = await loadSharedPayload()
        let statusTitle = presentResult(URLCleaner.cleanSharePayload(urls: payload.urls, texts: payload.texts))
        UIAccessibility.post(notification: .announcement, argument: statusTitle)
        UIView.animate(withDuration: 0.16) {
            self.cardView.alpha = 1
        }
        try? await Task.sleep(for: .milliseconds(650))
        finish()
    }

    private func loadSharedPayload() async -> (urls: [URL], texts: [String]) {
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        var loadedURLs: [URL] = []
        var loadedTexts: [String] = []
        for item in items {
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
                   let raw = await Self.loadString(from: provider, typeIdentifier: UTType.url.identifier),
                   let url = URL(string: raw)
                {
                    loadedURLs.append(url)
                }
                if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                   let text = await Self.loadString(from: provider, typeIdentifier: UTType.plainText.identifier)
                {
                    loadedTexts.append(text)
                } else if provider.hasItemConformingToTypeIdentifier(UTType.text.identifier),
                          let text = await Self.loadString(from: provider, typeIdentifier: UTType.text.identifier)
                {
                    loadedTexts.append(text)
                }
            }
        }
        return (loadedURLs, loadedTexts)
    }

    private func presentResult(_ result: URLCleaner.ShareResult?) -> String {
        guard let result else {
            let title = String(localized: "No link found", bundle: KeyboardKitStrings.baseBundle)
            iconView.image = UIImage(systemName: "link.badge.plus")
            iconView.tintColor = .secondaryLabel
            titleLabel.text = title
            detailLabel.text = nil
            detailLabel.isHidden = true
            return title
        }
        if let singleURL = result.singleURL {
            UIPasteboard.general.items = [
                [
                    UTType.url.identifier: singleURL,
                    UTType.utf8PlainText.identifier: result.text,
                ],
            ]
        } else {
            UIPasteboard.general.string = result.text
        }
        let title: String
        if result.removedCount > 0 {
            title = String(localized: "Copied clean link", bundle: KeyboardKitStrings.baseBundle)
            iconView.image = UIImage(systemName: "checkmark.circle.fill")
            iconView.tintColor = .systemGreen
        } else {
            title = String(localized: "Copied link", bundle: KeyboardKitStrings.baseBundle)
            iconView.image = UIImage(systemName: "link.circle.fill")
            iconView.tintColor = .label
        }
        titleLabel.text = title
        detailLabel.text = result.text
        detailLabel.isHidden = false
        return title
    }

    @objc private func handleTap() {
        finish()
    }

    private func finish() {
        guard !hasFinished else { return }
        hasFinished = true
        extensionContext?.completeRequest(returningItems: nil)
    }

    nonisolated private static func loadString(from provider: NSItemProvider, typeIdentifier: String) async -> String? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, _ in
                let string: String?
                if let url = item as? URL {
                    string = url.absoluteString
                } else if let nsURL = item as? NSURL {
                    string = nsURL.absoluteString
                } else if let text = item as? String {
                    string = text
                } else if let data = item as? Data {
                    string = String(data: data, encoding: .utf8)
                } else {
                    string = nil
                }
                continuation.resume(returning: string)
            }
        }
    }
}
