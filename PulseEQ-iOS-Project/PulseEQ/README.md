# PulseEQ

SwiftUI iOS music player and 10-band equalizer. Playback is processed by `AVAudioEngine` and `AVAudioUnitEQ`.

Music-library access is user-controlled through iOS authorization. Compatible local, non-DRM songs selected from the device music library are exported to a temporary M4A and played through the EQ chain. Protected subscription music cannot be extracted for third-party EQ processing.
