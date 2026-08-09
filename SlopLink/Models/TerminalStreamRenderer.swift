import Foundation

/// The bounded raw PTY stream used to rehydrate a terminal emulator view.
///
/// The sanitized transcript below remains useful for accessibility and
/// diagnostics, but a VT emulator must receive the original escape stream.
struct TerminalEmulatorBuffer: Equatable, Sendable {
    static let defaultByteLimit = 2 * 1_024 * 1_024
    static let empty = TerminalEmulatorBuffer()

    /// Identifies one continuous PTY byte stream. A newly-created buffer gets
    /// a new identifier even when its retained text happens to match an older
    /// terminal session.
    let streamIdentifier = UUID()
    private(set) var text = ""
    private var retainedStartByteOffset: UInt64 = 0
    private var streamEndByteOffset: UInt64 = 0
    private var byteCount = 0

    /// The absolute UTF-8 byte range represented by `text` in this stream.
    var retainedByteRange: Range<UInt64> {
        retainedStartByteOffset..<streamEndByteOffset
    }

    init(text: String = "") {
        self.text = text
        byteCount = text.utf8.count
        streamEndByteOffset = UInt64(byteCount)
        trim(to: Self.defaultByteLimit)
    }

    mutating func append(_ chunk: String, byteLimit: Int = Self.defaultByteLimit) {
        guard !chunk.isEmpty else { return }
        let appendedByteCount = chunk.utf8.count
        byteCount += appendedByteCount
        streamEndByteOffset += UInt64(appendedByteCount)
        text.append(chunk)
        trim(to: max(0, byteLimit))
    }

    private mutating func trim(to byteLimit: Int) {
        var bytesToDrop = max(0, byteCount - byteLimit)
        guard bytesToDrop > 0 else { return }

        var boundary = text.startIndex
        var droppedByteCount = 0
        while boundary < text.endIndex, bytesToDrop > 0 {
            let next = text.index(after: boundary)
            let characterByteCount = text[boundary..<next].utf8.count
            bytesToDrop -= characterByteCount
            droppedByteCount += characterByteCount
            boundary = next
        }
        text.removeSubrange(..<boundary)
        byteCount -= droppedByteCount
        retainedStartByteOffset += UInt64(droppedByteCount)
    }
}

enum TerminalTextColor: Equatable, Sendable {
    case indexed(UInt8)
    case rgb(red: UInt8, green: UInt8, blue: UInt8)
}

struct TerminalTextStyle: Equatable, Sendable {
    var foreground: TerminalTextColor?
    var background: TerminalTextColor?
    var isBold = false
    var isDim = false
    var isItalic = false
    var isUnderlined = false
    var isInverse = false
    var isStruckThrough = false
}

struct TerminalTextRun: Equatable, Sendable {
    var text: String
    var style: TerminalTextStyle
}

struct TerminalRenderedText: Equatable, Sendable {
    var plainText: String
    var runs: [TerminalTextRun]

    static func plain(_ text: String) -> TerminalRenderedText {
        TerminalRenderedText(
            plainText: text,
            runs: text.isEmpty ? [] : [TerminalTextRun(text: text, style: TerminalTextStyle())]
        )
    }
}

/// A bounded, text-oriented renderer for remote PTY output.
///
/// This is intentionally smaller than a VT emulator. It preserves ANSI SGR
/// presentation while filtering cursor/OSC control traffic and maintaining a
/// plain transcript for accessibility, selection, and tests.
struct TerminalStreamRenderer: Sendable {
    private enum EscapeState: Sendable {
        case normal
        case escape
        case controlSequence
        case operatingSystemCommand
        case operatingSystemCommandEscape
    }

    private var state: EscapeState = .normal
    private var controlSequence = ""
    private var activeStyle = TerminalTextStyle()
    private var history: [TerminalTextRun] = []
    private var currentLine: [TerminalTextRun] = []
    private var carriageReturnPending = false

    mutating func ingest(
        _ text: String,
        byteLimit: Int = 2 * 1_024 * 1_024
    ) -> TerminalRenderedText {
        for scalar in text.unicodeScalars {
            ingest(scalar)
        }
        trimHistory(to: max(0, byteLimit))
        return renderedText
    }

    private var renderedText: TerminalRenderedText {
        var runs: [TerminalTextRun] = []
        runs.reserveCapacity(history.count + currentLine.count)
        for run in history {
            Self.append(run.text, style: run.style, to: &runs)
        }
        for run in currentLine {
            Self.append(run.text, style: run.style, to: &runs)
        }
        var plainText = ""
        plainText.reserveCapacity(runs.reduce(into: 0) { $0 += $1.text.utf8.count })
        for run in runs {
            plainText.append(run.text)
        }
        return TerminalRenderedText(
            plainText: plainText,
            runs: runs
        )
    }

    private mutating func ingest(_ scalar: Unicode.Scalar) {
        switch state {
        case .normal:
            ingestVisible(scalar)
        case .escape:
            switch scalar.value {
            case 0x5B:  // [
                controlSequence = ""
                state = .controlSequence
            case 0x5D:  // ]
                state = .operatingSystemCommand
            default:
                state = .normal
            }
        case .controlSequence:
            if (0x40...0x7E).contains(scalar.value) {
                if scalar.value == 0x6D { applySGR(controlSequence) }  // m
                controlSequence = ""
                state = .normal
            } else if controlSequence.unicodeScalars.count < 256 {
                controlSequence.unicodeScalars.append(scalar)
            }
        case .operatingSystemCommand:
            if scalar.value == 0x07 || scalar.value == 0x9C {
                state = .normal
            } else if scalar.value == 0x1B {
                state = .operatingSystemCommandEscape
            }
        case .operatingSystemCommandEscape:
            state = scalar.value == 0x5C ? .normal : .operatingSystemCommand
        }
    }

    private mutating func ingestVisible(_ scalar: Unicode.Scalar) {
        if carriageReturnPending {
            carriageReturnPending = false
            if scalar.value != 0x0A { currentLine.removeAll(keepingCapacity: true) }
        }

        switch scalar.value {
        case 0x1B:
            state = .escape
        case 0x9B:
            controlSequence = ""
            state = .controlSequence
        case 0x9D:
            state = .operatingSystemCommand
        case 0x0D:
            carriageReturnPending = true
        case 0x0A:
            for run in currentLine {
                Self.append(run.text, style: run.style, to: &history)
            }
            Self.append("\n", style: activeStyle, to: &history)
            currentLine.removeAll(keepingCapacity: true)
        case 0x08, 0x7F:
            removeLastCharacter()
        case 0x09:
            Self.append("\t", style: activeStyle, to: &currentLine)
        case 0x20...0x7E, 0xA0...0x10_FFFF:
            var text = ""
            text.unicodeScalars.append(scalar)
            Self.append(text, style: activeStyle, to: &currentLine)
        default:
            break
        }
    }

    private mutating func removeLastCharacter() {
        while currentLine.last?.text.isEmpty == true { currentLine.removeLast() }
        guard !currentLine.isEmpty else { return }
        currentLine[currentLine.count - 1].text.removeLast()
        if currentLine.last?.text.isEmpty == true { currentLine.removeLast() }
    }

    private mutating func applySGR(_ rawParameters: String) {
        guard !rawParameters.isEmpty else {
            activeStyle = TerminalTextStyle()
            return
        }

        var semicolonParameters: [Int] = []
        let groups = rawParameters.split(separator: ";", omittingEmptySubsequences: false)
        for group in groups {
            if group.contains(":") {
                applySGRParameters(semicolonParameters)
                semicolonParameters.removeAll(keepingCapacity: true)
                applyColonSGR(String(group))
            } else {
                semicolonParameters.append(Int(group) ?? 0)
            }
        }
        applySGRParameters(semicolonParameters)
    }

    private mutating func applyColonSGR(_ rawParameter: String) {
        let parameters =
            rawParameter
            .split(separator: ":", omittingEmptySubsequences: false)
            .map { Int($0) }
        guard let firstParameter = parameters.first, let code = firstParameter else { return }
        guard code == 38 || code == 48, parameters.count >= 3 else {
            applySGRParameters([code])
            return
        }

        let color: TerminalTextColor?
        switch parameters[1] {
        case 5:
            color = parameters.compactMap { $0 }.last.flatMap(Self.indexedColor)
        case 2:
            let components = parameters.dropFirst(2).compactMap { $0 }.suffix(3)
            if components.count == 3 {
                let values = Array(components)
                color = Self.rgbColor(red: values[0], green: values[1], blue: values[2])
            } else {
                color = nil
            }
        default:
            color = nil
        }
        if let color { set(color, foreground: code == 38) }
    }

    private mutating func applySGRParameters(_ parameters: [Int]) {
        guard !parameters.isEmpty else { return }
        var index = 0
        while index < parameters.count {
            let code = parameters[index]
            switch code {
            case 0:
                activeStyle = TerminalTextStyle()
            case 1:
                activeStyle.isBold = true
            case 2:
                activeStyle.isDim = true
            case 3:
                activeStyle.isItalic = true
            case 4, 21:
                activeStyle.isUnderlined = true
            case 7:
                activeStyle.isInverse = true
            case 9:
                activeStyle.isStruckThrough = true
            case 22:
                activeStyle.isBold = false
                activeStyle.isDim = false
            case 23:
                activeStyle.isItalic = false
            case 24:
                activeStyle.isUnderlined = false
            case 27:
                activeStyle.isInverse = false
            case 29:
                activeStyle.isStruckThrough = false
            case 30...37:
                activeStyle.foreground = .indexed(UInt8(code - 30))
            case 39:
                activeStyle.foreground = nil
            case 40...47:
                activeStyle.background = .indexed(UInt8(code - 40))
            case 49:
                activeStyle.background = nil
            case 90...97:
                activeStyle.foreground = .indexed(UInt8(code - 90 + 8))
            case 100...107:
                activeStyle.background = .indexed(UInt8(code - 100 + 8))
            case 38, 48:
                let foreground = code == 38
                guard index + 1 < parameters.count else { break }
                switch parameters[index + 1] {
                case 5 where index + 2 < parameters.count:
                    if let color = Self.indexedColor(parameters[index + 2]) {
                        set(color, foreground: foreground)
                    }
                    index += 2
                case 2 where index + 4 < parameters.count:
                    if let color = Self.rgbColor(
                        red: parameters[index + 2],
                        green: parameters[index + 3],
                        blue: parameters[index + 4]
                    ) {
                        set(color, foreground: foreground)
                    }
                    index += 4
                default:
                    break
                }
            default:
                break
            }
            index += 1
        }
    }

    private mutating func set(_ color: TerminalTextColor?, foreground: Bool) {
        if foreground {
            activeStyle.foreground = color
        } else {
            activeStyle.background = color
        }
    }

    private static func indexedColor(_ value: Int) -> TerminalTextColor? {
        guard (0...255).contains(value) else { return nil }
        return .indexed(UInt8(value))
    }

    private static func rgbColor(red: Int, green: Int, blue: Int) -> TerminalTextColor? {
        guard (0...255).contains(red), (0...255).contains(green), (0...255).contains(blue) else {
            return nil
        }
        return .rgb(red: UInt8(red), green: UInt8(green), blue: UInt8(blue))
    }

    private mutating func trimHistory(to byteLimit: Int) {
        let historyBytes = Self.byteCount(history)
        let currentLineBytes = Self.byteCount(currentLine)
        guard historyBytes + currentLineBytes > byteLimit else { return }

        let targetHistoryBytes = max(0, byteLimit - currentLineBytes)
        if targetHistoryBytes == 0 {
            history.removeAll(keepingCapacity: true)
            Self.keepSuffix(of: &currentLine, byteLimit: byteLimit)
            return
        }

        Self.keepSuffix(of: &history, byteLimit: targetHistoryBytes)
        Self.dropThroughFirstNewline(from: &history)
    }

    private static func byteCount(_ runs: [TerminalTextRun]) -> Int {
        runs.reduce(into: 0) { $0 += $1.text.utf8.count }
    }

    private static func keepSuffix(of runs: inout [TerminalTextRun], byteLimit: Int) {
        var bytesToDrop = max(0, byteCount(runs) - byteLimit)
        while bytesToDrop > 0, !runs.isEmpty {
            let runBytes = runs[0].text.utf8.count
            if runBytes <= bytesToDrop {
                bytesToDrop -= runBytes
                runs.removeFirst()
                continue
            }

            var removedBytes = 0
            var end = runs[0].text.startIndex
            while end < runs[0].text.endIndex, removedBytes < bytesToDrop {
                let next = runs[0].text.index(after: end)
                removedBytes += runs[0].text[end..<next].utf8.count
                end = next
            }
            runs[0].text.removeSubrange(..<end)
            bytesToDrop = 0
        }
    }

    private static func dropThroughFirstNewline(from runs: inout [TerminalTextRun]) {
        guard let runIndex = runs.firstIndex(where: { $0.text.contains("\n") }),
            let newline = runs[runIndex].text.firstIndex(of: "\n")
        else { return }
        if runIndex > 0 { runs.removeFirst(runIndex) }
        let afterNewline = runs[0].text.index(after: newline)
        runs[0].text.removeSubrange(..<afterNewline)
        if runs[0].text.isEmpty { runs.removeFirst() }
    }

    private static func append(
        _ text: String,
        style: TerminalTextStyle,
        to runs: inout [TerminalTextRun]
    ) {
        guard !text.isEmpty else { return }
        if runs.last?.style == style {
            runs[runs.count - 1].text += text
        } else {
            runs.append(TerminalTextRun(text: text, style: style))
        }
    }
}
