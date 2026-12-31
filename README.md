# BetterRecorder

BetterRecorder is a Mac screen recorder written in Swift. It saves a screen or window to an MP4 and mixes system sound with an optional microphone. You can mute your mic mid-recording without cutting off the other audio.

What happens if you spend eight seconds talking over a slide that never changes?
ScreenCaptureKit can send just one video frame while audio keeps arriving.
[CaptureWriter](Sources/BetterRecorder/CaptureWriter.swift) repeats the frame
with a fresh timestamp about once a second so the MP4 writer can finish each
fragment.

The [crash test](Support/tests/main.swift) supplies one frame with system
audio enabled, waits eight seconds, saves the duration readable on disk, then kills
its own process. A second process reads both encoded tracks to the end and
checks that the MP4 still covers at least that duration. In a local run,
**about six seconds survived**. The last unfinished fragment can be lost.

## Build and run

Use Xcode 26 or later with its Swift toolchain. The package has no third-party dependencies. Screen recording runs on macOS 15 or later.

```sh
git clone https://github.com/PMN123/betterrecorder.git
cd betterrecorder
./build-app.sh
open dist/BetterRecorder.app
```

The [build script](build-app.sh) signs the app locally. To install a copy in `~/Applications`, quit any running copy and run `./build-app.sh --install`.

## Record a screen or window

1. Click **Choose screen or window** and pick a source. Choose a screen for sound from multiple apps. A window can limit audio to its own app.
2. Set **System audio** and **Microphone** before starting. The microphone defaults to off. Choose your input device, 30 or 60 fps, cursor visibility and an optional three-second countdown.
3. Click **Start recording**. Use the menu bar to mute the mic or stop while the main window is closed.
4. Click **Stop & save recording**. When **Recording saved** appears, play the file or reveal it in Finder.

Files go to `~/Movies/BetterRecorder` unless you pick another folder with **Change…**. Video keeps its aspect ratio up to a 3,840-pixel long edge. The writer encodes H.264 video and mixes enabled audio inputs into one stereo AAC track at 48 kHz.

With BetterRecorder active, press **⌘⇧R** to start or stop and **⌘⇧M** to toggle mic mute. To switch microphones, start a new recording.

If capture is blocked, check **System Settings → Privacy & Security → Screen & System Audio Recording** and **Microphone**. Some apps block recording of protected content.

## Interrupted recordings

If the selected window closes, [RecorderModel](Sources/BetterRecorder/RecorderModel.swift) tries to finish the file. Pick a new source before starting again.

After an abrupt exit, check the original MP4. On a writer error, look for a `*.partial.mp4` file in the same folder. BetterRecorder tries a hard link first and falls back to a unique filename on drives that cannot create one. Only completed fragments may survive. A recording interrupted before the first fragment closes can be unplayable.

## Run the checks

```sh
./Support/tests/run.sh
./Support/tests/run-meeting.sh
```

The media suite generates frames and tones in a temporary folder. It checks the 44.1 and 48 kHz mix, mute and resume, source loss, partial-file recovery and forced exit.

The [startup tests](Support/tests/StreamChecks.swift) exercise a race between
the first video frame and the reply from `startCapture()`. Either can arrive
first. If Stop or a writer error intervenes, a late reply still has to close
the original stream without stopping the next recording.

The meeting checks use fake chat responses and sample text. Neither suite records your screen, opens the microphone or sends messages. Live device permissions and speech recognition need a separate Mac session.

## Optional meeting transcript

Meeting mode requires macOS 26 or later, external power and a Codex CLI signed in with ChatGPT. [SpeechAnalyzer](Sources/BetterRecorder/MeetingTranscriber.swift) transcribes US English on the Mac and may download a speech model on first use. **Finalized text goes to the existing Codex chat you select.** Only share speech you have permission to send.

Choose **Meeting mode**, enable Mac audio, the microphone or both, then click **Choose Mac audio** and select a screen. Pick a chat and click **Start meeting & send transcript**. Use **Stop meeting** and **Open transcript** to review the saved text under `~/Documents/BetterRecorder Meetings/<session>/transcript.txt`. Meeting mode saves no audio or video file.

The [chat bridge](Sources/BetterRecorder/CodexChatBridge.swift) queues text about every ten seconds. A queue receipt confirms acceptance. If delivery is uncertain, forwarding pauses. Check the chat before retrying to avoid duplicate messages.
