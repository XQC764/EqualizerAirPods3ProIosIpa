import AVFoundation
import Combine
import Foundation
import MediaPlayer

@MainActor
final class AudioEngineManager: ObservableObject {
    static let frequencies: [Float] = [31, 62, 125, 250, 500, 1_000, 2_000, 4_000, 8_000, 16_000]
    static let frequencyLabels = ["31 Hz", "62 Hz", "125 Hz", "250 Hz", "500 Hz", "1 kHz", "2 kHz", "4 kHz", "8 kHz", "16 kHz"]

    @Published private(set) var gains: [Float] = AudioEngineManager.loadSavedGains()
    @Published private(set) var isPlaying = false
    @Published private(set) var isEQEnabled = UserDefaults.standard.object(forKey: "PulseEQ.EQEnabled") as? Bool ?? true
    @Published private(set) var currentTitle = "Nothing playing"
    @Published private(set) var currentArtist = "Choose a track or audio file"
    @Published private(set) var currentSourceURL: URL?
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var outputName = "Checking audio output…"
    @Published private(set) var audioLevel: Float = 0
    @Published private(set) var errorMessage: String?

    private var engine = AVAudioEngine()
    private var playerNode = AVAudioPlayerNode()
    private var equalizer = AVAudioUnitEQ(numberOfBands: 10)
    private var currentFile: AVAudioFile?
    private var currentFileURL: URL?
    private var deleteFileWhenFinished = false
    private var progressTimer: Timer?
    private var playbackBaseTime: TimeInterval = 0
    private var playStartedAt: Date?
    private var routeObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var mediaServicesResetObserver: NSObjectProtocol?
    private var playbackGeneration = 0
    private var hasMeterTap = false
    private var wasPlayingBeforeInterruption = false
    private var lastNowPlayingUpdate = Date.distantPast
    private static let gainsStorageKey = "PulseEQ.EQGains"

    init() {
        buildAudioGraph()
        configureAudioSession()
        updateOutputRoute()
        configureRemoteCommands()

        let center = NotificationCenter.default
        routeObserver = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.updateOutputRoute() }
        }
        interruptionObserver = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            Task { @MainActor in self?.handleAudioInterruption(notification) }
        }
        mediaServicesResetObserver = center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.recoverAfterMediaServicesReset() }
        }
    }

    deinit {
        progressTimer?.invalidate()
        let center = NotificationCenter.default
        if let routeObserver { center.removeObserver(routeObserver) }
        if let interruptionObserver { center.removeObserver(interruptionObserver) }
        if let mediaServicesResetObserver { center.removeObserver(mediaServicesResetObserver) }
    }

    func startPlayback(
        fileURL: URL,
        title: String,
        artist: String,
        sourceURL: URL? = nil,
        deleteFileWhenFinished: Bool = false
    ) throws {
        errorMessage = nil
        playbackGeneration += 1
        let generation = playbackGeneration

        playerNode.stop()
        progressTimer?.invalidate()
        progressTimer = nil
        playStartedAt = nil
        playbackBaseTime = 0
        currentTime = 0
        isPlaying = false
        cleanupCurrentFileIfNeeded()
        currentFile = nil
        currentFileURL = fileURL
        self.deleteFileWhenFinished = deleteFileWhenFinished

        do {
            try configureAndActivateAudioSession()
            let audioFile = try AVAudioFile(forReading: fileURL)
            guard audioFile.length > 0,
                  audioFile.processingFormat.sampleRate > 0,
                  audioFile.processingFormat.channelCount > 0 else {
                throw AudioPlaybackError.emptyAudioFile
            }

            // Reconnect the graph for this file's actual PCM format. Files can have
            // different sample rates/channel layouts, so reusing a stale graph can fail.
            try configureEngine(for: audioFile.processingFormat)

            currentFile = audioFile
            currentTitle = title
            currentArtist = artist
            currentSourceURL = sourceURL
            duration = Double(audioFile.length) / audioFile.processingFormat.sampleRate

            scheduleFromCurrentPosition(generation: generation)
            guard duration > 0 else { throw AudioPlaybackError.emptyAudioFile }
            playerNode.play()
            playStartedAt = Date()
            playbackBaseTime = 0
            isPlaying = true
            startProgressTimer()
            updateOutputRoute()
            updateNowPlayingInfo()
        } catch {
            stopPlayback(clearTrack: true)
            errorMessage = error.localizedDescription
            throw error
        }
    }

    /// Plays a short, low-volume tone generated locally. This verifies the audio
    /// engine and current output route without requiring Files access or a backend.
    func playTestTone() throws {
        let sampleRate = 48_000.0
        let duration: TimeInterval = 12
        let frameCount = AVAudioFrameCount(sampleRate * duration)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount),
              let channels = buffer.floatChannelData else {
            throw AudioPlaybackError.couldNotCreateTestAudio
        }

        buffer.frameLength = frameCount
        let frequencies: [Double] = [110, 220, 440, 880]
        for frame in 0..<Int(frameCount) {
            let time = Double(frame) / sampleRate
            let frequency = frequencies[min(Int(time / 3), frequencies.count - 1)]
            let fadeIn = min(time / 0.04, 1.0)
            let fadeOut = min((duration - time) / 0.08, 1.0)
            let envelope = max(0, min(fadeIn, fadeOut))
            let sample = Float(0.12 * envelope * sin(2.0 * Double.pi * frequency * time))
            channels[0][frame] = sample
            channels[1][frame] = sample
        }

        let testURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("PulseEQ-Test-\(UUID().uuidString).caf")
        let file = try AVAudioFile(forWriting: testURL, settings: format.settings)
        try file.write(from: buffer)
        try startPlayback(
            fileURL: testURL,
            title: "PulseEQ Audio Test",
            artist: "Built-in test tone",
            deleteFileWhenFinished: true
        )
    }

    /// Imports a song chosen from the iOS media-library picker into PulseEQ's
    /// own audio pipeline. AVAssetExportSession can export compatible local,
    /// non-DRM media; protected subscription tracks are intentionally rejected
    /// by iOS and cannot be passed through this app's equalizer.
    func playMusicLibraryItem(_ item: MPMediaItem) async throws {
        guard let assetURL = item.assetURL else {
            throw AudioPlaybackError.musicItemNotDownloaded
        }

        let asset = AVURLAsset(url: assetURL)
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("PulseEQ-Music-\(UUID().uuidString).m4a")

        do {
            try await exportMusicLibraryAsset(asset, to: outputURL)
            try startPlayback(
                fileURL: outputURL,
                title: item.title ?? "Untitled track",
                artist: item.artist ?? item.albumTitle ?? "Music Library",
                deleteFileWhenFinished: true
            )
        } catch {
            try? FileManager.default.removeItem(at: outputURL)
            if let playbackError = error as? AudioPlaybackError {
                throw playbackError
            }
            throw AudioPlaybackError.musicLibraryExportFailed(error.localizedDescription)
        }
    }

    private func exportMusicLibraryAsset(_ asset: AVAsset, to outputURL: URL) async throws {
        guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw AudioPlaybackError.musicLibraryExportFailed("iOS could not create an audio export session for this song.")
        }
        guard exporter.supportedFileTypes.contains(.m4a) else {
            throw AudioPlaybackError.musicLibraryExportFailed("iOS does not offer a compatible audio format for this song.")
        }

        try? FileManager.default.removeItem(at: outputURL)
        exporter.outputURL = outputURL
        exporter.outputFileType = .m4a
        exporter.shouldOptimizeForNetworkUse = false

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            exporter.exportAsynchronously {
                switch exporter.status {
                case .completed:
                    continuation.resume(returning: ())
                case .failed:
                    continuation.resume(throwing: exporter.error ?? AudioPlaybackError.musicLibraryExportFailed("The selected song could not be exported."))
                case .cancelled:
                    continuation.resume(throwing: AudioPlaybackError.musicLibraryExportFailed("The audio export was cancelled."))
                default:
                    continuation.resume(throwing: AudioPlaybackError.musicLibraryExportFailed("The audio export ended unexpectedly."))
                }
            }
        }

        let attributes = try? FileManager.default.attributesOfItem(atPath: outputURL.path)
        let outputSize = (attributes?[.size] as? NSNumber)?.intValue ?? 0
        guard FileManager.default.fileExists(atPath: outputURL.path), outputSize > 0 else {
            throw AudioPlaybackError.musicLibraryExportFailed("iOS returned an empty audio file.")
        }
    }

    func pause() {
        guard isPlaying else { return }
        updateProgress(forceNowPlayingUpdate: true)
        playerNode.pause()
        playbackBaseTime = currentTime
        playStartedAt = nil
        isPlaying = false
        updateNowPlayingInfo()
    }

    func resume() {
        guard !isPlaying, currentFile != nil else { return }
        do {
            try configureAndActivateAudioSession()
            if currentTime >= max(duration - 0.05, 0) {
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
            playbackBaseTime = currentTime
            playStartedAt = Date()
            isPlaying = true
            startProgressTimer()
            updateNowPlayingInfo()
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
        audioLevel = 0

        if clearTrack {
            cleanupCurrentFileIfNeeded()
            currentFile = nil
            currentFileURL = nil
            deleteFileWhenFinished = false
            duration = 0
            currentTitle = "Nothing playing"
            currentArtist = "Choose a track or audio file"
            currentSourceURL = nil
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            MPNowPlayingInfoCenter.default().playbackState = .stopped
        } else {
            updateNowPlayingInfo()
        }
    }

    func seek(to seconds: TimeInterval) {
        guard currentFile != nil, duration > 0, seconds.isFinite else { return }
        let wasPlaying = isPlaying
        playbackGeneration += 1
        playerNode.stop()
        currentTime = min(max(seconds, 0), max(duration - 0.05, 0))
        playbackBaseTime = currentTime
        playStartedAt = nil

        do {
            try configureAndActivateAudioSession()
            if !engine.isRunning {
                engine.prepare()
                try engine.start()
            }
            scheduleFromCurrentPosition(generation: playbackGeneration)
            if wasPlaying {
                playerNode.play()
                playStartedAt = Date()
                isPlaying = true
                startProgressTimer()
            } else {
                isPlaying = false
            }
            updateNowPlayingInfo()
        } catch {
            errorMessage = error.localizedDescription
            isPlaying = false
            updateNowPlayingInfo()
        }
    }

    func setGain(_ value: Float, at index: Int) {
        guard gains.indices.contains(index), equalizer.bands.indices.contains(index) else { return }
        let clamped = min(max(value, -12), 12)
        gains[index] = clamped
        equalizer.bands[index].gain = clamped
        UserDefaults.standard.set(gains.map { NSNumber(value: $0) }, forKey: Self.gainsStorageKey)
    }

    func applyPreset(_ preset: EQPreset) {
        for (index, value) in preset.values.enumerated() {
            setGain(value, at: index)
        }
    }

    func setEQEnabled(_ enabled: Bool) {
        isEQEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "PulseEQ.EQEnabled")
        equalizer.bypass = !enabled
    }

    func consumeError() -> String? {
        defer { errorMessage = nil }
        return errorMessage
    }

    private static func loadSavedGains() -> [Float] {
        guard let stored = UserDefaults.standard.array(forKey: gainsStorageKey) as? [NSNumber],
              stored.count == frequencies.count else {
            return Array(repeating: 0, count: frequencies.count)
        }
        return stored.map { min(max($0.floatValue, -12), 12) }
    }

    private func buildAudioGraph() {
        hasMeterTap = false
        engine = AVAudioEngine()
        playerNode = AVAudioPlayerNode()
        equalizer = AVAudioUnitEQ(numberOfBands: 10)

        for (index, band) in equalizer.bands.enumerated() {
            if index == 0 {
                band.filterType = .lowShelf
            } else if index == equalizer.bands.count - 1 {
                band.filterType = .highShelf
            } else {
                band.filterType = .parametric
            }
            band.frequency = Self.frequencies[index]
            band.bandwidth = 1.0
            band.gain = gains[index]
            band.bypass = false
        }

        engine.attach(playerNode)
        engine.attach(equalizer)
        engine.connect(playerNode, to: equalizer, format: nil)
        engine.connect(equalizer, to: engine.mainMixerNode, format: nil)
        equalizer.bypass = !isEQEnabled
        installAudioMeterTap()
    }

    private func configureEngine(for format: AVAudioFormat) throws {
        engine.stop()
        playerNode.stop()
        engine.disconnectNodeOutput(playerNode)
        engine.disconnectNodeOutput(equalizer)
        engine.connect(playerNode, to: equalizer, format: format)
        engine.connect(equalizer, to: engine.mainMixerNode, format: format)
        engine.prepare()
        try engine.start()
    }

    private func installAudioMeterTap() {
        guard !hasMeterTap else { return }
        let format = engine.mainMixerNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { return }

        engine.mainMixerNode.installTap(onBus: 0, bufferSize: 1_024, format: format) { [weak self] buffer, _ in
            guard let channels = buffer.floatChannelData else { return }
            let frameCount = Int(buffer.frameLength)
            let channelCount = Int(buffer.format.channelCount)
            guard frameCount > 0, channelCount > 0 else { return }

            var sumOfSquares: Float = 0
            for channel in 0..<channelCount {
                let samples = channels[channel]
                for frame in stride(from: 0, to: frameCount, by: 2) {
                    let sample = samples[frame]
                    sumOfSquares += sample * sample
                }
            }
            let sampledFrames = (frameCount + 1) / 2
            let sampleCount = Float(max(sampledFrames * channelCount, 1))
            let rms = sqrt(sumOfSquares / sampleCount)
            let level = min(max(rms * 7.0, 0), 1)

            Task { @MainActor [weak self] in
                self?.audioLevel = level
            }
        }
        hasMeterTap = true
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
        let sampleRate = currentFile.processingFormat.sampleRate
        guard sampleRate > 0 else {
            errorMessage = AudioPlaybackError.invalidAudioFormat.localizedDescription
            return
        }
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
        audioLevel = 0
        updateNowPlayingInfo()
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

    private func updateProgress(forceNowPlayingUpdate: Bool = false) {
        guard isPlaying, let playStartedAt else { return }
        currentTime = min(playbackBaseTime + Date().timeIntervalSince(playStartedAt), duration)
        if currentTime >= duration {
            handlePlaybackFinished(generation: playbackGeneration)
            return
        }
        if forceNowPlayingUpdate || Date().timeIntervalSince(lastNowPlayingUpdate) >= 1 {
            updateNowPlayingInfo()
        }
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.stopCommand.isEnabled = true
        center.changePlaybackPositionCommand.isEnabled = true

        center.playCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            Task { @MainActor in self.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            Task { @MainActor in self.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            Task { @MainActor in self.togglePlayback() }
            return .success
        }
        center.stopCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            Task { @MainActor in self.stopPlayback() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let self, let positionEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            Task { @MainActor in self.seek(to: positionEvent.positionTime) }
            return .success
        }
    }

    private func updateNowPlayingInfo() {
        guard currentTitle != "Nothing playing" else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            MPNowPlayingInfoCenter.default().playbackState = .stopped
            return
        }

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: currentTitle,
            MPMediaItemPropertyArtist: currentArtist,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]
        info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
        lastNowPlayingUpdate = Date()
    }

    private func handleAudioInterruption(_ notification: Notification) {
        guard let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }

        switch type {
        case .began:
            wasPlayingBeforeInterruption = isPlaying
            if isPlaying { pause() }
        case .ended:
            let rawOptions = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
            let shouldResume = wasPlayingBeforeInterruption && options.contains(.shouldResume)
            wasPlayingBeforeInterruption = false
            if shouldResume { resume() }
        @unknown default:
            wasPlayingBeforeInterruption = false
        }
    }

    private func recoverAfterMediaServicesReset() {
        let shouldResume = isPlaying
        progressTimer?.invalidate()
        progressTimer = nil
        playStartedAt = nil
        isPlaying = false
        playbackGeneration += 1
        audioLevel = 0

        do {
            try configureAndActivateAudioSession()
            buildAudioGraph()
            if let currentFileURL {
                let restoredFile = try AVAudioFile(forReading: currentFileURL)
                currentFile = restoredFile
                duration = Double(restoredFile.length) / restoredFile.processingFormat.sampleRate
                try configureEngine(for: restoredFile.processingFormat)
                scheduleFromCurrentPosition(generation: playbackGeneration)
                if shouldResume {
                    playerNode.play()
                    playStartedAt = Date()
                    playbackBaseTime = currentTime
                    isPlaying = true
                    startProgressTimer()
                }
            }
            updateNowPlayingInfo()
        } catch {
            errorMessage = "Audio services restarted. Tap Play to resume. \(error.localizedDescription)"
        }
    }

    private func updateOutputRoute() {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        guard !outputs.isEmpty else {
            outputName = "No audio output"
            return
        }
        outputName = outputs.map(\.portName).joined(separator: ", ")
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
    case invalidAudioFormat
    case couldNotCreateTestAudio
    case importedFileUnavailable
    case musicItemNotDownloaded
    case musicLibraryExportFailed(String)

    var errorDescription: String? {
        switch self {
        case .emptyAudioFile:
            return "The selected audio file is empty or cannot be decoded."
        case .invalidAudioFormat:
            return "The selected audio file has an unsupported audio format."
        case .couldNotCreateTestAudio:
            return "PulseEQ could not create its built-in audio test. Restart the app and try again."
        case .importedFileUnavailable:
            return "The selected file provider did not make the audio file available. Download it to your iPhone in Files, then try again."
        case .musicItemNotDownloaded:
            return "This song is not downloaded on your iPhone. Download it in the Music app or choose an audio file from Files."
        case .musicLibraryExportFailed(let detail):
            return "iOS could not provide this song to PulseEQ. Apple Music subscription songs and other DRM-protected tracks cannot be processed by PulseEQ's equalizer. Try a downloaded, DRM-free song instead. Details: \(detail)"
        }
    }
}
