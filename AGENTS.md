# CloudBox: instructions for AI agents and contributors

This is the only full set of rules in this repository. Tool-specific files (`CLAUDE.md`, `GEMINI.md`, `.cursorrules`, `.windsurfrules`, `.kiro/steering/`) point here. Change rules here, not there.

New to the project? Read [CONTINUATION.md](CONTINUATION.md) first, then this file, then Part A of [docs/PROJECT_CONTEXT.md](docs/PROJECT_CONTEXT.md).

## Approval

- Commits, pushes, builds, deployments, service restarts and server changes each need the owner's explicit approval at the time. An earlier approval does not carry over.
- Do the task that was asked, and nothing beside it. Ask before widening the scope.
- After the start-up documents, begin with the file most related to the task. Stop and ask before reading further project files, unless the owner has already approved them.
- Never rewrite Git history, force-push, or change repository visibility or settings.

## Debugging and changes

- Evidence first. Find and show the root cause before proposing a fix. Say what is verified, what is assumed and what is unknown.
- Make the smallest change that fixes the cause. No unrelated refactoring, renaming or formatting.
- Prefer narrow rules to broad ones. Never guess when matching files or posters: a missing poster is better than a wrong one.
- Check that existing behaviour still works, and report failures and skipped checks plainly.
- "Compiles", "tested", "deployed" and "confirmed on the iPhone" are different claims. Use the right one.

## Protected

- The Player (`PlayerView.swift`, `VLCPlayerView.swift` and subtitle handling) stays untouched unless the owner explicitly asks.
- Approved design: Cinematic Home, the Edge tab bar, and Signature for the folder view only. Other screens stay as they are until the owner approves a change to that screen. Show a preview before building a new design.
- Working functionality stays. The web downloader remains available alongside the iPhone app.
- Items listed as future plans are not approved work.

## Safety rules

- Legal files only.
- Private through Tailscale only. Never expose the backend, qBittorrent or file ports publicly, and never whitelist the whole Tailscale range `100.64.0.0/10`.
- Keep downloads under 10GB, as a guideline. The software does not enforce it. Do not add enforcement without approval.
- Delete completed files soon after use. Deletion is always the user's action; completion never deletes a file.

## Credentials and private details

- Never read out, print, log, copy or commit credentials, private keys, tokens or `.env` files.
- This repository is public. Do not write server addresses, SSH usernames, key names or server paths in documents or commit messages. Use the placeholders in CONTINUATION.md, section 8.
- Do not include personal details about anyone.

## Production cautions

- `GET /api/completed-files` is not read-only: it can move loose videos into folders and clean up subtitles. `GET /api/torrents` can pause completed torrents. Do not use them as harmless probes; use `GET /api/health`.
- The server directory is not a Git repository. Never run `git pull` there. Follow the procedure in PROJECT_CONTEXT, section A5.

## Optional tool: code-review-graph

If the `code-review-graph` MCP tools are available in your environment, use them before searching or reading files: they are faster and show callers, dependents and test coverage. If they are not available, use normal search; nothing in this project depends on them. The rule about asking before reading further files still applies.

| Tool | Use when |
|------|----------|
| `detect_changes` | Reviewing code changes — gives risk-scored analysis |
| `get_review_context` | Need source snippets for review — token-efficient |
| `get_impact_radius` | Understanding blast radius of a change |
| `get_affected_flows` | Finding which execution paths are impacted |
| `query_graph` | Tracing callers, callees, imports, tests, dependencies |
| `semantic_search_nodes` | Finding functions/classes by name or keyword |
| `get_architecture_overview` | Understanding high-level codebase structure |
| `refactor_tool` | Planning renames, finding dead code |

The graph updates itself through hooks where the tool is installed. Use `query_graph` with `callers_of`, `callees_of`, `imports_of` or `tests_for` to trace relationships.
