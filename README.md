# CueDesk

A native personal interview helper for macOS 14.2 and later. CueDesk lives entirely in the menu bar: click its waveform icon to open one panel whose main action is **Start live interview**. Preparation, mock interviews, written prompts, review and history sit below it as optional tools. Choose **Try a sample session** from the settings menu to explore it. Right-click the icon for quick actions, including **Start Live Interview**. Sample sessions use bundled examples and run locally.

## Connect a live session

1. Open **Provider connections** from the settings menu and run **Test connection**. With Fireworks selected, this tests transcription and generates a sample answer. Audio is **Automatic** by default: CueDesk finds the call app playing audio, such as Zoom, Teams, FaceTime, Slack, the ChatGPT app, or a browser running Google Meet, and switches to another call app if the first one goes quiet or closes. You can instead pick one app, or explicitly select **All system audio** to capture playback from all apps; Automatic never falls back to it. Use **Test** next to the audio source with spoken playback on the output route you plan to use.
2. Choose the interview language, round, and automatic or manual generation. CueDesk supports English, Spanish, French, German, and Hindi for transcription, question detection, and answers. Add a résumé, job description, or saved interview profile. Use the scratchpad for schemas, code, and constraints. Keep useful project examples in the story bank. Add vocabulary hints for names the transcriber might mishear.
3. Choose **Start live interview**, or press Return. CueDesk starts its backend and connects automatically. Grant macOS system-audio access on first use. The microphone is off by default. You can turn it on under **Microphone and vocabulary** or from the **More** menu during the session.
4. Read answers in the movable, resizable panel. It shows one running feed of questions and answers. The answer being written scrolls to the top of the panel so you can read it from its first line, and a button takes you back to it if you scroll up to an earlier answer. The caption bar shows what CueDesk just heard; choose **Answer this** when a question wasn’t picked up. Under each answer you can copy it, make it shorter, redo it, or correct a misheard question. The **More** menu sets answer mode, detail and text size. New questions queue while the current answer streams. Explicit requests move ahead of pending automatic answers. If an answer is interrupted, retry it from the same card after the connection resumes.
5. Type your own question in the bar at the bottom of the panel. For a written prompt, choose **+** to select a screen area, import a screenshot, or use an image from the clipboard. CueDesk reads the image on your Mac and puts the text in the bar so you can edit it before sending it. **Written prompts** on the home screen also opens this workflow by itself, with no call app or microphone needed.
6. End the session to return home, where you can choose **Interview review**. Add notes, ask for practice priorities, and select the items you want to export.

### Global controls

| Shortcut | Action |
|---|---|
| Control–Option–Command–Space | Show or close the CueDesk panel |
| Control–Option–Command–I | Start a live interview with the selected audio source |
| Control–Option–Command–Return | Send the latest completed question or finish a voice repeat |
| Control–Option–Command–R | Start recording a repeated question. Press again to send it |
| Control–Option–Command–P | Pause or resume |
| Control–Option–Command–S | End the active session |
| Control–Option–Command–H | Hide or restore CueDesk for screen sharing |

Automatic mode waits for three seconds of quiet before sending a completed question. Choose **On demand** to send questions yourself. For a voice repeat, wait until the panel says the microphone is ready, speak the whole question, then press the repeat shortcut again. Command–N focuses the text field when the answer panel is open. See available global shortcuts in setup or the menu-bar context menu.

## Practice, review, and history

Open **Mock interview** for spoken, role-specific questions. Type a response or record it with the microphone, then edit the transcript before you submit. The chosen language applies to spoken questions, voice input, and feedback. Submitted responses and feedback stay in the current review when you return to setup. Coaching works with up to 12 selected questions at a time and can include speech associated with those questions. You can export a larger selection.

Use **Save to history** to keep a review on this Mac across app launches. **Interview history** lets you search saved reviews, reopen one, or select two to compare. The current review stays in memory until you save or export it.

## Screen sharing

Before sharing your entire display, right-click the CueDesk menu-bar icon and choose **Hide for Screen Sharing**, or press **Control–Option–Command–H**. You can also use the eye-slash button in the answer panel. The panel and icon disappear on your Mac while the session continues. After ending the share, press the same shortcut to restore CueDesk.

To keep reading answers during a share, select a specific window in your meeting app. ScreenCaptureKit supports capturing just that window, so a separate CueDesk panel can remain visible on your Mac. Check the meeting app’s share preview to confirm the selected source. [Apple’s screen capture documentation](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-in-macos)

## Backend operation

The bundled Go service opens the ElevenLabs transcription connection and streams answers from the selected answer provider. It listens on an ephemeral loopback port and hands the desktop process a per-launch session token over a private pipe. Closing CueDesk terminates the service.

Use **Provider connections** in setup to enter and test keys. CueDesk saves them in `~/Library/Application Support/CueDesk/providers.env` with owner-only permissions and passes them to the helper through a private pipe. You can also edit the file with one unquoted `NAME=value` per line, then restart CueDesk. A managed `ELEVENLABS_API_KEY` environment value takes precedence.

Choose **Fireworks AI** to use GLM-5.3-Flash for answers, mock interviews, and review coaching. To use another Fireworks model, enter its model or deployment ID. CueDesk uses your saved Fireworks key and selected model first. Without a saved key, it can read `FIREWORKS_API_KEY` and `FIREWORKS_MODEL` from the environment. Run `build/CueDesk.app/Contents/MacOS/CueDesk --configure-fireworks-from-environment` to import a Fireworks key already in your terminal environment, then restart the app. [Fireworks model card](https://fireworks.ai/models/fireworks/glm-5p3-flash)

When **ElevenLabs** is selected for answers, the backend uses `ELEVENLABS_AGENT_ID` if configured, then an agent ID saved in setup, then its automatically managed agent. If an automatically selected agent is missing, the backend provisions a replacement and retries once. Agent provisioning requires permission to create a private text-only agent. The backend caches automatically created agents under Application Support, with separate caches for different API keys entered in setup.

## Stack

| Component | Implementation |
|---|---|
| macOS application | Swift and SwiftUI in a menu bar NSStatusItem with a non-activating NSPanel |
| Provider backend | Go and Gorilla WebSocket, launched automatically by the app |
| Audio input | Core Audio process taps and AVAudioConverter for mono 16 kHz PCM |
| Live transcription | ElevenLabs Scribe v2 Realtime over a WebSocket |
| Question detection | English, Spanish, French, German, and Hindi question patterns, with fragment and constraint assembly and bounded settling |
| Answers | Fireworks AI streaming chat completions or an ElevenLabs text-only Agent, with a session queue and incremental text |
| Documents | PDFKit, Foundation and AppKit for PDF, DOCX and plain text |
| Storage | Credentials in a private environment file or the managed environment, preferences in UserDefaults, saved profiles, stories, and opt-in review history in Application Support |

In a live session, ElevenLabs receives the selected call audio and, when enabled, microphone audio on a separate stream. The selected answer provider receives questions and the relevant text context used to answer them. Vocabulary hints add ElevenLabs’ 20% transcription premium when sent. Provider retention follows the account and service settings. [Realtime transcription](https://elevenlabs.io/docs/api-reference/speech-to-text/v-1-speech-to-text-realtime) · [Fireworks chat completions](https://docs.fireworks.ai/api-reference/post-chatcompletions)

## Build and verify

Open Package.swift in Xcode to work on the source. To create the locally signed app bundle, run `./build-app.sh` from this folder on a Mac with Xcode and Go installed. The default destination is `build/CueDesk.app`. Run `swift test` and `swift build -Xswiftc -strict-concurrency=complete` for the app, and `go test -race ./...` and `go vet ./...` inside `backend` for the relay. Run `build/CueDesk.app/Contents/MacOS/CueDesk --check-backend` to verify the packaged app’s authenticated helper handshake without opening a window or using provider credentials.

The tests cover document extraction, question detection, answer recovery, local OCR, reconnect behavior, audio preflight, optional microphone separation, workspace saves, and the mock and review flows. Use the [live call benchmark](docs/live-call-benchmark.md) to measure from the end of the spoken question to the first useful text on screen and verify route switching.
