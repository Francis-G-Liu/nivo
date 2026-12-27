# Nivo Feed & Connector Server (Windows Docker)

Self-hosted backend for Nivo's **500/25 Feed buffer** (Simplified Chinese authoring with hero images and learned reading style), **Senses-driven autonomous interest & style learning**, **server-hosted MCP connectors** (with autonomous read-only patrol and one-time iPhone write approvals), **Main Chat proactive message queue (SSE + pull/ACK)**, and **Bark lock-screen push notifications** (no Apple Developer account required).

## One-Line Automated Install (Hosted on GitHub)

**Windows PowerShell** (no `git` or `openssl` required; preserves existing `.env` and `data/` on re-run):
```powershell
irm https://raw.githubusercontent.com/Francis-G-Liu/nivo/dev/0.5.3-web-search/deploy/feed-docker/install.ps1 | iex
```

**Linux / WSL2 / macOS / Git Bash (`wget` or `curl`)**:
```sh
wget -qO- https://raw.githubusercontent.com/Francis-G-Liu/nivo/dev/0.5.3-web-search/deploy/feed-docker/install.sh | bash
```
Or with `curl`:
```sh
curl -fsSL https://raw.githubusercontent.com/Francis-G-Liu/nivo/dev/0.5.3-web-search/deploy/feed-docker/install.sh | bash
```

Both installers automatically generate random `NIVO_API_TOKEN` and `NIVO_ENCRYPTION_KEY`, prompt for your LLM/proxy/Bark settings (or accept env vars with `NIVO_NONINTERACTIVE=1`), start Docker Compose, wait for `/health`, and print the URL + Token to paste into **Nivo › Settings › Cloud Server**.

## Quick Start (Manual — Windows + Docker Desktop)

1. Copy `.env.example` to `.env` and fill in:
   - `NIVO_API_TOKEN` (any long random string)
   - `NIVO_ENCRYPTION_KEY` (64 hex chars / 32 bytes for AES-256-GCM encryption at rest)
   - `LLM_BASE_URL`, `LLM_API_KEY`, `LLM_MODEL` (any OpenAI-compatible provider, or local Ollama/LM Studio)
   - Optional `HTTP_PROXY` / `HTTPS_PROXY` if your Windows PC uses a proxy (`http://host.docker.internal:<port>`)
2. Start the stack:
   ```powershell
   cd deploy\feed-docker
   docker compose up -d --build
   ```
3. Verify:
   ```powershell
   curl http://127.0.0.1:8787/health
   ```
4. Connect your iPhone Nivo app under **Settings › Cloud Server**:
   - **Same Wi-Fi**: `http://<WINDOWS_LAN_IP>:8787` (works directly because Nivo enables `NSAllowsLocalNetworking`)
   - **Outside LAN (recommended)**: install **Tailscale** on Windows + iPhone (or run `docker compose --profile tunnel up -d` with a Cloudflare Tunnel token) and use the HTTPS URL.
   - Enter the same `NIVO_API_TOKEN`.
5. Optional Lock-Screen Push via **Bark** (free, no Apple Developer cert needed):
   - Install **Bark** on iPhone, add your self-hosted server `http://<WINDOWS_LAN_IP>:8085` (or Tailscale/Tunnel HTTPS URL).
   - Copy the device key into `BARK_DEVICE_KEY` in `.env` and restart `nivo-feed-server`.
   - Tapping a notification opens `nivo://chat?session=main&msg=<id>` directly in Main Chat.
   - Set `BARK_MINIMAL_PRIVACY=true` if you prefer generic lock-screen banners ("Nivo has a new alert") without message text traversing APNs.

## Windows Docker Tips

- Set Windows Power Plan to **Never Sleep** (screen off is fine) and enable Docker Desktop **Start when you sign in**.
- Cap WSL2 memory in `%USERPROFILE%\.wslconfig`:
  ```ini
  [wsl2]
  memory=4GB
  processors=2
  ```
- Connectors live solely on this server to avoid OAuth refresh-token collisions across devices. Configure connectors via `POST /connectors` with `Authorization: Bearer <NIVO_API_TOKEN>`.

## Run Server Tests Locally

```sh
cd deploy/feed-docker/server
npm test
```
