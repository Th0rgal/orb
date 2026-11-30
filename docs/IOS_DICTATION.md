# iOS dictation

Tap the microphone in a conversation, side question, or inline Inbox reply. Orb captures 16 kHz mono PCM and streams it to ElevenLabs while you speak. The capsule shows provisional words, microphone levels, and elapsed time. Tap Stop or the upward arrow to insert the committed transcript into the originating draft. Cancel discards the recording. Hold the microphone to select the recognition language.

Orb requests a single-use token from its authenticated Core connection at `POST /api/voice/realtime-token`. Audio goes directly to Scribe v2 Realtime over TLS. Orb retains the same samples in memory for up to 120 seconds. A failed token request, broken socket, or missing final acknowledgement clears the provisional text and sends the complete recording to the existing Spark relay after you stop. Spark receives a WAV through `POST /api/voice/transcribe?language=fr`. A failed fallback retains the recording for retry while the composer is open. Settings → Dictation → Use Spark only keeps audio on the Orb/Spark path.

The microphone permission string explains remote transcription. Leaving the composer, entering background, or an audio interruption cancels and fences late responses. A microphone permission dialog may temporarily make the scene inactive; this must not cancel permission acquisition. The existing draft stays intact.

Audio route-change and interruption notifications are delivered to composer observers on the main queue before accessing SwiftUI or `OrbDictation` state. System audio notifications can originate on a secondary thread; invoking a MainActor callback directly can crash under Swift 6. Regression coverage posts both notifications from a background queue and exercises real microphone permission and recorder startup in the simulator, alongside the deterministic transcription fixtures.

## Server configuration

Core mints single-use Scribe tokens with `ELEVENLABS_API_KEY_FILE` or `ELEVENLABS_API_KEY`. Only the token reaches the iPhone.

- `SANDBOXED_VOICE_TRANSCRIPTION_URL`: trusted upstream endpoint; default `http://100.77.4.93:8000/v1/audio/transcriptions`, reachable from Core over Tailscale.
- `SANDBOXED_VOICE_TRANSCRIPTION_TOKEN`: optional upstream bearer token; never forwarded to the client. The client's Orb JWT is never forwarded upstream.

The existing Spark `dgx-router` forwards `/v1/audio/*` to Cohere Transcribe on localhost:8002 under its foreground GPU lock. Do not bypass the router, reload models, or restart chat/ASR inference to test iOS.

The Spark endpoint requires normal Core authentication, accepts only bounded PCM WAV (4 MiB / 120 s recording plus one second of audio-frame timing tolerance), permits two simultaneous requests, times out after 90 seconds, does not follow redirects and bounds the transcript response to 64 KiB. Busy or unavailable upstreams return a retryable error without exposing upstream response bodies/credentials.
