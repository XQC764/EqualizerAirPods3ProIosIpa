import SwiftUI
import Foundation
import UniformTypeIdentifiers
import MediaPlayer
import UIKit

private enum AppPalette {
    static let background = Color(red: 0.035, green: 0.04, blue: 0.055)
    static let panel = Color(red: 0.085, green: 0.09, blue: 0.11)
    static let panelLight = Color(red: 0.12, green: 0.13, blue: 0.15)
    static let orange = Color(red: 1.0, green: 0.34, blue: 0.06)
    static let mint = Color(red: 0.26, green: 0.91, blue: 0.72)
    static let muted = Color.white.opacity(0.52)
}

struct ContentView: View {
    @EnvironmentObject private var audio: AudioEngineManager
    @EnvironmentObject private var soundCloudAccount: SoundCloudAccountManager
    @AppStorage("soundCloudBackendURL") private var backendURL = "https://your-backend.example.com"

    @State private var selectedTab = 0
    @State private var activePreset: EQPreset? = .flat
    @State private var searchText = ""
    @State private var searchResults: [SoundCloudTrack] = []
    @State private var isSearching = false
    @State private var didSearch = false
    @State private var scrubPosition: TimeInterval = 0
    @State private var isScrubbing = false
    @State private var loadingTrackID: Int64?
    @State private var showingFileImporter = false
    @State private var showingMusicPicker = false
    @State private var showingSettings = false
    @State private var alertMessage: String?

    private var isBackendConfigured: Bool {
        let value = backendURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return !value.isEmpty && value != "https://your-backend.example.com"
    }

    var body: some View {
        ZStack {
            AppPalette.background.ignoresSafeArea()
            ambientGlow

            VStack(spacing: 0) {
                header
                modePicker
                    .padding(.horizontal, 20)
                    .padding(.top, 18)

                Group {
                    if selectedTab == 0 {
                        playerScreen
                    } else {
                        equalizerScreen
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                miniPlayer
            }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showingSettings) {
            SettingsView()
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .fileImporter(
            isPresented: $showingFileImporter,
            allowedContentTypes: [.audio],
            allowsMultipleSelection: false,
            onCompletion: handleFileImport
        )
        .alert("Playback / connection issue", isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } }
        )) {
            Button("OK", role: .cancel) { alertMessage = nil }
        } message: {
            Text(alertMessage ?? "")
        }
        .onChange(of: audio.errorMessage) { _, newValue in
            if let newValue { alertMessage = newValue }
        }
        .task {
            if soundCloudAccount.isConnected && isBackendConfigured && soundCloudAccount.recentTracks.isEmpty {
                do {
                    try await soundCloudAccount.refreshRecentTracks(backendURL: backendURL)
                } catch {
                    // The Player's account card displays the connection error and
                    // offers a manual retry; don't interrupt startup with an alert.
                }
            }
        }
    }

    private var ambientGlow: some View {
        GeometryReader { proxy in
            Circle()
                .fill(AppPalette.orange.opacity(0.14))
                .frame(width: 290, height: 290)
                .blur(radius: 90)
                .position(x: proxy.size.width * 0.92, y: 120)
            Circle()
                .fill(AppPalette.mint.opacity(0.08))
                .frame(width: 250, height: 250)
                .blur(radius: 90)
                .position(x: 10, y: proxy.size.height * 0.82)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Image(systemName: "waveform.path")
                        .font(.system(size: 20, weight: .black))
                        .foregroundStyle(AppPalette.orange)
                    Text("PULSE")
                        .font(.system(size: 22, weight: .black, design: .rounded))
                        .tracking(2.2)
                    Text("EQ")
                        .font(.system(size: 22, weight: .black, design: .rounded))
                        .tracking(1.5)
                        .foregroundStyle(AppPalette.orange)
                }
                Text("YOUR SOUND. YOUR SIGNATURE.")
                    .font(.system(size: 8, weight: .bold, design: .rounded))
                    .tracking(2.2)
                    .foregroundStyle(AppPalette.muted)
            }

            Spacer()

            HStack(spacing: 7) {
                Circle()
                    .fill(audio.outputName.localizedCaseInsensitiveContains("airpods") ? AppPalette.mint : AppPalette.orange)
                    .frame(width: 7, height: 7)
                    .shadow(color: AppPalette.mint.opacity(0.8), radius: 5)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(audio.outputName.localizedCaseInsensitiveContains("airpods") ? "AIRPODS" : "AUDIO OUT")
                        .font(.system(size: 9, weight: .heavy, design: .rounded))
                        .tracking(1.1)
                    Text(audio.outputName)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(AppPalette.muted)
                        .lineLimit(1)
                        .frame(maxWidth: 105, alignment: .trailing)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(AppPalette.panel, in: Capsule())

            Button { showingSettings = true } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(AppPalette.panelLight, in: Circle())
                    .overlay(Circle().stroke(.white.opacity(0.08), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Settings")
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
    }

    private var modePicker: some View {
        Picker("App section", selection: $selectedTab) {
            Text("PLAYER").tag(0)
            Text("EQUALIZER").tag(1)
        }
        .pickerStyle(.segmented)
        .tint(AppPalette.orange)
    }

    private var playerScreen: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 18) {
                nowPlayingCard
                soundCloudActivityCard
                localAudioButton
                soundCloudSearchCard
                if didSearch && searchResults.isEmpty && !isSearching {
                    Text("No publicly playable tracks were found. Try another search.")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(AppPalette.muted)
                        .padding(.horizontal, 4)
                }
                if !searchResults.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            sectionEyebrow("PLAYABLE RESULTS")
                            Spacer()
                            Text("\(searchResults.count) TRACKS")
                                .font(.system(size: 9, weight: .bold, design: .rounded))
                                .foregroundStyle(AppPalette.muted)
                        }
                        ForEach(searchResults) { track in
                            trackRow(track)
                        }
                    }
                }
                soundCloudAttribution
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 22)
        }
    }

    private var nowPlayingCard: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                sectionEyebrow("NOW PLAYING")
                Spacer()
                HStack(spacing: 5) {
                    Circle().fill(audio.isPlaying ? AppPalette.mint : AppPalette.orange).frame(width: 6, height: 6)
                    Text(audio.isPlaying ? "LIVE" : "READY")
                        .font(.system(size: 9, weight: .heavy, design: .rounded))
                        .tracking(1.4)
                        .foregroundStyle(audio.isPlaying ? AppPalette.mint : AppPalette.muted)
                }
            }

            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 18)
                        .fill(LinearGradient(colors: [AppPalette.orange.opacity(0.9), Color(red: 0.35, green: 0.10, blue: 0.06)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    Image(systemName: "waveform")
                        .font(.system(size: 32, weight: .medium))
                        .foregroundStyle(.white.opacity(0.92))
                    Circle()
                        .stroke(.white.opacity(0.28), lineWidth: 1)
                        .padding(8)
                }
                .frame(width: 76, height: 76)

                VStack(alignment: .leading, spacing: 5) {
                    Text(audio.currentTitle)
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    Text(audio.currentArtist)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(AppPalette.muted)
                        .lineLimit(1)
                    Text(audio.currentTitle == "Nothing playing" ? "LOCAL AUDIO + SOUNDCLOUD" : (audio.isEQEnabled ? "10-BAND EQ ACTIVE" : "EQ BYPASSED"))
                        .font(.system(size: 8, weight: .heavy, design: .rounded))
                        .tracking(1.3)
                        .foregroundStyle(AppPalette.orange)
                        .padding(.top, 2)
                }
                Spacer(minLength: 0)
            }

            AnimatedSignalBars(level: audio.audioLevel)
                .frame(height: 37)

            VStack(spacing: 6) {
                Slider(
                    value: Binding(
                        get: { isScrubbing ? scrubPosition : audio.currentTime },
                        set: { scrubPosition = $0 }
                    ),
                    in: 0...max(audio.duration, 0.1),
                    onEditingChanged: { editing in
                        if editing {
                            isScrubbing = true
                            scrubPosition = audio.currentTime
                        } else {
                            isScrubbing = false
                            audio.seek(to: scrubPosition)
                        }
                    }
                )
                .tint(AppPalette.orange)
                .disabled(audio.duration <= 0)
                HStack {
                    Text(timeString(audio.currentTime))
                    Spacer()
                    Text(timeString(audio.duration))
                }
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundStyle(AppPalette.muted)
            }

            HStack(spacing: 14) {
                Button { audio.stopPlayback() } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 42, height: 42)
                        .background(AppPalette.panelLight, in: Circle())
                }
                .buttonStyle(.plain)
                Button { audio.togglePlayback() } label: {
                    Image(systemName: audio.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 17, weight: .black))
                        .foregroundStyle(.black)
                        .frame(width: 54, height: 54)
                        .background(AppPalette.orange, in: Circle())
                        .shadow(color: AppPalette.orange.opacity(0.38), radius: 16, y: 5)
                }
                .buttonStyle(.plain)
                .disabled(audio.currentTitle == "Nothing playing")
                Spacer()
                Button {
                    selectedTab = 1
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "slider.vertical.3")
                        Text("TUNE EQ")
                    }
                    .font(.system(size: 10, weight: .heavy, design: .rounded))
                    .tracking(1.0)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(AppPalette.panelLight, in: Capsule())
                    .overlay(Capsule().stroke(.white.opacity(0.08), lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(17)
        .background(
            RoundedRectangle(cornerRadius: 25)
                .fill(LinearGradient(colors: [Color(red: 0.12, green: 0.12, blue: 0.14), AppPalette.panel], startPoint: .topLeading, endPoint: .bottomTrailing))
        )
        .overlay(RoundedRectangle(cornerRadius: 25).stroke(.white.opacity(0.08), lineWidth: 1))
    }

    private var localAudioButton: some View {
        VStack(spacing: 9) {
            Button { showingFileImporter = true } label: {
                HStack(spacing: 12) {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(AppPalette.mint)
                        .frame(width: 42, height: 42)
                        .background(AppPalette.mint.opacity(0.12), in: RoundedRectangle(cornerRadius: 13))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("PLAY AUDIO FROM FILES")
                            .font(.system(size: 11, weight: .heavy, design: .rounded))
                            .tracking(0.7)
                        Text("MP3 · AAC · WAV · AIFF and more")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(AppPalette.muted)
                    }
                    Spacer()
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(AppPalette.muted)
                }
                .padding(13)
                .background(AppPalette.panel, in: RoundedRectangle(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).stroke(.white.opacity(0.07), lineWidth: 1))
            }
            .buttonStyle(.plain)

            Button {
                do {
                    try audio.playTestTone()
                } catch {
                    alertMessage = "Audio test failed: \(error.localizedDescription)"
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "waveform.circle.fill")
                    VStack(alignment: .leading, spacing: 2) {
                        Text("PLAY BUILT-IN AUDIO TEST")
                        Text("Checks playback and EQ without Files or SoundCloud")
                            .font(.system(size: 9, weight: .medium))
                            .tracking(0)
                            .foregroundStyle(AppPalette.muted)
                    }
                    Spacer()
                    Text("12 SEC")
                        .foregroundStyle(AppPalette.muted)
                }
                .font(.system(size: 10, weight: .heavy, design: .rounded))
                .tracking(0.7)
                .foregroundStyle(AppPalette.mint)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(AppPalette.mint.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(AppPalette.mint.opacity(0.18), lineWidth: 1))
            }
            .buttonStyle(.plain)

            Button(action: openMusicLibrary) {
                HStack(spacing: 12) {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(AppPalette.orange)
                        .frame(width: 42, height: 42)
                        .background(AppPalette.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 13))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("PLAY FROM MY MUSIC LIBRARY")
                            .font(.system(size: 11, weight: .heavy, design: .rounded))
                            .tracking(0.55)
                        Text("Choose downloaded songs stored on this iPhone")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(AppPalette.muted)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(AppPalette.muted)
                }
                .padding(13)
                .background(AppPalette.panel, in: RoundedRectangle(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).stroke(.white.opacity(0.07), lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
        .sheet(isPresented: $showingMusicPicker) {
            MusicLibraryPicker(
                onPick: { collection in
                    showingMusicPicker = false
                    guard let item = collection.items.first else { return }
                    Task {
                        do {
                            try await audio.playMusicLibraryItem(item)
                        } catch {
                            alertMessage = error.localizedDescription
                        }
                    }
                },
                onCancel: { showingMusicPicker = false }
            )
            .ignoresSafeArea()
        }
    }

    private var soundCloudActivityCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Image(systemName: "waveform.path.ecg")
                    .foregroundStyle(AppPalette.orange)
                sectionEyebrow("YOUR SOUNDCLOUD LISTENING")
                Spacer()
                if soundCloudAccount.isConnected {
                    Button {
                        Task {
                            do {
                                try await soundCloudAccount.refreshRecentTracks(backendURL: backendURL)
                            } catch {
                                alertMessage = error.localizedDescription
                            }
                        }
                    } label: {
                        if soundCloudAccount.isLoadingRecentTracks {
                            ProgressView().tint(AppPalette.orange)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(AppPalette.orange)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(soundCloudAccount.isLoadingRecentTracks)
                    .accessibilityLabel("Refresh recent SoundCloud plays")
                } else {
                    Text("NOT CONNECTED")
                        .font(.system(size: 8, weight: .black, design: .rounded))
                        .foregroundStyle(AppPalette.muted)
                }
            }

            if soundCloudAccount.isConnected {
                HStack {
                    Label("Connected as @\(soundCloudAccount.username ?? "SoundCloud user")", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(AppPalette.mint)
                        .lineLimit(1)
                    Spacer()
                    Text("LAST 25 PLAYS")
                        .font(.system(size: 8, weight: .heavy, design: .rounded))
                        .foregroundStyle(AppPalette.muted)
                }
                if soundCloudAccount.recentTracks.isEmpty && !soundCloudAccount.isLoadingRecentTracks {
                    Text("No recent tracks were returned by SoundCloud. Pull to refresh or check your SoundCloud account connection in Settings.")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(AppPalette.muted)
                } else {
                    ForEach(soundCloudAccount.recentTracks) { track in
                        trackRow(track)
                    }
                }
                if let error = soundCloudAccount.lastError {
                    Text(error)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.orange)
                }
            } else {
                Text("Connect your SoundCloud account to see up to 25 recent plays. PulseEQ only reads the SoundCloud profile and recent tracks you authorize; it cannot monitor other apps or read live audio from the SoundCloud app.")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(AppPalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    showingSettings = true
                } label: {
                    Label("CONNECT SOUNDCLOUD ACCOUNT", systemImage: "person.crop.circle.badge.checkmark")
                        .font(.system(size: 10, weight: .heavy, design: .rounded))
                        .tracking(0.5)
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(AppPalette.orange, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(15)
        .background(AppPalette.panel, in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(.white.opacity(0.07), lineWidth: 1))
    }

    private var soundCloudSearchCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "cloud.fill")
                    .foregroundStyle(AppPalette.orange)
                sectionEyebrow("SOUNDCLOUD DISCOVERY")
                Spacer()
                Text("API")
                    .font(.system(size: 8, weight: .black, design: .rounded))
                    .foregroundStyle(AppPalette.orange)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(AppPalette.orange.opacity(0.13), in: Capsule())
            }

            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(AppPalette.muted)
                TextField("Search tracks, artists, mixes…", text: $searchText)
                    .font(.system(size: 13, weight: .medium))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit { searchSoundCloud() }
                if !searchText.isEmpty {
                    Button { searchText = ""; searchResults = [] } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(AppPalette.muted)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 13)
            .frame(height: 48)
            .background(AppPalette.background, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.07), lineWidth: 1))

            Button(action: searchSoundCloud) {
                HStack(spacing: 8) {
                    if isSearching { ProgressView().tint(.black).scaleEffect(0.8) }
                    else { Image(systemName: "waveform.path") }
                    Text(isSearching ? "SEARCHING…" : "SEARCH SOUNDCLOUD")
                }
                .font(.system(size: 11, weight: .black, design: .rounded))
                .tracking(1.1)
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity)
                .frame(height: 45)
                .background(AppPalette.orange, in: RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(.plain)
            .disabled(isSearching || !isBackendConfigured || searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            Text(isBackendConfigured
                 ? "Public, playable tracks only. SoundCloud audio is routed through this app so the equalizer can process it."
                 : "SoundCloud is not connected yet. Set your deployed HTTPS backend in Settings. Local audio files and the equalizer work without it.")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(AppPalette.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .background(AppPalette.panel, in: RoundedRectangle(cornerRadius: 21))
        .overlay(RoundedRectangle(cornerRadius: 21).stroke(.white.opacity(0.07), lineWidth: 1))
    }

    private var soundCloudAttribution: some View {
        HStack(spacing: 12) {
            if let logoURL = URL(string: "https://developers.soundcloud.com/assets/logo_big_white-a38cb93cd8fa05a93183280f295e13aff1a4ae0945ca2fb0efbe85b82588431e.png"),
               let homeURL = URL(string: "https://soundcloud.com") {
                Link(destination: homeURL) {
                    AsyncImage(url: logoURL) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFit()
                        } else {
                            HStack(spacing: 5) {
                                Image(systemName: "cloud.fill").foregroundStyle(AppPalette.orange)
                                Text("SOUNDCLOUD").font(.system(size: 10, weight: .black, design: .rounded)).tracking(1)
                            }
                        }
                    }
                    .frame(width: 112, height: 28)
                    .accessibilityLabel("SoundCloud logo")
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("POWERED BY SOUNDCLOUD")
                    .font(.system(size: 8, weight: .black, design: .rounded))
                    .tracking(0.9)
                    .foregroundStyle(.white)
                Text("Creator credit and original track links appear with each result.")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(AppPalette.muted)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 5)
    }

    private func trackRow(_ track: SoundCloudTrack) -> some View {
        VStack(spacing: 3) {
            Button {
                playSoundCloudTrack(track)
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 11).fill(AppPalette.panelLight)
                        if let artwork = track.artworkURL, let url = URL(string: artwork) {
                            AsyncImage(url: url) { phase in
                                if let image = phase.image { image.resizable().scaledToFill() }
                                else { Image(systemName: "waveform").foregroundStyle(AppPalette.orange) }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 11))
                        } else {
                            Image(systemName: "waveform").foregroundStyle(AppPalette.orange)
                        }
                    }
                    .frame(width: 49, height: 49)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(track.title)
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(track.artistName)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(AppPalette.muted)
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            Text("SOUNDCLOUD")
                                .foregroundStyle(AppPalette.orange)
                            Text("· \(track.durationText)")
                                .foregroundStyle(AppPalette.muted)
                        }
                        .font(.system(size: 8, weight: .heavy, design: .rounded))
                        .tracking(0.5)
                    }
                    Spacer(minLength: 0)
                    if loadingTrackID == track.id {
                        ProgressView().tint(AppPalette.orange)
                    } else {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 25))
                            .foregroundStyle(AppPalette.orange)
                    }
                }
                .padding(10)
                .background(AppPalette.panel, in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(.white.opacity(0.06), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(loadingTrackID != nil)

            if let sourceURL = track.safePermalinkURL {
                HStack {
                    Spacer()
                    Link(destination: sourceURL) {
                        HStack(spacing: 4) {
                            Text("OPEN ORIGINAL TRACK ON SOUNDCLOUD")
                            Image(systemName: "arrow.up.right")
                        }
                        .font(.system(size: 8, weight: .heavy, design: .rounded))
                        .tracking(0.45)
                        .foregroundStyle(AppPalette.orange)
                    }
                }
                .padding(.horizontal, 4)
                .padding(.bottom, 4)
            }
        }
    }

    private var equalizerScreen: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 5) {
                            sectionEyebrow("REAL-TIME AUDIO PROCESSING")
                            Text("10-BAND EQ")
                                .font(.system(size: 28, weight: .black, design: .rounded))
                                .tracking(0.5)
                        }
                        Spacer()
                        Toggle("EQ", isOn: Binding(
                            get: { audio.isEQEnabled },
                            set: { audio.setEQEnabled($0) }
                        ))
                        .labelsHidden()
                        .tint(AppPalette.orange)
                    }
                    Text("Adjust the live AVAudioEngine signal chain. Changes apply to the sound leaving this app.")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(AppPalette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }

                presetSelector

                VStack(spacing: 16) {
                    ForEach(0..<AudioEngineManager.frequencies.count, id: \.self) { index in
                        bandSlider(index: index)
                    }
                }
                .padding(17)
                .background(AppPalette.panel, in: RoundedRectangle(cornerRadius: 22))
                .overlay(RoundedRectangle(cornerRadius: 22).stroke(.white.opacity(0.07), lineWidth: 1))

                HStack(spacing: 8) {
                    Image(systemName: "airpodspro")
                        .foregroundStyle(AppPalette.mint)
                    Text("OUTPUT")
                        .font(.system(size: 9, weight: .black, design: .rounded))
                        .tracking(1.1)
                    Spacer()
                    Text(audio.outputName)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(AppPalette.muted)
                        .lineLimit(1)
                }
                .padding(14)
                .background(AppPalette.panel, in: RoundedRectangle(cornerRadius: 16))
                currentTrackAttribution
                Text("Tip: keep preamp/headphone volume moderate when boosting bass or treble. iOS sends audio to the output selected in Control Center.")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(AppPalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 24)
        }
    }

    private var presetSelector: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionEyebrow("QUICK PRESETS")
                Spacer()
                Button("RESET") { activePreset = .flat; audio.applyPreset(.flat) }
                    .font(.system(size: 9, weight: .black, design: .rounded))
                    .tracking(1)
                    .foregroundStyle(AppPalette.orange)
                    .buttonStyle(.plain)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(EQPreset.allCases) { preset in
                        Button {
                            withAnimation(.spring(response: 0.32, dampingFraction: 0.75)) {
                                activePreset = preset
                                audio.applyPreset(preset)
                            }
                        } label: {
                            Text(preset.rawValue.uppercased())
                                .font(.system(size: 9, weight: .black, design: .rounded))
                                .tracking(0.6)
                                .foregroundStyle(activePreset == preset ? .black : .white)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 11)
                                .background(activePreset == preset ? AppPalette.orange : AppPalette.panelLight, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func bandSlider(index: Int) -> some View {
        VStack(spacing: 5) {
            HStack {
                Text(AudioEngineManager.frequencyLabels[index])
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Spacer()
                Text(String(format: "%+.1f dB", Double(audio.gains[index])))
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(audio.gains[index] > 0.05 ? AppPalette.orange : AppPalette.muted)
            }
            Slider(value: Binding(
                get: { Double(audio.gains[index]) },
                set: { activePreset = nil; audio.setGain(Float($0), at: index) }
            ), in: -12...12, step: 0.5)
            .tint(AppPalette.orange)
            HStack {
                Text("−12 dB")
                Spacer()
                Text("0")
                Spacer()
                Text("+12 dB")
            }
            .font(.system(size: 8, weight: .medium, design: .monospaced))
            .foregroundStyle(AppPalette.muted.opacity(0.65))
        }
        .opacity(audio.isEQEnabled ? 1 : 0.42)
        .disabled(!audio.isEQEnabled)
    }

    @ViewBuilder
    private var currentTrackAttribution: some View {
        if let sourceURL = audio.currentSourceURL {
            Link(destination: sourceURL) {
                HStack(spacing: 8) {
                    Image(systemName: "cloud.fill")
                        .foregroundStyle(AppPalette.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("SOUNDCLOUD CREATOR CREDIT")
                            .font(.system(size: 9, weight: .black, design: .rounded))
                            .tracking(0.8)
                            .foregroundStyle(.white)
                        Text("\(audio.currentArtist) · Open original track")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(AppPalette.muted)
                            .lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: "arrow.up.right.square")
                        .foregroundStyle(AppPalette.orange)
                }
                .padding(13)
                .background(AppPalette.panel, in: RoundedRectangle(cornerRadius: 15))
            }
        }
    }

    private var miniPlayer: some View {
        HStack(spacing: 11) {
            ZStack {
                RoundedRectangle(cornerRadius: 9).fill(AppPalette.orange.opacity(0.16))
                Image(systemName: "waveform")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(AppPalette.orange)
            }
            .frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(audio.currentTitle)
                    .font(.system(size: 10, weight: .bold))
                    .lineLimit(1)
                Text(audio.currentArtist)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(AppPalette.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button { selectedTab = 1 } label: {
                Image(systemName: "slider.vertical.3")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(AppPalette.muted)
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)
            Button { audio.togglePlayback() } label: {
                Image(systemName: audio.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 13, weight: .black))
                    .foregroundStyle(.black)
                    .frame(width: 36, height: 36)
                    .background(AppPalette.orange, in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(audio.currentTitle == "Nothing playing")
        }
        .padding(.horizontal, 17)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.07)).frame(height: 1) }
    }

    private func sectionEyebrow(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 9, weight: .black, design: .rounded))
            .tracking(1.6)
            .foregroundStyle(AppPalette.muted)
    }

    private func searchSoundCloud() {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isSearching, !query.isEmpty else { return }
        guard isBackendConfigured else {
            alertMessage = "SoundCloud is not connected. Deploy the companion backend, then enter its HTTPS address in Settings."
            showingSettings = true
            return
        }
        isSearching = true
        didSearch = false
        searchResults = []
        Task {
            defer { isSearching = false }
            do {
                searchResults = try await SoundCloudService.shared.searchTracks(query: query, backendURL: backendURL)
                didSearch = true
            } catch {
                alertMessage = error.localizedDescription
                didSearch = true
            }
        }
    }

    private func playSoundCloudTrack(_ track: SoundCloudTrack) {
        guard isBackendConfigured else {
            alertMessage = "SoundCloud is not connected. Set your deployed HTTPS backend address in Settings."
            showingSettings = true
            return
        }
        loadingTrackID = track.id
        Task {
            defer { loadingTrackID = nil }
            do {
                let fileURL = try await SoundCloudService.shared.downloadTrack(track, backendURL: backendURL)
                try audio.startPlayback(
                    fileURL: fileURL,
                    title: track.title,
                    artist: "\(track.artistName) · SoundCloud",
                    sourceURL: track.safePermalinkURL,
                    deleteFileWhenFinished: true
                )
            } catch {
                alertMessage = error.localizedDescription
            }
        }
    }

    private func openMusicLibrary() {
        switch MPMediaLibrary.authorizationStatus() {
        case .authorized:
            showingMusicPicker = true
        case .notDetermined:
            MPMediaLibrary.requestAuthorization { status in
                DispatchQueue.main.async {
                    if status == .authorized {
                        showingMusicPicker = true
                    } else {
                        alertMessage = "Music Library access was declined. You can enable it later in iPhone Settings → PulseEQ → Media & Apple Music."
                    }
                }
            }
        case .denied:
            alertMessage = "Music Library access is turned off. Open Settings → PulseEQ → Media & Apple Music and allow access, then try again."
        case .restricted:
            alertMessage = "Music Library access is restricted by this iPhone's settings or parental controls."
        @unknown default:
            alertMessage = "The iPhone returned an unknown Music Library permission status."
        }
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        do {
            let urls = try result.get()
            guard let source = urls.first else { return }
            let hasAccess = source.startAccessingSecurityScopedResource()
            defer { if hasAccess { source.stopAccessingSecurityScopedResource() } }

            let destinationFolder = FileManager.default.temporaryDirectory
                .appendingPathComponent("PulseEQ-Local", isDirectory: true)
            try FileManager.default.createDirectory(at: destinationFolder, withIntermediateDirectories: true)
            let safeName = source.lastPathComponent.isEmpty ? "Imported-Audio" : source.lastPathComponent
            let destination = destinationFolder.appendingPathComponent("\(UUID().uuidString)-\(safeName)")

            // File providers (including iCloud Drive) require coordinated reads.
            // Copy into the app container before releasing the security scope.
            let coordinator = NSFileCoordinator(filePresenter: nil)
            var coordinationError: NSError?
            var copyError: Error?
            coordinator.coordinate(readingItemAt: source, options: [], error: &coordinationError) { readableURL in
                do {
                    try FileManager.default.copyItem(at: readableURL, to: destination)
                } catch {
                    copyError = error
                }
            }
            if let coordinationError { throw coordinationError }
            if let copyError { throw copyError }
            guard FileManager.default.fileExists(atPath: destination.path) else {
                throw AudioPlaybackError.importedFileUnavailable
            }

            try audio.startPlayback(
                fileURL: destination,
                title: source.deletingPathExtension().lastPathComponent,
                artist: "Local audio file",
                deleteFileWhenFinished: true
            )
        } catch {
            alertMessage = "Couldn't open that audio file: \(error.localizedDescription)"
        }
    }

    private func timeString(_ value: TimeInterval) -> String {
        guard value.isFinite else { return "0:00" }
        let seconds = max(0, Int(value))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

private struct AnimatedSignalBars: View {
    let level: Float

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.08, paused: level < 0.01)) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 4) {
                ForEach(0..<34, id: \.self) { index in
                    let variation = 0.42 + 0.58 * abs(sin(time * 2.8 + Double(index) * 0.39))
                    let amplitude = min(max(Double(level), 0), 1) * variation
                    Capsule()
                        .fill(LinearGradient(colors: [AppPalette.orange, AppPalette.mint.opacity(0.9)], startPoint: .bottom, endPoint: .top))
                        .frame(maxWidth: .infinity)
                        .frame(height: 3 + CGFloat(amplitude) * 33)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeOut(duration: 0.10), value: level)
        }
        .accessibilityLabel(level > 0.01 ? "Live audio level meter" : "Audio signal idle")
    }
}

private struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var soundCloudAccount: SoundCloudAccountManager
    @AppStorage("soundCloudBackendURL") private var backendURL = "https://your-backend.example.com"
    @State private var isTestingBackend = false
    @State private var backendStatus: String?
    @State private var backendTestSucceeded = false
    @State private var musicLibraryStatus = MPMediaLibrary.authorizationStatus()
    @State private var isSoundCloudActionRunning = false
    @State private var soundCloudAccountMessage: String?
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            Form {
                Section("SoundCloud connection") {
                    TextField("https://your-backend.example.com", text: $backendURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    Text("Enter the public HTTPS address of your deployed companion backend. The example address is not a real server. Keep SoundCloud API credentials on the server, never in the app.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button {
                        testBackend()
                    } label: {
                        HStack {
                            if isTestingBackend { ProgressView() }
                            Text(isTestingBackend ? "CHECKING BACKEND…" : "TEST CONNECTION")
                        }
                    }
                    .disabled(isTestingBackend || backendURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if let backendStatus {
                        Label(backendStatus, systemImage: backendTestSucceeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(backendTestSucceeded ? .green : .orange)
                    }
                }
                Section("SoundCloud account access") {
                    if soundCloudAccount.isConnected {
                        Label("Connected as @\(soundCloudAccount.username ?? "SoundCloud user")", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Button {
                            runSoundCloudAction {
                                try await soundCloudAccount.refreshRecentTracks(backendURL: backendURL)
                                soundCloudAccountMessage = "Recent SoundCloud plays refreshed."
                            }
                        } label: {
                            HStack {
                                if isSoundCloudActionRunning { ProgressView() }
                                Text("REFRESH RECENT LISTENING")
                            }
                        }
                        .disabled(isSoundCloudActionRunning || !isBackendConfigured)
                        Button("DISCONNECT SOUNDCLOUD", role: .destructive) {
                            Task {
                                isSoundCloudActionRunning = true
                                await soundCloudAccount.disconnect(backendURL: backendURL)
                                soundCloudAccountMessage = "SoundCloud was disconnected and the saved tokens were removed from this iPhone."
                                isSoundCloudActionRunning = false
                            }
                        }
                        .disabled(isSoundCloudActionRunning)
                    } else {
                        Text("Connect with SoundCloud's official authorization page. PulseEQ requests access only to your account profile and SoundCloud's recent-track history.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Button {
                            runSoundCloudAction {
                                try await soundCloudAccount.connect(backendURL: backendURL)
                                soundCloudAccountMessage = "Connected to SoundCloud. Recent tracks are available in Player."
                            }
                        } label: {
                            HStack {
                                if isSoundCloudActionRunning || soundCloudAccount.isConnecting { ProgressView() }
                                Text("CONNECT WITH SOUNDCLOUD")
                            }
                        }
                        .disabled(isSoundCloudActionRunning || soundCloudAccount.isConnecting || !isBackendConfigured)
                    }
                    Text("What PulseEQ can access: your SoundCloud profile and up to 25 recent tracks returned by SoundCloud. It does not read other apps, messages, browsing activity, microphone audio, or a live playback stream from the standalone SoundCloud app.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text("Tracks are processed by the equalizer only when you start them inside PulseEQ. Some tracks may be unavailable for in-app playback because of SoundCloud's access, region, or creator restrictions.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if let soundCloudAccountMessage {
                        Label(soundCloudAccountMessage, systemImage: "info.circle")
                            .font(.footnote)
                    }
                }
                Section("Music library access") {
                    HStack {
                        Label("iPhone music library", systemImage: musicLibraryStatus == .authorized ? "checkmark.circle.fill" : "music.note.list")
                        Spacer()
                        Text(musicLibraryStatusText)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(musicLibraryStatus == .authorized ? .green : .secondary)
                    }
                    Text("PulseEQ asks iOS for permission to browse your music library. If you allow it, you can choose compatible songs stored on this iPhone and play them through the 10-band equalizer.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text("Important: Apple Music subscription tracks protected by DRM, and songs available only in the cloud, cannot be passed through PulseEQ's equalizer. Use downloaded, compatible tracks or import an audio file in Files.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if musicLibraryStatus == .denied {
                        Button("OPEN IPHONE SETTINGS", systemImage: "arrow.up.forward.app") {
                            openSystemSettings()
                        }
                    } else if musicLibraryStatus == .restricted {
                        Label("Access is restricted on this device.", systemImage: "lock.fill")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else if musicLibraryStatus == .authorized {
                        Label("Access is enabled. Use Player → Play from My Music Library to choose a song.", systemImage: "checkmark.circle.fill")
                            .font(.footnote)
                            .foregroundStyle(.green)
                    } else {
                        Button("ALLOW MUSIC LIBRARY ACCESS", systemImage: "music.note.list") {
                            requestMusicLibraryAccess()
                        }
                    }
                }
                Section("Audio routing") {
                    Label("AirPods Pro 3 and other Bluetooth headphones are supported through the iOS audio route.", systemImage: "airpodspro")
                    Text("Connect or select your headphones in iOS Control Center. The app follows the system-selected output.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("About the equalizer") {
                    Text("The 10-band EQ is an AVAudioUnitEQ inside PulseEQ's playback chain. It processes imported audio files and compatible, non-DRM songs selected from your iPhone music library. Apple Music subscription tracks protected by DRM cannot be routed through this equalizer, and iOS does not let PulseEQ change audio in other apps.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("PulseEQ Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .tint(AppPalette.orange)
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            musicLibraryStatus = MPMediaLibrary.authorizationStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            musicLibraryStatus = MPMediaLibrary.authorizationStatus()
        }
    }

    private var isBackendConfigured: Bool {
        let value = backendURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return !value.isEmpty && value != "https://your-backend.example.com"
    }

    private func runSoundCloudAction(_ action: @escaping () async throws -> Void) {
        isSoundCloudActionRunning = true
        soundCloudAccountMessage = nil
        Task {
            defer { isSoundCloudActionRunning = false }
            do {
                try await action()
            } catch {
                soundCloudAccountMessage = error.localizedDescription
            }
        }
    }

    private var musicLibraryStatusText: String {
        switch musicLibraryStatus {
        case .notDetermined: return "Not asked"
        case .denied: return "Declined"
        case .authorized: return "Allowed"
        case .restricted: return "Restricted"
        @unknown default: return "Unknown"
        }
    }

    private func requestMusicLibraryAccess() {
        MPMediaLibrary.requestAuthorization { status in
            DispatchQueue.main.async {
                musicLibraryStatus = status
            }
        }
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        openURL(url)
    }

    private func testBackend() {
        isTestingBackend = true
        backendStatus = nil
        Task {
            defer { isTestingBackend = false }
            do {
                try await SoundCloudService.shared.testBackend(backendURL: backendURL)
                backendTestSucceeded = true
                backendStatus = "Connected. SoundCloud credentials are configured."
            } catch {
                backendTestSucceeded = false
                backendStatus = error.localizedDescription
            }
        }
    }
}


/// Presents Apple's native media-library picker after the user grants access.
private struct MusicLibraryPicker: UIViewControllerRepresentable {
    let onPick: (MPMediaItemCollection) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onCancel: onCancel)
    }

    func makeUIViewController(context: Context) -> MPMediaPickerController {
        let picker = MPMediaPickerController(mediaTypes: .music)
        picker.delegate = context.coordinator
        picker.allowsPickingMultipleItems = false
        picker.showsCloudItems = false
        picker.prompt = "Choose a downloaded song to play through PulseEQ's equalizer"
        return picker
    }

    func updateUIViewController(_ uiViewController: MPMediaPickerController, context: Context) {}

    final class Coordinator: NSObject, MPMediaPickerControllerDelegate {
        private let onPick: (MPMediaItemCollection) -> Void
        private let onCancel: () -> Void

        init(onPick: @escaping (MPMediaItemCollection) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }

        func mediaPicker(_ mediaPicker: MPMediaPickerController, didPickMediaItems mediaItemCollection: MPMediaItemCollection) {
            onPick(mediaItemCollection)
        }

        func mediaPickerDidCancel(_ mediaPicker: MPMediaPickerController) {
            onCancel()
        }
    }
}
