# Security

CloudBox is private. **Tailscale is the access control:** the backend has no login or API key of its own, so anyone who can reach its port can use it.

## Rules

- Keep qBittorrent (`8080`), FastAPI (`8000`) and the Nginx file server (`8090`) reachable through Tailscale only. Do not add them to public cloud security lists.
- Never whitelist the whole Tailscale range `100.64.0.0/10`, and do not bypass the qBittorrent login.
- Use a strong qBittorrent password.
- Keep `.env` files, keys, tokens and passwords out of Git, logs, chats and documents.
- Give each device its own SSH key and Tailscale login. Remove the access of a lost device.
- Legal files only.

## Firewall

```bash
sudo ufw allow OpenSSH
sudo ufw allow in on tailscale0 to any port 8080 proto tcp
sudo ufw allow in on tailscale0 to any port 8000 proto tcp
sudo ufw allow in on tailscale0 to any port 8090 proto tcp
sudo ufw enable
```

Restrict public SSH to your own address, or allow SSH through Tailscale only.

## Public repository

This repository is public. Documents use placeholders for the server address, SSH login and server paths; see [CONTINUATION.md](../CONTINUATION.md), section 8. Application code, scripts and older Git history still contain some of these details. None of them grants access without Tailscale and valid credentials.
