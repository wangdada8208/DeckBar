#if os(macOS)
import AppKit
import Foundation

enum MenuBarWidthMeasurement {
    static let horizontalPadding: CGFloat = 20
    static let imageTitleSpacing: CGFloat = 5
    static let fallbackImageWidth: CGFloat = 18

    static var font: NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    }

    static func paragraphStyle() -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byClipping
        style.alignment = .left
        style.lineSpacing = 0
        return style
    }

    static func titleAttributes(font: NSFont = MenuBarWidthMeasurement.font) -> [NSAttributedString.Key: Any] {
        [
            .font: font,
            .paragraphStyle: paragraphStyle()
        ]
    }

    static func width(of text: String, font: NSFont = MenuBarWidthMeasurement.font) -> CGFloat {
        NSAttributedString(string: text, attributes: titleAttributes(font: font)).size().width
    }

    static func statusItemLength(
        referenceText: String,
        font: NSFont = MenuBarWidthMeasurement.font,
        imageWidth: CGFloat = fallbackImageWidth
    ) -> CGFloat {
        let textWidth = width(of: referenceText, font: font)
        return (textWidth + max(imageWidth, fallbackImageWidth) + imageTitleSpacing + horizontalPadding).rounded(.up)
    }
}
#endif
