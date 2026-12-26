# PulseEQ — iOS audio player + 10-band equalizer

PulseEQ is a SwiftUI iOS app project for playback through the iPhone's currently selected audio route, including AirPods Pro 3 and other Bluetooth headphones. It inserts Apple's `AVAudioUnitEQ` into an `AVAudioEngine` graph, so the 10 sliders and presets change audio in the app's actual playback chain.

## What is implemented

- Native SwiftUI interface with animated signal bars, gradient/glow styling, mini player and a custom app icon.
- 10 parametric EQ bands at 31, 62, 125, 250, 500, 1k, 2k, 4k, 8k and 16k Hz; each supports -12 to +12 dB.
- Flat, Bass Boost, Vocal, Treble, Electronic and Acoustic presets; live EQ enable/bypass switch.
- Local audio import from Files using `AVAudioFile` + `AVAudioPlayerNode`.
- AirPods support through the system audio route. The app reads and displays the current iOS output route; connect/select AirPods in Bluetooth / Control Center.
- SoundCloud public-track search and custom-player playback through the included companion backend. Creator names and original track links are displayed, with SoundCloud branding linked to SoundCloud.
- SoundCloud audio is temporarily buffered to the app's temporary directory for the EQ audio engine and is not placed in a user-facing offline library.

## Important audio boundary

The EQ processes audio played **inside PulseEQ**. iOS does not let a normal third-party app insert an equalizer into another app's audio output, so this cannot EQ audio playing in the official SoundCloud app, Apple Music, Spotify, etc.

## 1. Build the iOS app (requires a Mac with Xcode)

This workspace is an Xcode project targeting iOS 17 or later.

1. Open `PulseEQ.xcodeproj` in Xcode on a Mac.
2. In **Signing & Capabilities**, choose your Apple Developer team and replace `com.example.PulseEQ` with a bundle identifier you control.
3. Choose an iPhone simulator to test the UI/local file playback, or select your connected iPhone.
4. Build and run. To export an IPA from Terminal, run `TEAM_ID=YOUR_TEAM_ID BUNDLE_ID=com.yourname.pulseeq ./build-ipa.sh` on the Mac. The script defaults to a development-signed export; set `EXPORT_METHOD=ad-hoc` or `EXPORT_METHOD=app-store-connect` for the matching Apple distribution workflow and provisioning setup.

An IPA cannot be reliably produced or signed in this Linux workspace: Apple's iOS SDK, Xcode build tools, and your signing certificate/provisioning profile are not available here. The included project is the source/build handoff, not a pre-signed IPA.

## 2. Configure SoundCloud API access

SoundCloud currently requires a registered application and treats API clients as confidential; its token exchange uses a client ID and client secret. **Do not put the client secret in the iOS app.** This project keeps it on the companion backend.

1. Register/manage the integration in [SoundCloud Your Apps](https://soundcloud.com/you/apps/) and follow the current [SoundCloud API key instructions](https://developers.soundcloud.com/docs/api/register-app). SoundCloud's current registration guide says an **Artist Pro subscription is required** to register API applications and receive a Client ID/Client Secret.
2. Copy `SoundCloudBackend/.env.example` to `SoundCloudBackend/.env`.
3. Put your SoundCloud `SOUNDCLOUD_CLIENT_ID` and `SOUNDCLOUD_CLIENT_SECRET` in `.env`. Keep `.env` private and never commit it.
4. On a machine/server with Node.js 20 or later:

   ```bash
   cd SoundCloudBackend
   npm install
   npm start
   ```

5. Install FFmpeg on the backend host (the `ffmpeg` executable must be on `PATH`, or set `FFMPEG_PATH` in `.env`). Deploy the backend behind HTTPS. In PulseEQ, open Settings and enter the backend's HTTPS base URL (for example `https://audio-api.yourdomain.com`). The `https://your-backend.example.com` value in the app is intentionally a placeholder.

The backend requests only public, playable tracks (`access=playable`). SoundCloud may block tracks because of creator restrictions, subscription/paywall rules or geography; those tracks will not play. The included backend has a simple per-IP rate limiter for personal use. Add authentication, monitoring and stricter rate controls before operating it as a public multi-user service.

### Backend endpoints

- `GET /health` — backend status and credential-configured flag.
- `GET /api/search?q=...` — SoundCloud public/playable track search.
- `GET /api/tracks/:urn/audio` — reads SoundCloud's current `/tracks/{track_urn}/streams` HLS URL and transcodes it with FFmpeg to temporary MP3 audio for the app's local EQ playback chain.

The server caches OAuth tokens and persists the replacement refresh token because SoundCloud refresh tokens are single-use. The token cache file is ignored by Git and should remain private.

## 3. AirPods Pro 3

1. Pair AirPods Pro 3 in iOS Settings → Bluetooth.
2. Open PulseEQ and select the AirPods output in Control Center if iOS has not selected it automatically.
3. The app follows the selected system route. It does not attempt to control AirPods firmware features such as ANC, Adaptive Audio or Apple's device-level Adaptive EQ.

The product is officially named **AirPods Pro 3**. The app is designed to work with the Bluetooth audio route; it does not require a private AirPods API.

## 4. Validation status and known limitations

- Swift sources were syntax-parsed in the provided Linux environment.
- The backend JavaScript passed `node --check`.
- The Xcode project file passed `plutil -lint`.
- A real iOS compile, simulator run, device playback test, SoundCloud API call and signed IPA export were **not** possible here because this environment is Linux, has no `xcodebuild`/iOS SDK, and has no SoundCloud credentials or Apple signing identity.
- SoundCloud tracks are fetched via the companion backend. The backend uses SoundCloud's current HLS stream endpoint and FFmpeg to provide an MP3 stream; the iOS app buffers that response to a temporary file before playback so its `AVAudioEngine` EQ can process it. This is not gapless progressive playback; use only in accordance with SoundCloud's current API terms and track availability.
- The SoundCloud attribution logo is loaded from SoundCloud's official white-logo asset URL on the attribution strip; for a production build, consider bundling the current approved asset from the [SoundCloud Buttons & Logos guide](https://developers.soundcloud.com/docs/api/buttons-logos) so it is available offline and remains aligned with current brand guidance.

## Project layout

```text
PulseEQ/
├── PulseEQ.xcodeproj/
├── build-ipa.sh
├── App/
│   ├── PulseEQApp.swift
│   ├── ContentView.swift
│   ├── AudioEngineManager.swift
│   └── SoundCloudService.swift
├── Assets.xcassets/
└── SoundCloudBackend/
    ├── server.mjs
    ├── package.json
    ├── .env.example
    └── .gitignore
```
