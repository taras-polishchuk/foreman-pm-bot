# Foreman PM Bot

Production-ready Telegram bot that turns a construction foreman's daily messages (text, voice, photos, round videos, regular videos) into structured project logs with on-demand AI summaries for clients.

Built on **n8n + PostgreSQL + OpenAI + FFmpeg**, deployed via **Docker Compose**.

---

## What it does

### Foreman flow (writes)
Foreman sends any message to the bot. Bot handles each type:
- **Text** → saves as-is
- **Voice** → transcribes via OpenAI Whisper → saves text
- **Photo** → GPT-4o-mini Vision extracts a brief construction caption → saves
- **Video Note** (round video) → FFmpeg extracts audio → Whisper → saves
- **Regular Video** → FFmpeg extracts compressed audio → Whisper → saves + temp file deleted

Only the Telegram `file_id` is stored in PostgreSQL. **No media bytes touch the VPS disk long-term.**

### Client flow (reads)
Client sends `/start` to the bot. Bot presents a menu of timeframes + actions:

| Button | Action |
|---|---|
| 📊 Отримати звіт (сьогодні / 3 дні / тиждень) | Fetches raw logs → GPT-4o-mini generates a structured Ukrainian summary |
| 📷 Медіа (сьогодні / 3 дні / тиждень) | Forwards original photos/videos/voices using only Telegram `file_id`s (no re-upload from VPS) |

Client only sees their own project. Multi-tenant isolation enforced at SQL level.

---

## Architecture

```
┌──────────┐ HTTPS    ┌────────────┐
│ Telegram │ ──────► │   Caddy    │ :443 → :80 → n8n:5678
└──────────┘          └────────────┘
                            │
                            ▼
                    ┌───────────────┐    SQL    ┌──────────────┐
                    │     n8n       │ ────────► │  PostgreSQL  │
                    │ (workflows/   │           │   (Users,    │
                    │  *.json)      │           │   Projects,  │
                    │               │           │   Updates,   │
                    │               │           │   Media)     │
                    │               │           └──────────────┘
                    │               │  docker exec
                    │               ├────────► ┌──────────────┐
                    │               │           │   FFmpeg     │
                    │               │           │   (audio     │
                    │               │           │    extract)  │
                    │               │  HTTPS    └──────────────┘
                    │               ├────────► ┌──────────────┐
                    │               │           │   OpenAI     │
                    │               │           │  (Whisper +  │
                    │               │           │  GPT-4o-mini)│
                    │               │           └──────────────┘
                    └───────────────┘
```

---

## Quick start (VPS deploy)

### Prerequisites
- VPS with Docker + Docker Compose installed (Ubuntu 24.04 recommended)
- Domain pointing to VPS IP (for HTTPS via Let's Encrypt)
- Telegram Bot Token (create via @BotFather)
- OpenAI API key

### One-time setup

```bash
# 1. SSH to VPS
ssh user@your-vps

# 2. Install Docker + compose (Ubuntu 24.04)
curl -fsSL https://get.docker.com | sh
sudo usermod -aG docker $USER  # log out + back in

# 3. Copy project files
scp -r .env.example docker-compose.yml Caddyfile sql/ workflows/ user@your-vps:foreman-bot/
ssh user@your-vps "cd foreman-bot && cp .env.example .env && chmod 600 .env"

# 4. Edit .env (set real passwords, tokens, domain)
ssh user@your-vps
nano .env
# Required changes:
#   POSTGRES_PASSWORD=<openssl rand -base64 24>
#   N8N_WEBHOOK_URL=https://bot.your-domain.com
#   TELEGRAM_BOT_TOKEN=<from @BotFather>
#   FOREMAN_TELEGRAM_ID=<numeric ID from @userinfobot>
#   OPENAI_API_KEY=sk-...

# 5. Edit Caddyfile (set real domain)
nano Caddyfile
# Replace CHANGE_ME.example.com with your domain

# 6. Start the stack
docker compose up -d

# 7. Wait ~60s for n8n first boot
docker compose logs -f n8n  # watch for "Editor is now accessible"

# 8. Open n8n UI
# Visit https://bot.your-domain.com
# Complete the owner setup wizard (email + password)

# 9. Create Postgres credentials in n8n
#   n8n UI → Credentials → New → Postgres
#     Host: postgres (internal Docker DNS)
#     Port: 5432
#     Database: foreman
#     User: foreman
#     Password: <POSTGRES_PASSWORD from .env>
#   Save → note the credential ID (used below)

# 10. Create OpenAI credentials in n8n
#   n8n UI → Credentials → New → OpenAI
#     API Key: <OPENAI_API_KEY from .env>
#   Save → note the credential ID

# 11. Import workflows
#   n8n UI → Workflows → Import from File
#     → workflows/foreman-ingestion.json
#     → workflows/foreman-reporting.json
#   After each import:
#     Open the workflow, replace all "PG_CREDS_ID" and "OPENAI_CREDS_ID"
#     placeholders with the real credential IDs from steps 9 and 10.

# 12. Activate both workflows

# 13. Set Telegram webhook
curl "https://api.telegram.org/bot<TELEGRAM_BOT_TOKEN>/setWebhook?url=https://bot.your-domain.com/webhook/telegram"
curl "https://api.telegram.org/bot<TELEGRAM_BOT_TOKEN>/setWebhook?url=https://bot.your-domain.com/webhook/telegram-callback"

# 14. Bootstrap Users table
docker compose exec postgres psql -U foreman -d foreman -c \
  "UPDATE \"Users\" SET telegram_id = <YOUR_TELEGRAM_ID>, username = 'foreman_real' WHERE role = 'foreman';"
docker compose exec postgres psql -U foreman -d foreman -c \
  "UPDATE \"Users\" SET telegram_id = <CLIENT_TELEGRAM_ID>, username = 'client_real' WHERE role = 'client';"

# 15. Create first Project
docker compose exec postgres psql -U foreman -d foreman -c \
  "INSERT INTO \"Projects\" (name, client_telegram_id) VALUES ('Kyiv Renovation', <CLIENT_TELEGRAM_ID>);"

# 16. Test
# - Foreman sends /start → bot shows nothing (only clients get menu)
# - Foreman sends a text → bot saves silently (200 OK to Telegram)
# - Client sends /start → bot shows menu
# - Client clicks "Отримати звіт (сьогодні)" → bot fetches logs, sends summary
```

### Verify storage policy

```bash
# Should be EMPTY (or near-empty) after each video processing — proves temp files are cleaned
docker compose exec ffmpeg ls -la /work/
# Expected: no leftover .mp4 or .mp3 files

# Should only show schema + Users (placeholder) + Projects
docker compose exec postgres psql -U foreman -d foreman -c \
  "SELECT 'projects' AS t, COUNT(*) FROM \"Projects\" UNION ALL
   SELECT 'updates', COUNT(*) FROM \"Updates\" UNION ALL
   SELECT 'media', COUNT(*) FROM \"Media\";"
```

---

## File layout

```
foreman-pm-bot/
├── README.md                         # This file
├── docker-compose.yml                 # Postgres + n8n + FFmpeg + Caddy
├── Caddyfile                          # Reverse proxy + auto-HTTPS
├── .env.example                       # Template; copy to .env
├── .gitignore                         # Excludes .env, data/, etc.
├── sql/
│   └── init.sql                        # Schema (auto-runs on first PG boot)
├── workflows/
│   ├── foreman-ingestion.json          # Workflow 1: Foreman → DB
│   └── foreman-reporting.json          # Workflow 2: Client → AI summary + media
├── docs/
│   ├── architecture.md                 # Design rationale
│   ├── operations.md                   # Backup, restore, scaling
│   └── troubleshooting.md              # Common issues + fixes
└── examples/
    ├── sample-update.txt                # Example text update
    └── curl-setwebhook.sh               # Helper to set/clear webhooks
```

---

## Required env vars (Taras must provide)

See `.env.example`. All values must be filled before first run.

| Variable | Where to get | Required |
|---|---|---|
| `POSTGRES_PASSWORD` | `openssl rand -base64 24` | YES |
| `N8N_WEBHOOK_URL` | Your domain + https, e.g. `https://bot.example.com` | YES |
| `TELEGRAM_BOT_TOKEN` | @BotFather on Telegram → `/newbot` | YES |
| `FOREMAN_TELEGRAM_ID` | @userinfobot on Telegram | YES |
| `OPENAI_API_KEY` | https://platform.openai.com/api-keys | YES |

Estimated Taras effort to gather these: **~15 min** (5 min for Telegram + 2 min for OpenAI + 5 min for VPS + 3 min for password).

**Розблокує автономної роботи Hermes:** ~2 hours (deploy automation, smoke tests, webhook verification, monitoring setup).

---

## What this sprint does NOT do (deferred)

- Auth for n8n UI beyond owner account (no SSO; only the foreman should have VPS access)
- Multi-foreman support (schema allows multiple foremen in `Users`; workflows assume one)
- Media retention policy (Telegram file_ids are forever-valid per Telegram docs, so no expiration needed)
- Backups (Postgres data is in a Docker volume — see `docs/operations.md` for backup cron)
- Horizontal scaling (single-instance n8n; Postgres persists in volume)
- Web dashboard for foreman (intentionally Telegram-only per the brief)
- Audio files in Workflow 2 (clients only get summary or original media; no AI transcription re-run)

---

## Cost estimate (monthly, active construction site)

- **OpenAI**: ~$1-3 (Whisper $0.006/min × ~30 voice updates/month + GPT-4o-mini $0.15/Mtok × ~10K tokens)
- **VPS**: $5-10/mo (Hetzner CX22 or DO droplet — 2 vCPU / 4GB / 50GB)
- **Domain**: $10-12/yr (any registrar)
- **Telegram**: $0

Total: **~$6-13/mo for active site**