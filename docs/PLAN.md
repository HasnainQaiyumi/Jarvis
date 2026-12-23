# Personal voice assistant for iPhone: draft plan

Status: DRAFT, waiting for owner approval. No app code exists yet.

**Goal:** a private, voice-first assistant on one iPhone 17 Pro Max that knows its owner, remembers
conversations and people, works offline, does money maths, and ignores other people's voices.

**Character:** original. Calm, dry-witted, British, brief, one step ahead. Working name **Alden**
(one constant, easy to change). It has its own name, voice and look, and does not copy the film
character, the actor's voice or the film's interface.

## Version 1 (five features)

| # | Feature | How | Offline? |
|---|---|---|---|
| 1 | Talk and listen | Apple `SpeechAnalyzer` for hearing; Kokoro British voice via FluidAudio for speaking | Yes |
| 2 | Only obeys the owner | Voiceprint from about 1 minute of enrolment, checked on every command | Yes |
| 3 | Memory | Encrypted on-phone database: facts, people, past conversations; view, edit, delete | Yes |
| 4 | Thinking | Apple's on-phone model offline; Claude online for harder questions (switchable) | Partly |
| 5 | Money calculator | Loans, savings, budgets, percentages, currency. Code does the maths, never the AI | Yes, except live rates |

## Limits set by iOS

- **Always on:** Apple reserves the system wake word for Siri. The app can keep listening with the
  screen locked only while its own audio session is running, with the microphone indicator showing.
  Restarting the phone, force-quitting, or a phone call can end the session. Ways back in to build:
  Action Button, Siri phrase, Lock Screen control.
- A developer reported iOS 26.5 killing a background recorder after about 50 seconds. Unconfirmed,
  so slice 1 tests exactly this on the real phone before anything else is built on it.
- **Voiceprint is a filter, not a lock.** A good recording or clone could pass. Private money data
  and anything irreversible also need Face ID.
- **"Learn everything"** means what the owner says or allows. iOS does not let apps read messages,
  calls or other apps. Calendar, contacts and reminders are possible with permission (version 2).
- **Other people:** audio is never stored, and speech that fails the voiceprint is discarded.

## Approaches considered

1. **Native Swift app (chosen).** The only route to background audio, the on-phone model, Neural
   Engine voiceprints and Action Button. Needs a Mac to compile, which GitHub's hosted Macs provide.
2. Web app on the home screen. Quickest, but no background listening and weak offline voice.
3. React Native or Flutter. The hard parts would still be native Swift, plus a second layer to maintain.

## Layout

- `Core/`: plain Swift package (memory, money maths, routing, voiceprint matching logic).
  Builds and tests on Linux, so it is checked in the cloud environment on every change.
- `App/`: SwiftUI, audio, Face ID, Live Activity. Compiled by GitHub Actions on `xcode-27`.
- Delivery: GitHub Actions -> TestFlight -> iPhone. Requires a paid Apple Developer membership.

## Build order

1. **Proof on the phone:** listens with screen locked, hears its name, replies offline.
   Pass: still answering after 60 minutes locked; battery use recorded.
2. **Owner's voice only.** Pass: owner accepted at least 95 of 100, others accepted at most 2 of 100.
3. **Memory and people.** Pass: a fact told on day 1 is recalled on day 2 in airplane mode.
4. **Money calculator.** Pass: results match a reference sheet to the cent.
5. **Claude online, finish and security review.** Pass: dropping the network mid-chat falls back cleanly.

## Out of scope for version 1

Smart home, sending messages, payments, bank connections, Apple Watch, Android, App Store release.

## Keys

| Key | Lives in | Needed at |
|---|---|---|
| Apple signing and App Store Connect key | GitHub Actions secrets | Slice 1 |
| Claude API key | iPhone Keychain, entered in the app | Slice 5 |

Nothing secret goes in this repository or in cloud environment variables.
