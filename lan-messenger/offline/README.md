# Offline Bundle System

This directory allows preparing **LAN Messenger** while internet is available and running it on an air-gapped or offline WiFi/LAN network.

## 1. Prepare (while online)

```bash
./offline/offline.sh prepare
```

This builds `frontend/dist`, installs `backend/node_modules`, and (if Docker is installed) exports `offline/bundle/lan-messenger-image.tar.gz`.

## 2. Run Offline with Docker (recommended)

```bash
./offline/offline.sh run docker
```

## 3. Run Offline with Node/npm Fallback

```bash
./offline/offline.sh run npm
```

