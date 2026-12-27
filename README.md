# CloudBox (Personal Cloud Downloader)

A private downloader and media library for legal files only. It runs on one Oracle Cloud server and is reachable only through Tailscale.

**Continuing work on this project? Start with [CONTINUATION.md](CONTINUATION.md).**

## Layout

```text
backend/   FastAPI backend and qBittorrent client
frontend/  Web downloader (plain HTML, CSS, JavaScript)
ios/       CloudBox iPhone app (SwiftUI, XcodeGen, CocoaPods)
scripts/   Trends, backup and server helper scripts
docs/      Project context, setup, security, usage and older plans
```

## Documentation

- [CONTINUATION.md](CONTINUATION.md): current checkpoint and how to continue
- [AGENTS.md](AGENTS.md): rules for contributors and AI agents
- [docs/PROJECT_CONTEXT.md](docs/PROJECT_CONTEXT.md): architecture, features, API, design, deployment
- [docs/SETUP.md](docs/SETUP.md), [docs/SECURITY.md](docs/SECURITY.md), [docs/USAGE.md](docs/USAGE.md)

Never expose qBittorrent, FastAPI or the file server publicly.
