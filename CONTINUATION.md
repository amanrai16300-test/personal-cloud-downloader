# CloudBox: start here

This is the entry point for any new session, on any device, with any AI coding tool or none. Everything needed to understand and develop CloudBox is in this repository. You do not need the original PC or any earlier conversation.

CloudBox (repository name: Personal Cloud Downloader) is a private downloader and media library: a FastAPI backend, a web downloader and a SwiftUI iPhone app, running on one Oracle Cloud server that is reachable only through Tailscale. It is for legal files only.

## 1. Read in this order

1. This file.
2. [AGENTS.md](AGENTS.md): the rules every person and AI agent follows here.
3. [docs/PROJECT_CONTEXT.md](docs/PROJECT_CONTEXT.md), Part A: architecture, features, API, design, limitations, future plans. Part B is the detailed record; read a section only when your task touches it.
4. For local setup, [docs/SETUP.md](docs/SETUP.md). For access rules, [docs/SECURITY.md](docs/SECURITY.md).

The other files in `docs/` are early plans and logs. Each says so at the top. Where they disagree with the files above, the files above win.

## 2. Verified checkpoint (28 December 2026)

| Item | State |
| --- | --- |
| Repository | `https://github.com/amanrai16300-test/personal-cloud-downloader` (public) |
| Active branch | `feature/direct-downloads`. `main` is far behind; do not start from it. |
| Production backend | Commit `b9c2603`, deployed 27 December 2026, health check passing |
| Production web app | Commit `e54b5fb` (August 2026). **Older than the branch**, see section 4. |
| iPhone app | Unsigned IPA build #89 from commit `cd25e65`, installed and in use |

Commits after `b9c2603` that touch only documentation do not change production.

**iPhone checks, confirmed by the owner.** These are functional checks by hand, not automated tests:

- The Home Library is sorted latest first.
- Official posters display correctly after the backend deployment.
- *Normal* appears as a standalone movie.
- The KINGDOM RG intro clip is hidden from Home.
- *Adarsh Baal Vidyalaya* opens as a series.
- Continue Watching and the Player work normally.

The repository has no automated test suite. CI only checks that the iOS app compiles.

## 3. Completed work

- Cinematic Home, the full Library row, the Edge tab bar and the Signature folder view.
- Library sorting, artwork loading and release-group intro fixes (`cd25e65`).
- Official poster matching for "&" and renamed titles (`b9c2603`).
- Direct Downloads: public HTTPS links, Google Drive and Direct Cloud, with safe removal.
- The July 2026 reliability and safety audit.

Details, causes and evidence are in PROJECT_CONTEXT, sections A7 and Part B.

## 4. Unresolved issues

- **The web app in the branch is not deployed.** The web changes in `88c3c35` are committed, but production still serves the August files. Deploying them needs the owner's approval.
- **KINGDOM RG thumbnail generation still fails** and is retried without end. The clip is hidden on Home, but remains in the Videos tab.
- **Direct Downloads history is lost when the backend restarts.** Downloaded files are kept.
- **"Latest first" uses modification time**, which only approximates the date a file was added.
- **The under-10GB rule is a guideline.** Nothing in the software enforces it.

The full list is in PROJECT_CONTEXT, section A8. Ideas that are not approved are in section A9; do not build them from that list.

## 5. Approved design and protected areas

- **Player:** do not touch it unless the owner explicitly asks. This covers appearance, controls, gestures, playback, subtitles, timeline and orientation.
- **Cinematic Home and the Edge tab bar** are approved. Tabs, their order and their function stay as they are.
- **Signature** is approved for the folder view only.
- Every other screen stays unchanged until the owner approves a change to that screen. Approval for one screen never covers another.
- For a new design, show a preview first and wait for approval.

The design is described in PROJECT_CONTEXT, section A6.

## 6. Working safely

**Develop.** Clone the repository and check out `feature/direct-downloads`. [docs/SETUP.md](docs/SETUP.md) covers running the backend locally with safe settings. It works without the production server.

**Check.** At minimum: `python -m py_compile backend/*.py` for the backend, `node --check frontend/app.js` for the web app, and the GitHub Actions compile check for iOS.

**Build, deploy and roll back.** The procedures are in PROJECT_CONTEXT, section A5. Commits, pushes, builds, deployments and restarts each need the owner's approval at the time. An earlier approval does not carry over.

## 7. What each task needs

| Task | Needs |
| --- | --- |
| Read, understand, edit code | Nothing beyond a clone. The repository is public. |
| Run the backend locally | Python 3. Optional: `ffmpeg`, Tesseract, a TMDB key |
| Compile the iOS app | GitHub Actions, or a Mac with Xcode, XcodeGen and CocoaPods |
| Push commits | GitHub login with write access |
| Start an IPA build or download its artifact | GitHub login with access to the repository |
| Open the live app or call the live API | A device in the owner's Tailscale network |
| Deploy, restart, read logs, roll back | Tailscale plus SSH access to the server |
| Install the IPA on the iPhone | A Windows PC or Mac with Sideloadly, the iPhone, and the owner's Apple ID |

Nothing requires the original PC. Its only special role today is that it holds the owner's SSH key and Sideloadly; both can be set up on another authorized device.

## 8. Details the owner supplies privately

The repository is public, so these are never written in it. Ask the owner for them through a private channel, only when a task needs them. The documentation uses these placeholders:

| Placeholder | Meaning |
| --- | --- |
| `<TAILSCALE_HOST>` | Tailscale address of the server |
| `<SSH_USER>`, `<SSH_KEY_PATH>` | SSH login, and where the key is on your device |
| `<APP_DIR>` | Application directory on the server |
| `<WEB_ROOT>` | Directory Nginx serves as `/app/` |
| `<MEDIA_ROOT>` | Mount point of the media storage |
| `<SERVER_HOME>`, `<SERVER_HOSTNAME>`, `<PRIVATE_IP>` | Other server details in older records |
| `<TMDB_ENV_FILE>` | Server file holding the TMDB key |
| `<LOCAL_REPO>` | Your clone of this repository |

Also private: the qBittorrent login, the TMDB and OpenSubtitles keys, backup storage details and the Apple ID. Give a new device its own SSH key and its own Tailscale login instead of copying existing ones. Never paste a key or password into a chat, a commit or a document.

## 9. Prompt for a new session

```text
Continue CloudBox: https://github.com/amanrai16300-test/personal-cloud-downloader, branch feature/direct-downloads.
Read CONTINUATION.md, AGENTS.md and Part A of docs/PROJECT_CONTEXT.md first, and follow them.
Compare the checkpoint with the latest commits, then tell me the current state in a few lines and wait for my task.
Do not change, commit, push, build or deploy anything without my approval.
```

## 10. Keeping this current

After an approved release, update section 2 here and sections A1 and A7 in PROJECT_CONTEXT in the same piece of work. State what was verified and how. Keep private details out.
