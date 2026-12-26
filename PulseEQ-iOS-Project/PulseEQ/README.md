# PulseEQ — iOS audio player + 10-band equalizer

PulseEQ is a SwiftUI iPhone app that plays audio inside the app and processes that audio through an `AVAudioUnitEQ` node in an `AVAudioEngine` graph. It follows the active iOS output route, including AirPods and other Bluetooth headphones.

## What the app does

- 10 adjustable bands at 31, 62, 125, 250, 500, 1k, 2k, 4k, 8k and 16k Hz, each from -12 dB to +12 dB.
- Flat, Bass Boost, Vocal, Treble, Electronic and Acoustic presets; live EQ bypass.
- Low-shelf and high-shelf filters at the ends of the EQ, with parametric mid bands.
- Local audio playback from Files using `AVAudioFile` and `AVAudioPlayerNode`.
- In-app SoundCloud search and playback through the companion backend.
- Playback controls and track metadata for the iOS Lock Screen / Control Center.
- Background audio playback, interruption handling, audio-route updates and recovery after media services reset.
- A live output-level meter driven by audio samples from the engine mixer (not a decorative random animation).
- A built-in 12-second, low-volume test tone to verify playback/output/EQ without relying on iCloud Files or a SoundCloud backend.
- File-provider-coordinated copying for local audio imports, including Files/iCloud locations.
- The supplied SoundCloud Equalizer artwork installed as an opaque 1024 × 1024 app icon.

## Important iOS limitation

**This app cannot equalize sound produced by a different app.** iOS does not provide a public API for a normal third-party app to intercept Spotify, Apple Music, the official SoundCloud app, YouTube, or other apps' audio output. The EQ processes audio played by PulseEQ itself: a file opened in PulseEQ or a SoundCloud track played by PulseEQ's own player. Select AirPods in iOS Control Center to hear PulseEQ through them.

## Build the iOS app

A Mac with Xcode 16 or later and the iOS 17 SDK is required.

1. Open `PulseEQ.xcodeproj` in Xcode.
2. In **Signing & Capabilities**, choose your Apple Developer team and replace `com.example.PulseEQ` with a bundle identifier you control.
3. Build and run on an iPhone or export an IPA from Xcode.
4. The project includes the `audio` background mode so playback can continue with the screen locked. Test this on a real device; simulator playback and Bluetooth routing are not a substitute for device testing.

The `build-ipa.sh` script can archive/export a signed build from a Mac when `TEAM_ID` and `BUNDLE_ID` are supplied. The `codemagic.yaml` workflow builds an **unsigned** IPA for a later signing step.

## Enable SoundCloud search and playback

SoundCloud requires a registered API application and a Client ID / Client Secret. Current SoundCloud registration instructions require an Artist Pro subscription. Keep the secret on the server; never put it in the iOS app.

1. Register or retrieve API credentials using the official [SoundCloud API key guide](https://developers.soundcloud.com/docs/api/register-app).
2. On a server with Node.js 20+ and FFmpeg installed, open `SoundCloudBackend/`.
3. Run `npm install`.
4. Copy `.env.example` to `.env` and set `SOUNDCLOUD_CLIENT_ID` and `SOUNDCLOUD_CLIENT_SECRET`. Do not commit `.env`.
5. Run `npm start` and publish the service behind HTTPS.
6. In PulseEQ → Settings, enter the public HTTPS base URL for that server and tap **Test Connection**.

The app's default URL is deliberately a placeholder; SoundCloud will not work until a real backend is deployed and credentials are configured. Local audio imported from Files, the built-in audio test, and the EQ do not need the SoundCloud backend. In the Player tab, use **PLAY BUILT-IN AUDIO TEST** first to verify that PulseEQ can send sound to the currently selected iPhone/AirPods output. If that tone works, then try **PLAY AUDIO FROM FILES**. SoundCloud search/playback remains unavailable until you deploy the backend and enter its HTTPS URL in Settings.

### Backend endpoints

- `GET /health` — reports service status and whether credentials are configured.
- `GET /api/search?q=...` — searches public, playable tracks.
- `GET /api/tracks/:urn/audio` — requests the SoundCloud AAC HLS stream and transcodes it to MP3 for the in-app EQ audio chain.

The backend uses the current AAC HLS fields (`hls_aac_160_url`, with `hls_aac_96_url` as fallback). Legacy MP3/Opus stream fields were scheduled for removal after December 31, 2025. The backend accepts only SoundCloud's documented current playback CDN host and does not forward the private OAuth token to the signed CDN URL. See the [SoundCloud streaming migration notice](https://developers.soundcloud.com/blog/api-streaming-urls/).

SoundCloud can restrict individual tracks by creator settings, subscription/paywall rules or geography. Only tracks that SoundCloud exposes as playable can be streamed by this integration. Use the SoundCloud attribution and original-track link displayed in the app, and comply with SoundCloud's API Terms and attribution rules.

## AirPods

Pair AirPods in iOS Settings → Bluetooth. PulseEQ follows the iPhone's selected audio output; use Control Center to select AirPods when needed. It does not control AirPods firmware features such as ANC, Adaptive Audio or device-level Adaptive EQ.

## Validation and release notes

The source was syntax-parsed with Swift 6.2's frontend parser, `server.mjs` passed `node --check`, and the Xcode project / app Info.plist passed `plutil -lint` in the available Linux environment. This is **not** an Xcode build or device test: this environment does not include Apple's iOS SDK, `xcodebuild`, a signing certificate or provisioning profile. A real iPhone build and playback test remain required before release.

The uploaded IPA was not rebuilt from these source changes. The IPA in the upload has no embedded `_CodeSignature` directory; therefore it is not the final signed app package. Build the updated project on a Mac/CI runner, then submit that newly exported IPA to your signing workflow.
