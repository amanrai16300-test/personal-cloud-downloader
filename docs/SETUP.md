# Setup

For legal files only, on a private machine. Production runs on Oracle Cloud; its deployment procedure is in [PROJECT_CONTEXT.md](PROJECT_CONTEXT.md), section A5. `AWS_EC2_FREE_TIER_SETUP.md` is historical.

## Run the backend locally

This needs Python 3 and no access to the production server. Run these commands in `backend/`:

```bash
python3 -m venv .venv
source .venv/bin/activate        # Windows PowerShell: .venv\Scripts\Activate.ps1
pip install -r requirements.txt
cp .env.example .env
```

Edit `.env` before the first start:

- Point `DOWNLOAD_COMPLETE_DIR` and `DOWNLOAD_INCOMPLETE_DIR` at empty test folders. The backend can move files inside the completed folder.
- Set `QB_URL`, `QB_USERNAME` and `QB_PASSWORD` for a test qBittorrent, or leave them pointing at nothing. Never use the production qBittorrent: the backend pauses completed torrents.

`.env` is ignored by Git. Never commit it.

```bash
uvicorn main:app --host 127.0.0.1 --port 8000
```

`http://127.0.0.1:8000/api/health` returns `{"status":"ok"}`, and `http://127.0.0.1:8000/docs` lists every endpoint. Without qBittorrent, the torrent endpoints return errors and the rest still starts.

## Settings

| Variable | Purpose |
| --- | --- |
| `APP_HOST`, `APP_PORT` | Loaded, but not used; pass the address to `uvicorn` |
| `QB_URL`, `QB_USERNAME`, `QB_PASSWORD` | qBittorrent Web API |
| `DOWNLOAD_COMPLETE_DIR`, `DOWNLOAD_INCOMPLETE_DIR` | Storage folders |
| `STREAM_BASE_URL` | Base address of the file links, for example `http://<TAILSCALE_HOST>:8090/files` |
| `MAX_DOWNLOAD_GB` | Loaded, but not enforced anywhere |
| `AUTO_PAUSE_ON_COMPLETE` | Pauses torrents when they finish |
| `DELETE_FILES_ONLY_ON_USER_ACTION` | Loaded, but not used; the code never deletes a finished download by itself |
| `TMDB_API_KEY` | Optional: official posters and Trends |
| `OPENSUBTITLES_API_KEY`, `OPENSUBTITLES_USERNAME`, `OPENSUBTITLES_PASSWORD` | Optional: subtitle search; all three are needed |

Optional programs: `ffmpeg` with `ffprobe` (thumbnails, subtitles) and Tesseract (text from photos).

## Web app

Serve the folder with `python3 -m http.server 8090 -d frontend` from the repository root. The app calls the backend at port 8000 of the host it was opened from.

The backend accepts browser requests only from the production web address, so a locally served page cannot read a local backend. For full local web testing, change the allowed origin in `backend/main.py` in your working copy only, and do not commit that change.

## iPhone app

On a Mac, in `ios/`: run `xcodegen generate`, then `pod install`, then open the generated `.xcworkspace`. Without a Mac, use the GitHub Actions workflows described in PROJECT_CONTEXT, section A5.

## Server

A new server needs Ubuntu, `python3-venv`, `nginx`, `qbittorrent-nox`, `ffmpeg`, `tesseract-ocr`, `ufw` and Tailscale. Apply [SECURITY.md](SECURITY.md) before starting any service.
