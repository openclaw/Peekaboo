import Foundation
import Observation
import os.log
import Tachikoma
import TachikomaAudio

public enum AudioInputError: LocalizedError, Equatable {
    case alreadyRecording
    case notRecording
    case fileNotFound(URL)
    case unsupportedFileType(String)
    case fileTooLarge(Int)
    case microphonePermissionDenied
    case audioSessionError(String)
    case transcriptionFailed(String)
    case apiKeyMissing

    public var errorDescription: String? {
        switch self {
        case .alreadyRecording:
            "Already recording audio"
        case .notRecording:
            "Not currently recording"
        case let .fileNotFound(url):
            "Audio file not found at \(url.path)"
        case let .unsupportedFileType(type):
            "Unsupported audio file type: \(type)"
        case let .fileTooLarge(size):
            "Audio file too large: \(size) bytes (max 25MB)"
        case .microphonePermissionDenied:
            "Microphone permission denied"
        case let .audioSessionError(message):
            "Audio session error: \(message)"
        case let .transcriptionFailed(message):
            "Transcription failed: \(message)"
        case .apiKeyMissing:
            "OpenAI API key is required for transcription"
        }
    }
}

@MainActor
@Observable
public final class AudioInputService {
    @ObservationIgnored
    private let makeAIService: @MainActor () -> PeekabooAIService
    @ObservationIgnored
    private lazy var aiService = self.makeAIService()
    @ObservationIgnored
    private let credentialProvider: any AudioTranscriptionCredentialProviding
    @ObservationIgnored
    private let logger = Logger(subsystem: "boo.peekaboo.core", category: "AudioInputService")
    @ObservationIgnored
    private let recorder: any AudioRecorderProtocol
    @ObservationIgnored
    private nonisolated(unsafe) var stateObservationTask: Task<Void, Never>?

    public private(set) var isRecording = false
    public private(set) var recordingDuration: TimeInterval = 0

    /// Maximum file size: 25MB (OpenAI Whisper limit)
    @ObservationIgnored
    private let maxFileSize = 25 * 1024 * 1024

    /// Supported audio formats for transcription
    @ObservationIgnored
    private let supportedExtensions = ["wav", "mp3", "m4a", "mp4", "mpeg", "mpga", "webm"]

    package convenience init() {
        self.init(makeAIService: { PeekabooAIService() })
    }

    public convenience init(aiService: PeekabooAIService) {
        self.init(makeAIService: { aiService })
    }

    init(
        makeAIService: @escaping @MainActor () -> PeekabooAIService,
        credentialProvider: any AudioTranscriptionCredentialProviding = ConfigurationCredentialProvider(),
        recorder: any AudioRecorderProtocol = AudioRecorder())
    {
        self.makeAIService = makeAIService
        self.credentialProvider = credentialProvider
        self.recorder = recorder
    }

    deinit {
        self.stateObservationTask?.cancel()
    }

    public var isAvailable: Bool {
        self.recorder.isAvailable
    }

    private func observeRecorderState() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(100))
            self.isRecording = self.recorder.isRecording
            self.recordingDuration = self.recorder.recordingDuration

            if !self.recorder.isRecording {
                return
            }
        }
    }

    private func startStateObservationIfNeeded() {
        guard self.stateObservationTask == nil else { return }
        self.stateObservationTask = Task { @MainActor [weak self] in
            await self?.observeRecorderState()
        }
    }

    private func stopStateObservation() {
        self.stateObservationTask?.cancel()
        self.stateObservationTask = nil
    }

    public func startRecording() async throws {
        do {
            try await self.recorder.startRecording()
            self.isRecording = true
            self.startStateObservationIfNeeded()
            self.logger.info("Started audio recording")
        } catch let error as AudioRecordingError {
            switch error {
            case .alreadyRecording:
                throw AudioInputError.alreadyRecording
            case .microphonePermissionDenied:
                throw AudioInputError.microphonePermissionDenied
            case let .audioEngineError(message):
                throw AudioInputError.audioSessionError(message)
            default:
                throw AudioInputError.audioSessionError(error.localizedDescription)
            }
        } catch {
            throw AudioInputError.audioSessionError(error.localizedDescription)
        }
    }

    public func stopRecording() async throws -> String {
        do {
            let audioData = try await self.recorder.stopRecording()
            self.isRecording = false
            self.recordingDuration = 0
            self.stopStateObservation()
            self.logger.info("Stopped audio recording")

            return try await self.aiService.transcribeAudio(
                audioData, openAICredential: self.transcriptionCredential())
        } catch let error as AudioRecordingError {
            switch error {
            case .notRecording:
                throw AudioInputError.notRecording
            case .noRecordingAvailable:
                throw AudioInputError.audioSessionError("No recording available")
            default:
                throw AudioInputError.audioSessionError(error.localizedDescription)
            }
        } catch let error as AudioInputError {
            throw error
        } catch {
            throw transcriptionError(error)
        }
    }

    public func cancelRecording() async {
        await self.recorder.cancelRecording()
        self.isRecording = false
        self.stopStateObservation()
        self.logger.info("Cancelled audio recording")
    }

    public func transcribeAudioFile(_ url: URL) async throws -> String {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw AudioInputError.fileNotFound(url)
        }

        let fileExtension = url.pathExtension.lowercased()
        guard self.supportedExtensions.contains(fileExtension) else {
            throw AudioInputError.unsupportedFileType(fileExtension)
        }

        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        if let fileSize = attributes[.size] as? Int {
            guard fileSize <= self.maxFileSize else {
                throw AudioInputError.fileTooLarge(fileSize)
            }
        }

        let transcription = try await self.aiService.transcribeAudio(
            at: url, openAICredential: self.transcriptionCredential())
        self.logger.info("Successfully transcribed audio file")
        return transcription
    }

    private func transcriptionCredential() throws -> String {
        guard let key = self.credentialProvider.currentOpenAIKey(),
              !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            throw AudioInputError.apiKeyMissing
        }
        return key
    }
}

protocol AudioTranscriptionCredentialProviding: Sendable {
    func currentOpenAIKey() -> String?
}

struct ConfigurationCredentialProvider: AudioTranscriptionCredentialProviding {
    func currentOpenAIKey() -> String? {
        ConfigurationManager.shared.getOpenAITranscriptionCredential()
    }
}

private func transcriptionError(_ error: any Error) -> AudioInputError {
    switch error {
    case let TachikomaError.authenticationFailed(message) where message.contains("API_KEY"):
        .apiKeyMissing
    case let TachikomaError.invalidInput(message), let TachikomaError.apiError(message):
        .transcriptionFailed(message)
    default:
        .transcriptionFailed(error.localizedDescription)
    }
}

extension PeekabooAIService {
    public func transcribeAudio(_ audioData: AudioData, openAICredential: String? = nil) async throws -> String {
        let configuration = self.audioConfiguration(openAICredential: openAICredential)
        return try await transcribe(audioData, configuration: configuration)
    }

    public func transcribeAudio(at url: URL, openAICredential: String? = nil) async throws -> String {
        let configuration = self.audioConfiguration(openAICredential: openAICredential)
        do {
            return try await transcribe(contentsOf: url, configuration: configuration)
        } catch {
            throw transcriptionError(error)
        }
    }

    private func audioConfiguration(openAICredential: String?) -> TachikomaConfiguration {
        let configuration = TachikomaConfiguration(loadFromEnvironment: true)
        if let openAICredential, !openAICredential.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            configuration.setAPIKey(openAICredential, for: .openai)
        }
        return configuration
    }
}
