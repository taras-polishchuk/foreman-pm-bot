# Architecture — Foreman PM Bot

## Why n8n, not a custom Node/Express app?

The brief specified n8n. Beyond that constraint, n8n fits because:

1. **Visual workflow = auditability.** Foreman can ask "what does the bot do with my videos?" and a recruiter can see the answer at a glance. Custom code requires reading TypeScript.
2. **Zero-storage enforcement is structural.** The bot cannot persist files because there's no Postgres column for file bytes — only `telegram_file_id`. Code review of a custom app would have to catch every accidental `fs.writeFile`.
3. **n8n webhook + Telegram getFile API handles the 25MB limit for free.** Custom code would need streaming downloads, retry logic, disk quotas — all of which n8n + the FFmpeg sidecar encapsulate.
4. **Multi-LLM swap is one credential change.** If GPT-4o-mini gets expensive or unavailable, swap to Anthropic Claude Haiku in one workflow node.

## Why a separate FFmpeg sidecar, not baked into n8n?

n8nio/n8n is based on Node Alpine. Baked-in FFmpeg would require:

- Custom Dockerfile
- Maintenance burden on every n8n version bump
- Larger image (Alpine FFmpeg binaries are ~30MB)

A separate `jrottenberg/ffmpeg:7.1-alpine` sidecar:

- Stays on jrottenberg's official multi-arch image (auto-updates)
- Shared FFmpeg across future workflows
- n8n stays as upstream
- `docker exec foreman-ffmpeg ffmpeg -i ...` is the call pattern

## Why `telegram_file_id` instead of local URLs?

Telegram's file_id system lets you re-deliver the SAME media to anyone with just the ID — no need to keep a copy on the bot's server. This means:

- **Zero storage cost** (no VPS disk used for media)
- **Zero bandwidth cost** (Telegram serves the media directly)
- **Zero CDN complexity** (Telegram handles global delivery)
- **Zero GDPR concerns** (data stays on Telegram, subject to their retention)

The tradeoff: if the original message is deleted from Telegram, the bot loses access. For project logs spanning weeks/months, this is acceptable (foreman rarely deletes original messages).

## Why OPEN projects table (not closed-by-default)?

The brief specifies one client per project. We allow multiple projects in `Projects` (multiple sites per foreman), but only one active (`closed_at IS NULL`) per foreman at a time. This matches reality: a foreman manages one current job, but the system can archive past jobs.

## Why `summary_text` is filled on-demand (not at ingestion)?

AI summarization is expensive (Whisper + GPT-4o-mini per report). If we summarized at ingestion:

- Foreman's silent voice → photo chain would burn tokens for nothing
- Client never asked → wasted summary

Filling on-demand (in Workflow 2) means:

- Cost is incurred only when a client asks
- Same summary text can be cached if multiple clients ask for the same period (future optimization)
- Foreman has zero impact on AI cost

## Why `message_type` as TEXT (not ENUM)?

Postgres ENUMs are a pain to evolve (you have to `ALTER TYPE` migrations for every new value). If foreman starts sending new media types (e.g., animations, video stickers), adding `message_type = 'sticker'` is a trivial TEXT update + CHECK constraint refresh.

This is a deliberate trade: lose compile-time type safety, gain schema flexibility.

## Database schema rationale

- **CASCADE on Updates → Media**: deleting an update cleans up its media row. Avoids orphans.
- **No UPDATE on Updates**: `summary_text` is the only mutable field, and it only ever gets filled in (never reset). All other fields are write-once at insertion.
- **Index on `(project_id, timestamp DESC)`**: matches the client reporting query exactly (`WHERE project_id = $1 AND timestamp >= $2 ORDER BY timestamp DESC`).
- **`v_updates_with_media` view**: pre-joins the three tables for the media-forwarding query in Workflow 2 (one SELECT instead of JOIN in the workflow node).
- **No ORM, raw SQL in n8n**: keeps the workflow JSON readable. Drizzle/Prisma would add a dependency layer without runtime benefit (n8n's postgres node is already parameterized).

## Security posture

- **Telegram bot tokens**: in `.env` (gitignored), passed to n8n as env vars, never logged.
- **OpenAI keys**: same.
- **Postgres password**: same.
- **HTTPS only**: Caddy enforces HSTS via Let's Encrypt.
- **Foreman-only write path**: Workflow 1 checks `role = 'foreman'` from DB before ingesting. Client messages bypass Workflow 1 entirely (different webhook path).
- **Client only sees their project**: `Projects.client_telegram_id = X` enforces multi-tenant isolation at SQL level. No URL parameter tricks can leak data.

## Failure modes handled

| Failure | Behavior |
|---|---|
| OpenAI Whisper returns error | n8n marks execution as failed; foreman sees nothing. Manual retry possible from n8n UI. |
| Telegram webhook times out (>10s) | Telegram retries up to 3 times. n8n execution is async. |
| Video file > 100MB (Telegram limit) | Telegram blocks the upload; n8n never sees it. |
| Postgres unreachable | n8n healthcheck fails; Caddy 502s the webhook; Telegram retries. |
| FFmpeg crashes mid-extraction | Cleanup node (rm -f) still runs because Execute Command is fire-and-forget. No leftover files. |
| Foreman sends 1000 messages in a minute | All are processed serially. n8n queue handles this. No data loss. |

