import GameController
@preconcurrency import SwiftTerm
import SwiftUI
import UIKit

struct TerminalGrid: Equatable {
    var rows: Int
    var columns: Int
}

enum TerminalAppearance: Equatable {
    case light
    case dark

    init(colorScheme: ColorScheme) {
        self = colorScheme == .dark ? .dark : .light
    }

    var backgroundColor: UIColor {
        UIColor.systemBackground.resolvedColor(with: traits)
    }

    var foregroundColor: UIColor {
        UIColor.label.resolvedColor(with: traits)
    }

    var accentColor: UIColor {
        UIColor.systemBlue.resolvedColor(with: traits)
    }

    var selectionBackgroundColor: UIColor {
        accentColor.withAlphaComponent(self == .dark ? 0.34 : 0.22)
    }

    var ansiColors: [SwiftTerm.Color] {
        let palette: [UInt32]
        switch self {
        case .light:
            palette = [
                0x24292F, 0xCF222E, 0x116329, 0x4D2D00,
                0x0969DA, 0x8250DF, 0x1B7C83, 0x6E7781,
                0x57606A, 0xA40E26, 0x1A7F37, 0x633C01,
                0x218BFF, 0xA475F9, 0x3192AA, 0x8C959F,
            ]
        case .dark:
            palette = [
                0x484F58, 0xFF7B72, 0x3FB950, 0xD29922,
                0x58A6FF, 0xBC8CFF, 0x39C5CF, 0xB1BAC4,
                0x6E7681, 0xFFA198, 0x56D364, 0xE3B341,
                0x79C0FF, 0xD2A8FF, 0x56D4DD, 0xF0F6FC,
            ]
        }
        return palette.map(Self.swiftTermColor)
    }

    private var traits: UITraitCollection {
        UITraitCollection(userInterfaceStyle: self == .dark ? .dark : .light)
    }

    private static func swiftTermColor(_ rgb: UInt32) -> SwiftTerm.Color {
        SwiftTerm.Color(
            red: UInt16((rgb >> 16) & 0xFF) * 257,
            green: UInt16((rgb >> 8) & 0xFF) * 257,
            blue: UInt16(rgb & 0xFF) * 257
        )
    }
}

enum TerminalFeedUpdate: Equatable {
    case none
    case append(String)
    case reset(String)
}

struct TerminalFeedState: Equatable {
    private var streamIdentifier: UUID?
    private var nextByteOffset: UInt64?

    mutating func update(with buffer: TerminalEmulatorBuffer) -> TerminalFeedUpdate {
        let retainedRange = buffer.retainedByteRange
        defer {
            streamIdentifier = buffer.streamIdentifier
            nextByteOffset = retainedRange.upperBound
        }

        guard let nextByteOffset, streamIdentifier == buffer.streamIdentifier else {
            if streamIdentifier == nil {
                return buffer.text.isEmpty ? .none : .append(buffer.text)
            }
            return .reset(buffer.text)
        }

        guard nextByteOffset != retainedRange.upperBound else { return .none }
        guard nextByteOffset >= retainedRange.lowerBound,
            nextByteOffset < retainedRange.upperBound
        else {
            // The consumer either fell behind the retained window or the host
            // restarted this stream without changing the terminal surface.
            return .reset(buffer.text)
        }

        let relativeByteOffset = nextByteOffset - retainedRange.lowerBound
        guard relativeByteOffset <= UInt64(Int.max) else {
            return .reset(buffer.text)
        }
        let utf8 = buffer.text.utf8
        let suffixStart = utf8.index(
            utf8.startIndex,
            offsetBy: Int(relativeByteOffset)
        )
        let suffix = String(decoding: utf8[suffixStart...], as: UTF8.self)
        return suffix.isEmpty ? .none : .append(suffix)
    }
}

struct TerminalAccessibilitySummary: Equatable {
    let excerpt: String
    let isTruncated: Bool

    init(output: String) {
        // Bound both the reverse traversal and line splitting. Terminal output
        // can reach multiple MiB and this summary is rebuilt for every chunk.
        let boundedSuffix = output.suffix(601)
        let characterLimitWasApplied = boundedSuffix.count > 600
        let characterTail =
            characterLimitWasApplied
            ? boundedSuffix.dropFirst()
            : boundedSuffix[...]
        let lines = characterTail.split(separator: "\n", omittingEmptySubsequences: false)
        let recentLines = lines.suffix(12)

        excerpt = recentLines.joined(separator: "\n")
        isTruncated = characterLimitWasApplied || recentLines.count < lines.count
    }
}

struct RemoteTerminalSurface: UIViewRepresentable {
    var terminalID: String?
    var rawOutput: TerminalEmulatorBuffer
    var feedsOutput = true
    var isEnabled: Bool
    var fontSize: CGFloat
    @Binding var optionAsMetaKey: Bool
    @Binding var isFocused: Bool
    @Binding var grid: TerminalGrid?
    var focusRequest: Int
    var reportsResize: Bool
    var accessibilityIdentifier: String
    var accessibilityValue: String
    var onInput: (String) -> Void
    var onResize: (String, Int, Int) -> Void
    var onOpenURL: (URL) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            isFocused: $isFocused,
            grid: $grid,
            optionAsMetaKey: $optionAsMetaKey
        )
    }

    func makeUIView(context: Context) -> CodexTerminalView {
        let view = CodexTerminalView(
            frame: .zero,
            font: .monospacedSystemFont(ofSize: fontSize, weight: .regular)
        )
        view.terminalDelegate = context.coordinator
        view.changeScrollback(10_000)
        view.allowMouseReporting = true
        view.linkReporting = .implicit
        view.linkHighlightMode = .hover
        view.backspaceSendsControlH = false
        view.setOptionAsMetaKey(optionAsMetaKey)
        view.caretViewTracksFocus = true
        view.keyboardDismissMode = .interactive
        view.usesSteadyCursor =
            ProcessInfo.processInfo.environment["SLOPLINK_UI_TEST_DEMO"] == "1"
            || ProcessInfo.processInfo.environment["SLOPLINK_UI_TEST_UNLOCK"] == "1"
        if view.usesSteadyCursor {
            let terminal = view.getTerminal()
            terminal.options.cursorStyle = .steadyBlock
            view.cursorStyleChanged(source: terminal, newStyle: .steadyBlock)
        }
        view.onFocusChange = { focused in
            context.coordinator.setFocused(focused)
        }
        view.onOptionAsMetaKeyChange = { enabled in
            context.coordinator.setOptionAsMetaKey(enabled)
        }
        view.beginHardwareKeyboardMonitoring()
        context.coordinator.update(from: self)
        configure(
            view,
            coordinator: context.coordinator,
            appearance: TerminalAppearance(colorScheme: context.environment.colorScheme)
        )
        return view
    }

    func updateUIView(_ view: CodexTerminalView, context: Context) {
        let resumedResizeReporting = context.coordinator.update(from: self)
        configure(
            view,
            coordinator: context.coordinator,
            appearance: TerminalAppearance(colorScheme: context.environment.colorScheme)
        )
        if resumedResizeReporting {
            context.coordinator.reportCurrentSize(of: view)
        }
    }

    static func dismantleUIView(_ view: CodexTerminalView, coordinator: Coordinator) {
        _ = view.resignFirstResponder()
        view.endHardwareKeyboardMonitoring()
        view.terminalDelegate = nil
        view.onFocusChange = nil
        view.onOptionAsMetaKeyChange = nil
    }

    private func configure(
        _ view: CodexTerminalView,
        coordinator: Coordinator,
        appearance: TerminalAppearance
    ) {
        view.applyTerminalAppearance(appearance)
        view.acceptsInput = isEnabled
        view.accessibilityIdentifier = accessibilityIdentifier
        view.accessibilityLabel = String(localized: "Terminal")
        view.accessibilityValue = accessibilityValue
        view.accessibilityHint =
            isEnabled
            ? String(localized: "Focuses terminal input. Typed characters send immediately.")
            : String(localized: "Choose a running terminal first")
        if isEnabled {
            view.accessibilityTraits.remove(.notEnabled)
            view.accessibilityTraits.insert(.button)
        } else {
            view.accessibilityTraits.insert(.notEnabled)
            view.accessibilityTraits.remove(.button)
        }
        view.setOptionAsMetaKey(optionAsMetaKey)

        if view.font.pointSize != fontSize {
            view.font = .monospacedSystemFont(ofSize: fontSize, weight: .regular)
        }

        if feedsOutput {
            coordinator.feed(rawOutput, to: view)
        }
        if isEnabled, isFocused {
            if !view.isFirstResponder || coordinator.lastFocusRequest != focusRequest {
                coordinator.lastFocusRequest = focusRequest
                DispatchQueue.main.async { [weak view] in
                    guard let view, view.acceptsInput else { return }
                    _ = view.becomeFirstResponder()
                }
            }
        } else if view.isFirstResponder {
            _ = view.resignFirstResponder()
        }
    }

    @MainActor
    final class Coordinator: NSObject, @preconcurrency TerminalViewDelegate {
        private var isFocused: Binding<Bool>
        private var grid: Binding<TerminalGrid?>
        private var optionAsMetaKey: Binding<Bool>
        private var feedState = TerminalFeedState()
        private var terminalID: String?
        private var acceptsInput = false
        private var reportsResize = false
        private var lastReportedGrid: TerminalGrid?
        private var onInput: (String) -> Void = { _ in }
        private var onResize: (String, Int, Int) -> Void = { _, _, _ in }
        private var onOpenURL: (URL) -> Void = { _ in }
        var lastFocusRequest = 0

        init(
            isFocused: Binding<Bool>,
            grid: Binding<TerminalGrid?>,
            optionAsMetaKey: Binding<Bool>
        ) {
            self.isFocused = isFocused
            self.grid = grid
            self.optionAsMetaKey = optionAsMetaKey
        }

        @discardableResult
        func update(from surface: RemoteTerminalSurface) -> Bool {
            let wasReportingResize = reportsResize
            isFocused = surface.$isFocused
            grid = surface.$grid
            optionAsMetaKey = surface.$optionAsMetaKey
            terminalID = surface.terminalID
            acceptsInput = surface.isEnabled
            reportsResize = surface.reportsResize
            onInput = surface.onInput
            onResize = surface.onResize
            onOpenURL = surface.onOpenURL
            if reportsResize, !wasReportingResize {
                lastReportedGrid = nil
            }
            return reportsResize && !wasReportingResize
        }

        func feed(_ output: TerminalEmulatorBuffer, to view: CodexTerminalView) {
            switch feedState.update(with: output) {
            case .none:
                break
            case .append(let chunk):
                view.feed(text: chunk)
            case .reset(let replacement):
                view.getTerminal().resetToInitialState()
                if !replacement.isEmpty { view.feed(text: replacement) }
            }
        }

        func setFocused(_ focused: Bool) {
            if isFocused.wrappedValue != focused {
                isFocused.wrappedValue = focused
            }
        }

        func setOptionAsMetaKey(_ enabled: Bool) {
            if optionAsMetaKey.wrappedValue != enabled {
                optionAsMetaKey.wrappedValue = enabled
            }
        }

        func reportCurrentSize(of view: CodexTerminalView) {
            let terminal = view.getTerminal()
            sizeChanged(source: view, newCols: terminal.cols, newRows: terminal.rows)
        }

        func sizeChanged(source: SwiftTerm.TerminalView, newCols: Int, newRows: Int) {
            guard newCols > 0, newRows > 0 else { return }
            let measuredGrid = TerminalGrid(rows: newRows, columns: newCols)
            let measuredTerminalID = terminalID
            DispatchQueue.main.async { [weak self] in
                guard let self, self.terminalID == measuredTerminalID else { return }
                if self.grid.wrappedValue != measuredGrid {
                    self.grid.wrappedValue = measuredGrid
                }
                guard self.reportsResize,
                    measuredGrid != self.lastReportedGrid,
                    let terminalID = self.terminalID
                else { return }
                self.lastReportedGrid = measuredGrid
                self.onResize(terminalID, newRows, newCols)
            }
        }

        func setTerminalTitle(source: SwiftTerm.TerminalView, title: String) {}

        func hostCurrentDirectoryUpdate(source: SwiftTerm.TerminalView, directory: String?) {}

        func send(source: SwiftTerm.TerminalView, data: ArraySlice<UInt8>) {
            guard acceptsInput, !data.isEmpty else { return }
            onInput(String(decoding: data, as: UTF8.self))
        }

        func scrolled(source: SwiftTerm.TerminalView, position: Double) {}

        func requestOpenLink(
            source: SwiftTerm.TerminalView,
            link: String,
            params: [String: String]
        ) {
            guard let url = URL(string: link),
                let scheme = url.scheme?.lowercased(),
                scheme == "https" || scheme == "http"
            else { return }
            onOpenURL(url)
        }

        func rangeChanged(source: SwiftTerm.TerminalView, startY: Int, endY: Int) {}
    }
}

final class CodexTerminalView: SwiftTerm.TerminalView {
    var acceptsInput = false
    var onFocusChange: ((Bool) -> Void)?
    var onOptionAsMetaKeyChange: ((Bool) -> Void)?
    var usesSteadyCursor = false
    private(set) var appliedTerminalAppearance: TerminalAppearance?
    private var isMonitoringHardwareKeyboard = false
    private var hardwareKeyboardConnected = false
    private var softwareKeyboardAccessoryView: UIView?
    private var softwareKeyboardInputView: UIView?

    func applyTerminalAppearance(_ appearance: TerminalAppearance) {
        guard appliedTerminalAppearance != appearance else { return }

        nativeForegroundColor = appearance.foregroundColor
        nativeBackgroundColor = appearance.backgroundColor
        backgroundColor = appearance.backgroundColor
        layer.backgroundColor = appearance.backgroundColor.cgColor
        caretColor = appearance.accentColor
        selectionHandleColor = appearance.accentColor
        selectedTextBackgroundColor = appearance.selectionBackgroundColor
        getTerminal().ansi256PaletteStrategy = .base16Lab
        installColors(appearance.ansiColors)
        appliedTerminalAppearance = appearance
        setNeedsDisplay()
    }

    func beginHardwareKeyboardMonitoring() {
        guard !isMonitoringHardwareKeyboard else { return }
        isMonitoringHardwareKeyboard = true
        softwareKeyboardAccessoryView = inputAccessoryView
        softwareKeyboardInputView = inputView
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(hardwareKeyboardDidConnect),
            name: .GCKeyboardDidConnect,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(hardwareKeyboardDidDisconnect),
            name: .GCKeyboardDidDisconnect,
            object: nil
        )
        applyHardwareKeyboardConnectionState(GCKeyboard.coalesced != nil)
    }

    func endHardwareKeyboardMonitoring() {
        guard isMonitoringHardwareKeyboard else { return }
        NotificationCenter.default.removeObserver(self, name: .GCKeyboardDidConnect, object: nil)
        NotificationCenter.default.removeObserver(self, name: .GCKeyboardDidDisconnect, object: nil)
        applyHardwareKeyboardConnectionState(false)
        isMonitoringHardwareKeyboard = false
    }

    func applyHardwareKeyboardConnectionState(_ connected: Bool) {
        guard connected != hardwareKeyboardConnected else { return }

        if connected {
            softwareKeyboardAccessoryView = inputAccessoryView ?? softwareKeyboardAccessoryView
            softwareKeyboardInputView = inputView
            inputAccessoryView = nil
            inputView = nil
        } else {
            inputAccessoryView = softwareKeyboardAccessoryView
            inputView = softwareKeyboardInputView
        }
        hardwareKeyboardConnected = connected

        if isFirstResponder {
            reloadInputViews()
        }
    }

    @objc private func hardwareKeyboardDidConnect(_ notification: Notification) {
        applyHardwareKeyboardConnectionState(true)
    }

    @objc private func hardwareKeyboardDidDisconnect(_ notification: Notification) {
        applyHardwareKeyboardConnectionState(GCKeyboard.coalesced != nil)
    }

    override func cursorStyleChanged(source: SwiftTerm.Terminal, newStyle: CursorStyle) {
        let renderedStyle: CursorStyle
        switch newStyle {
        case .blinkBlock where usesSteadyCursor:
            renderedStyle = .steadyBlock
        case .blinkUnderline where usesSteadyCursor:
            renderedStyle = .steadyUnderline
        case .blinkBar where usesSteadyCursor:
            renderedStyle = .steadyBar
        default:
            renderedStyle = newStyle
        }
        super.cursorStyleChanged(source: source, newStyle: renderedStyle)
    }

    override var canBecomeFirstResponder: Bool {
        acceptsInput && super.canBecomeFirstResponder
    }

    override var canBecomeFocused: Bool {
        acceptsInput && super.canBecomeFocused
    }

    override func accessibilityActivate() -> Bool {
        guard acceptsInput else { return false }
        return becomeFirstResponder()
    }

    override func becomeFirstResponder() -> Bool {
        guard acceptsInput else { return false }
        let didBecomeFirstResponder = super.becomeFirstResponder()
        if didBecomeFirstResponder { onFocusChange?(true) }
        return didBecomeFirstResponder
    }

    override var keyCommands: [UIKeyCommand]? {
        var commands = super.keyCommands ?? []
        let optionAsMeta = UIKeyCommand(
            title: String(localized: "Use Option as Meta"),
            action: #selector(toggleOptionAsMetaKeyFromKeyboard),
            input: "o",
            modifierFlags: [.command, .alternate]
        )
        optionAsMeta.state = optionAsMetaKey ? .on : .off
        commands.append(optionAsMeta)
        return commands
    }

    func setOptionAsMetaKey(_ enabled: Bool) {
        guard optionAsMetaKey != enabled else { return }
        optionAsMetaKey = enabled
    }

    @objc func toggleOptionAsMetaKeyFromKeyboard() {
        setOptionAsMetaKey(!optionAsMetaKey)
        onOptionAsMetaKeyChange?(optionAsMetaKey)
    }

    override func resignFirstResponder() -> Bool {
        let didResignFirstResponder = super.resignFirstResponder()
        if didResignFirstResponder { onFocusChange?(false) }
        return didResignFirstResponder
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }
}
