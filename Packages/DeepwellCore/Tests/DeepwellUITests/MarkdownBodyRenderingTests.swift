import XCTest
import SwiftUI
import DeepwellModel
@testable import DeepwellUI
#if canImport(UIKit)
import UIKit
#elseif os(macOS)
import AppKit
#endif

final class MarkdownBodyRenderingTests: XCTestCase {
    func testSelectableTextBlockPreservesExampleBadgeBackgroundAndCaptionSemiboldFont() throws {
        let attr = MarkdownBody.styledAttributed("**Example** Standalone example in a list item.", stylesListBadge: true)

        let rendered = SelectableTextBlock.makeNSAttributedString(attr, style: .body)

        let badgeBg = rendered.attribute(.backgroundColor, at: 0, effectiveRange: nil)
        XCTAssertNotNil(badgeBg, "Example badge background tint must survive the NSAttributedString bridge")
        XCTAssertNil(rendered.attribute(.backgroundColor, at: 8, effectiveRange: nil))

        #if os(macOS)
        let badgeFont = try XCTUnwrap(rendered.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        let bodyFont = try XCTUnwrap(rendered.attribute(.font, at: 8, effectiveRange: nil) as? NSFont)
        XCTAssertLessThan(badgeFont.pointSize, bodyFont.pointSize, "Example badge font should be caption-sized, not body-sized")
        XCTAssertEqual(bodyFont.pointSize, TextBlockStyle.body.fontSize, accuracy: 0.1)
        let badgeTraits = badgeFont.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]
        let badgeWeight = (badgeTraits?[.weight] as? CGFloat) ?? 0
        XCTAssertGreaterThanOrEqual(badgeWeight, NSFont.Weight.semibold.rawValue - 0.05)
        #endif
    }

    func testSelectableTextBlockPreservesSolutionBadgeAndSuperscriptCitations() throws {
        let attr = MarkdownBody.styledAttributed(
            "\(ArticleBlocks.badgeMarker)**Solution** **Evals:** Works best with structured fields.[19](#note-19) Evidence [1]. See section [2](#installation).",
            stylesListBadge: true,
            headingFragments: ["installation"]
        )

        let rendered = SelectableTextBlock.makeNSAttributedString(attr, style: .body)

        XCTAssertNotNil(rendered.attribute(.backgroundColor, at: 0, effectiveRange: nil))
        XCTAssertNil(rendered.attribute(.backgroundColor, at: 9, effectiveRange: nil))

        let nsString = rendered.string as NSString
        let refIndex = nsString.range(of: "19").location
        let fnIndex = nsString.range(of: "[1]").location
        let sectionIndex = nsString.range(of: "2").location

        let refOffset = try XCTUnwrap(rendered.attribute(.baselineOffset, at: refIndex, effectiveRange: nil) as? CGFloat)
        let fnOffset = try XCTUnwrap(rendered.attribute(.baselineOffset, at: fnIndex, effectiveRange: nil) as? CGFloat)
        XCTAssertEqual(refOffset, TextBlockStyle.body.citationBaselineOffset, accuracy: 0.1)
        XCTAssertEqual(fnOffset, TextBlockStyle.body.citationBaselineOffset, accuracy: 0.1)
        XCTAssertNil(rendered.attribute(.baselineOffset, at: sectionIndex, effectiveRange: nil))

        #if os(macOS)
        let badgeFont = try XCTUnwrap(rendered.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        let bodyFont = try XCTUnwrap(rendered.attribute(.font, at: 20, effectiveRange: nil) as? NSFont)
        let refFont = try XCTUnwrap(rendered.attribute(.font, at: refIndex, effectiveRange: nil) as? NSFont)
        let sectionFont = try XCTUnwrap(rendered.attribute(.font, at: sectionIndex, effectiveRange: nil) as? NSFont)
        XCTAssertLessThan(badgeFont.pointSize, bodyFont.pointSize)
        XCTAssertEqual(refFont.pointSize, TextBlockStyle.body.citationFontSize, accuracy: 0.1)
        XCTAssertEqual(sectionFont.pointSize, bodyFont.pointSize, accuracy: 0.1)
        #endif
    }

    #if os(macOS)
    @MainActor
    func testListMarkerAlignsWithFirstLineOfSelectableTextBlock() throws {
        let longText = "First line of a long bullet that wraps onto multiple lines inside a narrow reader column."
        let view = MarkdownBody(
            blocks: [
                .bullet(longText, indent: 0),
                .numbered("1.", longText, indent: 0),
            ],
            overlay: nil,
            onHighlight: { _ in },
            onAnnotate: { _ in },
            onWord: { _ in }
        )
        .frame(width: 240, alignment: .leading)

        let hosting = NSHostingView(rootView: view)
        let size = hosting.fittingSize
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()

        func findTextViews(in view: NSView) -> [NSTextView] {
            var out: [NSTextView] = []
            if let tv = view as? NSTextView { out.append(tv) }
            for sub in view.subviews { out.append(contentsOf: findTextViews(in: sub)) }
            return out
        }

        let textViews = findTextViews(in: hosting)
        XCTAssertEqual(textViews.count, 2, "Expected two SelectableTextBlock NSTextViews for bullet and numbered rows")
        let firstTV = textViews[0]
        let secondTV = textViews[1]
        let firstFrame = firstTV.convert(firstTV.bounds, to: hosting)
        let secondFrame = secondTV.convert(secondTV.bounds, to: hosting)
        // Distance from top of hosting view to top of first text view.
        let topOffset: CGFloat = hosting.isFlipped
            ? firstFrame.minY
            : hosting.bounds.maxY - firstFrame.maxY
        XCTAssertLessThan(abs(topOffset), 3.0, "First bullet's text view should start at top of row, not pushed down below the bullet (topOffset=\(topOffset))")
        // Gap between the two list rows should match the tight list spacing (8pt), not 8pt + a misaligned baseline offset.
        let verticalGap: CGFloat = hosting.isFlipped
            ? secondFrame.minY - firstFrame.maxY
            : firstFrame.minY - secondFrame.maxY
        XCTAssertEqual(verticalGap, 8.0, accuracy: 3.0, "Numbered row should align with its marker without an extra baseline gap (gap=\(verticalGap))")

        // Verify the alignment guide matches the native NSTextView's first-line glyph baseline.
        let layoutManager = try XCTUnwrap(firstTV.layoutManager)
        let container = try XCTUnwrap(firstTV.textContainer)
        layoutManager.ensureLayout(for: container)
        let nativeFirstBaseline = layoutManager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil).minY
            + layoutManager.location(forGlyphAt: 0).y
        let computedBaseline = SelectableTextBlock.firstBaselineOffset(
            for: MarkdownBody.styledAttributed(longText, stylesListBadge: true),
            style: .body,
            width: firstTV.bounds.width
        )
        XCTAssertEqual(computedBaseline, nativeFirstBaseline, accuracy: 0.5)
    }

    func testFirstBaselineOffsetTracksActualFirstLineFont() {
        let bodyAttr = MarkdownBody.styledAttributed("Body text in a list item.", stylesListBadge: true)
        let badgeOnlyAttr = MarkdownBody.styledAttributed("**Example**", stylesListBadge: true)
        let bodyBaseline = SelectableTextBlock.firstBaselineOffset(for: bodyAttr, style: .body, width: 240)
        let badgeOnlyBaseline = SelectableTextBlock.firstBaselineOffset(for: badgeOnlyAttr, style: .body, width: 240)
        XCTAssertLessThan(
            badgeOnlyBaseline,
            bodyBaseline - 2.0,
            "When the first rendered line uses only the caption-sized Example badge font, firstBaselineOffset should reflect that line rather than 17pt body text"
        )
    }
    #endif
}
