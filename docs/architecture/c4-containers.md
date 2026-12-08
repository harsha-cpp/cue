# CueDesk architecture and readiness

CueDesk is a working personal macOS interview helper. Two processes run on the candidate’s Mac. Swift handles the interview flow, and a bundled Go service manages access to ElevenLabs. Each Mac running this version needs a configured backend credential.

## Runtime diagram

![CueDesk audio and answer flow](cuedesk-architecture.png)

[Scalable diagram](cuedesk-architecture.svg) · [System context](c4-context.md)

## Container diagram source

```mermaid
C4Container
  title CueDesk runtime containers
  System_Ext(call, "Call application", "Plays interviewer audio")
  System_Boundary(local, "CueDesk on the candidate's Mac") {
    Container(app, "CueDesk", "SwiftUI, AppKit, Core Audio", "Captures audio, detects questions, renders text")
    Container(relay, "CueDesk backend", "Go, Gorilla WebSocket", "Authenticates and relays both streams")
  }
  System_Ext(keychain, "macOS Keychain", "Stores the backend credential on this Mac")
  System_Ext(scribe, "ElevenLabs Scribe v2 Realtime", "Produces partial and finalized transcripts")
  System_Ext(agent, "ElevenLabs text-only Agent", "Generates written suggestions")
  Rel(call, app, "Supplies playback", "Core Audio tap")
  Rel(app, relay, "Sends PCM or contextualized questions", "Authenticated loopback WebSockets")
  Rel(relay, app, "Forwards transcript or answer events", "Loopback WebSockets")
  Rel(relay, keychain, "Reads the provider credential")
  Rel(relay, scribe, "Sends 16 kHz mono audio", "WSS")
  Rel(scribe, relay, "Streams transcript events", "WSS")
  Rel(relay, agent, "Sends the question and selected context", "Signed WebSocket")
  Rel(agent, relay, "Streams answer text", "WSS")
```

The Swift app launches the backend and reads its loopback port and per-launch token through a private pipe. The backend also uses HTTPS for agent setup and signed connection URLs. Its environment can supply credentials for a managed installation.

The Swift process extracts resume and job-description text locally. It builds each prompt with the selected round, document excerpts, and relevant prior turns. The answer queue tracks finalized and interrupted responses so only finalized suggestions enter later prompt history. Changing the selected sources starts a fresh provider conversation. ElevenLabs receives audio on the transcription connection and the assembled prompt on the answer connection. Stop clears the live session and keeps its review in memory. Provider retention is governed by the ElevenLabs account settings.

## Readiness assessment

The packaged helper handshake and automated suites cover local behavior. The table records an earlier synthetic audio probe against the live provider.

| Live synthetic probe | Time to a useful phrase | Observation |
|---|---:|---|
| Inner join versus left join | 2.20 s | Explained matching rows, preserved left rows and nulls. |
| Two matching rows on the right | 2.19 s | Resolved the follow-up and explained duplicate output rows. |
| A process the candidate improved | 2.09 s | Used the fictional resume’s report-validation example and measured improvement. |
| How the result was measured | 2.19 s | Used the supplied timing method and the 50-to-20-minute change. |

One session used synthesized English speech, a fictional resume and job description, the packaged backend, and live ElevenLabs services. Timing started when the test fed the final 100 ms audio chunk containing speech and ended at the first observed answer prefix with substantive content. The measurement point was Swift session state, immediately upstream of the floating panel. The test injected PCM and bypassed physical audio capture. Treat the figures as approximate. The 38-of-40, three-second release target still needs a representative benchmark.

**Question detection.** An offline pass of the [benchmark script](../live-call-benchmark.md) through the current detector identified all 40 scripted questions and ignored the three call-logistics lines. The script inputs were finalized text, so the result covers the detector’s handling of phrasing, fragments, and late constraints.

**Session reliability.** The automated checks exercise interrupted answers, transcription recovery, authenticated relay access, and startup of the helper from the signed app bundle. Physical AirPods switching, full-screen behavior in meeting clients, and sustained calls on variable networks still need real-call verification.

**Release priority.** Run the [40-question live call benchmark](../live-call-benchmark.md) in an actual call client with AirPods. Track missed questions, false triggers, irrelevant answers, and time to the first useful phrase on screen.
