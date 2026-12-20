# Guitar EAD Chat — Web Client

A **Flutter Web** real-time audio, video, and chat client built for online guitar lessons. It is engineered to bypass browser voice-processing filters so musicians can stream **raw, high-fidelity stereo audio** (guitar + vocals simultaneously via an external audio interface) with minimal latency.

> **Backend Repository:** [rafaelsant/guitar-ead-chat-server](https://github.com/rafaelsant/guitar-ead-chat-server)

---

## Key Features & Engineering Highlights

- **Raw Stereo Audio Pipeline (`getUserMedia` Bypass):** Standard browser calls aggressively filter musical instruments as "background noise." The client explicitly configures WebRTC media constraints in `WebRTCService`:
  - `echoCancellation: false`
  - `autoGainControl: false`
  - `noiseSuppression: false` (disabled by default, with a live UI toggle when needed)
  - `channelCount: 2` (stereo capture for 2-channel audio interfaces)
  - Hot-swappable audio input device selection (`deviceId`).
- **Dual Call Topology (`SFU` & `P2P`):**
  - **Group Channels (`sfu`):** Connects through the Go + Pion WebRTC SFU server for multi-participant sessions.
  - **Direct Messages (`p2p`):** Establishes direct 1:1 peer connections for private lessons.
- **Screen Sharing:** Supports `getDisplayMedia` alongside camera streams, rendering shared screens as separate participant tiles in both SFU and P2P calls.
- **End-to-End Encrypted Chat:** Messages are encrypted client-side (AES via `ChatEncryptor`) using per-room keys stored in Firestore, with support for replies, edits, deletions, `@mentions`, and unread badges.
- **Firebase Auth + Local Dev Mode:** Authenticates users via Firebase Auth and Cloud Firestore, with an automatic fallback to **Local Dev Mode** (`dev-token-<UID>`) when Firebase config is absent.

---

## Architecture Overview

```mermaid
flowchart TD
    UI["Flutter Web UI<br/>(RoomScreen)"]
    AUTH["AuthService<br/>(Firebase Auth / Mock Fallback)"]
    RTC["WebRTCService<br/>(flutter_webrtc + Stereo Constraints)"]
    ENC["ChatEncryptor<br/>(Client-Side AES Encryption)"]
    SRV["Go SFU & Signaling Server<br/>(/ws)"]
    FB["Cloud Firestore<br/>(Rooms, Presence, Encrypted Messages)"]

    UI --> AUTH
    UI --> RTC
    UI --> ENC
    RTC -- "WSS Signaling + SRTP Media" --> SRV
    UI -- "Room State & Encrypted Chat" --> FB
```

---

## Tech Stack

- **Framework:** Flutter Web (Dart SDK `>=3.0.0 <4.0.0`)
- **Real-Time Media:** `flutter_webrtc` + `web_socket_channel`
- **Backend Services:** `firebase_core`, `firebase_auth`, `cloud_firestore`
- **State & Security:** `provider`, `encrypt`

---

## Getting Started

### Prerequisites

- **Flutter SDK** (Web enabled)
- **Google Chrome** (recommended for WebRTC & `getDisplayMedia` testing)
- Running instance of [guitar-ead-chat-server](https://github.com/rafaelsant/guitar-ead-chat-server)

### Setup & Run

```bash
git clone https://github.com/rafaelsant/guitar-ead-chat-client.git
cd guitar-ead-chat-client

# Install dependencies
flutter pub get

# Run on Chrome
flutter run -d chrome
```

> **Note on Firebase & Local Testing:**
> - If `lib/firebase_options.dart` is not configured for your Firebase project, the app gracefully falls back to **LOCAL DEV MODE**, generating `dev-token-<UID>` tokens compatible with the Go server's `-dev=true` flag.
> - Browser APIs require a **secure context** (`localhost` or `https://`) for microphone/camera capture and screen sharing (`getDisplayMedia`).

### Run Tests & Static Analysis

```bash
flutter analyze
flutter test
```

---

## Development Workflow

- **Branching Strategy:** Gitflow (`feature/<name>`, `fix/<description>`, `hotfix/<description>`).
- **CI/CD:** Automated linting and testing via GitHub Actions (`.github/workflows/ci.yml`).
