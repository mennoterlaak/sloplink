@preconcurrency import AVFAudio
import Combine
import Foundation
@preconcurrency import Speech

@MainActor
final class SpeechDictationController: ObservableObject {
    @Published private(set) var isRecording = false

    private let audioEngine = AVAudioEngine()
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var hasInstalledTap = false
    private var baseText = ""
    private var onTranscription: ((String) -> Void)?
    private var onFailure: ((String) -> Void)?

    func toggle(
        currentText: String,
        onTranscription: @escaping (String) -> Void,
        onFailure: @escaping (String) -> Void
    ) async {
        if isRecording {
            stop()
            return
        }

        do {
            try await authorize()
            try await start(
                currentText: currentText,
                onTranscription: onTranscription,
                onFailure: onFailure
            )
        } catch {
            stop()
            onFailure(error.localizedDescription)
        }
    }

    func stop() {
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        if hasInstalledTap {
            audioEngine.inputNode.removeTap(onBus: 0)
            hasInstalledTap = false
        }
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        recognitionRequest = nil
        recognitionTask = nil
        onTranscription = nil
        onFailure = nil
        isRecording = false
        AVAudioSession.sharedInstance().deactivate(options: [.notifyOthersOnDeactivation]) { _, _ in }
    }

    private func authorize() async throws {
        let speechStatus: SFSpeechRecognizerAuthorizationStatus
        switch SFSpeechRecognizer.authorizationStatus() {
        case .notDetermined:
            speechStatus = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status)
                }
            }
        case let status:
            speechStatus = status
        }

        guard speechStatus == .authorized else {
            throw DictationError.speechPermission
        }

        let microphoneAllowed: Bool
        switch AVAudioApplication.shared.recordPermission {
        case .undetermined:
            microphoneAllowed = await withCheckedContinuation { continuation in
                AVAudioApplication.requestRecordPermission { granted in
                    continuation.resume(returning: granted)
                }
            }
        case .granted:
            microphoneAllowed = true
        default:
            microphoneAllowed = false
        }

        guard microphoneAllowed else {
            throw DictationError.microphonePermission
        }
    }

    private func start(
        currentText: String,
        onTranscription: @escaping (String) -> Void,
        onFailure: @escaping (String) -> Void
    ) async throws {
        guard let recognizer = SFSpeechRecognizer(),
            recognizer.isAvailable,
            recognizer.supportsOnDeviceRecognition
        else {
            throw DictationError.unavailable
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        request.requiresOnDeviceRecognition = true

        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: .duckOthers)
        try await activate(session)

        let inputNode = audioEngine.inputNode
        let recordingFormat = inputNode.outputFormat(forBus: 0)
        guard recordingFormat.sampleRate > 0, recordingFormat.channelCount > 0 else {
            throw DictationError.unavailable
        }

        baseText = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        self.onTranscription = onTranscription
        self.onFailure = onFailure
        recognitionRequest = request

        try inputNode.installAudioTap(onBus: 0, bufferSize: 1_024, format: recordingFormat) { buffer, _ in
            request.append(AVAudioPCMBuffer(copying: buffer))
        }
        hasInstalledTap = true

        audioEngine.prepare()
        try audioEngine.start()
        isRecording = true

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let result {
                    let transcript = result.bestTranscription.formattedString
                    let separator = self.baseText.isEmpty || transcript.isEmpty ? "" : " "
                    self.onTranscription?(self.baseText + separator + transcript)
                    if result.isFinal {
                        self.stop()
                        return
                    }
                }
                if let error {
                    let failure = self.onFailure
                    self.stop()
                    failure?(error.localizedDescription)
                }
            }
        }
    }

    private func activate(_ session: AVAudioSession) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            session.activate(options: []) { activated, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if activated {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: DictationError.unavailable)
                }
            }
        }
    }
}

private enum DictationError: LocalizedError {
    case speechPermission
    case microphonePermission
    case unavailable

    var errorDescription: String? {
        switch self {
        case .speechPermission:
            String(localized: "Speech recognition is disabled in Settings.")
        case .microphonePermission:
            String(localized: "Microphone access is disabled in Settings.")
        case .unavailable:
            String(localized: "Speech recognition is unavailable.")
        }
    }
}
