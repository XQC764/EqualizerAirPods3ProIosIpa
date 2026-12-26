import AVFoundation
import Combine
import Foundation

@MainActor
final class AudioEngineManager: ObservableObject {
    static let frequencies: [Float] = [31, 62, 125, 250, 500, 1_000, 2_000, 4_000, 8_000, 16_000]
    static let frequencyLabels = ["31 Hz", "62 Hz", "125 Hz", "250 Hz", "500 Hz", "1 kHz", "2 kHz", "4 kHz", "8 kHz", "16 kHz"]

    @Published private(set) var gains: [Float] = Array(repeating: 0, count: 10)
    @Published private(set) var isPlaying = false
    @Published private(set) var isEQEnabled = true
    @Published private(set) var currentTitle = "Nothing playing"
    @Published private(set) var currentArtist = "Choose a track or audio file"
    @Published private(set) var currentSourceURL: URL?
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var outputName = "Checking audio output…"
    @Published private(set) var errorMessage: String?

    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let equalizer = AVAudioUnitEQ(numberOfBands: 10)
    private var currentFile: AVAudioFile?
    private var currentFileURL: URL?
    private var deleteFileWhenFinished = false
    private var progressTimer: Timer?
    private var playbackBaseTime: TimeInterval = 0
    private var playStartedAt: Date?
    private var routeObserver: NSObjectProtocol?
    private var playbackGeneration = 0

    init() {
        for (index, band) in equalizer.bands.enumerated() {
            band.filterType = .parametric
            band.frequency = Self.frequencies[index]
            band.bandwidth = 1.0
            band.gain = 0
            band.bypass = false
        }

        engine.attach(playerNode)
        engine.attach(equalizer)
        engine.connect(playerNode, to: equalizer, format: nil)
        engine.connect(equalizer, to: engine.mainMixerNode, format: nil)
        equalizer.bypass = false

        configureAudioSession()
        updateOutputRoute()
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.updateOutputRoute() }
        }
    }

    deinit {
        progressTimer?.invalidate()
        if let routeObserver {
            NotificationCenter.default.removeObserver(routeObserver)
        }
    }

    func startPlayback(fileURL: URL, title: String, artist: String, sourceURL: URL? = nil, deleteFileWhenFinished: Bool = false) throws {
        errorMessage = nil
        playerNode.stop()
        cleanupCurrentFileIfNeeded()
        currentFile = nil
        playbackGeneration += 1
        let generation = playbackGeneration

        progressTimer?.invalidate()
        progressTimer = nil
        playStartedAt = nil
        playbackBaseTime = 0
        currentTime = 0
        isPlaying = false

        do {
            try configureAndActivateAudioSession()
            let audioFile = try AVAudioFile(forReading: fileURL)
            guard audioFile.length > 0, audioFile.fileFormat.sampleRate > 0 else {
                throw AudioPlaybackError.emptyAudioFile
            }

            currentFile = audioFile
            currentFileURL = fileURL
            self.deleteFileWhenFinished = deleteFileWhenFinished
            currentTitle = title
            currentArtist = artist
            currentSourceURL = sourceURL
            duration = Double(audioFile.length) / audioFile.fileFormat.sampleRate

            if !engine.isRunning {
                engine.prepare()
                try engine.start()
            }

            scheduleFromCurrentPosition(generation: generation)
            playerNode.play()
            playStartedAt = Date()
            isPlaying = true
            startProgressTimer()
            updateOutputRoute()
        } catch {
            stopPlayback(clearTrack: true)
            errorMessage = error.localizedDescription
            throw error
        }
    }

    func pause() {
        guard isPlaying else { return }
        updateProgress()
        playerNode.pause()
        playbackBaseTime = currentTime
        playStartedAt = nil
        isPlaying = false
    }

    func resume() {
        guard !isPlaying, currentFile != nil else { return }
        do {
            try configureAndActivateAudioSession()
            if currentTime >= duration {
                playbackGeneration += 1
                currentTime = 0
                playbackBaseTime = 0
            }
            playerNode.stop()
            if !engine.isRunning {
                engine.prepare()
                try engine.start()
            }
            scheduleFromCurrentPosition(generation: playbackGeneration)
            playerNode.play()
            playStartedAt = Date()
            isPlaying = true
            startProgressTimer()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func togglePlayback() {
        if isPlaying { pause() } else { resume() }
    }

    func stopPlayback(clearTrack: Bool = false) {
        playbackGeneration += 1
        playerNode.stop()
        progressTimer?.invalidate()
        progressTimer = nil
        playStartedAt = nil
        playbackBaseTime = 0
        currentTime = 0
        isPlaying = false
        if clearTrack {
            cleanupCurrentFileIfNeeded()
            currentFile = nil
            currentFileURL = nil
            deleteFileWhenFinished = false
            duration = 0
            currentTitle = "Nothing playing"
            currentArtist = "Choose a track or audio file"
            currentSourceURL = nil
        }
    }

    func seek(to seconds: TimeInterval) {
        guard currentFile != nil, duration > 0 else { return }
        let wasPlaying = isPlaying
        playbackGeneration += 1
        playerNode.stop()
        currentTime = min(max(seconds, 0), max(duration - 0.05, 0))
        playbackBaseTime = currentTime
        playStartedAt = nil

        do {
            if !engine.isRunning {
                try configureAndActivateAudioSession()
                engine.prepare()
                try engine.start()
            }
            scheduleFromCurrentPosition(generation: playbackGeneration)
            if wasPlaying {
                playerNode.play()
                playStartedAt = Date()
                isPlaying = true
            } else {
                isPlaying = false
            }
        } catch {
            errorMessage = error.localizedDescription
            isPlaying = false
        }
    }

    func setGain(_ value: Float, at index: Int) {
        guard gains.indices.contains(index), equalizer.bands.indices.contains(index) else { return }
        let clamped = min(max(value, -12), 12)
        gains[index] = clamped
        equalizer.bands[index].gain = clamped
    }

    func applyPreset(_ preset: EQPreset) {
        for (index, value) in preset.values.enumerated() {
            setGain(value, at: index)
        }
    }

    func setEQEnabled(_ enabled: Bool) {
        isEQEnabled = enabled
        equalizer.bypass = !enabled
    }

    func consumeError() -> String? {
        defer { errorMessage = nil }
        return errorMessage
    }

    private func configureAudioSession() {
        do {
            try configureAndActivateAudioSession()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func configureAndActivateAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default, options: [.allowBluetoothA2DP, .allowAirPlay])
        try session.setActive(true)
    }

    private func scheduleFromCurrentPosition(generation: Int) {
        guard let currentFile else { return }
        let sampleRate = currentFile.fileFormat.sampleRate
        let startFrame = AVAudioFramePosition(max(0, currentTime * sampleRate))
        let remainingFrames = max(0, currentFile.length - startFrame)
        guard remainingFrames > 0 else {
            handlePlaybackFinished(generation: generation)
            return
        }
        let frameCount = AVAudioFrameCount(min(remainingFrames, AVAudioFramePosition(UInt32.max)))
        playerNode.scheduleSegment(
            currentFile,
            startingFrame: startFrame,
            frameCount: frameCount,
            at: nil
        ) { [weak self] in
            Task { @MainActor in
                self?.handlePlaybackFinished(generation: generation)
            }
        }
    }

    private func handlePlaybackFinished(generation: Int) {
        guard generation == playbackGeneration else { return }
        progressTimer?.invalidate()
        progressTimer = nil
        playStartedAt = nil
        currentTime = duration
        playbackBaseTime = duration
        isPlaying = false
    }

    private func cleanupCurrentFileIfNeeded() {
        guard deleteFileWhenFinished, let currentFileURL else { return }
        try? FileManager.default.removeItem(at: currentFileURL)
        self.currentFileURL = nil
        deleteFileWhenFinished = false
    }

    private func startProgressTimer() {
        progressTimer?.invalidate()
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.updateProgress() }
        }
    }

    private func updateProgress() {
        guard isPlaying, let playStartedAt else { return }
        currentTime = min(playbackBaseTime + Date().timeIntervalSince(playStartedAt), duration)
        if currentTime >= duration {
            handlePlaybackFinished(generation: playbackGeneration)
        }
    }

    private func updateOutputRoute() {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        guard !outputs.isEmpty else {
            outputName = "No audio output"
            return
        }
        let names = outputs.map { $0.portName }
        outputName = names.joined(separator: ", ")
    }
}

enum EQPreset: String, CaseIterable, Identifiable {
    case flat = "Flat"
    case bass = "Bass Boost"
    case vocal = "Vocal"
    case treble = "Treble"
    case electronic = "Electronic"
    case acoustic = "Acoustic"

    var id: String { rawValue }

    var values: [Float] {
        switch self {
        case .flat:       return [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        case .bass:       return [5, 4, 3, 1, 0, 0, -1, -2, -2, -2]
        case .vocal:      return [-2, -1, 0, 2, 4, 3, 1, 0, -1, -2]
        case .treble:     return [-2, -2, -1, 0, 0, 1, 2, 3, 4, 5]
        case .electronic: return [4, 3, 1, 0, -2, 1, 2, 3, 2, 3]
        case .acoustic:   return [2, 1, 0, 1, 2, 3, 2, 1, 0, 1]
        }
    }
}

enum AudioPlaybackError: LocalizedError {
    case emptyAudioFile

    var errorDescription: String? {
        switch self {
        case .emptyAudioFile: return "The selected audio file is empty or cannot be decoded."
        }
    }
}
