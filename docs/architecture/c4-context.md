# CueDesk system context

```mermaid
C4Context
  title CueDesk in an online interview
  Person(candidate, "Candidate", "Reads suggested answers during the call")
  System_Ext(call, "Call application", "Plays the remote interviewer's voice")
  System(cuedesk, "CueDesk", "Captures playback and displays suggestions")
  System_Ext(eleven, "ElevenLabs", "Provides transcription and a text-only agent")
  Rel(call, cuedesk, "Supplies digital playback", "macOS Core Audio tap")
  Rel(candidate, cuedesk, "Selects the source, round and optional documents")
  Rel(cuedesk, candidate, "Displays the suggested answer", "Floating macOS panel")
  Rel(cuedesk, eleven, "Sends audio and contextualized questions", "WSS")
  Rel(eleven, cuedesk, "Streams transcripts and written replies", "WSS")
```

The selected call app can be a browser. The tap operates on processes, so playback from multiple tabs can share the selected source. Audio routing with physical AirPods remains a release test.
