# PulseEQ

SwiftUI iOS music player and 10-band equalizer. Playback is processed by `AVAudioEngine` and `AVAudioUnitEQ`.

SoundCloud account connection is opt-in. The app uses SoundCloud OAuth 2.1 with PKCE and stores user tokens in iOS Keychain. After authorization it can request the authenticated user's profile and the API's documented last-25-recently-played-tracks endpoint. It does not monitor other apps or capture system audio. SoundCloud tracks are EQ-processed only when the user starts eligible tracks inside PulseEQ.

The companion backend must be deployed with `SOUNDCLOUD_CLIENT_ID`, `SOUNDCLOUD_CLIENT_SECRET`, and `SOUNDCLOUD_REDIRECT_URI=pulseeq://soundcloud/callback`. The redirect URI must also be registered in the SoundCloud app configuration. Never include the client secret in the iOS app or commit it to source control.

Music-library access remains user-controlled through iOS authorization. Compatible local, non-DRM songs selected from the device music library are exported to a temporary M4A and played through the EQ chain. Protected subscription music cannot be extracted for third-party equalization.
