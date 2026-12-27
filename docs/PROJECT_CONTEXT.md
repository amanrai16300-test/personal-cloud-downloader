# CloudBox (Personal Cloud Downloader): project context

**Part A** describes the project as it is now and is authoritative. **Part B** is the detailed and historical record of how it got there. Where they differ, Part A wins.

New to the project? Start with [CONTINUATION.md](../CONTINUATION.md). The rules are in [AGENTS.md](../AGENTS.md).

This repository is public. Private details appear only as placeholders such as `<TAILSCALE_HOST>`; CONTINUATION.md, section 8, explains them. Never add a key, password, token or private address here. Name a media title only when it is needed to identify a verified fix.

# Part A: current state

Last reviewed: 28 December 2026.

## A1. Checkpoint

| Part | Version | Evidence |
| --- | --- | --- |
| Active branch | `feature/direct-downloads`, not merged into `main` | Git |
| Production backend | `b9c2603`, deployed 27 December 2026 at 19:30 UTC | Live file checksum equals the GitHub file; health check passed |
| Production web app | `app.js` from `6e07f81`, `index.html` from `e54b5fb`, `style.css` from `e597ee5` | Live files compared with Git on 28 December 2026 |
| iPhone app | IPA build #89 from `cd25e65` | GitHub Actions run succeeded; owner confirmed six checks (A7) |

**The branch is ahead of production for the web app.** Commit `88c3c35` changed all three web files, and they have not been deployed. The iPhone app already requests `/app/?v=interaction-20261225`, but the server still answers with the August files.

SHA-256 of the deployed `backend/main.py`: `007b19c5892b9b715a6abeda96214d33b7b26c41694f814c9e4862c670390a8f`. The IPA of build #89: `f6a7cacd193ecc82a5577b2bb486c9f336d93e4bcaad09617b67444f1ffc8fe3`.

## A2. Architecture

```text
iPhone app / browser
        |  Tailscale only
        v
Oracle Cloud server (Ubuntu)
  Nginx          :8090   /app/ web downloader, /files/ completed files
  FastAPI        :8000   backend/main.py
  qBittorrent    :8080   Web API, used by the backend
        |
        v
<MEDIA_ROOT>: separate ext4 volume
  completed downloads, incomplete downloads, thumbnails
```

- **Services:** `personal-downloader-api` (backend), `qbittorrent-nox`, `nginx`. A cron job refreshes Trends every two hours.
- **Hosting:** Oracle Cloud Always Free A1, Ubuntu 24.04. AWS is a stopped, historical backup.
- **Access control:** Tailscale. The backend has no login of its own.
- **State:** torrents live in qBittorrent, and files on the media volume. Direct Downloads jobs and the poster cache live only in memory and are lost on restart. Video progress is stored on the server, and also on the phone.
- **Storage, read from the dashboard on 27 December 2026:** media volume 105.1 GB with 47.8 GB used; root filesystem 102.9 GB. Older records say the root disk is 50 GB. That does not match, so check the Oracle Console before planning any storage change.

### Repository

```text
backend/main.py          All API routes and logic
backend/qb_client.py     qBittorrent Web API client
backend/settings.py      Settings from environment variables
frontend/                Web downloader: app.js, index.html, style.css
ios/project.yml          XcodeGen project; Podfile adds MobileVLCKit
ios/PersonalCloudDownloader/
  RootTabView.swift            Tabs, Edge tab bar, reconnect, More screen
  CloudBoxEndpoints.swift      The only place the app's server address is set
  Views/HomeView.swift         Cinematic Home and Library
  Views/VideosView.swift       Videos, VideoGrouping, Signature folder view
  Views/PlayerView.swift       Player (protected)
  Views/VLCPlayerView.swift    VLC engine (protected)
  Support/CloudBoxInteraction.swift  Shared colours, touch feedback, stills
  TrendsView.swift, Views/...  Trends, Network, Settings, Converter, web screens
scripts/                 Trends fetcher, app backup, server helpers
.github/workflows/       iOS compile check and unsigned IPA build
```

### Dependencies

- **Backend:** FastAPI, Uvicorn, Requests, Pydantic, python-dotenv, python-multipart, MarkItDown, pytesseract, Pillow. Versions are not pinned in `requirements.txt`.
- **Server programs:** `ffmpeg` and `ffprobe` (thumbnails, subtitles), Tesseract (text in photos).
- **iPhone app:** iOS 16 or later, SwiftUI, AVPlayer, WKWebView, MobileVLCKit `~> 3.6.0`. `Podfile.lock` is not in the repository, so each build resolves the newest 3.6.x version.
- **Outside services:** TMDB (posters, Trends) and OpenSubtitles (optional). Their keys exist only on the server.

## A3. Features

**Backend**

- Torrents through qBittorrent, with automatic pause on completion.
- Direct Downloads from public HTTP/HTTPS links, Google Drive and Direct Cloud. Every address, redirect and connected peer is checked, so private and internal addresses are refused.
- Deletion that verifies exact paths before removing anything.
- Completed-file library, thumbnails, official TMDB artwork and saved video progress.
- Subtitle extraction and search, document and web page conversion to Markdown, Trends, network and storage figures.

**Web downloader**

- One page: start a download by Magnet or Direct Link, follow the queue, stream, download, copy a VLC link or delete completed files, and view Trends.
- Torrents refresh about every 5 seconds and completed files every 30 seconds. Direct Downloads refresh every 3 seconds when active and 15 when idle.

**iPhone app**

- **Home:** resume the last film, server, download, network and storage readings, signing expiry of the installed app, and the full Library.
- **Downloader:** the web downloader inside the app.
- **Videos:** the library for watching, grouped by folder. It has no delete or file-management controls.
- **Network:** traffic figures.
- **More:** qBittorrent, Files, Trends, Markdown Converter, Settings.
- **Player:** AVPlayer for mp4, mov and m4v; VLC for mkv, avi and webm. Playback resumes, and a video counts as watched at 90%.

## A4. API

The backend listens on port 8000. The list matches the routes in `backend/main.py` at `b9c2603`.

| Method and path | Purpose |
| --- | --- |
| `GET /api/health` | Health check. The only safe probe. |
| `GET /api/home-dashboard` | All Home data. Also queues missing thumbnails and posters. |
| `GET /api/network-usage` | Traffic figures |
| `GET /api/trends` | Stored Trends data |
| `POST /api/add-magnet` | Add a torrent |
| `GET /api/torrents` | List torrents. **Can pause completed torrents.** |
| `GET /api/torrents/{hash}/files` | Files in a torrent |
| `POST /api/torrents/{hash}/select-file`, `/start`, `/pause` | Control a torrent |
| `DELETE /api/torrents/{hash}` | Delete a torrent and its verified files |
| `GET /api/qbittorrent/test` | Test the qBittorrent login |
| `POST /api/direct-downloads`, `GET /api/direct-downloads` | Start, list |
| `GET /api/direct-downloads/{id}` | One job |
| `POST /api/direct-downloads/{id}/cancel` | Cancel an active job |
| `DELETE /api/direct-downloads/{id}` | Remove a finished job and its file |
| `GET /api/completed-files` | Library. **Not read-only:** can move loose videos into folders, clean up subtitles and queue thumbnails. |
| `DELETE /api/completed-files?path=` | Delete one exact file or folder |
| `GET /api/video-progress`, `POST /api/video-progress` | Read, save progress |
| `POST /api/subtitles/extract`, `POST /api/subtitles/search` | Subtitles for one video |
| `POST /api/convert-markdown`, `POST /api/convert-markdown-url` | Convert a file, a web page |

Browser requests are accepted only from the production web address.

## A5. Build, deploy, verify, roll back

Each step here needs the owner's approval at the time. The server directory is not a Git repository; never run `git pull` there.

### Backend

1. Commit and push the change. Deploy only the pushed version.
2. Confirm that the live file equals the last deployed commit, apart from line endings. If it does not, stop and find out why.
3. Check that no Direct Download is active. A restart cancels active jobs and clears the list.
4. Upload `main.py` to a new temporary name, never straight over the live file. Compare its SHA-256 with `git show <commit>:backend/main.py | sha256sum`. Do not hash a Windows working copy, because its line endings differ.
5. Run `python3 -m py_compile` on the uploaded file.
6. Back up the live file beside itself: `cp -p main.py main.py.before-<change>-<UTC time>`.
7. Move the new file into place and restart only `personal-downloader-api.service`.
8. Poll `/api/health` for up to 30 seconds, then check the service log for errors and test the changed behaviour.

**Roll back:** copy the backup over `main.py`, restart the same service and check `/api/health`. The backup from the latest deployment is `<APP_DIR>/backend/main.py.before-poster-match-20261227-193032`. It holds the version from commit `8184189`.

### Web app

Back up the three live files in `<WEB_ROOT>`, then replace `app.js`, `index.html` and `style.css` together. When a file changes, change its `?v=` value in `index.html`, and in `CloudBoxEndpoints.swift` for the iPhone app. Nothing needs a restart. Check the page on port 8090; port 80 is a different site. Roll back by restoring the three files.

### Trends script

Copy `scripts/fetch_trends.py`, compile it, then run it with the environment from `<TMDB_ENV_FILE>`. See section 12.

### iPhone app

- **iOS Build Check** (`ios-build.yml`): compiles for the simulator. Runs on pull requests, or by hand.
- **iOS Unsigned Device IPA** (`ios-unsigned-ipa.yml`): by hand only. Choose the branch in GitHub under Actions, then download the `PersonalCloudDownloader-unsigned` artifact.

Record the run number, commit and SHA-256. Install with Sideloadly. A free Apple ID signature lasts seven days; Home shows the expiry date. To roll back, install the previous IPA, or build the earlier commit from a branch that points to it. GitHub deletes old artifacts, so keep the last good IPA.

### Backups

- **Before each deployment:** a timestamped copy beside the replaced file, as above.
- **App backup:** `scripts/backup_cloudbox_app.sh` saves the app, its settings and service files to Oracle Object Storage, without media. `scripts/cloudbox-app-backup.cron` runs it daily once installed. Whether it is installed and working on the server was not checked in this review. The backup contains secrets, so its location is private.
- **Media is not backed up.**

## A6. Approved design

Approved on 25 December 2026 and built in `d576b0f`.

**Principles.** Creativity should improve the application, not complicate it. No experimental metaphors. Server, storage, download and network information is always immediately accessible. Every element serves a purpose.

- **Cinematic Home.** The film being watched fills the top of the page, and its still gives every surface one colour. Below it, one panel holds every server reading. Then the Library shows every title in one horizontal row, latest first, without a limit. A series appears once, as its folder. It shows Watched only when all its videos are watched. A saved copy opens when the server is out of reach.
- **Edge tab bar.** Used on every tab: no box, a solid ground, and one bright line over the chosen tab. It takes its colour from the screen above. Tabs and order: Home, Downloader, Videos, Network, More. It is 74 points tall, like the bar it replaced.
- **Signature folder view.** For the folder view only. Neutral surfaces, so that the strong colours come from the films; a pale "ice" light marks what is live. The cover is a boxed set with one spine for each film, and progress is an engraved gauge.
- **Touch and motion.** Light means something happened. Touched surfaces sink and their edge brightens. Nothing overshoots. Reduce Motion keeps the light and drops the movement.

**Protected.** The Player stays exactly as it is unless the owner explicitly asks. All other screens keep their design until the owner approves a change to that screen. Approval is per screen, and a preview comes first.

**Not chosen.** The Glass and Title tab bars, and the earlier Home rounds (Refined, Signature, Bold, Feature, The Line, Label, Drawers).

## A7. Recent fixes and decisions

### Home Library (`cd25e65`, `HomeView.swift` only)

- **Order.** All server timestamps had fractional seconds that the date reader refused, so the row fell back to alphabetical order. They are now read correctly.
- **Creation time was rejected** as the sort key, because it records the start of a download. Modification time is used instead.
- **Artwork.** A stalled poster request also held back the video thumbnail. Both now load at the same time, and the poster wins. Official artwork requests time out after 15 idle seconds.
- **Grouping.** The film *Normal* appeared as a series because its folder also held a release group's 19.5-second intro clip. Home now hides such a clip only when all of these are true: the folder holds exactly two videos and has release details in its name; the clip is named "`<group> RG`", matching the end of the folder name; and the other video is the one the folder is named after. The general grouping rule, `VideoGrouping`, was not changed.
- **Review.** A rule check on 18 real names removed only the intro clip. Two independent reviews found no blocking defect.

### Official posters (`b9c2603`, `backend/main.py` only)

- **Cause.** Titles containing "&", and films renamed after release, did not equal TMDB's title.
- **Matching.** The strict comparison of title and year still runs first. If it finds nothing and the year is known, a second pass reads "&" as "and" on both sides, and accepts only a result with a date in the same year. A first version applied this to every title and broke names that drop the "&"; review caught that before release.
- **Aliases.** `TMDB_TITLE_ALIASES` maps two verified 2026 films to their TMDB titles: *G.D.N* and *Prahaar: The Untold Story of Ujjwal Nikam*. Add an alias only after verifying the film; never for a guess.
- **Fallback.** Without a confident match or a poster, the video thumbnail is shown. A wrong poster is never acceptable.
- **Cache.** Results, including "no match", stay in memory for 6 hours and are cleared by a restart.
- **Tests before release.** 39 of 39 checks and 7,938 old/new comparisons passed, using simulated TMDB answers. The final independent review passed. The scripts are not in the repository.
- **After deployment.** The three missing posters appeared and were correct, and the existing movies and episodes were unchanged.

### iPhone confirmation

The owner confirmed these by hand; they are functional checks, not automated tests: the Library is sorted latest first; official posters display correctly after the backend deployment; *Normal* appears as a standalone movie; the KINGDOM RG intro is hidden from Home; *Adarsh Baal Vidyalaya* opens as a series; Continue Watching and the Player work normally.

## A8. Known limitations and open checks

**Limitations**

- "Latest first" uses modification time, which only approximates the date added.
- Direct Downloads history is lost when the backend restarts. The files stay.
- KINGDOM RG thumbnail generation fails and is retried without end. The likely cause is the frame-quality check, but that is not proven.
- The intro clip is hidden on Home only. The Videos tab still groups that folder as before.
- The under-10GB rule is a guideline and is not enforced. `MAX_DOWNLOAD_GB` is loaded but never used. Do not add enforcement without approval.
- The web changes in `88c3c35` are not deployed (A1).
- A locally served web page cannot call a local backend, because of the allowed-origin setting ([SETUP.md](SETUP.md)).
- Home still contains temporary artwork diagnostics, opened by holding the CloudBox title for two seconds.
- There is no automated test suite.

**Not yet verified**

- A complete new Direct Download, from start to Remove, with the file confirmed gone (since `8184189`).
- That a loose file stays in place until qBittorrent has fully finished it.
- VLC behaviour during phone calls, audio interruptions and network stalls.
- The signing expiry shown on Home and the separate storage totals. Both are in build #89, but were not among the confirmed checks.
- Keyboard use of the web delete dialog in a production browser.

## A9. Future plans: not approved, not implemented

These are ideas only. None of this exists. Each needs its own design and the owner's approval before any work starts.

- An Android TV account for streaming only.
- A separate restricted account with limited access.
- A further dedicated 100 GB of Oracle storage. The recorded Always Free allowance is 200 GB for all volumes together, and the two current filesystems already add up to roughly that. Check the Oracle Console for actual volume sizes and possible cost first.
- Media transfers controlled by an administrator, without storing a file twice.
- A Direct Downloads history that survives restarts.
- Reliable tracking of the date each file was added.

The backend has no accounts today, so both account ideas need authentication first.

# Part B: detailed and historical record

Written as each piece of work finished. "Current" here means current at that time. Part A replaces anything that differs.

## 4A. CloudBox Reliability and Safety Audit Rollout — July 2026

Rollout checkpoint, July 2026:

- Branch: `fix/cloudbox-audit-reliability`.
- Main consolidated audit commit: `17fe898`.
- Branch is pushed to GitHub.
- Oracle backend, web frontend, and Trends script were manually deployed from this branch. Later backend deployments came from `feature/direct-downloads`.
- Consolidated unsigned IPA was built successfully from this branch, installed on an iPhone, and confirmed working.
- Archive compatibility compile errors were fixed in a later commit on the same branch. The later commit hash is intentionally not recorded here.
- This branch has not been documented as merged into `main`.

The production-verified state at that time, implemented code, remaining runtime checks, optional features, and historical experiments are separated below.

## 5. Current backend / API status

### Safe deletion and completed files

- Torrent deletion verifies actual qBittorrent content paths before deleting. It does not guess from torrent names or filename stems.
- `DELETE /api/completed-files?path=<relative-path>` deletes an exact completed file or folder using a validated relative path.
- Path traversal and paths outside the completed-download root are rejected.
- Exact sidecars, backups, temporary files, thumbnails, and saved progress are cleaned when appropriate.
- If qBittorrent removal fails but filesystem cleanup succeeds, the API returns a partial-warning result instead of claiming full success.
- Files remain user-deletable only; completion does not trigger automatic deletion.
- The loose completed-video organization guard is implemented in `backend/main.py`. Previously, `organize_loose_completed_videos()` moved every root-level video without checking whether qBittorrent was still downloading or writing it.
- Before moving loose media, the organizer now reads and validates the full qBittorrent torrent and file inventory. Matching uses resolved absolute `content_path`, `save_path`, and individual qBittorrent file paths; it does not guess from torrent names, video filenames, or filename stems.
- A qBittorrent-tracked file is safe to organize only when torrent progress is at least `1.0`, individual file progress is at least `1.0`, and torrent state is `pausedUP` or `stoppedUP`.
- Active, incomplete, checking, stalled, metadata, queued, malformed, unknown-state, and partial files are skipped. If the qBittorrent inventory cannot be read or validated, the entire organization pass fails safely without moving files.
- An untracked root video can still be organized after the complete qBittorrent inventory is read successfully and no exact path matches it. Multiple torrents matching one path combine conservatively, so one unsafe match blocks movement.
- Matching `.srt` and `.vtt` sidecars move only after the video is approved. A failure affecting one candidate does not fail `GET /api/completed-files`; `_cloudbox-thumbnails` exclusion and the completed-files API response shape are unchanged.

Deletion fix checkpoint:

- Root cause: `GET /api/completed-files` organized direct-root videos as `ROOT/<stem>/<filename>`, while qBittorrent retained the stale original paths. `DELETE /api/torrents/{hash}` then removed the qB entry with `delete_files=False`, allowing the moved file to remain and consume storage.
- The first backend fix mapped the exact deterministic organizer destination and required completed-root containment, a supported regular video file, and an exact qB-recorded byte-size match. Production testing then showed that stale qB `Failed`/`0%` metadata could still reject a valid moved file.
- The final backend fix removed the stale progress requirements while continuing to reject active and moving torrents. Exact-path matching remains mandatory; no fuzzy, partial-name, recursive, or arbitrary rename matching is used.
- Existing orphan cleanup removed Governor 720p, Disclosure Day, In the Grey, Seven Snipers, and subtitle-only leftovers. CloudBox storage use fell from about 20 GB to 7.7 GB.
- Final production verification passed: delete returned `200 OK`; the torrent disappeared from `/api/torrents`; the file disappeared from `/api/completed-files`; the physical organizer folder was removed; and storage fell by the deleted file size.
- Final commit: `cfd3e83`. Status: deployed to Oracle and verified working. This was a backend-only fix; no IPA rebuild was required.

### Security

- CORS is restricted to `http://<TAILSCALE_HOST>:8090`.
- Markdown URL conversion validates DNS resolution and the actual connected peer address. Redirect targets receive the same SSRF checks.
- Private, loopback, link-local, and internal addresses remain blocked.
- TLS verification remains enabled.
- qBittorrent authentication bypass was not implemented. Do not recommend bypassing authentication or whitelisting the full Tailscale CGNAT range.

### Responsiveness and concurrency

- Blocking qBittorrent monitor calls run away from the FastAPI event loop.
- Auto-pause monitoring survives individual pass failures.
- Missing thumbnail generation uses a bounded executor: 2 workers and 32 pending jobs.
- Uncached TMDB artwork uses a bounded executor: 3 workers and 32 pending jobs.
- `/api/completed-files` and `/api/home-dashboard` do not wait for every missing thumbnail or uncached artwork request.

### Video progress

- Progress-store access is lock-protected.
- Progress paths are validated and writes are atomic.
- Progress entries are removed after successful exact file/folder deletion.
- The watched/completed threshold is 90%; the effective backend constant is `WATCHED_COMPLETION_PERCENT = 90.0`.

### Oracle production verification

Verified live backend file: `<APP_DIR>/backend/main.py`.

- Backup: `backend/main.py.before-audit-fixes`.
- The deployed incomplete-file organization guard was verified in `<APP_DIR>/backend/main.py`. Before deployment, the guard constant and helper were present and no unexpected `psycopg` import was present.
- The uploaded Oracle file SHA-256 was `c72c394c7d52bf0b712b029a00b4927579d6c31ec68752f5c1458195fa79f685`.
- Python compilation passed, `personal-downloader-api.service` restarted successfully, and Uvicorn completed application startup. `GET /api/health` returned `200` with `status: ok`; `GET /api/completed-files` returned `200` with valid JSON; live web polling returned `200` for both `/api/torrents` and `/api/completed-files`; no new traceback occurred after final deployment.
- `GET /api/home-dashboard` also returned valid server, library, network, Continue Watching, and Recently Added data.
- Deployment lesson: run PowerShell `scp` commands from Windows PowerShell, not inside the Oracle Bash shell. Use a unique `/tmp/` filename and verify its checksum and content before copying over the live backend.
- A stale `/tmp/main.py` was copied once and caused a temporary crash loop from an unrelated `psycopg` import. The known-good backup was restored immediately, endpoints recovered, and the correct verified guard file was then deployed. This incident is resolved.

### Storage monitoring

- `backend/main.py` validates that `<MEDIA_ROOT>` is an actual mount or bind mount before reporting it as CloudBox storage.
- An existing but unmounted CloudBox directory can no longer inherit Oracle root-disk totals.
- Mount detection uses `/proc/self/mountinfo` with filesystem identity and performs a second identity check after reading usage to guard against mount-change races.
- CloudBox data storage and Oracle root storage are reported separately.
- Existing `library.storage_used_bytes` and `library.storage_total_bytes` remain CloudBox-only and backward compatible.
- `root_disk` is an optional additive response containing safe status and usage fields.
- When both targets share one filesystem, the API returns `shared_with_cloudbox` without duplicating totals.
- Missing, inaccessible, or changed storage returns safe unavailable/error states without exposing paths, raw exceptions, or internal details.
- Uploaded backend SHA-256: `ba0750cfab5e2018fd69c49e4829f05d47a2644c1028666031dd9a51008fdb02`.
- Python AST and `py_compile` checks passed. `personal-downloader-api.service` restarted and remained active, and Uvicorn completed startup successfully.
- `<MEDIA_ROOT>` was verified as `a separate block device`, ext4, and a real mount. `GET /api/home-dashboard` returned storage service available, separate CloudBox storage totals, `root_disk.status: ok`, and `same_filesystem_as_cloudbox: false`.
- No rollback was required.

### Secure Direct Downloads — August 2026

- Development branch: `feature/direct-downloads`. Initial backend commit: `547ecad` (`feat: add secure direct download backend`). The branch is pushed to GitHub and is not documented as merged into `main`.
- Main backend file: `backend/main.py`.
- Direct Downloads are separate from qBittorrent and use this API family:
  - `POST /api/direct-downloads`
  - `GET /api/direct-downloads`
  - `GET /api/direct-downloads/{id}`
  - `POST /api/direct-downloads/{id}/cancel`
  - `DELETE /api/direct-downloads/{id}`
- The backend supports generic publicly downloadable HTTP/HTTPS URLs, public Google Drive share links, and large public Google Drive files that require the virus-scan-warning confirmation flow.
- Downloads use backend-managed `requests` streaming; aria2 was intentionally not used. `requests.Session.trust_env` remains disabled for this path, and files are streamed without buffering the full file.
- DNS is validated for every URL and redirect, and the actual connected peer is validated as well. Only globally routable peer addresses are accepted. Loopback, private, internal, link-local, metadata/special-use addresses, and Tailscale CGNAT `100.64.0.0/10` are rejected.
- Redirect handling remains bounded. HTML landing pages remain rejected unless a narrowly supported resolver handles them.
- Direct-download admission/concurrency is bounded. Downloads enter a staging area and publish atomically only after success. Active jobs can be cancelled; cancelled or failed jobs do not publish partial completed files. Terminal jobs can be removed.
- No hard 10GB enforcement was added.
- Production verification passed for a generic HTTPS file, a small public Google Drive file, and a large Google Drive virus-warning file. Filename, total bytes, progress, and speed updated correctly.
- Production SSRF checks passed for loopback, metadata/internal addresses, and the current Tailscale address. Active cancellation, staging cleanup, no-partial-publish behavior, terminal removal, and existing backend health also passed.
- Intermediate Google Drive peer-capture and large-file confirmation fixes were completed; their exact commit hashes are not recorded here.

### Direct Cloud resolver — August 2026

- Commit: `752291e` (`feat: resolve Direct Cloud download links`). Changed file: `backend/main.py`.
- Resolver scope is intentionally limited to `https://dl.direct-cloud.top/d/...` and `https://storage.direct-cloud.org/d/...`.
- Flow: Direct Cloud landing URL → corresponding `storage.direct-cloud.org/d/...` page → parse exactly one `#generate_url` → read its `data-uid` and `data-token` → send the proven `DOWNLOAD_GENERATE` JSON only to `https://storage.direct-cloud.org/action` → require valid JSON with `status == true` and an HTTPS `download_url` → treat that URL as untrusted and pass it through the existing DNS, actual-connected-peer, redirect, and secure streaming path.
- This is a host-specific resolver, not a generic HTML/JavaScript resolver. The access token is neither logged nor exposed; landing and action bodies are size-bounded; the action endpoint is fixed; the action request's connected peer is validated; and the returned URL receives normal SSRF checks again.
- Unsupported HTML landing pages remain rejected. Google Drive handling, redirect protection, cancellation, staging, atomic publishing, concurrency limits, and qBittorrent behavior remain unchanged.
- The resolver was manually deployed to Oracle and production-verified with a real `dl.direct-cloud.top/d/...` link. CloudBox streamed and completed a 2.52 GB download, with final downloaded bytes equal to total bytes.

### Home/TMDB release-site filename normalization — August 2026

- Commit `4a828f8` (`fix: normalize release-site prefixes for TMDB`) is a backend-only `backend/main.py` change on `feature/direct-downloads`.
- `parse_media_filename()` now narrowly strips a release-site domain prefix only when it appears at the beginning of a filename and is followed by a separator. Existing title/year extraction and conservative TMDB matching remain unchanged after normalization.
- The normalization applies generally to future completed-media filenames; it is not specific to one title or provider.
- The change was manually deployed to Oracle. `py_compile`, the service restart, and `/api/health` passed. Production verification confirmed that a previously failing noisy Direct Download filename resolved to the correct official TMDB artwork.

### Ownership-safe Direct Download removal — August 2026

- Commit `8184189` (`fix: safely delete completed Direct Downloads`) is a backend-only `backend/main.py` change.
- Root cause: Direct Remove previously popped its job before best-effort disk cleanup and could return `removed` while completed media remained. The completed-file organizer can also move a loose Direct file from `<completed_root>/<filename>` to `<completed_root>/<stem>/<filename>`.
- Successful Direct publishes now record private filesystem ownership using device, inode, and size. These private fields are not exposed by Direct Download API responses.
- Remove keeps the Direct job until required physical deletion succeeds. It considers only the exact original loose destination and deterministic organizer-moved destination, and a present candidate must match the recorded filesystem identity before deletion.
- Same-named unrelated files are rejected instead of deleted. No recursive or fuzzy filename search was added. Existing completed-root path validation, sidecar cleanup, thumbnail cleanup, and video-progress cleanup remain in use.
- Deletion or ownership failure returns an error and retains the job; false-success `removed` responses are prevented. Cancelled/error jobs that never published media remain normally removable. Organizer behavior and folder cleanup remain limited and safe.
- Torrent deletion, Completed Files deletion, Direct Cloud, Google Drive, SSRF/TLS protections, storage layout, and download/publish semantics remain unchanged apart from recording private ownership.
- Oracle deployment used backup `backend/main.py.before-safe-direct-delete-20260817`. Uploaded and live SHA-256 matched `bf27d1e8f82e5a94988f4bdce4110af1989f7bd98250c19fe3bc47bf184bb533`.
- Python compilation passed; `personal-downloader-api.service` restarted and remained active; `/api/health` returned `{"status":"ok"}`; and live `/api/direct-downloads`, `/api/torrents`, and `/api/completed-files` requests returned 200 after startup. The first immediate health request preceded Uvicorn binding; its successful retry confirms this was startup timing, not a backend failure.
- Two legacy orphan media folders from pre-fix Direct Remove behavior were deleted separately through the existing safe `DELETE /api/completed-files` endpoint. Associated thumbnail cleanup completed without warnings, and read-only filesystem verification confirmed both paths were gone. These legacy items predated identity recording and were not claimed by the new Direct Remove endpoint.

## 6. iOS app and reconnect architecture

- App: CloudBox, in `ios/PersonalCloudDownloader/`.
- Stack: SwiftUI, WKWebView, URLSession/Codable, AVPlayer/AVKit, MobileVLCKit.
- Tabs: Home, Downloader, Videos, Network, More.
- qBittorrent, Files, Settings, and Trends are reached from More.

### Central endpoints

- Shared endpoint file: `ios/PersonalCloudDownloader/CloudBoxEndpoints.swift`.
- It centralizes Completed Files API, Downloader, Files, qBittorrent, Settings, Player, and VLC player endpoints.
- `project.yml` did not require changes for this centralization.

### iOS Downloader WebView cache-busting

- The iOS Downloader tab previously loaded the unversioned `http://<TAILSCALE_HOST>:8090/app/`. `DownloaderView.swift` passes `CloudBoxEndpoints.downloaderWebAppURL` through `WebScreen` to the shared `WebView`.
- The shared WebView creates `URLRequest(url:)` with the default `.useProtocolCachePolicy`. Because the HTML URL retained the same cache key after the Phase 6 web deployment, WKWebView could reuse stale `/app/` HTML and never discover the versioned CSS and JavaScript references.
- The earlier Phase 6 native fix changed only `ios/PersonalCloudDownloader/CloudBoxEndpoints.swift` and used `/app/?v=phase6-20260728`. That Phase 6 cache-bust was built, installed, and verified on iPhone.
- The August 2026 iOS cache-bust was `/app/?v=direct-downloads-20260816`, since replaced by `interaction-20261225` in `88c3c35`. It was included in commit `b33082a` (`fix: bust Direct Downloads web cache`), committed and pushed on `feature/direct-downloads`.
- No shared WebView cache policy changed. `WKWebsiteDataStore.default()`, cookies, sessions, Retry behavior, navigation, popup handling, and every other WebView remain unchanged.

### Root reconnect

- `RootTabView.swift` coordinates reconnect state.
- Initial probes remain immediate, then approximately 750ms and approximately 2 seconds.
- While active but unavailable, retry continues approximately every 10 seconds.
- Successful recovery refreshes Home, Videos, and Network together.
- Reconnect work stops appropriately when the app becomes inactive.

### Videos

- Videos root refreshes on reconnect and after returning from Player or a folder.
- Duplicate lifecycle loads are guarded.
- Folder screens own visible video/progress state and preserve existing rows when refresh fails.
- Folder progress merges stable full relative paths with timestamp-first ordering.
- Watched status is 90% or higher.
- Videos and folder rows support Dynamic Type and improved VoiceOver grouping.
- A stale-refresh inline notice appears only for an applicable failed replacement refresh; stale generations cannot overwrite newer state.

### Network and WebViews

- Network refresh cancellation, re-entry, reconnect, and loading-state handling are fixed.
- Fractional ISO timestamps decode correctly; storage labels are accurate; daily rows have stable enumerated identity.
- Network telemetry supports Dynamic Type and VoiceOver grouping.
- Backend and the Home dashboard now distinguish CloudBox data storage from Oracle root storage.
- Failed WebViews expose a real Retry action that reloads the same persistent `WKWebView` and website data store.
- qBittorrent session login may still be lost after a full app restart.

## 7. Web Downloader status (August 2026, still the deployed version)

### Phase 6 redesign checkpoint

- Redesign branch: `ui/cloudbox-responsive-redesign`.
- Confirmed pushed commits include `8316905` (responsive Downloader interface) and `3764b05` (status-led torrent cards). Later compact-composer, queue-summary, toast-polish, and cache-busting commits exist on the same branch; their hashes are not recorded here.
- The redesign preserves the existing single-page interface. It adds no Home, Videos, Network, or More web navigation, routes, sidebar, rail, or bottom tab bar.
- Below 760px, the Downloader form is no longer sticky. At 760px and wider, the form and queue use a readable two-column layout; the Trends entry and opened Trends view span the full grid width.
- Torrent cards use status-led 3px left rails and state-specific content: Downloading uses a blue rail, percentage, and one accessible progress bar; Waiting uses a muted rail, `Waiting for peers`, and a zero track; Completed uses a green rail and `✓ Ready — see Completed files` with no redundant bar; Failed uses a red rail and `✗ Download failed` with no empty bar.
- Torrent Delete is visually secondary, at least 44px high, and retains the existing confirmation flow. Full raw torrent hashes are not displayed in cards or delete confirmation.
- Progress uses one `role="progressbar"` representation with valid ARIA minimum, maximum, and current values.
- The compact composer uses the heading `Start a download`, a two-row magnet field, a prominent full-width Start button, and a visible Ctrl+Enter hint connected through `aria-describedby`.
- The Downloads header shows passive, non-zero summary chips for active, ready, failed, and waiting counts.
- Status feedback uses fixed success, warning, error, and offline toasts with timer ownership protection. Identical persistent offline errors are not rewritten on later five-second polls, preventing repeated live-region announcements.
- Initial queue loading shows exactly two reduced-motion-aware skeleton cards once. A torrent connectivity failure preserves and subtly dims existing cards; successful recovery restores their normal presentation.
- Existing API contracts, hostname-derived API URL, five-second torrent polling, thirty-second completed-file polling, generation guards, keyed reconciliation, focus preservation, delete-modal behavior, Completed Files, and Trends behavior remain unchanged.
- Cache-busting asset URLs in production since August 2026 are `style.css?v=phase6-20260728` and `app.js?v=direct-remove-confirm-20260817`. The CSS version intentionally remains unchanged.

- API base URL derives from `window.location.hostname`; the historical hardcoded Oracle IP is gone.
- API requests use a 15-second `AbortController` timeout with stale-controller cleanup.
- Data-generation guards prevent old poll responses from overwriting newer add/delete results.
- Torrent polling remains about every 5 seconds.
- Completed-file polling is about every 30 seconds plus initial load, manual refresh, deletion, and completion transition. Polls do not intentionally overlap.
- Duplicate Add Magnet submissions are blocked.
- API errors are normalized into concise user-safe messages; raw HTML, raw JSON, internal paths, and secrets are never displayed.
- Completed files and folders have Delete controls using the exact relative path with `DELETE /api/completed-files?path=...`.
- Delete results distinguish full success, partial success/warning, and zero deletion/failure.
- The UI reconciles with fresh server data instead of optimistically clearing all completed files.
- The completed-file delete-modal accessibility fix is implemented in `frontend/app.js`. Cancel receives initial focus; Tab and Shift+Tab remain trapped inside the open modal; Escape closes without deleting; and focus returns to the original Delete button when it still exists.
- The modal retains `role="dialog"`, its accessible name and description, and `aria-modal="true"`. Temporary keyboard listeners are removed on close, and repeated opens do not create duplicate listeners.
- The focus-preserving rerender fix is implemented in `frontend/app.js`. Polling and refreshes previously replaced the entire torrent and completed-file containers with `innerHTML`, destroying focused controls and causing unnecessary accessibility-tree churn.
- Torrent and completed-file rows now use keyed DOM reconciliation. Unchanged rows remain mounted, while new, changed, removed, and reordered rows still update normally.
- Focus is preserved using the stable row key and control position. Completed-file delete-modal opener references are remapped when their row changes, preserving existing modal focus restoration.
- Unchanged empty states and rows are not repeatedly rewritten, reducing unnecessary screen-reader announcements.
- Polling intervals, generation guards, API behavior, ordering, design, error handling, modal behavior, and Trends remain unchanged.
- Static verification passed: `node --check frontend/app.js` and `git diff --check`.
- The updated frontend was committed, pushed, deployed to Oracle, and browser-verified.

### Direct Downloads web UI and permanent cache bust — August 2026

- Commit `d3e9847` (`feat: add direct downloads to web downloader`) implements the web UI in `frontend/app.js` on `feature/direct-downloads`.
- The existing single-page CloudBox Downloader design remains. The `Start a download` composer now offers `Magnet` and `Direct Link` modes.
- Magnet mode continues to use the unchanged `POST /api/add-magnet` endpoint and payload. Direct Link mode uses the `/api/direct-downloads` API family.
- Direct cards show filename, state, progress, downloaded/total bytes, current speed, and a Direct badge. Active jobs provide Cancel; terminal jobs provide Remove. Torrent and Direct jobs have distinct identities and state.
- Active Direct polling is approximately 3 seconds and idle Direct polling approximately 15 seconds. Existing torrent polling remains approximately 5 seconds, and Completed Files polling remains approximately 30 seconds.
- Existing torrent behavior, Completed Files, Trends, modal behavior, focus preservation, generation guards, and accessibility behavior were not intentionally changed. No hard 10GB rule was added.
- `frontend/app.js` was deployed to `<WEB_ROOT>/app.js`. `node --check` passed, live-file grep confirmed the Direct Downloads code, Nginx served the updated JavaScript, and `/app/` returned HTTP 200.
- Browser testing completed a real public Google Drive download through Direct Link mode. Magnet mode and existing torrent cards remained operational.
- Commit `b33082a` (`fix: bust Direct Downloads web cache`) changed `frontend/index.html` and `ios/PersonalCloudDownloader/CloudBoxEndpoints.swift`. It introduced web reference `app.js?v=direct-downloads-20260816`, which has since been superseded; the iOS Downloader URL suffix at that time was `/app/?v=direct-downloads-20260816`.
- `<WEB_ROOT>/index.html` was updated on Oracle. Nginx served the new JavaScript version, `/app/` returned HTTP 200, and closing/reopening the browser normally—without a hard refresh—showed `Magnet | Direct Link` immediately. The permanent web cache-bust is deployed and browser-verified.
- Commit `6e07f81` (`fix: confirm Direct Download removal`) updates `frontend/app.js`. Terminal Direct Download Remove now opens the existing accessible delete-confirmation modal, shows the filename when available, and warns that the downloaded file will be permanently deleted. Cancel and Escape remain non-destructive, focus trapping/restoration is preserved, and active Direct Download Cancel remains immediate. Torrent and Completed Files deletion flows are unchanged.
- Commit `e54b5fb` (`fix: bust cache for Direct Remove confirmation`) changes only `frontend/index.html`. The served web reference is `app.js?v=direct-remove-confirm-20260817`; CSS remains `style.css?v=phase6-20260728`.
- `app.js` and `index.html` were manually deployed to `<WEB_ROOT>/`. Nginx configuration passed. Correct static-app production verification uses port 8090: `/app/` returned 200 and served both the new JavaScript reference and confirmation code. Plain localhost port 80 is a different Nginx vhost and returns 404 for `/app/`.

### Web Trends refresh and staleness

- The fix is implemented in `frontend/app.js`. `trendsState.loaded` previously prevented later `/api/trends` requests, manual Refresh did not refresh Trends, and refresh/error rendering replaced valid cached content.
- Trends data becomes refresh-due after 5 minutes. Opening Trends refreshes only when due; manual Refresh forces a Trends refresh while the Trends view is visible.
- Overlapping Trends requests are prevented, at most one forced follow-up is queued, and older request responses cannot overwrite newer state.
- Stale data is shown only when the API returns `stale: true` or `updated_at` is at least 24 hours old. Missing or malformed `updated_at` does not falsely mark data stale.
- Last valid Trends cards remain visible when a background refresh fails. Unchanged Trends responses do not rebuild the cards.
- Existing design, wording, sorting, cards, endpoint, Downloader behavior, polling, modal, and focus reconciliation remain unchanged.
- Static verification passed: `node --check frontend/app.js` and `git diff --check -- frontend/app.js`.
- The change was committed, pushed, deployed to Oracle, checksum/live-file verified, and browser-verified.

### Oracle production verification

- Live URL remains `http://<TAILSCALE_HOST>:8090/app/`.
- The live files served by `/app/` remain `<WEB_ROOT>/app.js`, `<WEB_ROOT>/index.html`, and `<WEB_ROOT>/style.css`. The current web JavaScript cache version is `direct-remove-confirm-20260817`; the unchanged CSS cache version remains `phase6-20260728`.
- Browser verification confirmed that the versioned `app.js` loaded, `.dl-card` rows rendered, old `Delete torrent/files` text was absent, the queue summary displayed (for example, `5 ready`), and the compact `Start a download` composer appeared.
- The backend/API remained healthy and returned live torrent data.
- The redesign remains Tailscale-private and preserves the legal-files-only, quick-delete, and 10GB-guidance rules.

Remaining web follow-ups are lower priority: production browser verification of delete-modal keyboard/focus accessibility.

## 8. Home dashboard and TMDB artwork

The Home layout described here was replaced by the Cinematic Home (A6). The data, cache and refresh behaviour still apply unless A7 says otherwise.

- Home uses one aggregated `GET /api/home-dashboard` response for server, library, downloads, network, Continue Watching, and Recently Added data.
- Home no longer fetches and rebuilds the entire completed-video library every 12 seconds. It uses cached completed-video data and refreshes it only when needed.
- Card tap resolution is deduplicated and cached.
- Missing/unavailable media produces a user-visible alert.
- See All / View All navigate to Videos.
- Last successful Home refresh time is persisted; stale-data age can be shown after temporary backend loss.
- Cache-first launch, generation guards, reconnect refresh, and the fixed-width Continue Watching artwork layout remain in place.
- The Continue Watching artwork width fix is included in the successfully built and installed consolidated IPA; it is no longer an unbuilt or inspection-only change.
- The request-time wording cleanup is implemented in `ios/PersonalCloudDownloader/Views/HomeView.swift`. The foreground reconnect mode had already been removed, but remaining request timing text incorrectly described the dashboard round-trip as “latency.”
- Initial load now shows “Measuring request time,” refresh with an existing value shows “Updating request time,” failure shows “Request time unavailable,” and successful requests continue showing the measured milliseconds.
- Dead foreground-reconnect state and unreachable reconnect wording were removed. `reconnectCycle` and `reconnectRefreshToken` remain unchanged as valid refresh triggers.
- Confirmed foreground reconnect fix is implemented in `ios/PersonalCloudDownloader/Views/HomeView.swift`: the reconnect-token refresh previously hit the existing 3-second `startRefreshLoop()` dedupe guard and was swallowed.
- `startRefreshLoop(force: Bool = false)` now exists; only `.onChange(of: reconnectRefreshToken)` passes `force: true`. The forced path bypasses dedupe, cancels the pre-recovery refresh, increments the existing generation, and starts a fresh dashboard request.
- Existing generation guards prevent the cancelled request from applying stale offline or dashboard state. Normal `onAppear`, reconnect-cycle, cache-first, and 12-second polling behavior remain unchanged.
- A new IPA was built, installed, and tested on iPhone. After CloudBox remained in the background, returning later kept the user on Home and refreshed successfully. Existing reconnect indicator remains sufficient; no Oracle/backend or web deployment was required.
- Only `HomeView.swift` changed for the code fix. Home layout, cards, navigation, cache flow, API request, and Videos/Network behavior remain unchanged.
- Static verification passed: `git diff --check` and the obsolete-symbol scan.
- The change was committed as `0eccea6` and pushed to `origin/fix/cloudbox-audit-reliability`.
- `ios/PersonalCloudDownloader/Views/HomeView.swift` optionally decodes `root_disk` and the storage service status.
- The existing storage column distinguishes separate CloudBox and Oracle filesystems, a shared filesystem, CloudBox unavailable, Oracle root unavailable, and legacy cached responses without the new fields.
- New response fields are optional, so older cached dashboard JSON still decodes.
- Existing layout, cards, navigation, cache, refresh, reconnect, media actions, and API compatibility remain unchanged.
- `git diff --check` passed.

TMDB artwork remains server-side metadata enrichment. Missing keys, network failures, non-200 responses, parse failures, and no matches return safely without failing the dashboard; the key is never returned to iOS.

### Home App Refresh / sideload expiry checkpoint — August 16, 2026

- Changed code file: `ios/PersonalCloudDownloader/Views/HomeView.swift` on branch `ui/cloudbox-responsive-redesign`.
- Commit `e925c55` (`feat: add Home app refresh expiry status`) is pushed to GitHub.
- Home reads the installed `embedded.mobileprovision` locally, uses its real `ExpirationDate`, and displays the calculated remaining signing days plus the exact expiry date. The card refreshes when Home appears and when the app becomes active, allowing a newly re-signed installation to pick up its new expiry.
- The compact card matches the existing CloudBox Home surface, bloom, hairline, spacing, and status-color language: blue normally, amber at 2–3 days, urgent red at 0–1 day, and a quiet neutral unavailable state. Dynamic Type and VoiceOver handling are included.
- If the provisioning profile cannot be read, the card safely shows `Refresh status unavailable`.
- This is local iOS functionality. No Apple ID, credentials, secrets, network calls, backend API changes, Oracle changes, or deployment were added or required. Existing Home artwork/cache, reconnect, dashboard polling, navigation, and other Home behavior were not intentionally changed.
- `git diff --cached --check` passed before commit. Build/tests were not run during the Windows code-edit step.
- Status: included in IPA builds since then, including #89. The expiry display was not among the checks the owner confirmed. The earlier Home poster IPA verification remains valid historical status and is not replaced by this checkpoint.

### Home official-poster regression resolution — August 2026

- Root cause: a fresh `GET /api/home-dashboard` response could temporarily arrive before TMDB enrichment completed, with `poster_url = nil`. During reconciliation, iOS treated that nil as authoritative and downgraded a previously known official poster to `local_thumbnail_url`. The generated video-frame screenshot then appeared until a later enriched refresh restored the official poster.
- Production fix: `ios/PersonalCloudDownloader/Views/HomeView.swift` remembers previously confirmed official artwork. After decoding a fresh dashboard response and before reconciliation, it independently merges the remembered poster and backdrop into only the corresponding missing fresh artwork fields. Fresh non-nil official artwork always wins. A generated thumbnail remains fallback only when neither fresh nor remembered official artwork exists.
- This is an iOS reconciliation fix, not a backend workaround. No Oracle deployment was required for it.
- Existing supporting behavior remains intact: `homeKnownOfficialArtworkV1` official-artwork memory, foreground artwork restoration, the persistent official-artwork disk cache, and the existing Home artwork diagnostics and in-app diagnostic viewer. Generated thumbnails remain outside the official-artwork cache.
- Relevant commit history:
  - `d2c3f48` — earlier backend bare-`Exx` episode parser fix; already deployed to Oracle and remains valid independently of the final iOS fix.
  - `4eca932` — Preserve official Home artwork during refresh.
  - `a28c6a4` — Fix Home artwork diagnostic compile error.
  - `abe4277` — Add temporary Home artwork forced test.
  - `aae841a` — Remove temporary Home artwork forced test.

### Deterministic verification evidence

- The temporary forced test applied only to the existing diagnostic Recently Added item and activated only when remembered official artwork already existed.
- After dashboard decode and before `mergingRememberedArtwork`, the test deliberately forced only the fresh poster to nil. It did not change the thumbnail, backdrop, title, IDs, grouping, progress, navigation, ordering, backend data, or any other media item.
- The test repeatedly exercised the failure condition from approximately refresh generation 2 through generation 25.
- The repeated diagnostic sequence was:

```text
forced-missing-poster-test
posterBefore=set
forcedPoster=nil
rememberedPoster=set

→ fresh-memory-merge
rawPoster=nil
rememberedPoster=set
mergedPoster=set
source=official

→ refresh-response
poster=set
source=official
```

- The first applicable reconciliation showed `reconcile-applied poster=set source=official`.
- Subsequent refreshes correctly showed `reconcile=false` because the effective official artwork no longer changed.
- No tested forced cycle downgraded to `source=thumbnail`. The production merge therefore prevented the exact known failure condition.
- Commit `aae841a` completely removed the temporary forced-test helper and all `TEMP ARTWORK FORCED TEST` code.

### Production and real-device verification

- The earlier backend parser fix in `d2c3f48` remains manually deployed and production-verified on Oracle. It is separate from the final iOS reconciliation fix.
- The final normal IPA was built from commit `aae841a` on branch `ui/cloudbox-responsive-redesign` and installed on the iPhone.
- Home worked correctly immediately. Verification passed again after more than six hours of inactivity/background time.
- On reopen, the correct official poster appeared immediately; the generated movie-scene screenshot did not appear first.
- Final status: the original long-duration Home official-poster regression is device-verified fixed.

## 9. Current Markdown Converter

- iOS validates the 25MB client-side limit before upload.
- Photos are downsampled with ImageIO to an approximately 3000px maximum dimension at approximately 0.85 JPEG quality.
- Conversion requests use generation guards; Clear invalidates stale work; duplicate submissions are blocked.
- Retry stores an immutable snapshot of the previous URL/document/photo input.
- Backend URL conversion uses the connected-peer SSRF validation described in Section 5.
- Failure-path hardening is implemented in `backend/main.py` and `ios/PersonalCloudDownloader/Views/MarkdownConverterView.swift`. Validation and cancellation paths could previously bypass temporary-file cleanup, timed-out workers could race endpoint cleanup, blank or malformed output could be treated as success, and iOS malformed responses appeared as generic network failures and could erase a valid preview.
- Converter uploads now use guarded `cloudbox-markdown-` temporary files. Pre-worker failures clean up synchronously; after launch, the worker owns cleanup on success, conversion failure, timeout, cancellation, or exception.
- Cleanup is restricted to the system temporary directory and converter-prefixed files. It cannot remove files outside that location or without the prefix.
- Empty uploads and blank, malformed, or non-string conversion results return safe `422` responses. Internal paths, tracebacks, secrets, and raw exceptions are not exposed.
- iOS maps malformed or empty successful responses to one safe conversion error before changing the preview. Failed retries preserve the last valid preview, and stale requests cannot update state or announce errors.
- VoiceOver announces the current file-conversion error once without changing focus or opening the keyboard.
- Valid document conversion, image OCR, URL conversion, limits, formatting, preview layout, and existing actions remain unchanged.
- Backend AST/compile checks and `git diff --check` passed. The changes were committed and pushed.

### Production and device verification

- `personal-downloader-api.service` was active and `/api/health` returned `200`.
- A valid text conversion returned `200` with Markdown; an empty upload returned a safe `422`; no `cloudbox-markdown-*` temporary files leaked.
- A new IPA was built, installed, and device-verified. Valid file/photo conversion worked, a failed retry preserved the preview, VoiceOver announced the error once, focus remained stable, and existing actions were unchanged.
- The same new IPA passed Home foreground reconnect verification: returning to CloudBox after backgrounding it refreshed Home without changing tabs.

Lower-priority follow-ups: brittle substring-based backend error mapping, remaining Markdown Dynamic Type polish, and background completion of a request after leaving the screen.

## 10. Current Player and progress status

### VLC progress

- Backend and local progress merge timestamp-first; an older backend snapshot cannot roll newer local progress backward.
- Pending/in-flight synchronization retains only the newest snapshot.
- Backend failure does not block playback or dismissal.
- Completion threshold is 90%; completed progress cannot be resurrected by a stale lower update.
- The compiler-warning cleanup is implemented in `ios/PersonalCloudDownloader/Views/PlayerView.swift`. Two `VLCTime.stringValue` expressions used `?? "--:--"` even though `stringValue` returns a non-optional `String`, causing unreachable nil-coalescing warnings.
- Only the two redundant fallbacks in `VLCFullscreenView.scrubTimeLabels` were removed. Playback, fullscreen controls, subtitles, audio, progress saving, resume, locking, gestures, menus, alerts, navigation, and UI remain unchanged.
- `git diff --check` passed. The change was committed as `73d90fd` and pushed to `origin/fix/cloudbox-audit-reliability`.

### AVPlayer parity

AVPlayer progress/resume is implemented for `mp4`, `mov`, and `m4v`.

- Stable identity is exact backend `video.path`.
- Progress uses the existing local VLC-compatible store and merges local/backend snapshots timestamp-first.
- Resume seeks with millisecond accuracy below 90%.
- Videos at or above 90% start from the beginning.
- One 5-second periodic observer saves progress on pause, dismissal/navigation exit, and playback end.
- Observer cleanup, duplicate registration, and duplicate teardown saves are guarded.
- Backend synchronization is asynchronous; network failure cannot block playback or dismissal.
- 89.9% remains resumable; 90.0% is completed.
- VLC routing and behavior were not changed by AVPlayer parity.

### Other player behavior

- Delayed sidecar subtitle fetches cannot override a manual subtitle selection.
- Sidecar and embedded subtitle mutual exclusion remains. Native VLC embedded subtitles cannot be repositioned or resized through SwiftUI.
- Fullscreen temporarily changes brightness and restores the original value on exit.
- VLC owns an app-scoped playback audio session through fullscreen handoffs and deactivates it on final dismissal with `.notifyOthersOnDeactivation`.
- VLC `.failed` is separate from `.ended`; fullscreen failure UI has Retry and Close actions.
- Fullscreen controls have explicit VoiceOver labels and an adjustable timeline with approximately ±10-second accessibility actions.

Remaining device checks: phone-call/audio interruption recovery, real VLC network-stall classification (`.stopped` versus `.failed`), every 89.9%/90.0% boundary scenario, and every offline-to-online progress merge scenario.

## 11. Earlier UI system

This was the design before 25 December 2026. Home, the tab bar and the folder view now follow A6; the other screens still use this style.

- SwiftUI CloudBox visual language: deep navy background, raised surfaces, restrained bloom, white hairlines, blue accent, tinted icon chips, tracked captions, monospaced infrastructure labels, and Reduce Motion support.
- Custom floating tab bar: Home, Downloader, Videos, Network, More; selected traits, haptics, home-indicator clearance, and existing accessibility remain.
- More is the control hub for qBittorrent, Files, Trends, and Settings.
- Home, Network, Videos, Trends, More, Settings, Player, and folder UI received Dynamic Type and VoiceOver improvements without changing their navigation or service contracts.

## 12. Current Trends status

### Script reliability

- Trends remains legal TMDB metadata only; no torrent scraping, magnets, hashes, seeds, leechers, torrent links, or download links.
- One failing category/source/page does not abort all output. Partial successful data can still be written; if all categories fail, the previous valid file is preserved.
- Trailer cache: `/tmp/cloudbox-trends-trailer-cache.json`.
- Cache key: media type plus TMDB ID. TTL: 7 days. Cache writes are atomic. Temporary lookup failures are not cached as successful results.

### iOS and web

- Item-level tolerant decoding skips malformed items; required fields include usable title and media type.
- Trailer URLs must be HTTPS with a valid host.
- Trends UI supports Dynamic Type, accessible card summaries, explicit trailer-button labels, and four-section ordering.
- iOS calls the backend only; no TMDB key is in iOS. Trailer opens in an in-app `SFSafariViewController` sheet.
- Web Trends uses `/api/trends`.

### Production cron verification

- Cron file: `/etc/cron.d/cloudbox-trends`.
- Shell: `/bin/bash`.
- Schedule: `@reboot` after approximately 90 seconds and `0 */2 * * *` every 2 hours.
- Timeout: 300 seconds.
- Command changes into `<APP_DIR>`, sources `<TMDB_ENV_FILE>`, then runs `/usr/bin/python3 scripts/fetch_trends.py`.
- Logs append to `/tmp/cloudbox-trends.log`.

Verified live script: `<APP_DIR>/scripts/fetch_trends.py`; backup: `scripts/fetch_trends.py.before-audit-fixes`.

- Script compiled successfully.
- Exact sourced production command exited 0 with no `TMDB_API_KEY is not set` errors.
- `/tmp/trends.json` received a fresh modification time and passed JSON validation.
- Counts were 15 each for `global_movies`, `global_series`, `india_movies`, and `india_series`.
- Trailer cache was created.
- Caveat: the fallback parser was not independently verified during an unsourced test. Production verification relies on Bash sourcing the environment file first.

## 13. Branch and build history (to August 2026)

Branches at that time:

- `feature/direct-downloads` contains the secure Direct Downloads backend, web UI, permanent cache-busting changes, and Direct Cloud resolver. It is pushed to GitHub and is not documented as merged into `main`.
- Direct Downloads commits:
  - `547ecad` — `feat: add secure direct download backend`.
  - `d3e9847` — `feat: add direct downloads to web downloader`.
  - `b33082a` — `fix: bust Direct Downloads web cache`.
  - `752291e` — `feat: resolve Direct Cloud download links`.
  - `4a828f8` — `fix: normalize release-site prefixes for TMDB`.
  - `6e07f81` — `fix: confirm Direct Download removal`.
  - `e54b5fb` — `fix: bust cache for Direct Remove confirmation`.
  - `8184189` — `fix: safely delete completed Direct Downloads`.
- `fix/cloudbox-audit-reliability` remains the consolidated backend/iOS reliability branch.
- Main audit commit: `17fe898`.
- Later iOS archive compatibility commit exists on the same branch; its hash is not recorded here.
- Branch is pushed and tracks `origin/fix/cloudbox-audit-reliability`.
- Working tree was clean after the main push.
- `ui/cloudbox-responsive-redesign` contains the earlier production-deployed Web Downloader redesign. Confirmed pushed commits include `8316905` and `3764b05`; later Phase 5, Phase 6, toast-polish, and cache-busting commits exist on the same branch without hashes recorded here.
- The Home poster-artwork investigation and fixes were completed on `ui/cloudbox-responsive-redesign`, which is pushed to GitHub. Relevant earlier commits include:
  - `6810443` — artwork URL added to the Home reconciliation signature.
  - `0b64067` — temporary Home artwork diagnostics.
  - `4edb511` — temporary in-app artwork log viewer.
  - `d2c3f48` — earlier bare-episode poster metadata lookup fix, manually deployed and production-verified on Oracle.
  - `4eca932` — Preserve official Home artwork during refresh.
  - `a28c6a4` — Fix Home artwork diagnostic compile error.
  - `abe4277` — Add temporary Home artwork forced test.
  - `aae841a` — Remove temporary Home artwork forced test.
- The device-verified August IPA was built from `aae841a` on `ui/cloudbox-responsive-redesign`. This branch is not documented as merged into `main`.
- App Refresh / sideload expiry status was committed as `e925c55` (`feat: add Home app refresh expiry status`) on `ui/cloudbox-responsive-redesign` and pushed to GitHub.
- The final reconciliation fix was iOS-only and required no Oracle/backend update. Backend commit `d2c3f48` remains separately deployed and valid.
- Oracle deploys are manual because the Oracle directory is not a Git repository.
- IPA workflow is manual-only.
- The consolidated audit IPA history remains on `fix/cloudbox-audit-reliability`; the final verified Home-poster IPA was built from `aae841a` on `ui/cloudbox-responsive-redesign`.
- Do not use `feature/series-progress-fix-current-ui`, `feature/subtitle-gesture-controls`, or `feature/video-thumbnails-v2` for current builds. They may remain historical milestones.
- None of these current branches is documented as merged into `main`; do not claim a merge unless it is later verified.

## 14. Historical and superseded experiments

- AWS is historical stopped backup; Oracle is current production.
- Earlier feature branches and chronological checkpoints are historical, not current build instructions.
- The subtitle drag/resize experiment was removed because the tested subtitle was native VLC embedded content rendered inside the VLC drawable. SwiftUI gesture changes could not affect it. Native embedded subtitles still cannot be moved or resized through SwiftUI; sidecar subtitle behavior remains the supported app-rendered path.
- Keep root-cause lessons from older checkpoints, but do not describe removed subtitle gestures as current functionality.

## 15. Status after the July and August 2026 rollouts

- Oracle backend, web frontend, and Trends script are deployed and production-verified.
- The secure Direct Downloads backend is deployed and production-verified. Generic HTTPS public-file downloads, small public Google Drive downloads, and the large Google Drive virus-warning flow work.
- The Direct Cloud resolver is deployed and production-verified with a completed 2.52 GB download.
- The web `Magnet | Direct Link` interface and permanent Direct Downloads web cache-bust are deployed and browser-verified. Existing qBittorrent Downloader behavior remains operational.
- The Direct Remove confirmation UI and `direct-remove-confirm-20260817` web cache bust are deployed and production-served on port 8090. Active Direct Cancel and existing torrent/Completed Files confirmation behavior remain unchanged.
- The ownership-safe Direct physical-delete backend is deployed, checksum-matched, compilation-checked, service-restarted, and backend-health verified. Legacy pre-fix orphans were removed separately through the safe Completed Files endpoint and verified absent.
- A fresh Direct Download created after `8184189` has not yet completed the full production runtime check of download → completed → Remove → physical file absent; do not describe that path as end-to-end production-verified yet.
- Backend storage separation is deployed and production-verified.
- The consolidated IPA from `fix/cloudbox-audit-reliability` built successfully, was installed, and is working.
- The latest Home foreground reconnect fix is built, installed, and iPhone-verified.
- The August 2026 long-duration Home official-poster regression is fixed in iOS and device-verified, including after more than six hours of inactivity/background time.
- App Refresh / sideload expiry status is committed and pushed in `e925c55`, and included in later IPA builds; no Oracle/backend/web deployment is required.
- Backend, Downloader, Home, Videos, folders, Player, Network, Trends, Markdown Converter, qBittorrent WebView, Files WebView, TMDB artwork, subtitles, AVPlayer/VLC progress, and reconnect infrastructure are operational.
- Everything remains private through Tailscale.
- 10GB is guidance only; legal-files-only, Tailscale-private, and quick-delete rules remain mandatory.
- Remaining work consists of edge-case runtime checks, lower-priority cleanup, and optional enrichment—not blockers for the current rollout.

## 16. Follow-ups from the July and August 2026 rollouts

A8 holds the current list of limitations and open checks. The optional features below are not approved work.

### Home artwork diagnostic cleanup

- Low priority only: later remove `[HomeArtworkDiag]` logging and the in-app artwork diagnostic viewer if they are no longer useful.
- Diagnostic cleanup is not a blocker and does not reopen the device-verified fixed poster issue.
- Any cleanup must preserve `homeKnownOfficialArtworkV1`, foreground artwork restoration, the persistent official-artwork disk cache, fresh-over-remembered official-artwork precedence, generated-thumbnail fallback, cache-first launch, generation guards, forced reconnect refresh, 12-second Home polling, offline cached data, navigation, card layout, and Continue Watching behavior.

### Runtime/configuration checks

- Create a fresh Direct Download after `8184189` and verify the complete production path: download → completed → Remove → exact physical media absent. This is the remaining runtime verification for ownership-safe Direct deletion.
- On the next genuine active or paused-incomplete download, confirm the loose media file remains unmoved until qBittorrent reports full torrent and file completion plus a safe terminal state (`pausedUP` or `stoppedUP`). This is runtime verification, not an implementation blocker.
- Test VLC phone calls and audio interruptions.
- Test real VLC network stalls and `.stopped` versus `.failed` reporting.
- Review actual trusted Tailscale device IPs before considering any qBittorrent login bypass; never whitelist the entire CGNAT range.

### Lower-priority code cleanup

- Production browser verification of Web delete-modal keyboard/focus accessibility.
- Remaining player text cleanup.

### Optional features

- Storage warnings or threshold colors.
- Playback speed and sidecar subtitle delay.
- Web pause/resume/select-file controls.
- Finished-watching delete prompt.
- Paste-image OCR.
- Monthly egress budget.
- Videos search, sort, unwatched, and Up Next.

- Verify that Home shows separate CloudBox and Oracle root totals, preserves legacy cached-response loading, and leaves other Home behavior unchanged.

Do not re-add hard 10GB enforcement as an optional feature.
