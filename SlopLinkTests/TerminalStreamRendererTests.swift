import UIKit
import XCTest

@testable import SlopLink

final class TerminalStreamRendererTests: XCTestCase {
    @MainActor
    func testTerminalAppearanceFollowsSystemLightAndDarkModes() throws {
        let view = CodexTerminalView(
            frame: .zero,
            font: .monospacedSystemFont(ofSize: 12, weight: .regular)
        )

        view.applyTerminalAppearance(.light)

        XCTAssertEqual(view.appliedTerminalAppearance, .light)
        XCTAssertTrue(view.nativeBackgroundColor.isEqual(TerminalAppearance.light.backgroundColor))
        XCTAssertTrue(view.nativeForegroundColor.isEqual(TerminalAppearance.light.foregroundColor))
        XCTAssertTrue(view.caretColor.isEqual(TerminalAppearance.light.accentColor))
        XCTAssertTrue(
            UIColor(cgColor: try XCTUnwrap(view.layer.backgroundColor))
                .isEqual(TerminalAppearance.light.backgroundColor)
        )

        view.applyTerminalAppearance(.dark)

        XCTAssertEqual(view.appliedTerminalAppearance, .dark)
        XCTAssertTrue(view.nativeBackgroundColor.isEqual(TerminalAppearance.dark.backgroundColor))
        XCTAssertTrue(view.nativeForegroundColor.isEqual(TerminalAppearance.dark.foregroundColor))
        XCTAssertTrue(view.caretColor.isEqual(TerminalAppearance.dark.accentColor))
    }

    func testTerminalAppearancesProvideDistinctCompleteANSIPalettes() {
        XCTAssertEqual(TerminalAppearance.light.ansiColors.count, 16)
        XCTAssertEqual(TerminalAppearance.dark.ansiColors.count, 16)
        XCTAssertNotEqual(TerminalAppearance.light.ansiColors, TerminalAppearance.dark.ansiColors)
    }

    @MainActor
    func testHardwareKeyboardHidesAndRestoresTerminalKeyboardChrome() throws {
        let view = CodexTerminalView(
            frame: .zero,
            font: .monospacedSystemFont(ofSize: 12, weight: .regular)
        )
        let accessory = try XCTUnwrap(view.inputAccessoryView)
        let customInput = UIView()
        view.inputView = customInput

        view.applyHardwareKeyboardConnectionState(true)

        XCTAssertNil(view.inputAccessoryView)
        XCTAssertNil(view.inputView)

        view.applyHardwareKeyboardConnectionState(false)

        XCTAssertTrue(view.inputAccessoryView === accessory)
        XCTAssertTrue(view.inputView === customInput)
    }

    @MainActor
    func testTerminalOptionMetaShortcutUpdatesTheAppSetting() {
        let view = CodexTerminalView(
            frame: .zero,
            font: .monospacedSystemFont(ofSize: 12, weight: .regular)
        )
        var persistedValue: Bool?
        view.setOptionAsMetaKey(false)
        view.onOptionAsMetaKeyChange = { persistedValue = $0 }

        view.toggleOptionAsMetaKeyFromKeyboard()

        XCTAssertTrue(view.optionAsMetaKey)
        XCTAssertEqual(persistedValue, true)
        XCTAssertTrue(
            view.keyCommands?.contains(where: {
                $0.input == "o" && $0.modifierFlags == [.command, .alternate]
            }) == true
        )
    }

    func testRawEmulatorBufferPreservesControlTrafficAcrossChunks() {
        var buffer = TerminalEmulatorBuffer()

        buffer.append("before\u{1B}[?")
        buffer.append("1049hafter")

        XCTAssertEqual(buffer.text, "before\u{1B}[?1049hafter")
    }

    func testRawEmulatorBufferTrimsAtAUnicodeBoundary() {
        var buffer = TerminalEmulatorBuffer()

        buffer.append("ab🙂cd", byteLimit: 6)

        XCTAssertEqual(buffer.text, "🙂cd")
        XCTAssertEqual(buffer.text.utf8.count, 6)
    }

    func testRawEmulatorBufferKeepsItsByteCountAfterUnicodeTrimming() {
        var buffer = TerminalEmulatorBuffer()

        buffer.append("ab🙂cd", byteLimit: 6)
        buffer.append("ef", byteLimit: 6)
        buffer.append("gh", byteLimit: 6)

        XCTAssertEqual(buffer.text, "cdefgh")
        XCTAssertEqual(buffer.text.utf8.count, 6)
        XCTAssertEqual(buffer.retainedByteRange, 6..<12)
    }

    func testTerminalFeedStateAppendsWithoutRefeedingAfterPrefixTrimming() {
        var state = TerminalFeedState()
        var buffer = TerminalEmulatorBuffer()

        buffer.append("abcdef", byteLimit: 6)
        XCTAssertEqual(state.update(with: buffer), .append("abcdef"))

        buffer.append("gh", byteLimit: 6)
        XCTAssertEqual(buffer.text, "cdefgh")
        XCTAssertEqual(state.update(with: buffer), .append("gh"))

        buffer.append("ij", byteLimit: 6)
        XCTAssertEqual(buffer.text, "efghij")
        XCTAssertEqual(state.update(with: buffer), .append("ij"))
        XCTAssertEqual(state.update(with: buffer), .none)
    }

    func testTerminalFeedStateUsesOffsetsWhenRetainedTextIsIdentical() {
        var state = TerminalFeedState()
        var buffer = TerminalEmulatorBuffer()

        buffer.append("aaaa", byteLimit: 4)
        XCTAssertEqual(state.update(with: buffer), .append("aaaa"))

        buffer.append("a", byteLimit: 4)
        XCTAssertEqual(buffer.text, "aaaa")
        XCTAssertEqual(state.update(with: buffer), .append("a"))
    }

    func testTerminalFeedStateRehydratesOnceWhenConsumerFallsBehind() {
        var state = TerminalFeedState()
        var buffer = TerminalEmulatorBuffer()

        buffer.append("abcdef", byteLimit: 6)
        XCTAssertEqual(state.update(with: buffer), .append("abcdef"))

        buffer.append("ghijklmnop", byteLimit: 6)
        XCTAssertEqual(buffer.text, "klmnop")
        XCTAssertEqual(state.update(with: buffer), .reset("klmnop"))

        buffer.append("qr", byteLimit: 6)
        XCTAssertEqual(state.update(with: buffer), .append("qr"))
    }

    func testTerminalFeedStateResetsForANewStreamGeneration() {
        var state = TerminalFeedState()
        let initial = TerminalEmulatorBuffer(text: "one two")
        let replacement = TerminalEmulatorBuffer(text: "replacement")

        XCTAssertEqual(state.update(with: initial), .append("one two"))
        XCTAssertEqual(state.update(with: replacement), .reset("replacement"))
    }

    func testTerminalAccessibilitySummaryBoundsWorkAndPreservesRecentLines() {
        let output = (0..<100).map { "line-\($0)" }.joined(separator: "\n")

        let summary = TerminalAccessibilitySummary(output: output)

        XCTAssertTrue(summary.isTruncated)
        XCTAssertEqual(summary.excerpt.split(separator: "\n").count, 12)
        XCTAssertTrue(summary.excerpt.hasSuffix("line-99"))
    }

    func testTerminalAccessibilitySummaryKeepsShortOutputVerbatim() {
        let summary = TerminalAccessibilitySummary(output: "first\nsecond\n")

        XCTAssertFalse(summary.isTruncated)
        XCTAssertEqual(summary.excerpt, "first\nsecond\n")
    }

    func testPreservesSplitANSIColorSequences() throws {
        var renderer = TerminalStreamRenderer()
        XCTAssertEqual(renderer.ingest("plain \u{1B}[3").plainText, "plain ")

        let output = renderer.ingest("1mred\u{1B}[0m\n")

        XCTAssertEqual(output.plainText, "plain red\n")
        let red = try XCTUnwrap(output.runs.first { $0.text == "red" })
        XCTAssertEqual(red.style.foreground, .indexed(1))
        XCTAssertEqual(output.runs.last?.style, TerminalTextStyle())
    }

    func testPreservesTextAttributesAndSelectiveResets() throws {
        var renderer = TerminalStreamRenderer()
        let output = renderer.ingest(
            "\u{1B}[1;2;3;4;7;9;31;44mstyled"
                + "\u{1B}[22;23;24;27;29;39;49m plain"
        )

        let styled = try XCTUnwrap(output.runs.first { $0.text == "styled" })
        XCTAssertEqual(styled.style.foreground, .indexed(1))
        XCTAssertEqual(styled.style.background, .indexed(4))
        XCTAssertTrue(styled.style.isBold)
        XCTAssertTrue(styled.style.isDim)
        XCTAssertTrue(styled.style.isItalic)
        XCTAssertTrue(styled.style.isUnderlined)
        XCTAssertTrue(styled.style.isInverse)
        XCTAssertTrue(styled.style.isStruckThrough)
        XCTAssertEqual(output.runs.last?.style, TerminalTextStyle())
    }

    func testSupportsIndexedAndTrueColorForms() throws {
        var renderer = TerminalStreamRenderer()
        let output = renderer.ingest(
            "\u{1B}[38;5;196;48;2;1;2;3mindexed\u{1B}[0m "
                + "\u{1B}[38:2::12:34:56mtrue"
        )

        let indexed = try XCTUnwrap(output.runs.first { $0.text == "indexed" })
        XCTAssertEqual(indexed.style.foreground, .indexed(196))
        XCTAssertEqual(indexed.style.background, .rgb(red: 1, green: 2, blue: 3))
        let trueColor = try XCTUnwrap(output.runs.first { $0.text == "true" })
        XCTAssertEqual(trueColor.style.foreground, .rgb(red: 12, green: 34, blue: 56))
    }

    func testCarriageReturnReplacesProgressLineAndStyle() throws {
        var renderer = TerminalStreamRenderer()
        XCTAssertEqual(
            renderer.ingest("\u{1B}[31mLoading 10%\r").plainText,
            "Loading 10%"
        )

        let output = renderer.ingest("\u{1B}[32mLoading 90%\u{1B}[0m\nDone\n")

        XCTAssertEqual(output.plainText, "Loading 90%\nDone\n")
        let progress = try XCTUnwrap(output.runs.first { $0.text == "Loading 90%" })
        XCTAssertEqual(progress.style.foreground, .indexed(2))
    }

    func testBackspaceEditsCurrentStyledLine() {
        var renderer = TerminalStreamRenderer()
        let output = renderer.ingest("\u{1B}[35mcodexx\u{8}\u{1B}[0m\n")

        XCTAssertEqual(output.plainText, "codex\n")
        XCTAssertEqual(output.runs.first?.text, "codex")
        XCTAssertEqual(output.runs.first?.style.foreground, .indexed(5))
    }

    func testFiltersNonPresentationControlTraffic() {
        var renderer = TerminalStreamRenderer()
        let output = renderer.ingest(
            "before\u{1B}]0;window title\u{7}after\u{1B}[2K\n"
        )

        XCTAssertEqual(output.plainText, "beforeafter\n")
        XCTAssertEqual(output.runs.count, 1)
        XCTAssertEqual(output.runs.first?.style, TerminalTextStyle())
    }

    func testTrimmingKeepsCompleteStyledLines() {
        var renderer = TerminalStreamRenderer()
        let output = renderer.ingest(
            "\u{1B}[31mfirst\n\u{1B}[32msecond\n\u{1B}[34mthird",
            byteLimit: 13
        )

        XCTAssertEqual(output.plainText, "second\nthird")
        XCTAssertEqual(output.runs.first?.style.foreground, .indexed(2))
        XCTAssertEqual(output.runs.last?.style.foreground, .indexed(4))
    }
}
