# How Overhear works

## The flow of one meeting

```mermaid
sequenceDiagram
    participant Teams as Call app
    participant Det as MeetingDetector
    participant UI as Popup and pill
    participant Ctl as AppController
    participant Rec as Recorder
    participant Tr as Transcriber
    participant Disk as Meeting folder

    Teams->>Det: takes the microphone
    Note over Det: polls Core Audio every 1.5 s, needs 2 s of mic use
    Det->>Ctl: call started (Microsoft Teams)
    Ctl->>UI: show popup Record this meeting
    UI->>Ctl: Record
    Ctl->>Disk: create folder and meeting.json (recording)
    Ctl->>Rec: start
    Rec->>Disk: mic.caf and system.caf, 16 kHz, one timeline
    Teams->>Det: releases the microphone
    Note over Det: waits 20 s so a reconnect does not end the meeting
    Det->>Ctl: call ended
    Ctl->>Rec: stop
    Ctl->>Disk: meeting.json (queued)
    Ctl->>Tr: enqueue
    Note over Tr: loads Parakeet once, chunks each channel at pauses, max 28 s
    Tr->>Ctl: transcript
    Ctl->>Disk: transcript.json and transcript.md, compress to m4a
    Ctl->>Disk: copy transcript.md to the export folder
    Ctl->>UI: notification Transcript ready
```

## Files

| Concept | Path | Symbol |
|---|---|---|
| App wiring, state, actions | `Sources/Overhear/App/AppController.swift` | `AppController` |
| Windows, panels, URL scheme | `Sources/Overhear/App/AppDelegate.swift` | `AppDelegate` |
| Which app has the mic | `Sources/Overhear/Detection/MeetingDetector.swift` | `AudioProcesses`, `MeetingApps`, `MeetingDetector` |
| Capture | `Sources/Overhear/Recording/Recorder.swift` | `Recorder` |
| One timeline for two clocks | `Sources/Overhear/Recording/ChannelWriter.swift` | `ChannelWriter.placement` |
| What to send to the model | `Sources/Overhear/Transcription/Chunker.swift` | `Chunker` |
| Running the model | `Sources/Overhear/Transcription/Transcriber.swift` | `Transcriber` |
| Speaker echo on the mic | `Sources/Overhear/Transcription/EchoFilter.swift` | `EchoFilter` |
| Turns and markdown | `Sources/Overhear/Transcription/TranscriptFormatter.swift` | `TranscriptFormatter` |
| Speech engines (Parakeet, Apple, command) | `Sources/Overhear/Transcription/Engines/` | `SpeechEngine`, `EngineChoice`, `SpeechEngines.make` |
| MCP server | `Sources/Overhear/Integrations/MCPServer.swift` | `MCPServer.handle(line:)` |
| After-transcript command | `Sources/Overhear/Support/AfterTranscriptHook.swift` | `AfterTranscriptHook.run` |
| Shell commands with the login PATH | `Sources/Overhear/Support/Shell.swift` | `Shell.run`, `Shell.loginPath` |
| Claude Code plugin | `plugins/overhear/`, `.claude-plugin/marketplace.json` | skills `summarize`, `follow-ups`, `recall` |
| Model install | `Sources/Overhear/Transcription/ModelLocator.swift` | `ModelLocator` |
| Storage | `Sources/Overhear/Model/MeetingStore.swift` | `MeetingFiles`, `MeetingStore` |
| Anarlog import, CLI | `Sources/Overhear/App/CommandLineTool.swift` | `AnarlogImporter`, `CommandLineTool` |
| Parakeet (vendored) | `Sources/SpeechKit/Parakeet/ParakeetASR.swift` | `ParakeetASRModel` |
| Mic and system capture (vendored) | `Sources/SpeechKit/Audio/` | `MicrophoneCapture`, `SystemAudioTap` |

## Numbers and why

| Number | Where | Why |
|---|---|---|
| 1.5 s poll, 2 s to start | `MeetingDetector` | A Core Audio poll is a few property reads; 2 s ignores a quick mic test. |
| 20 s to end | `MeetingDetector.endAfter` | Call apps drop the mic briefly on device switches and reconnects. |
| 16 kHz mono 16-bit | `ChannelWriter` | The model's input rate; 115 MB per hour per channel while recording. CAF survives a crash. |
| 100 ms / 250 ms | `ChannelWriter.gapTolerance`, `aheadTolerance` | Below 100 ms is clock jitter; a gap above it is real silence to fill. Running 250 ms ahead is resynced. |
| 28 s max chunk, cut after 15 s | `Chunker.Config` | The encoder window is 30 s; cutting at the quietest 300 ms keeps words whole. |
| 0.002 floor, 3x noise, 0.01 cap | `Chunker.Config` | Sound is above both the absolute floor and 3x the room noise; the cap stops continuous speech from being taken as noise. |
| 0.8 s bridge, 3 s merge | `Chunker.Config` | Pauses between words stay inside a chunk; short phrases are merged for context. |
| 0.6 shared words, 1.5 s slack | `EchoFilter` | On speakers the mic repeats the call. Echo transcribes slightly differently; a reply rarely repeats most of what it answers. |
| 32 kbit/s AAC | `AudioCompressor` | About 14 MB per hour, enough to listen and re-transcribe. |
| 60 s per turn, 2 s join | `TranscriptFormatter.turns` | Keeps a timestamp at least every minute. |
| 300 s per command chunk | `CommandEngine.timeout` | A 28 s chunk should take seconds; this only stops a hung program. |
| 600 s per hook | `AfterTranscriptHook.timeout` | Enough for a local LLM to summarize a long meeting. |

## Model

NVIDIA Parakeet TDT 0.6B v3 in CoreML (INT8 encoder on the Neural Engine, joint network on CPU), from `aufklarer/Parakeet-TDT-v3-CoreML-INT8-30s` at revision `8054d9f`. The same files Anarlog used for local transcription. 25 European languages including English, Italian and Romanian; with no language setting it detects per chunk.
