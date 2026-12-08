# CueDesk

CueDesk is a macOS menu-bar app for interview prep and live assistance. It transcribes audio from the selected call app with ElevenLabs and streams suggested answers from Fireworks AI.

## Build

Requires macOS 14.2 or later, Xcode, and Go.

```sh
./build-app.sh
open build/CueDesk.app
```

## Use

1. Click the waveform icon and open **Provider connections**. Enter your ElevenLabs and Fireworks keys, select **Fireworks AI** for answers, and test the connection.
2. Select the call app or leave the audio source on **Automatic**. Use **Test** to check that CueDesk can hear the call, then start a live interview.
3. **Automatic** sends completed questions after three seconds of quiet. **On demand** waits for you to send them. You can also type a question, repeat it aloud, or capture a written prompt.

The home panel also includes interview profiles, mock interviews, and session reviews.

| Shortcut | Action |
| --- | --- |
| Control–Option–Command–Space | Show or close CueDesk |
| Control–Option–Command–I | Start a live interview |
| Control–Option–Command–Return | Send the latest question |
| Control–Option–Command–R | Start or send a voice repeat |
| Control–Option–Command–P | Pause or resume |
| Control–Option–Command–S | End the session |
| Control–Option–Command–H | Hide or restore CueDesk for screen sharing |

CueDesk stores keys in an owner-only `providers.env` file under `~/Library/Application Support/CueDesk/`. During a live session, ElevenLabs receives the selected audio. The answer provider receives the question and relevant text context.

## Verify

```sh
swift test
swift build -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors
(cd backend && go test -race ./... && go vet ./...)
build/CueDesk.app/Contents/MacOS/CueDesk --check-backend
```
