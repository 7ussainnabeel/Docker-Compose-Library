# LAN Messenger (PWA & Mobile Apps)

An offline-first LAN messenger with a React PWA, a Node.js + Express + WebSocket + SQLite backend, WebRTC voice calling, AES-GCM encrypted messaging & push-to-talk voice notes, mDNS/Bonjour LAN discovery, Docker support, air-gapped offline bundling, and native Android/iOS builds via Flutter.

## Features

- **Real-time LAN Messaging:** WebSocket-based 1:1 and group chat with SQLite persistence.
- **End-to-End Encryption:** AES-GCM encrypted messages and push-to-talk voice notes.
- **Voice Calling:** Peer-to-peer WebRTC voice calls over the local network.
- **Zero-Config Discovery:** Automatic mDNS/Bonjour service advertisement (`MDNS_SERVICE_NAME`) plus `/api/discovery`.
- **Offline / Air-Gapped Ready:** Prepare a self-contained Docker or Node/npm bundle via `offline/offline.sh`.
- **Cross-Platform Clients:** React PWA (`frontend/`) and Flutter mobile app (`mobile_flutter/`) for Android & iOS.

## Project Structure

```text
lan-messenger/
├── backend/            # Node.js (Express + ws + SQLite + Bonjour mDNS)
├── frontend/           # React + Vite PWA
├── mobile_flutter/     # Flutter mobile client (Android & iOS)
├── offline/            # Air-gapped bundle & runner scripts
├── build_artifacts.sh  # Builds PWA, runs Flutter tests, and outputs APK/IPA to mobile-builds/
├── docker-compose.yml  # Docker Compose service & persistent volume
├── Dockerfile          # Multi-stage build (React PWA + Node.js backend)
└── .env.example        # Environment variable template
```

## Quick Start (Docker)

```bash
cp .env.example .env
docker compose up -d --build
```

Open from any device on the same LAN:
`http://<host-lan-ip>:3000`

Data is persisted in the `messenger_data` Docker volume mounted at `/app/data` (`DB_PATH=/app/data/messenger.db`).

## Local Development

### Backend
```bash
cd backend
npm install
npm run dev   # or: npm start
```

### Frontend (Vite Dev Server)
```bash
cd frontend
npm install
npm run dev
```

### Integrated Mode (Backend serving built PWA)
```bash
cd frontend && npm install && npm run build
cd ../backend && npm install && npm start
```

## Offline / Air-Gapped Deployment

See [offline/README.md](offline/README.md) for full details.

```bash
# 1. While online: build frontend, install backend deps, and export Docker image
./offline/offline.sh prepare

# 2. On the offline host: run with Docker (recommended)
./offline/offline.sh run docker

# Or run directly with Node/npm
./offline/offline.sh run npm
```

## Mobile Apps (Flutter — Android APK & iOS IPA)

The mobile client lives in `mobile_flutter/`. To run tests and build both release artifacts (`mobile-builds/lan-messenger.apk` and an unsigned `mobile-builds/lan-messenger.ipa`):

```bash
./build_artifacts.sh
```

Pass `--docker` to also build the `lan-messenger:latest` Docker image:

```bash
./build_artifacts.sh --docker
```

For local Flutter development:

```bash
cd mobile_flutter
flutter pub get
flutter run
```

In the mobile app, connect to your LAN server automatically via mDNS discovery or enter the server URL manually (e.g. `http://192.168.1.50:3000`).

## Environment Variables

Copy `.env.example` to `.env` to customize settings:

| Variable | Default (`.env.example`) | Description |
| --- | --- | --- |
| `PORT` | `3000` | HTTP & WebSocket server port |
| `HOST` | `0.0.0.0` | Bind address |
| `DB_PATH` | `/app/data/messenger.db` | SQLite database file path |
| `RATE_LIMIT_WINDOW_MS` | `60000` | HTTP `/api` rate-limit window (ms) |
| `RATE_LIMIT_MAX` | `120` | Max `/api` requests per window |
| `HTTP_PAYLOAD_CAP` | `10mb` | Express JSON body size limit |
| `WS_MAX_PAYLOAD_BYTES` | `10485760` | Max WebSocket payload size (bytes) |
| `WS_MSG_RATE_WINDOW_MS` | `10000` | WebSocket message rate-limit window (ms) |
| `WS_MSG_RATE_MAX` | `150` | Max WebSocket messages per window |
| `MDNS_ENABLED` | `true` | Enable/disable Bonjour/mDNS advertisement |
| `MDNS_SERVICE_NAME` | `LAN Messenger` | Advertised mDNS service name |
