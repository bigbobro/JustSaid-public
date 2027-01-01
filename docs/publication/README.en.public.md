<div align="center">

<img src="https://github.com/user-attachments/assets/b8b5f33c-ca2e-4f9e-9200-c3114b83d1db" width="96" height="96" alt="JustSaid icon">

# JustSaid

**What was just said, right here.**

An open-source meeting notes app for macOS. It transcribes on your Mac as people talk, turns the discussion into tables, timelines and key points while the meeting is still going, and writes the minutes afterwards with your own model.

[Download](https://github.com/bigbobro/JustSaid-public/releases/latest) · [Changelog](https://github.com/bigbobro/JustSaid-public/blob/main/CHANGELOG.md) · [Report an issue](https://github.com/bigbobro/JustSaid-public/issues) · [简体中文](https://github.com/bigbobro/JustSaid-public/blob/main/README.md)

[![Release](https://img.shields.io/github/v/release/bigbobro/JustSaid-public)](https://github.com/bigbobro/JustSaid-public/releases/latest)
![Platform](https://img.shields.io/badge/macOS-15%2B%20%C2%B7%20Apple%20Silicon-lightgrey)
[![License](https://img.shields.io/badge/license-MIT-blue)](https://github.com/bigbobro/JustSaid-public/blob/main/LICENSE)

</div>

<div align="center">

https://github.com/user-attachments/assets/43599ee6-7ab4-457b-9f45-4de8ee55e6f6

</div>

> **Language note.** The app's interface is in Simplified Chinese. Meetings can be in Chinese or English: live transcription has Auto, Chinese and English modes.

## What it does

- **Live transcription on your Mac.** Your microphone and the system audio are transcribed side by side with Qwen3-ASR running locally. Live transcription never uploads audio.
- **Knows who is talking.** Optional on-device speaker separation labels different remote speakers as 发言人 1, 发言人 2 (Speaker 1, Speaker 2). If several people share one microphone, transcribing the recording again on your Mac after the meeting can separate them too.
- **Follow a discussion as it unfolds.** Read a quick recap of the last few minutes, review conclusions so far or revisit earlier topics. Notes can include tables, timelines, key figures, architecture diagrams and flowcharts.
- **Track a question (experimental).** Add a question under 视角 (Focus) in the right sidebar or choose 设为视角 after an answer. Once you confirm, Focus reviews this meeting from the start and follows new remarks. Pause at any time or revisit the results under 会中记录 → 我的视角 after the meeting.
- **Covered when someone calls your name.** If someone says your name, a floating window alerts you and shows what the conversation is about.
- **Promises don't get lost.** Commitments and to-dos mentioned in the meeting are captured with owner and deadline, then land in My To-dos, where you can sort them on an Eisenhower matrix.
- **Reminds you when a call starts.** When a meeting app starts a call, a prompt appears at the top of the screen; one click starts recording. Recordings started this way capture only that meeting app's audio by default.
- **Minutes on one page.** After the meeting, the live transcript is turned into the full transcript on your Mac, without uploading the recording; then your model writes the minutes and action items. Bring your own API key, or use your ChatGPT subscription. For a second pass over the recording, turn on Pro 模式 (Pro mode) to transcribe on your Mac, or use your own cloud speech-recognition service. If a cloud job is queued, the meeting page shows how long you’ve been waiting.
- **Names in one place.** People, clients, projects and terms live in 名册 (Roster). Pick from it when you name a speaker, assign a to-do or tag a meeting.
- **Works with Claude Code and Codex.** Install it once under Settings → 通用 (General) → Claude Code、Codex, and Claude Code and Codex can get your original meeting transcripts and notes as files and fill in a meeting's missing client and project.

<table>
  <tr>
    <td width="50%"><img src="https://github.com/user-attachments/assets/605c71da-051a-4d21-85a5-f228c4dbf678" alt="Live meeting page: segment summaries already contain a table and steps, with your notes and captured commitments on the right"><br><sub>The table is ready before the meeting ends</sub></td>
    <td width="50%"><img src="https://github.com/user-attachments/assets/b8653608-f707-4c7f-b781-27af32dcf92c" alt="Home page: choose a client, project and microphone, turn on name-call alerts and start recording; recent meetings are listed below"><br><sub>Pick a client and project, then start. Name-call alerts are here too</sub></td>
  </tr>
  <tr>
    <td width="50%"><img src="https://github.com/user-attachments/assets/14d8347d-dd1c-4708-a2d6-c91ea6ef04a8" alt="Meeting page: key conclusions, open questions and action items"><br><sub>Conclusions, open questions and actions on one page</sub></td>
    <td width="50%"><img src="https://github.com/user-attachments/assets/73a139e6-d351-483f-915a-cf859348235d" alt="Meeting library: meetings listed by day, with filters for status, client, project and time"><br><sub>Find past meetings by client, project or time</sub></td>
  </tr>
</table>

<sub>The meetings shown are made-up examples. The app interface is in Chinese.</sub>

## Install

Requires an Apple Silicon Mac running macOS 15 or later.

1. Download the latest `JustSaid-<version>-b<build>-arm64.dmg` from [Releases](https://github.com/bigbobro/JustSaid-public/releases/latest).
2. Open the DMG and drag `JustSaid.app` into Applications.
3. JustSaid is self-signed and not notarized by Apple, so macOS blocks the first launch. Double-click JustSaid in Applications once and click Done in the warning, then go to System Settings → Privacy & Security and click Open Anyway under Security. You don't need to turn off Gatekeeper or run any commands.
4. On your first recording, allow microphone access and Screen & System Audio Recording when macOS asks. On first launch the app offers to download the local speech models (Qwen3-ASR and Silero VAD); it only goes online after you confirm.

<details>
<summary>Verify the download (optional)</summary>

In Terminal, in the folder with the DMG:

```sh
shasum -a 256 JustSaid-*.dmg
```

The output should match the `.dmg.sha256` file on the same Release page. `VERSION.txt` at the root of the DMG names the source commit the build came from; `source_sha` in `PUBLIC_EXPORT_MANIFEST.json` under the matching version tag in this repository should be the same. If all three match, the build came from the source published here.

</details>

## Setup

No cloud accounts or keys are bundled. Live transcription and the post-meeting transcript use local models by default and work right after install. Live summaries, minutes and the optional cloud transcription use your own services, configured per role in Settings (`⌘,`) → 模型与服务 (Models & Services):

| Role | What you need |
| --- | --- |
| Live transcription | Nothing; local Qwen3-ASR by default. Turning on 区分发言人 (Speaker separation) downloads one local model |
| Post-meeting transcript | Nothing; the default 用会中速记 (Use live transcript) builds it on your Mac. Only 云端精转 (Cloud transcription) needs the next row. To transcribe your own recordings again on your Mac, turn on Pro 模式 (Pro mode) and download its model, about 2.2 GB |
| Cloud transcription (optional) | Credentials for Volcengine Doubao recording-file recognition, plus your own Cloudflare R2 bucket for temporary audio transfer |
| Fast and slow live summaries | An OpenAI-compatible chat model service (API endpoint, model name, API key), or sign in with your ChatGPT subscription |
| Minutes | Same as above. Choose a channel, model and reasoning level for each role. |
| Live and post-meeting Q&A, Focus (optional) | All three use the Q&A model. It defaults to the slow summary model. You can choose a different model for Q&A and Focus. |

**Using your ChatGPT subscription:** in 模型与服务, click 新建渠道 (New Channel), choose ChatGPT 计划用量 (ChatGPT plan usage) as the provider, click 保存 (Save) at the bottom right, then click Continue with ChatGPT to sign in in your browser and pick a model for each role. Summaries and minutes count against your ChatGPT plan; cloud transcription still uses the recognition service above.

If you use cloud transcription, step-by-step guides (in Chinese) for Doubao recording-file recognition and Cloudflare R2 ship in the `docs/` folder at the root of the DMG; the 「怎么申请」 (How to apply) buttons under 「会后精转」 (post-meeting transcription) in the app's settings open them too. Keys are stored only in your Mac's keychain; give each credential the minimum permissions the app needs.

## Where your data goes

| Step | Where | Notes |
| --- | --- | --- |
| Recording and live transcription | Your Mac | Qwen3-ASR runs locally; live audio is never uploaded |
| Post-meeting transcript (default) | Your Mac | Built from the live transcript; the recording is not uploaded |
| On-device transcription (optional) | Your Mac | Listens to the recording again without uploading it. Meetings you recorded need Pro mode |
| Speaker separation | Your Mac | Optional; the model runs locally |
| Voice recognition (experimental) | Your Mac | Enrollment is optional. Voice profiles and matching stay on this Mac. The enrollment reading is not saved. |
| Echo cancellation | Your Mac | Applied live and again after the meeting; the original recording is kept |
| Meeting files | Your Mac, `~/JustSaid/meetings` | Audio, transcripts, minutes and notes, one folder per meeting; back up or delete freely |
| Terms and roster names | Your cloud transcription, live summary (fast and slow), minutes and speaker suggestion services | These services receive glossary terms and all names and aliases with their own roster entries, including yours, other people, clients and projects. Voiceprints stay on your Mac. The list omits speaker numbers and affiliations. Names can also appear in speech, notes and past minutes used in Q&A. |
| Live summaries and minutes | Your model service or ChatGPT | The model receives transcript text. It also uses your saved notes when writing minutes. Once you mark which speaker is you, your lines are labeled 我 (Me) in the transcript sent for minutes and post-meeting Q&A. |
| Speaker name suggestions | Your fast live summary model service or ChatGPT | Each new full transcript is sent once to look for clues about who is who, which may incur charges. Small talk and passages you excluded are left out. Nothing is sent if no fast live summary model is set up |
| Live and post-meeting Q&A (optional) | Your Q&A model | The model receives your question and transcript text. It may also receive topics, saved notes, up to five recent exchanges and earlier minutes from the same project. Post-meeting questions skip excluded passages. Content you saved as a note may still be sent with your notes. Supported services can search the web when explicitly asked. |
| Screenshots in notes | Your Mac; your minutes and Q&A models | Text is recognized on your Mac when you save. When minutes are generated, screenshots from this meeting that do not yet have a brief description are sent to a model that supports images. When you ask about details, relevant screenshots may be sent again. Having a model read images may incur charges. |
| Focus (optional) | The same Q&A model | Once you confirm, the model receives your question, transcript excerpts from this meeting and earlier findings in batches. Focus does not search the web. Catching up can incur charges even during silence. |
| Cloud transcription (optional) | Your R2 bucket and recognition service | The recording is uploaded temporarily and JustSaid deletes the transfer copy when recognition ends. If transcription is interrupted, the copy is deleted once its read link expires, about a day later. If deletion fails, the meeting still completes, the meeting page shows a notice, and the app retries at launch, after you save storage settings and periodically while running. The R2 guide shows how to add a 3-day lifecycle rule to the bucket as a backstop |
| Claude Code and Codex (optional) | Your working folder and the agent's model service | Meeting files are saved in the working folder. Any text the agent reads is sent to the model service it uses. The command that comes with JustSaid doesn't go online or call a model |
| API keys and ChatGPT sign-in | Your Mac's keychain | Stored separately |
| Update checks | This repository's public update feed | No meeting content or system information is sent |

Recordings started from a meeting prompt capture only that meeting app's system audio by default (for a meeting in a browser, the whole browser). If per-app capture fails, the app falls back to all system audio and tells you. Recordings you start manually capture all system audio. Each service's data retention follows its own terms and your account settings.

<details>
<summary>More features</summary>

- **Name-call alerts.** Add your name and aliases in 名册 → 人 → 我 (Roster → People → Me). Choose which ones to listen for in Settings → 点名提醒 (Name alerts). Alerts work only while recording. They reuse live transcription, so they lag a few seconds and can miss a name. The floating display can dock to an edge, float as a small window, or stay off; the strong alert shows the name with a 知道了 (Got it) button even when the floating display is off. The 点名 button in the left sidebar pauses or resumes alerts.
- **Notes and highlights.** Add a note or mark the current moment with a shortcut. You can delete individual notes during or after the meeting and undo a deletion within 10 seconds.
- **Share an answer or Focus finding.** Choose 存为补充记录 (Save as a note) on the item. It will appear in the exported meeting package and the model can use it the next time you generate minutes. Other Q&A and Focus entries stay in the meeting folder and are left out of the export.
- **Off-the-record.** During a recording, click 闲聊 (Small talk) next to the 实时转写 (Live transcript) heading or press `⌥⌘X` to start, and again to stop. That stretch is still recorded and transcribed but left out of the minutes. You can also exclude passages later in the full transcript.
- **Speaker naming.** Once the post-meeting transcript is ready, the app suggests who is who from the conversation (introductions, people being addressed by name), with the quote as evidence. Text suggestions change names only when you accept them.
- **On-device voice recognition (experimental).** Download the voice model under 模型与服务 → 会中速记. Read a sentence in 名册 → 人 → 我 (Roster → People → Me) to enroll yourself. In meetings transcribed on your Mac, the app then asks whether a speaker who sounds like you is you, and you decide. You can also enroll other speakers during transcript review. Automatic names can be wrong. You can correct them, pause recognition or remove a profile.
- **Three meeting tabs.** Read minutes, check off to-dos and jump to quotes in 这场会 (This meeting). Check speakers in 完整转写 (Full transcript). Revisit live summaries, notes, Q&A and Focus findings in 会中记录 (Live record).
- **Ask a follow-up after the meeting.** Once the full transcript is ready, click 问这一场 (Ask about this meeting) on the meeting page or press `⌘J`. Reviewing past answers is free. Each new question uses your chosen Q&A model and may incur charges.
- **Meeting library.** Chronological, with full-text search, client and project grouping, and meeting package export.
- **Import recordings.** Drop existing audio or video files (mp3, m4a, wav and more) anywhere in the main area of the home screen, choose on-device or cloud transcription, then generate minutes.
- **My To-dos.** Add items by hand or confirm candidates from a meeting; filter by smart views (today, overdue, incomplete) or by client and project, and switch between a list and the four-quadrant matrix.
- **Roster and suggested terms.** Merge duplicates or file a term or suggestion under people, clients or projects. Each entry contributes its name and aliases as hotwords. Names found only in meetings, to-dos or client affiliations do not count.
- **Using two Macs.** If you sync `词典.txt`, each Mac keeps its own categories. Deleting a name filed from the glossary removes its line. The other Mac keeps the name only if it has already filed it. Older versions send the glossary to the services listed above. If a sync conflict brings a deleted name back, the app checks this Mac’s deletion records and withholds matching names. Choose 再删一次 (Delete again) or 留着 (Keep) under 术语 (Terms).

</details>

## Updates

Choose 检查更新… (Check for Updates…) in the JustSaid menu, or turn on automatic checks in Settings → 通用 (General) → 应用更新 (App updates). You decide when to install: install and relaunch now, or install the next time you quit the app (closing the main window keeps it running in the background). While recording, post-meeting processing, importing or model setup is in progress, the updater asks you to try again afterwards. Version 1.0.3 and earlier need one manual install of an updater-enabled version from Releases.

## Known limitations

- **The keychain asks again after each update.** After updating, macOS may ask for your login keychain password before JustSaid can read your saved API keys or ChatGPT sign-in. Allow it; choosing Always Allow does not carry over to the next update. If you clicked Deny by mistake, save the key again or restart JustSaid and allow access; your saved keys are kept.
- **Not notarized by Apple.** The first launch needs the Privacy & Security step above.
- **Apple Silicon and macOS 15 or later only.**
- **Interface in Chinese only.** See the language note above.
- **Name-call alerts lag.** They depend on live transcription, usually a few seconds behind, and can miss a name.

## Build from source

This repository uses Swift Package Manager. On an Apple Silicon Mac with macOS 15 or later and the Xcode command line tools:

```sh
swift package resolve
swift build --build-system native --product JustSaid
```

This produces an unpackaged executable; the DMG on Releases is the packaged, signed build.

<details>
<summary>Dependencies and repository scope</summary>

Pinned versions of sherpa-onnx, Sparkle, WebRTC Audio Processing, transcribe.cpp and FluidAudio (only the parts used for speaker separation). SwiftPM downloads a roughly 1.25 MB arm64 static XCFramework from the separate `deps-webrtc-apm-2.1` Release, and an arm64 dynamic XCFramework built from transcribe.cpp 0.4.0 (with ggml, MIT, plus one local ggml-metal patch) from the separate `deps-transcribe-cpp-0.4.0-js1` Release, and checks each pinned SHA-256; to install the app, still download the app's DMG.

This repository holds product source selected and exported from the development repository: the app, its two libraries and the bundled command. Verification fixtures, internal research notes and real meeting material are not included. Every export writes `PUBLIC_EXPORT_MANIFEST.json`, recording the source commit and file list; the export boundary is described in `docs/publication/PUBLIC_SCOPE.md`. Please don't submit recordings, credentials, signing material or any meeting data to this repository.

</details>

## Feedback

Report problems and suggestions in [Issues](https://github.com/bigbobro/JustSaid-public/issues), with the version and build number shown at the bottom of Settings. Don't include API keys, access keys or full recordings.

## Acknowledgements

Thanks to the [Linux.do](https://linux.do) community for the discussions, feedback and support.

Thanks also to the open-source projects JustSaid builds on, including Qwen3-ASR, sherpa-onnx, transcribe.cpp, ggml, Silero VAD, FluidAudio, NVIDIA Nemotron 3 Diarization, Sparkle and WebRTC Audio Processing.

## License

Source code is released under the MIT license; see [LICENSE](https://github.com/bigbobro/JustSaid-public/blob/main/LICENSE). Licenses for third-party components and local models are in `Support/ThirdPartyNotices.txt` and `Support/ThirdPartyLicenses/`.
