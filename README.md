<p align="center">
  <img src="docs/images/icon.png" width="96" alt="Overhear icon">
</p>

<h1 align="center">Overhear</h1>

<p align="center">
  <b>The 2 MB meeting recorder for macOS.</b><br>
  Notices your call, records you and the other side on separate tracks, and transcribes on your Mac when the call ends.<br>
  No bot joins the meeting. No account. No cloud. No dependencies.
</p>

<p align="center">
  <img src="docs/images/library.png" width="820" alt="Overhear's meeting library with a transcript">
</p>

## Why

Meeting recorders keep growing: AI summaries, sync, team workspaces, chat with your notes, a 400 MB download. If what you want is a recording and an accurate transcript of every call, without thinking about it, all of that is weight.

Overhear does one job:

- **Notices the call.** When Teams, Zoom, Google Meet, WhatsApp, FaceTime, Slack, Webex, Telegram or Signal starts using the microphone, a small popup asks whether to record. One click.
- **Shows that it is recording.** A small floating pill with the time, live levels for you and the call, and a stop button.
- **Stops by itself.** When the call app releases the microphone, recording ends.
- **Transcribes locally.** NVIDIA Parakeet TDT v3 runs on the Neural Engine after the call: a 50-minute meeting takes about 1 minute on an M1 Pro. 25 European languages, detected automatically.
- **Knows which lines are yours.** Your microphone and the call audio are recorded as two separate tracks, so every line is labelled as you or the call without guessing.
- **Keeps plain files.** One folder per meeting: `meeting.json`, two audio tracks, `transcript.md`. Optionally copied to a folder you choose, such as an Obsidian vault.
- **Plugs into your AI tools.** A built-in MCP server lets Claude Code, Claude Desktop, Cursor and other MCP clients search and read your meetings. A Claude Code plugin adds `/overhear:summarize`, `/overhear:follow-ups` and `/overhear:recall`.
- **Runs your command after each transcript.** Summarize with `claude -p` or a local LLM, file it into Notion, post it to Slack: one line in Settings.
- **Lets you pick the model.** Parakeet (built in), Apple's on-device speech model (macOS 26), or any command-line model such as whisper.cpp.

<p align="center">
  <img src="docs/images/popup.png" width="380" alt="Popup offering to record a Microsoft Teams call">
  &nbsp;
  <img src="docs/images/pill.png" width="210" alt="Recording pill with elapsed time and levels">
</p>

## How it compares

| | Overhear | Typical AI meeting app |
|---|---|---|
| Download | **0.7 MB** (app 2 MB) | 100-450 MB |
| Dependencies | **none** (Swift and Apple frameworks) | Electron or Tauri, Python, many packages |
| Account, cloud, telemetry | **none** | usually |
| Bot in the meeting | no | sometimes |
| Who said it | exact for you vs. the call (separate tracks) | speaker guessing |
| Summaries, chat with notes | your choice: MCP server, Claude plugin, or a command after each transcript | built in, often paid |
| MCP server, CLI, hooks | **free, built in** | often a paid tier |
| Speech model | Parakeet, Apple Speech, or any command | fixed, or a short list |
| Storage | plain folders and markdown | database |

Overhear does not separate the other participants from each other (the whole call is one track), show live captions, or write summaries itself. It hands the transcript to whatever does that best for you.

## Install

Requires macOS 15 or later on Apple Silicon.

1. Download `Overhear-<version>.zip` from [Releases](../../releases), unzip it, and move **Overhear.app** to Applications.
2. Open it. The release is not notarized, so macOS blocks the first launch: open **System Settings > Privacy & Security** and click **Open Anyway**.
3. Click the waveform in the menu bar and choose **Start Recording** once. Allow **Microphone** and **System Audio Recording** when asked.

The speech model (640 MB) downloads from Hugging Face before your first transcription and is kept in `~/Library/Application Support/Overhear/Models`. The first transcription also takes about a minute longer while macOS compiles the model for the Neural Engine, once.

Or build it yourself (Xcode 26 or later; the app itself runs on macOS 15 and later):

```sh
git clone https://github.com/eddii1/overhear && cd overhear
scripts/build-app.sh     # builds, signs (Apple Development identity if you have one), installs to /Applications
```

## Use

| | |
|---|---|
| Start or stop | ⌃⌥⌘R, the menu bar item, or **Record** in the call popup |
| Your meetings | menu bar item > **Open Overhear** (⌘O), or open the app again |
| Find something | search covers titles and full transcripts |
| Jump in the audio | click a timestamp |
| Settings | your name in transcripts, languages, export folder, launch at login |

A transcript looks like this:

```markdown
# Weekly product sync

Overhear meeting 2026-12-04_0930_1f2e3d4c, Fri 2026-12-04 09:30-10:02 (32 min), Zoom. Local transcription (Parakeet TDT v3). Me = microphone, Call = everyone else on the call.

[00:02] Call: Morning everyone. Let's start with the release. Where are we on the export bug?
[00:09] Me: Fixed yesterday. The file name had a colon in it, which Finder doesn't like.
```

## Use it from Claude and other AI tools

Overhear includes an MCP server (`Overhear --mcp`) with six tools: `list_meetings`, `get_transcript`, `search_transcripts`, `recording_status`, `start_recording`, `stop_recording`. It reads the meeting folders directly, on your Mac.

**Claude Code plugin** (MCP server plus skills):

```
/plugin install overhear --marketplace eddii1/overhear
```

Then ask "summarize my last meeting", or use `/overhear:summarize`, `/overhear:follow-ups` (what you promised this week) and `/overhear:recall` (what was said about something, with timestamps).

**Just the MCP server in Claude Code:**

```sh
claude mcp add --scope user overhear -- /Applications/Overhear.app/Contents/MacOS/Overhear --mcp
```

**Claude Desktop, Cursor and other clients:** add this to their MCP config (Claude Desktop: `~/Library/Application Support/Claude/claude_desktop_config.json`), or use **Settings > Automation > Connect…** to copy it:

```json
{
  "mcpServers": {
    "overhear": {
      "command": "/Applications/Overhear.app/Contents/MacOS/Overhear",
      "args": ["--mcp"]
    }
  }
}
```

## Run something after each transcript

**Settings > Automation** takes one shell command. It runs in the meeting's folder when a transcript is ready, with these variables set: `OVERHEAR_TRANSCRIPT` (the markdown), `OVERHEAR_TRANSCRIPT_JSON` (segments with word times), `OVERHEAR_TITLE`, `OVERHEAR_APP`, `OVERHEAR_MEETING_ID`, `OVERHEAR_STARTED_AT`, `OVERHEAR_DURATION_SECONDS`, `OVERHEAR_MEETING_DIR`, `OVERHEAR_EXPORTED_TO`. Output goes to `hook.log`; a failure shows a notification.

```sh
# Summary next to the transcript, with Claude Code
claude -p 'Summarize this meeting: decisions, action items with owners, open questions.' < "$OVERHEAR_TRANSCRIPT" > summary.md

# Or with a local model through Ollama
ollama run llama3.2 "Summarize this meeting with action items: $(cat "$OVERHEAR_TRANSCRIPT")" > summary.md

# Or send it somewhere
curl -s -X POST "$MY_WEBHOOK_URL" --data-binary @"$OVERHEAR_TRANSCRIPT"
```

## Choose the speech model

**Settings > Model**:

| Model | Languages | Download | Notes |
|---|---|---|---|
| **Parakeet TDT v3** (default) | 25 European, detected per stretch of speech | 640 MB, once | NVIDIA's 0.6B model on the Neural Engine. 50 min of audio in about 1 min on an M1 Pro. |
| **Apple Speech** | one per meeting: the first code in Languages, otherwise your macOS language | none, macOS manages it | macOS 26 and later. Very fast. |
| **Custom command** | whatever the model supports | yours | Any program that reads a WAV file and prints text. |

A custom command runs once per stretch of speech (up to 28 s). `{input}` is the path of a 16 kHz mono WAV file and `{language}` the first language code, or `auto`. Whatever the command prints is the text. For example, [whisper.cpp](https://github.com/ggml-org/whisper.cpp) (`brew install whisper-cpp`, then download a model):

```sh
whisper-cli -m ~/models/ggml-large-v3-turbo.bin -l {language} -nt -np -f {input}
```

Commands run with your login shell's `PATH`, so tools installed with Homebrew, pipx or uv are found. **Transcribe Again** in the library re-runs a meeting with the current model, which makes comparing models easy.

## Coming from Anarlog or Hyprnote

Overhear can copy your Anarlog (formerly Hyprnote) meetings, with transcripts and audio:

```sh
/Applications/Overhear.app/Contents/MacOS/Overhear --import-anarlog
```

It opens Anarlog's database read-only and clones the audio files (APFS clones, so no extra disk space). Running it again skips meetings already imported. If Anarlog already downloaded Parakeet, Overhear reuses those model files.

## Privacy

Audio and transcripts stay on your Mac. The only network request Overhear makes is the one-time model download from Hugging Face. No analytics, no update check. The MCP server and the after-transcript command only do what you connect them to: if you point them at a cloud service, the transcript goes there.

## How it works

```mermaid
sequenceDiagram
    participant App as Call app
    participant Det as Detector
    participant Rec as Recorder
    participant Tr as Transcriber
    App->>Det: starts using the microphone
    Det->>Rec: you click Record
    Note over Rec: mic and system audio, two tracks, one timeline
    App->>Det: releases the microphone
    Det->>Rec: stop after 20 s
    Rec->>Tr: queue
    Note over Tr: Parakeet on the Neural Engine, chunked at pauses
    Tr->>Tr: transcript.md, audio compressed to AAC
```

Every threshold and why it was chosen: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Command line

The app binary is also a command-line tool:

```sh
Overhear --probe-mic            # which apps are using the microphone right now
Overhear --transcribe ID [--engine parakeet|apple|command] [--command CMD] [--language en]
                                # transcribe one meeting again and print it
Overhear --mcp                  # MCP server on stdin/stdout
Overhear --record-test 5        # record 5 s and report what each track captured
Overhear --import-anarlog       # copy Anarlog meetings
open overhear://toggle          # also: start, stop, library, settings
```

## Development

```sh
swift build && swift test
OVERHEAR_HOME=/tmp/overhear-demo .build/debug/Overhear --seed-demo   # sample meetings
```

`Sources/SpeechKit` holds a few files vendored from [soniqo/speech-swift](https://github.com/soniqo/speech-swift) (Apache-2.0): the Parakeet runner and Core Audio capture. See [NOTICE](NOTICE).

## License

MIT. The Parakeet model is by NVIDIA, CC-BY-4.0.
