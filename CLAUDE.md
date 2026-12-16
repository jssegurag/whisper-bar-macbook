# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

**Gluffi** is a native macOS menu bar application for offline voice-to-text transcription. It captures audio input via hotkey (⌘⌥), transcribes it locally using whisper.cpp, and pastes the result directly at the cursor. Written in Swift with SwiftUI for preferences/history UI.

**Key capabilities:**
- Offline transcription via whisper-cli (no external APIs)
- Spelling fixed by the system spell checker — no model to download
- Voice action detection (web search, reminders, app launching)
- Real-time streaming transcription with floating window (whisper-stream)
- Hotkey-driven workflow: hold ⌘⌥ to record, release to transcribe
- Floating pill UI for quick recording toggle
- Searchable transcription history with timestamps
- Custom dictionary that rewrites the user's own vocabulary (brands, clients, acronyms) to its canonical form
- Voice snippets: say a trigger phrase, get a preconfigured text; sensitive ones are encrypted and gated behind Touch ID

## What this app deliberately does not do

Three features were removed after they shipped, and the reasoning is worth keeping so
nobody adds them back by reflex:

- **LLM text correction.** The system spell checker does the same job for free. The
  model cost a gigabyte, added seconds per dictation, and rewrote the user's own terms
  — which is why the dictionary had to run after it.
- **Voice commands.** macOS already has Siri. And it required a model to decide whether
  "abre Safari" was an order or part of what you were dictating; getting that wrong
  eats a dictation.
- **Translation to languages other than English.** whisper's `-tr` only goes *to*
  English. Reaching other languages meant routing the transcript through a language
  model.

**Dictation itself still needs only the voice model.** Nothing in the transcribe →
paste path downloads a second model, and none of the three features above came back.

`LocalLLM` (HU-004) adds an *optional* local model on top, for skills that cannot be
written as rules. It is off unless a skill asks for it, and no skill ships enabled.
What killed the old corrector was that it ran on **every** dictation whether the user
wanted it or not; that is the part that must not return.

## SystemPolish — the model macOS already ships

`SystemPolish` is an **opt-in** layer that runs the transcript through Apple's
on-device model via `FoundationModels`. It answers the obvious question — "can we have
something smarter?" — without downloading anything: on macOS 26 the model is already
there.

Three things worth knowing before touching it:

- **It runs *before* the dictionary**, not after. A language model tends to "correct"
  the user's own terms into standard Spanish — that is exactly why the llama.cpp
  corrector was removed — so the dictionary runs afterwards and puts them back.
- **Any failure returns `nil` and the caller pastes the original.** A polish that fails
  must never cost the user their dictation. There is an 8-second timeout for the same
  reason.
- **`clean(_:original:)` rejects answers that stopped correcting and started writing**,
  by comparing length against the original. Small models add preambles and quotes.

**CI compiles this file but cannot run it.** The runner is `macos-26` (SDK 26.5), so
`canImport(FoundationModels)` is true and a syntax error fails CI. It has no Apple
Intelligence, though, so the tests that need the model skip themselves. Until
December 2026 CI ran on `macos-14`, whose older SDK excluded the whole
implementation — a syntax error inside it passed CI.

`FoundationModels` is **weak-linked** (`-Xlinker -weak_framework`), so the app still
launches on macOS 13 where the framework does not exist. `availability` reports why it
cannot be used in words the user can act on.

## Agent mode — dictating an order instead of a text

Your shortcut **plus the space bar**: what you dictate stops being text to paste
and becomes an order. `AgentComposer` turns it into the text you wanted. Full
story in `docs/historias/HU-006-modo-agente.md`.

- **Snippets run first here, and only here.** Everywhere else they go last,
  because their body is literal text the user wrote. But an order *talks about*
  them — «diciendo que este es mi correo» — so an unresolved «mi correo» would
  have the model write that literally, or invent an address. The dictionary
  still runs **after** the model: HU-004's acceptance run proved it rewrites the
  user's own terms on its own.
- **On failure nothing is pasted.** The rest of the app falls back to the
  original text; here the "original" is the order, and pasting «Redacta un
  correo para Juan…» into the mail to Juan is a visible disaster. `compose`
  returns an error, never a substitute. The order still reaches the history with
  `kind: .agent`, so a failed run does not lose what was dictated.
- **The mode is picked before speaking**, with a toggle on the pill (and in the
  menu, since the pill can be hidden). The shortcut is the same for both: it
  means «start listening», not «what kind of listening». An earlier version used
  the shortcut plus the space bar and was withdrawn — the shortcut fires the
  moment it completes, so for a second the user did not know which of the two
  was happening
- **The mode does not survive a restart.** A persistent mode turns a visible
  failure into an invisible one: you open the laptop, dictate «llego en diez
  minutos» without looking at the pill, and get a four-paragraph email because
  last night you left the agent on. Starting in the safe mode costs one click a
  day; the opposite costs a sent email
- **`DictationIntent` travels in `DictationSession`**, same discipline as the
  profile: a long dictation leaves plenty of time to flip the toggle, and reading
  it at the end would apply a mode the user did not pick when they started
- **`LocalLLM.warmUp()` fires when the space bar arrives**, not on release:
  24,9 s cold against ~1,5 s warm, so the model loads while the user is still
  dictating — time that was being spent anyway.
- `clean` strips what small models add unasked — «¡Claro! Aquí tienes:»,
  wrapping quotes — the same problem `SystemPolish` already had. A single line
  ending in a colon is **never** a preamble: it was the answer.
- The instruction inside the order outranks the style profile, which is why it
  goes last in the system prompt. `maxTokens` is 1024 here; the rest stays at 512.
- The pill says so **before** the key is released — different accent, an «Orden»
  label, and a model-state dot — because this mode pastes something the user did
  not say, and that can only be caught while it can still be cancelled. Asleep
  paints no dot: off is the correct state, not a fault.

### The style profile

`StyleProfiler` deduces how the user writes from texts they paste, instead of
asking them to fill in dropdowns. Nobody can describe their own register, and
what they would pick off a list does not match how they actually write.

- **The samples are not stored.** They are used to deduce and discarded — the
  text area is cleared on success, which is what makes that claim visible. What
  persists is the derived paragraph, so even if the user ignores the warning and
  pastes a client's email, what lands on disk is «you write short sentences and
  sign off with "quedo atento"»
- **Two samples minimum**, split on blank lines. It started at five, out of fear
  that few samples would make the model describe *that text* instead of the
  person's style. Real use said otherwise: five of your own emails are hard to
  gather —half of what anyone writes in a day is a two-line reply— and two
  already produce a good profile. One is still not enough: with a single text
  there is no way to separate how someone writes from what they were writing about
- **Checked before the model starts.** Making someone wait twenty seconds to be
  told «paste more texts» is abuse
- **Never truncated silently.** If the samples do not fit the configured context
  it says so, and says how to fix it — a truncated sample set yields a bad
  profile with no explanation
- **Editable by hand and clearable.** If the model gets it wrong you correct it
  by typing. Empty profile = neutral register, and agent mode works the same

## LocalLLM — the optional downloaded model

`LocalLLM` runs `llama-server` and talks to it over HTTP on `127.0.0.1`. Full story in
`docs/historias/HU-004-modelo-de-lenguaje-local.md`.

- **Server, not `llama-cli`.** Measured here: a one-shot call takes **24.9 s** because
  it reloads the 2.5 GB GGUF every time, against **~1.5 s** with the model resident.
  The whole design follows from that number.
- **It costs ~3 GB of RAM while loaded**, so the server starts on first use and shuts
  itself down after `llmIdleMinutes` of silence. The idle shutdown is what makes
  keeping the model acceptable at all — it is not a cosmetic setting.
- **The port is requested from the kernel, never fixed.** A fixed port collides with a
  second copy of the app, or with a `llama-server` the user runs themselves.
- **Any failure returns `nil`** and the caller keeps the original text — same rule as
  `SystemPolish`, same reason.
- **A language model rewrites the user's own terms.** In the acceptance run it got
  "DocFly" and "Oriuno" right on its own, which is precisely the proof that it touches
  them. Any skill returning text to the user must run the dictionary **after** it.

Tests spawn a **fake** `llama-server` (a python HTTP server answering `/health` and
`/v1/chat/completions`), so the whole lifecycle is covered without the 2.5 GB model —
CI has neither the model nor `llama.cpp`.

## Naming

The app is called **Gluffi**. Everything the user sees says Gluffi: the bundle display
name, window titles, the menu, notifications, exported filenames.

Three things deliberately still say `WhisperBar`, and **must not be "fixed"**:

- `CFBundleIdentifier` = `com.user.WhisperBar` — the `UserDefaults` domain derives from
  it, so changing it wipes every setting.
- `SecretBox.keychainService` = `com.user.WhisperBar` — the encryption key for sensitive
  snippets is looked up by this service/account pair; changing it makes already-stored
  sensitive snippets unreadable.
- `~/Library/Application Support/WhisperBar/` — holds `history.json`, `dictionary.json`
  and `snippets.json`.

All three change together, with a migration, the day the app gets a real bundle
identifier for a Developer ID signature. Doing it piecemeal costs one migration each.

The repo and the internal project keep the whisper name; that is not a leftover.

## Architecture Overview

The app follows a **modular, single-responsibility** design:

### Core Modules

**Config.swift** — Centralized configuration via UserDefaults
- Auto-detects binary paths (whisper-cli, whisper-stream) in Homebrew locations
- Falls back to `which` command if not found in standard paths
- Validates executable/model file existence before use
- Manages user preferences: language, LLM enable/disable, streaming parameters, floating pill position

**AppDelegate.swift** — Main orchestrator & menu bar UI
- Manages NSStatusBar icon and menu
- Registers and monitors hotkeys via HotkeyManager (⌘⌥, ⌘⌥⇧, ⌘⌥⌃ combinations)
- Coordinates recording → transcription → LLM correction → paste pipeline
- Captures paste target application before UI steals focus (critical for reliable Cmd+V)
- Implements Cmd+V via CGEvent posting to restore transcribed text to correct app
- Preserves and restores user's previous clipboard content after pasting
- Manages floating transcription window and floating pill visibility
- Handles both transcription and translation workflows

**AudioRecorder.swift** — Audio capture from microphone
- Records in PCM 16kHz mono (Whisper's required format), exposed as `AudioRecorder.recordSettings`
- `start()` throws `AudioRecorderError.couldNotStart` when `AVAudioRecorder.record()` returns false (mic permission denied or device busy). Ignoring that Bool used to leave the app "recording" against an empty WAV, so the user got a blank transcription with no error
- Tracks recording duration for minimum threshold validation; `stop()` releases the recorder and returns 0 when nothing was recording
- Stores temporary WAV file in NSTemporaryDirectory

**Transcriber.swift** — whisper-cli integration
- Invokes whisper-cli as subprocess with 60s timeout
- Drains stdout **and** stderr concurrently while the process runs. whisper-cli streams progress to stderr; an undrained pipe fills the kernel buffer (~64 KB) and blocks the subprocess mid-write, which used to surface as a bogus 60s timeout on long audio
- `cancel()` is thread-safe (NSLock guards process + cancelled flag) and only terminates an already-launched process; a stale `cancel()` (fired while merely recording) does not poison the next transcription
- Errors: `invalidConfig`, `timeout(seconds:)`, `cancelled`, `processFailed(status:stderr:)` — a non-zero exit reports the last stderr lines instead of silently returning empty text
- Parses output via `cleanOutput`: filters timestamp lines and joins transcribed segments
- Returns cleaned text ready for LLM or pasting


**HotkeyBinding.swift / ShortcutCapture** — The shortcut model, and composing a new one
- `ShortcutCapture` lives outside the view because the event sequence is not obvious and that is where the bug was: `flagsChanged` fires on **press and on release**, so composing ⌃⇧ produces four events — `⌃ · ⌃⇧ · ⌃ · none`. Validating each one meant the third (a single key, already on the way up) lit «hace falta combinar al menos dos teclas» on top of a shortcut that had just been saved correctly on the second. **The shortcut was right and the screen said it was wrong**
- So the capture only ever grows, and the decision happens on release. The button shows what is composed so far instead of a fixed «Pulsa las teclas…»
- `normalize` keeps only the four modifiers: the flags field also carries left/right and numeric-pad bits

**HotkeyMatcher.swift** — The decision behind the hotkeys (pure)
- Event in, action out. No `NSEvent`, no monitors, no global state — hotkeys are the one thing that cannot be exercised from outside (global events plus an Accessibility grant) and the most expensive to break: a bug here leaves the whole app deaf to the keyboard
- **The extra key does not fire, it transforms.** A modifiers-only shortcut fires the moment it completes, so by the time the space bar arrives the recording is already running. Waiting «just in case» would add latency to the path used a hundred times a day. Instead the recording is the same and the key changes what happens to it on release — and you get to start dictating and decide halfway through that it was an order
- Auto-repeat is ignored, and a shortcut transforms **once** per press: the key repeats while held, and transforming twice would turn the mode on and back off
- In `toggle` mode the shortcut outlives the keys, so the extra key still applies — that is the long-dictation case

**HotkeyManager.swift** — Global keyboard event monitoring
- Uses NSEvent.addGlobalMonitorForEvents with flagsChanged; a second `.keyDown` monitor is installed **only** when some shortcut declares an extra key, so with no agent mode nothing watches every keystroke
- All decisions delegate to `HotkeyMatcher`; this type only wires monitors to callbacks
- Supports exact modifier combination matching (⌘⌥, ⌘⌥⇧, ⌘⌥⌃) without conflicts
- Prioritizes combinations with more modifiers to avoid false matches
- Requests Accessibility permission (prompts once, then retries if denied)
- Invokes onKeyDown/onKeyUp callbacks for each registered combination

**StreamingTranscriber.swift** — Real-time transcription via whisper-stream
- Processes streaming audio chunks with progressive text updates
- Strips ANSI escape codes and timestamp lines
- Detects finalized vs. partial text (newline boundary)
- Filters hallucination patterns (common non-speech outputs)
- Emits callbacks: onFinalizedText (completed sentences) and onPartialUpdate (live preview)
- Implements rolling buffer to prevent text duplication

**FloatingTranscriptionViewModel.swift** — Streaming UI state
- Manages finalized text (completed transcriptions) and partial text (in-progress)
- Implements deduplication: silences repeated consecutive segments after 2 occurrences (anti-hallucination)
- Rolling buffer: truncates display to 800 chars, keeping most recent content
- Tracks lastFragment and repeatCount for dedup logic

**FloatingTranscriptionWindowController.swift** — Real-time transcription panel
- Non-activating NSWindow showing live text updates
- Shows both finalized and partial (in-progress) text
- Positioned to not interfere with user's active app

**PreferencesView.swift & PreferencesWindowController.swift** — Settings UI
- `PreferencesView` is the sidebar shell with six sections. Each lives in its own file: `PreferencesGeneralTab.swift`, `PreferencesTextSection.swift`, `PreferencesTranslationTab.swift`, `PreferencesLiveSection.swift`, `PreferencesAudioTab.swift`, `PreferencesShortcutsTab.swift`
- `PreferencesComponents.swift` holds what several tabs share: `UpdateRow` and `PathField`
- The Dictionary and Snippets tabs live with their feature instead, in `DictionaryView.swift` and `SnippetsView.swift`
- Why: the ten screens used to sit in one 806-line file, so changing one tab risked the other nine and two people editing different tabs always conflicted. Splitting it is step 1 of the sequence in `docs/AUDITORIA-UX.md` — make the change easy, then make the easy change

**HistoryView.swift & HistoryWindowController.swift** — Transcription history
- SwiftUI search interface for past transcriptions
- Stores: timestamp, text, source app, recording duration
- JSON persistence in ~/Library/Application Support/WhisperBar/history.json
- Click to copy entry to clipboard


**PillView.swift, PillWindowController.swift** — Floating microphone button
- Draggable pill UI showing recording/transcribing state
- Click to toggle recording; persists position in UserDefaults
- The shortcut hint reads `Config.hotkeyModifiers(for: .transcribe)` through `HotkeyBinding.glyphs`, and refreshes on `.gluffiHotkeysChanged` — the same notification `AppDelegate` uses to re-register the hotkeys. It used to be the string `"⌘⌥"` written by hand, so it lied the moment anyone rebound the shortcut, which is exactly what someone does when the default collides with another app (Photoshop, in the report). It also had the modifiers in the wrong order: `glyphs` uses macOS's ⌃⌥⇧⌘, so the hint now matches what the Shortcuts tab shows

**TranscriptionHistory.swift** — Data model & persistence
- TranscriptionEntry: text, duration, timestamp, sourceApp
- Singleton with JSON serialization to Application Support directory
- Limits history to maxHistoryCount (default 100)

**PhraseRewriter.swift** — Shared rewriting engine (pure functions)
- Phrase in → text out. Used by both the dictionary (misheard form → canonical) and snippets (trigger → body): same mechanism, only the size ratio differs
- Matches windows of 1..N words, longest first; compares lowercased and accent-folded; writes the replacement verbatim; whole tokens only; preserves edge punctuation and original whitespace
- `DictionaryProcessor` is a thin layer over it, kept as its own type so the dictionary's API and tests didn't have to change

**RewritePipeline.swift** — The order rewrites happen in
- Cleanup, dictionary, spell check, snippets. Exists as a named type because the order **is** part of the feature: snippet bodies are literal text the user wrote, and a dictionary pass afterwards would rewrite their own signature
- Cleanup runs **first**, on the text as dictated. Running it after the dictionary would make it decide about terms the user never pronounced that way

**Cleaner.swift** — Deterministic cleanup of the dictation (pure functions)
- Four rules: isolated fillers, immediate repetition, self-correction, spoken lists. No language model — tables and rules, ~4 ms for 300 words
- **Never removes or alters a protected token**: every word of every dictionary form (canonical and variants, active or not) and every snippet trigger. Snippet bodies need no protection — they are inserted after this stage
- Ambiguous construction → the sentence comes back **untouched**. So does a sentence cleanup would leave empty
- Works sentence by sentence, and a sentence no rule touched is returned **byte for byte**, spacing included. Only the sentence that changed gets re-rendered
- Self-correction deletes back to where the correction *restarts* (the anchor is its first word, searched backwards), not to the start of the sentence. Without an anchor it does nothing — that is what keeps «te pido perdón por el retraso» intact
- Fillers come in two lists for a reason: the ambiguous ones («este», «claro») are removed only between two pauses, or «lo tengo claro, gracias» would lose a word

**HallucinationFilter.swift** — What whisper invents over silence
- Whisper was trained on 680k hours of web audio, much of it YouTube subtitles. Given silence it still has to predict something, and what it learned follows silence is a video sign-off. Reproducible offline with a WAV of pure digital silence — `whisper-cli … -f silence.wav` → `Gracias por ver el video.` **It is not a leak and not a corrupted model**; the model's sha256 matches the official one. Worth knowing, because it looks alarming
- It lands at the **end** of a dictation: that is where the silence between "stopped talking" and "released the key" sits
- **Matched sentence by sentence, not line by line.** Whisper chains several into one line — `¡gracias por ver el video! ¡Suscríbete al canal!` — and the whole-line comparison matches neither. The sentence split ignores a period glued to what follows, or `Amara.org` breaks in two and the most frequent hallucination of all stops being recognised
- **Two confidence tiers, and the split is by phrase *length and register*, not by topic.** Long spoken-presentation closers («gracias a todos por su atención») are unambiguous: whisper hallucinates them and nobody *dictates* them. Short everyday ones («gracias a todos», «hasta la próxima») stay ambiguous, because anyone ends an email that way. **The accepted cost:** someone who really dictates the long form loses it — the list is an editable resource, so it comes out without recompiling. There is a test that asserts this cost rather than hiding it
- **Two confidence tiers.** `frases` are unambiguous (nobody dictates «gracias por ver el video»); `frasesAmbiguas` whisper also produces but a human says for real — «Buen trabajo hoy. Gracias a todos.» An ambiguous one is only dropped when an unambiguous one sits in the same tail. That is what separates a hallucinated burst from a genuine sign-off, which comes alone
- **A dictation that is *only* short sign-offs (two or more, no content) is dropped too.** No speech happened. One alone is kept: «Gracias.» is a normal short reply. The risk left is the cheap kind — nothing gets pasted and you see it instantly; what must never happen is deleting a phrase *inside* a long text, which is what nobody rereads
- **`keptSentences` returns nil when there is nothing to drop**, so untouched input is returned exactly as it came. Returning the reassembled text instead made `cleanOutput` join segments with newlines rather than spaces — a silent regression on dictations with no hallucination at all
- **Exact match on the whole normalized sentence, never a prefix.** The first version of this lived in `StreamingTranscriber`, matched with `hasPrefix`, and its list included bare «gracias» — so it ate «Gracias por el reporte, lo reviso mañana» whole. It also missed «¡Gracias por ver el video!», because it compared raw text and ignored the punctuation marks
- **Only the tail is dropped.** One of these phrases mid-dictation is content: there the user was talking
- Shared by both paths. It used to exist only in `StreamingTranscriber`, so the floating window filtered and **the normal ⌘⌥ dictation did not** — 4 of 100 dictations in the real history ended in the hallucination
- List in `Resources/hallucinations.json`, same lookup and same live-reload as `CleanupRules`. **Rule for editing it: only phrases nobody would dictate in earnest.** «gracias» and «suscríbete» are deliberately absent

**CleanupRules.swift** — Its tables, and the three levels
- `CleanupLevel`: `desactivado` | `conservador` (rules 1–2, the default) | `completo` (all four). The `rawValue`s are Spanish because they are what `defaults write` takes
- Tables live in `Resources/cleanup-es.json`, not in the code. Looked up in the user's Application Support first, then the bundle, then `Resources/` under the cwd (tests and tools run outside a bundle)
- Re-read when the file's modification date changes, so editing the filler list needs no restart
- **No built-in fallback list on purpose.** With no tables the cleaner is inert: without a list there is no way to know what is a filler, and guessing is exactly the failure the safety rule forbids

**SecretBox.swift** — AES-GCM 256 for sensitive snippet bodies
- Key in Keychain (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`), ciphertext in the app's JSON. A key stored next to the ciphertext is not encryption, it's obfuscation
- Key provider is injectable (tests never touch the real Keychain) and lazy: a user who never marks a snippet sensitive never sees a Keychain prompt
- Keychain items are bound to the code signature, and ad-hoc signing changes the hash on every build — so macOS re-prompts after each `build.sh`, same toll as Accessibility, same cause

**SnippetAuth.swift** — LocalAuthentication gate
- Touch ID or system password, asked **once per app session**, not per snippet
- Deliberately does not gate insertion: dictating a trigger pastes the value without authenticating, or the feature would be useless. It gates *viewing and editing* in the window
- `evaluator` is injectable so tests never raise a system dialog

**SnippetStore.swift** — Snippet model & persistence
- `Snippet`: name (the menu label), triggers, body (plain or sealed), isSensitive, isActive
- JSON in ~/Library/Application Support/WhisperBar/snippets.json; sensitive bodies stored encrypted
- `search` never looks inside bodies — a sensitive value must not leak through the search box
- `dictionaryCollisions(for:entries:)` detects a dictionary entry that rewrites a trigger, which would silently keep the snippet from ever firing
- `rules(includeSensitive:)` — `false` for the live floating window, which may be on a shared screen
- Export skips sensitive snippets and records how many were omitted, so nobody believes they backed up everything

**SnippetsView.swift & SnippetsWindowController.swift** — Snippets UI
- Deliberately mirrors the dictionary window: conventions get learned once
- Rows show the trigger prominently (it is the thing the user must recall) and mask sensitive bodies with a Show button
- Closing the window re-locks the session

**CustomDictionary.swift** — Custom dictionary model & persistence
- `DictionaryEntry`: canonical form, variants whisper produces, isActive, createdAt
- The canonical form is itself a match target: registering "DocFly" already fixes "docfly" and "DOC FLY"
- JSON persistence in ~/Library/Application Support/WhisperBar/dictionary.json
- `storageURL` is injectable so tests never touch the user's real dictionary
- `sanitize` drops empty/duplicate variants and variants that only differ from the canonical by case or accents (the matcher already ignores both)
- Import/export merges by canonical form; a corrupt file throws and leaves the dictionary untouched

**DictionaryProcessor.swift** — Dictionary rewriting engine (pure functions)
- Matches windows of 1..N words, longest window first — whisper splits names ("DocFly" arrives as "doc fly"), and "Banco de Bogotá" must win over "Banco"
- Compares lowercased and accent-folded; always writes the canonical form verbatim
- Operates on whole tokens, so "documento fly" is never rewritten
- Preserves edge punctuation and the original whitespace, including newlines and tabs
- Idempotent: applying it to already-corrected text changes nothing

**DictionaryView.swift & DictionaryWindowController.swift** — Dictionary UI
- Search, add/edit/delete with confirmation, per-entry active toggle
- Live test field: type a phrase as whisper would hear it and see the corrected result
- Warns when another entry already claims a form, naming which one takes precedence
- Import/export via NSOpenPanel/NSSavePanel

**AudioFeedback.swift** — Sound feedback during transcription
- Defines `AudioPreset` struct: 6 built-in presets (theta/alpha/beta binaurals, 432Hz, 528Hz, deep drone) + custom file mode
- Presets synthesized via AVAudioEngine with PCM buffer (1s loop); custom files played via AVAudioPlayer
- `preview(presetId:volume:)` plays 3 seconds for in-Preferences auditioning; uses a separate timer, safe to call concurrently
- `start()` reads `Config.audioFeedbackPreset` and `audioFeedbackCustomPath` at call time

### Data Flow

```
User holds ⌘⌥
  ↓
HotkeyManager detects onKeyDown
  ↓
AppDelegate.startRecording() captures paste target app, starts AudioRecorder
  ↓
User releases ⌘⌥
  ↓
HotkeyManager detects onKeyUp → AppDelegate.stopAndTranscribe()
  ↓
AudioRecorder outputs WAV → Transcriber invokes whisper-cli
  ↓
Transcriber returns text
  ↓
[If enabled] RewritePipeline: Cleaner strips fillers, dictionary rewrites custom
             terms, the spell checker fixes typos, then snippets expand
  ↓
Paste text
  ↓
AppDelegate posts Cmd+V to captured paste target app
  ↓
Restore user's clipboard, reset UI to idle
```

### Configuration Persistence

All settings stored in `com.user.WhisperBar` UserDefaults domain:
- `whisperCliPath`, `modelPath` — binary/model paths (auto-detected if not set)
- `language` — transcription language code (default: "es")
- `minRecordingDuration` — minimum seconds before transcribing (default: 0.5)
- `translationEnabled` — translate to English while dictating. Gates the ⌘⌥⇧ hotkey (`Config.activeHotkeyBindings`). Turning it on fetches what translation needs: on macOS 26 the system's language packs (macOS shows its own download dialog), otherwise `VoiceModel.translation` (`small`). See **Translation** below
- `floatingPillEnabled`, `floatingPillOriginX/Y` — floating button state & position
- `streamStepMs`, `streamLengthMs`, `streamKeepMs` — streaming parameters
- `maxHistoryCount` — history size limit
- `audioFeedbackEnabled` — play sound while transcribing (default: true)
- `audioFeedbackVolume` — volume 0.0–1.0 (default: 1.0)
- `audioFeedbackPreset` — preset ID: `theta` | `deep` | `528hz` | `alpha` | `beta` | `432hz` | `custom` (default: `theta`)
- `audioFeedbackCustomPath` — path to user-supplied audio file (used when preset = `custom`)
- `agentModeEnabled` — the space bar turns a dictation into an order (default: true). Turning it off saves no memory —the model only starts when used and shuts itself down— it is for when the key combination gets in the way
- `agentStyleProfile` — how the user writes, deduced from their own texts. Empty = neutral register
- `cleanupLevel` — `desactivado` | `conservador` | `completo` (default: `conservador`). Read on every dictation, so `defaults write com.user.WhisperBar cleanupLevel completo` applies without a restart
- `dictionaryEnabled` — apply the custom dictionary to transcriptions (default: true; inert when the dictionary is empty)
- `snippetsEnabled` — expand voice snippets (default: true; inert with no snippets)
- `initialCapitalEnabled` — capitalize the first letter (default: true — inert on whisper's usual output; off forces lowercase)
- `trailingPeriodEnabled` — keep the final period (default: true — keeping means not touching; off removes it)
- `profilesSeeded` — the three seed profiles were already created; deleting them must not bring them back
- `llmModelPath`, `llamaServerPath` — modelo GGUF y binario; vacío = autodetectar
- `llmContextSize` — ventana de contexto (default 4096; más contexto es más RAM)
- `llmIdleMinutes` — minutos sin uso antes de apagar el servidor (default 5)

## Build & Development

### Prerequisites

- macOS 13+ (Ventura or later)
- Xcode Command Line Tools: `xcode-select --install`
- Homebrew packages:
  - `whisper-cpp` (for whisper-cli binary)
- Whisper model: download to `~/.whisper-realtime/`. The default is `ggml-large-v3-turbo-q5_0.bin` (`VoiceModel.default`): turbo quantized to 5 bits. Same text as full turbo in every measurement, 0.84 s vs 1.1–1.4 s, and 0.83 GB peak RAM vs 1.9 GB — whisper-cli reloads the model per dictation, so size is both the wait and the RAM spike. Measured, not assumed; the reasoning is in `VoiceModel.default`
- LLM model: optional GGUF file in `~/.whisper-realtime/`. Autodetection prefers `Qwen3-4B-Instruct-2507-Q4_K_M.gguf`, then `Qwen3-1.7B-Q4_K_M.gguf`, then any valid `.gguf` in that folder (`Config.detectLlmModel`)

### Build

```bash
bash build.sh
```

Compiles every file listed in `build.sh` to a single binary, bundles with Info.plist and icon, ad-hoc code signs, and installs to `~/Applications/Gluffi.app`. Adding a source file means adding it to both `build.sh` and `run_tests.sh`.

`Resources/` is copied into the bundle. `cleanup-es.json` lives there instead of in the binary so the filler list can be edited; `run_tests.sh` `cd`s to the repo root because the tests read it by relative path.

Architecture detection is automatic (arm64 vs x86_64).

**After building:** macOS revokes Accessibility permission due to signature change. Re-enable in System Settings → Privacy & Security → Accessibility.

### Code signing

`build.sh` signs with a stable identity when one exists, and falls back to ad-hoc.

Why it matters: with an ad-hoc signature the app's identity **is its binary hash**,
so every rebuild looks like a different app to macOS, which then revokes what was
tied to the old identity — the Accessibility permission the global hotkey needs, and
the Keychain access that holds the encryption key for sensitive snippets.

`bash signing.sh` walks through creating a self-signed code-signing certificate named
`Gluffi Dev`. That has to happen in Keychain Access, and the reason is verified, not
assumed: importing a certificate from the command line leaves it **untrusted for code
signing**, and `codesign` then reports «no identity found». Certificate Assistant sets
the trust up as part of creating it.

Override with `GLUFFI_SIGN_IDENTITY="…"` if a different identity is wanted.

**What this deliberately does not solve:** Gatekeeper on someone else's Mac, and
notarization. Both need a paid Developer ID, which makes no sense while the app is
internal. When that day comes, two things are needed beyond the certificate:

- `codesign --options runtime --timestamp`, then `xcrun notarytool submit` and
  `xcrun stapler staple`.
- **An entitlements file with `com.apple.security.automation.apple-events`.** The
  hardened runtime that notarization requires blocks Apple Events by default, and the
  voice actions use them to open apps and create reminders. Without that entitlement
  that feature dies silently.

### Preview the UI without installing

```bash
bash preview_ui.sh
```

Compiles every file in `Sources/` except `main.swift`, plus `Tools/PreviewUI.swift`
(its own entry point), and opens the real Preferences and History windows.

Why it exists: `build.sh` re-signs the bundle, which makes macOS revoke Accessibility
every time. The harness never installs or signs, never instantiates `AppDelegate` (so
no global hotkeys and no microphone/Accessibility prompts), and runs with `HOME`
pointed at a throwaway directory seeded from `Tools/sample-dictionary.json` — so
toggling settings or editing dictionary entries during a design review never touches
the user's real config.

It deliberately opens only windows that exist on every branch; anything else is
reached from inside (the dictionary manager, for instance, from its Preferences tab).
It does **not** replace `build.sh` for validation: it exercises no hotkeys, no
recording and no whisper-cli.

### Run Tests

```bash
bash run_tests.sh
```

Comprehensive integration test suite covering:
- StreamingTranscriber: ANSI stripping, hallucination filtering, text extraction
- FloatingTranscriptionViewModel: text appending, deduplication, rolling buffer, partial updates
- Config: language names, path validation, auto-detection
- PillViewModel: state transitions
- End-to-end scenarios: streaming simulation, hallucination filtering

Tests use a simple custom harness (in Tests/RunTests.swift) with colored output and pass/fail counts. All 20+ test suites must pass.

### Continuous Integration

`.github/workflows/ci.yml` runs `run_tests.sh` and `build.sh` on `macos-26` for every
pull request and every push to `main`. A red PR does not get merged.

The runner was `macos-14` until GitHub retired that image: runs then died in one
second with «The configuration 'macos-14-arm64-us-default' is not supported»,
before compiling anything. If CI fails that fast again, suspect the runner label
before the code.

`build.sh` runs in CI on purpose, not just a compile check: it catches the easiest
mistake to make in this project — adding a file to `Sources/` and forgetting to
register it in `build.sh` (and `run_tests.sh`).

The runner has no `whisper-cpp` and no model, and they are deliberately not installed
(~3 GB). The subprocess suites install a fake `whisper-cli` themselves, and the suites
with conditional assertions on detected binaries simply skip those branches — so the
test total CI prints is lower than on a dev machine. **Never assert a test count**;
the exit code is the contract.

### Working on several branches at once

`git checkout` handles one branch. This repo is worked with several open at a
time, and switching branches with uncommitted work on top drags that work onto
the new branch — it has already happened here: two features being edited in one
tree ended up mixed into one feature's commits, and the branch had to be rebuilt.

```bash
bash worktree.sh nueva feat/51-whatever   # new branch off main + its own directory
bash worktree.sh abre  feat/50-something  # directory for a branch that exists
bash worktree.sh lista
bash worktree.sh quita feat/51-whatever   # refuses if there is unsaved work
```

Directories live **outside** the repo, in `../Whisper-worktrees/`. Inside they
would show up in every `grep -r`, `find` and build glob of the parent tree, with
a full copy of `Sources/` per open branch.

`build.sh` installs to `$GLUFFI_APP_PATH` when set, so a worktree can build
without overwriting the main install:

```bash
GLUFFI_APP_PATH="$HOME/Applications/Gluffi-dev.app" bash build.sh
```

That separates binaries, **not data**. The bundle identifier is unchanged, so
both apps share preferences, history, dictionary, snippets and Keychain — and
must not run at the same time: they fight over the global hotkey and write to the
same `UserDefaults` domain.

### Development Workflow

1. **Edit source file** in `Sources/*.swift`
2. **Build:** `bash build.sh`
3. **Test (if touching test-relevant code):** `bash run_tests.sh`
4. **Run app:** Open `~/Applications/Gluffi.app` or `open ~/Applications/Gluffi.app`
5. **Verify hotkey:** ⌘⌥S (or check menu for current binding)
6. **Grant Accessibility permission if needed** after rebuild

### Key Development Constraints

- **No external dependencies:** Only Apple frameworks (Cocoa, AVFoundation, AppKit, SwiftUI, ApplicationServices, CoreGraphics)
- **Single-file modules:** Each file has one clear responsibility; keep interdependencies minimal
- **Configuration over hardcoding:** All paths and settings go in Config.swift
- **Non-blocking UI:** Long operations (transcription, LLM) run on background DispatchQueue
- **Accessibility-aware:** Hotkey registration requires explicit permission prompt; document if adding new input methods
- **Architecture-agnostic:** Code must compile for both arm64 (Apple Silicon) and x86_64 (Intel)

## Testing Notes

**Test file:** `/Tests/RunTests.swift` (~970 lines)

Tests are organized by module/feature with colored output. No external testing framework; simple custom assertions. Key test areas:

- **Streaming logic** — ANSI stripping, progressive text updates, finalization on newline
- **Hallucination filtering** — the four real cases from the user's history, the punctuated variant `¡…!` the old matcher missed, and the phrases it must **not** eat («Gracias por el reporte…», «Gracias», «Suscríbete»); tail-only stripping, and a mid-dictation occurrence left alone
- **Deduplication** — Repeated text silenced after 2 occurrences
- **Rolling buffer** — Display truncated to 800 chars, preserving recent content
- **Action detection** — Parsing LLM output for intents and parameters
- **Configuration** — Validation, auto-detection, defaults, audio feedback settings
- **State management** — ViewModel and window controller state transitions
- **Cancel callback** — `onPillCancelTapped` assignment and invocation
- **Recording format & start failure** — `recordSettings` is PCM 16 kHz mono 16-bit, and `AudioRecorderError.couldNotStart` carries a message pointing at the Microphone permission (the tests do not open the mic, so they run unattended)
- **Voice snippets** — AES-GCM round trip and tamper detection, the sensitive body never appearing in plaintext on disk, search not reaching into bodies, one-auth-per-session logic (with an injected evaluator, so no system dialog), cross-collisions with the dictionary, export omitting sensitive entries, and the pipeline order
- **Dictation cleanup** — the resource loads (and a file missing a section still loads the rest), 24 input/output pairs in Spanish across the four rules, **16 negative cases** that must not fire, `desactivado` returning the input byte for byte, the safety rule (occurrences of a dictionary term counted before and after, at every level), which text the dictionary actually *sees* — not just the final result — and 300 words under 15 ms
- **Custom dictionary** — normalization, index building, every H1 acceptance criterion (n-gram splits, accents, punctuation, longest-match precedence, inactive entries, idempotence), CRUD, persistence round-trip, import/export, and the streaming rule that only finalized text is rewritten
- **whisper-cli subprocess** — stderr flood (~270 KB) must not stall the run, non-zero exit surfaces as `processFailed`, `cancel()` from another thread returns `cancelled` promptly. These suites install a fake `whisper-cli` (an `sh` script) via `Config`, so they run without whisper-cpp installed and restore the original UserDefaults afterwards

Run with `bash run_tests.sh`; exit code 0 = all pass, 1 = failures. The runner prints the total on every run — don't hardcode it here, it drifts (this line claimed 122 while `main` actually had 118).

## Important Details

### Clipboard Handling

The app preserves the user's clipboard across the paste operation:
1. Save previous clipboard content
2. Replace with transcribed text
3. Post Cmd+V event to captured app
4. After 300ms, restore original clipboard

This happens in `AppDelegate.paste(text:)`.

### Hotkey Registration

HotkeyManager uses flagsChanged event monitoring (not key-down detection) to support modifier-only hotkeys. Three combinations are registered:
- `⌘⌥` → transcribe (most common)
- `⌘⌥⇧` → translate (only while `translationEnabled`; before, the toggle did nothing but light a dot)
- `⌘⌥⌃` → toggle floating window

Exact modifier matching prevents false matches. Requires Accessibility permission; the app prompts once and retries every 2 seconds until granted.

### Paste Target Capture

AppDelegate captures the foreground application **before** starting recording, because the floating pill or menu might steal focus, and `paste(text:)` activates that app before posting Cmd+V.

Two things this fixes, both of which were broken:

1. `paste(text:)` used to ignore `pasteTargetApp` entirely and post Cmd+V to whatever was frontmost. The captured value was dead state.
2. `currentPasteTarget()` returned `nil` when Gluffi itself was frontmost — which is exactly what happens after the user opens Preferences, History or Snippets, since those call `NSApp.activate`. Dictating right after left the transcription in the history with nothing pasted anywhere.

`PasteTargetTracker` subscribes to `NSWorkspace.didActivateApplicationNotification` and remembers the last **external** app, so the target resolves to the frontmost app when it belongs to someone else, and to the last app the user actually worked in when the frontmost is one of our own windows. With no external app ever seen, it returns `nil` — not pasting beats pasting into the wrong window.

### Cancel Recording / Transcription

The user can cancel at any point (during recording or while whisper-cli is running) without pasting anything. Three ways to cancel:
1. Press `Esc` — a global `NSEvent.addGlobalMonitorForEvents(.keyDown)` monitor is registered in `AppDelegate` when recording starts and removed when the operation ends.
2. Click the `✕` button on the floating pill (visible in `.recording` and `.transcribing` states).

`AppDelegate.cancelRecording()` coordinates the cancel:
- Sets `isCancelled = true` (guards all paste paths in background threads)
- Calls `recorder.stop()` if still recording
- Calls `transcriber.cancel()` to `terminate()` the whisper-cli subprocess
- Stops audio feedback and resets UI to idle

The Esc monitor is always removed when the operation ends (normally or via cancel) so it doesn't interfere with other apps.

**The Esc monitor is also the test for "is there anything to cancel".**
`AppDelegate.canCancel(alreadyCancelled:escMonitor:)` reads that monitor and
nothing else, because its lifetime *is* the operation's: registered in
`startRecording()`, removed on a failed start, on cancel, and in `resetIdleUI()`.

Do not go back to asking the recorder or the sound, which is what the guard used
to do (`recorder.isRecording || audioFeedback.isPlaying`). Neither signal covers
the transcribing phase: `stopAndTranscribe()` calls `recorder.stop()` **before**
launching whisper, so `isRecording` is false for the seconds that matter, and the
guard was left hanging on `audioFeedback.isPlaying` alone — which is false
whenever `audioFeedbackEnabled` is off, since `AudioFeedback.start()` returns
early without touching `isPlaying`. The result was that a user with the sound
turned off could not cancel a transcription at all: neither Esc nor the pill's
`✕` did anything, silently. Cancelling must not depend on a cosmetic setting.

`canCancel` is `static` so it can be tested: instantiating `AppDelegate` in a
test drags in the menu bar and the global hotkeys.

### Custom Dictionary

whisper transcribes phonetically and knows nobody's vocabulary: "Oriuno" comes back as "o riuno", "DocFly" as "doc flai". The dictionary rewrites those to the form the user registered.

Order in the pipeline matters and is deliberate:

- **Fed to whisper as an initial prompt** (`WhisperPrompt`), so the terms are heard correctly in the first place instead of being repaired afterwards. The dictionary stays as the safety net for whatever is still misheard.
- **Before the spell checker**, so it finds the user's terms already in canonical form and leaves them alone.
- **Only on finalized streaming text**, never on the partial text — whisper-stream rewrites the partial on every update, so correcting it would make the floating window flicker.

Insertion points: `AppDelegate.applyDictionary(_:)` called from `stopAndTranscribe()` and `stopAndTranslate()` (proper nouns are not translated), and `FloatingTranscriptionViewModel.appendFinalizedText(_:)`. The ViewModel takes its entries through an injectable `dictionaryEntries` closure so tests don't write to the user's real dictionary.

The engine deliberately does **not** do fuzzy matching: in a work email, replacing a word the user actually said is worse than one misspelling. Variants are explicit. See `docs/historias/HU-001-diccionario-personalizado.md` for the full story and what v2 leaves out.

### Per-App Profiles

A profile is an **override layer** over the global preferences, not a parallel
configuration system. Every field of `ProfileOverrides` is `Optional`, and `nil`
means *inherit*. That single decision buys three things: a new profile behaves
exactly like no profile (there is a test asserting it field by field), the
Preferences window is not duplicated, and adding a setting to the app later does
not force a change here.

**The profile is resolved once, when the hotkey is pressed, and travels as
`DictationSession`.** No stage reads `Config` while processing. Two reasons, both
of them the feature:

- Language and model are needed **before** invoking whisper-cli. Reading them at
  the end would arrive too late.
- A long transcription leaves plenty of time to switch windows. A stage reading
  global state would apply half of one app's profile and half of another's, with
  a different result every time.

`whisperCliPath` and `recognitionBias` travel too even though no profile
overrides them — the rule takes no exceptions, and both used to be read inside
the background thread.

Order of the rewrite pipeline, with the stage this feature added:

```
whisper-cli → SystemPolish → Cleaner → dictionary → SpellFixer → TextFinish → snippets
```

`TextFinish` (initial capital, trailing period) sits there and **not earlier**
because `SystemPolish` fixes punctuation by design and would undo it. It sits
before snippets because a snippet body is literal text the user wrote.

Things that must not be "simplified":

- **Matching is exact — no wildcards, no prefixes, no regex.** A pattern that
  matches too much applies the wrong profile and the user has no way to find out
  why their dictation came out strange.
- **The user never types a bundle ID.** A mistyped one produces a profile that
  never applies, silently. `AppCatalog` offers installed *and* running apps, with
  name and icon; Gluffi excludes itself.
- **With a Gluffi window frontmost, the profile is the last external app's**, not
  the global one — because that is where the text lands. Resolving to global
  would mean pasting into Terminal with the email formatting. The issue asked for
  the opposite; the divergence is deliberate and documented.
- **A profile's model that is not downloaded falls back to the global one.** A
  misconfigured setting must never cost the user their dictation.

There are **nine** overridable settings, not the eight the issue listed.
`systemPolish` was added on performance grounds: it is the most expensive
post-processing stage (seconds per dictation, 8 s ceiling) and contributes
nothing to a terminal command.

**Why the model is the lever that matters:** whisper-cli spawns a fresh process
per dictation and reloads the model from disk every time, so on a short dictation
that load *is* the wait. Measured on an M5 over 1.6 s of audio: `large-v3` 3.3 s
warm, `small` 0.6 s — 5.4× — at a real accuracy cost (`small` drops the `s` in
"tests"). And since nothing is warm, alternating models between profiles has no
structural penalty.

Seed profiles are created once, on first load of `ProfileStore.shared`, with the
**whole** `KnownApps` catalogue — not filtered against what is installed. The
first version filtered, and that left the feature half-useful: installing Slack
the next day never added it to «Mensajería». A bundle ID for an app you do not
have is harmless because matching is exact, and `KnownApps` ships the display
name alongside it, so the list reads «Slack» instead of
`com.tinyspeck.slackmacgap`. Apps that are not installed render dimmed.

**The seeding lives in `ProfileStore`, not in `AppDelegate`.** It used to hang off
the delegate, which meant any entry point that is not the full app — the
`preview_ui.sh` harness, for one — opened the Profiles tab empty, and the feature
is incomprehensible from an empty tab.

If the user deletes the profiles they do not come back (`SeedProfiles.doneKey`).
The bundle IDs of apps that were installed here were **verified on a real
machine** with `osascript -e 'id of app "…"'`, not recalled: Cursor uses a
todesktop identifier that changes between versions, and JetBrains ones vary per
product. The rest come from vendor documentation and are marked as such in
`KnownApps`.

See `docs/historias/HU-005-perfiles-por-app.md` for the three specification
assumptions the code disproved.

### Voice Snippets

Say "agrega mi correo" and the configured email is written. Triggers are explicit phrases, not LLM intent detection: a false positive here does not misspell a word, it **inserts your email into a message where it did not belong**.

Substitution happens in place, so one behavior covers both cases — if the utterance is only the trigger, the result is only the snippet.

What the auth gate protects, and what it does not:

- **Protects** viewing and editing a sensitive body in the window (someone at your unlocked Mac, someone watching a shared screen).
- **Does not protect** usage: dictating the trigger, or picking it from the menu, pastes without authenticating.
- **Does not protect** against malware running as the user, which can ask the Keychain for the key the same way the app does.

Sensitive snippets are excluded from the live floating transcription window — it floats over whatever the user is screen-sharing.

The menu carries an **Insertar snippet** submenu because nobody remembers their own voice commands three months later. That path uses `pasteTargetApp`, captured in `menuWillOpen`, and activates the target before posting Cmd+V.

See `docs/historias/HU-002-snippets-por-voz.md` for the full story, the key-storage options that were weighed, and what v2 leaves out.

### Translation

`TranslationProcessor` has two paths, tried in order:

1. **macOS 26 — `SystemTranslation`:** transcribe with the dictation model, run the
   dictionary so the user's terms reach the translator in canonical form, then
   translate the *text* with Apple's `Translation` framework. Measured on five real
   dictations: ~1.2 s end to end, correct imperatives, brand names kept.
2. **Fallback — `whisper -tr` with `small`:** macOS before 26, missing language
   packs, or the system translator failed. Never with the dictation model: the
   default `large-v3-turbo` was trained without translation data and `-tr` silently
   returns the source language.

If neither works it fails with a notification; untranslated text is never pasted.

Things that bite:

- **`SystemTranslation` must never run on the main thread.** The framework needs the
  main thread to answer, so blocking it on a semaphore deadlocks until the timeout
  and reports "not installed" with the packs installed (3 s and `false`, against
  0.007 s and `true` off-main). A `dispatchPrecondition` enforces it.
- **Only a view can trigger the language download.** `prepareTranslation()` needs a
  session from `.translationTask`; that call shows macOS's dialog, with **two**
  rows (source and target) the user must both download. `TranslationTab` does it.
- **Gated on the macOS 26 SDK:** `TranslationSession(installedSource:target:)`
  exists only there, so the code is gated on
  `canImport(FoundationModels) && canImport(Translation)`. CI (`macos-26`)
  compiles it, but has no language packs, so the real-translation test skips.
  `Translation` is weak-linked next to `FoundationModels` in `build.sh` and
  `run_tests.sh` (it does not exist before macOS 15).
- Target stays English-only even though Apple's translator could do more: the
  fallback cannot, and the same setting working or not depending on the Mac is worse.

### Streaming Real-Time Transcription

The floating window (FloatingTranscriptionWindowController) receives whisper-stream output chunks and renders live updates via FloatingTranscriptionViewModel. The ViewModel implements:
- Text append with space joining
- Deduplication (silence >2 consecutive identical segments)
- Rolling buffer (800 char max, keeps newest content)
- Distinction between finalized (newline-terminated) and partial (in-progress) text

## File Locations

- **Source code:** `/Sources/`
- **Tests:** `/Tests/RunTests.swift`
- **Hallucination list:** `/Resources/hallucinations.json` (same lookup as the cleanup tables)
- **Cleanup tables:** `/Resources/cleanup-es.json` (copied into the bundle; the user's copy in Application Support wins)
- **Cleanup validation tool:** `/Tools/CleanupReport.swift` + `cleanup_report.sh` — runs the cleaner over the real `history.json` and reports what it would change
- **Build intermediate:** `./Gluffi_bin` (compiled binary before bundling; safe to delete)
- **Build output:** `~/Applications/Gluffi.app`
- **UI preview harness:** `/Tools/PreviewUI.swift` + `preview_ui.sh` (build artifacts go to `$TMPDIR/whisperbar-preview`, never the repo)
- **Build intermediate:** `./WhisperBar_bin` (compiled binary before bundling; safe to delete)
- **Build output:** `~/Applications/WhisperBar.app`
- **Config (UserDefaults):** `com.user.WhisperBar` domain
- **History (JSON):** `~/Library/Application Support/WhisperBar/history.json`
- **Dictionary (JSON):** `~/Library/Application Support/WhisperBar/dictionary.json`
- **Profiles (JSON):** `~/Library/Application Support/WhisperBar/profiles.json` (has a `version` envelope; the other two do not and cannot get one without a migration)
- **Snippets (JSON):** `~/Library/Application Support/WhisperBar/snippets.json` (sensitive bodies encrypted; key in Keychain under service `com.user.WhisperBar`, account `snippets-encryption-key-v1`)
- **Audio temporary:** `/tmp/whisperbar_recording.wav`
- **Whisper model:** `~/.whisper-realtime/ggml-*.bin`
- **LLM model:** `~/.whisper-realtime/*.gguf`

## Resources

- **README.md:** Full user documentation, installation steps, troubleshooting
- **CONTRIBUTING.md:** Guidelines for bugs, features, and pull requests
- **Info.plist:** Bundle metadata (bundle ID: `com.user.WhisperBar`)
- **AppIcon.icns:** Menu bar icon
- **build.sh & run_tests.sh:** Build and test orchestration

