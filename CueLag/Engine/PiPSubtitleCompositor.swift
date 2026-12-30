import AVFoundation
import CoreImage
import Foundation
import UIKit

/// Real-time GPU Core Image subtitle compositor for progressive MP4 VODs.
/// Keeps portrait inline playback 100% unobstructed (0% overhead), and automatically
/// burns crisp movie-style subtitles onto the video frame whenever entering PiP or Fullscreen!
final class PiPSubtitleCompositor {
    private let subtitleStore: SubtitleStore
    private let lock = NSLock()
    private var burnInEnabled: Bool = false
    private var cachedText: String = ""
    private var cachedSize: CGSize = .zero
    private var cachedOverlay: CIImage?

    init(subtitleStore: SubtitleStore) {
        self.subtitleStore = subtitleStore
    }

    func setBurnInEnabled(_ enabled: Bool) {
        lock.lock()
        burnInEnabled = enabled
        lock.unlock()
    }

    func resetCache() {
        lock.lock()
        cachedText = ""
        cachedSize = .zero
        cachedOverlay = nil
        lock.unlock()
    }

    func makeVideoComposition(for asset: AVAsset) -> AVVideoComposition {
        AVMutableVideoComposition(asset: asset) { [weak self] request in
            let source = request.sourceImage
            guard let self else {
                request.finish(with: source, context: nil)
                return
            }

            self.lock.lock()
            let active = self.burnInEnabled
            self.lock.unlock()

            guard active else {
                request.finish(with: source, context: nil)
                return
            }

            let seconds = request.compositionTime.seconds
            guard seconds.isFinite && seconds >= 0 else {
                request.finish(with: source, context: nil)
                return
            }

            let pts90k = UInt64((seconds * 90000.0).rounded())
            guard let cue = self.subtitleStore.activeCue(atPTS90k: pts90k),
                  !cue.translatedText.isEmpty else {
                request.finish(with: source, context: nil)
                return
            }

            let extent = source.extent
            guard extent.width >= 64, extent.height >= 64 else {
                request.finish(with: source, context: nil)
                return
            }

            if let overlay = self.subtitleOverlayImage(text: cue.translatedText, videoSize: extent.size) {
                let positioned: CIImage
                if extent.origin != .zero {
                    positioned = overlay.transformed(by: CGAffineTransform(translationX: extent.origin.x, y: extent.origin.y))
                } else {
                    positioned = overlay
                }
                let composited = positioned.composited(over: source).cropped(to: extent)
                request.finish(with: composited, context: nil)
            } else {
                request.finish(with: source, context: nil)
            }
        }
    }

    private func subtitleOverlayImage(text: String, videoSize: CGSize) -> CIImage? {
        lock.lock()
        if cachedText == text && cachedSize == videoSize, let cached = cachedOverlay {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let rendered = renderPillCIImage(text: text, canvasSize: videoSize)

        lock.lock()
        cachedText = text
        cachedSize = videoSize
        cachedOverlay = rendered
        lock.unlock()
        return rendered
    }

    private func renderPillCIImage(text: String, canvasSize: CGSize) -> CIImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = false

        let renderer = UIGraphicsImageRenderer(size: canvasSize, format: format)
        let uiImage = renderer.image { ctx in
            let cgCtx = ctx.cgContext
            cgCtx.clear(CGRect(origin: .zero, size: canvasSize))

            // Scale font cleanly to shorter video dimension so both 16:9 landscape and 9:16 vertical videos stay crisp!
            let shortSide = min(canvasSize.width, canvasSize.height)
            let fontSize = max(18.0, min(48.0, shortSide * 0.06))
            let font = UIFont.systemFont(ofSize: fontSize, weight: .bold)

            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            paragraph.lineBreakMode = .byWordWrapping

            let shadow = NSShadow()
            shadow.shadowColor = UIColor.black.withAlphaComponent(0.9)
            shadow.shadowBlurRadius = 4
            shadow.shadowOffset = CGSize(width: 0, height: 1)

            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: UIColor.white,
                .paragraphStyle: paragraph,
                .shadow: shadow
            ]

            let maxTextWidth = canvasSize.width * 0.88
            let attributed = NSAttributedString(string: text, attributes: attrs)
            let bounds = attributed.boundingRect(
                with: CGSize(width: maxTextWidth, height: canvasSize.height * 0.34),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                context: nil
            ).integral

            let padH = fontSize * 0.55
            let padV = fontSize * 0.28
            let pillWidth = min(canvasSize.width * 0.94, bounds.width + padH * 2)
            let pillHeight = bounds.height + padV * 2
            let bottomMargin = max(14.0, canvasSize.height * 0.045)

            let pillRect = CGRect(
                x: (canvasSize.width - pillWidth) / 2.0,
                y: canvasSize.height - pillHeight - bottomMargin,
                width: pillWidth,
                height: pillHeight
            )

            let pillPath = UIBezierPath(roundedRect: pillRect, cornerRadius: fontSize * 0.32)
            UIColor.black.withAlphaComponent(0.74).setFill()
            pillPath.fill()

            let drawRect = CGRect(
                x: pillRect.minX + padH,
                y: pillRect.minY + padV,
                width: pillRect.width - padH * 2,
                height: pillRect.height - padV * 2
            )
            attributed.draw(in: drawRect)
        }

        if let cgImage = uiImage.cgImage {
            return CIImage(cgImage: cgImage)
        }
        return CIImage(image: uiImage)
    }
}
