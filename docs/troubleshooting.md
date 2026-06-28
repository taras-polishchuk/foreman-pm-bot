# Troubleshooting

## Bot doesn't respond to messages

1. Check n8n webhook listener:
   ```bash
   curl https://bot.your-domain.com/healthz
   # Expected: {"status":"ok"}
   ```

2. Check Telegram webhook is set:
   ```bash
   curl "https://api.telegram.org/bot<TOKEN>/getWebhookInfo"
   # Should show your URL + "last_error_message" if any
   ```

3. Check n8n workflow is active:
   - Visit `https://bot.your-domain.com`
   - Workflows → foreman-ingestion → toggle should be ON

4. Check Postgres credentials in n8n:
   - Settings → Credentials → "Foreman Postgres" → Test Connection

## Bot returns "За обраний період оновлень не було" when updates exist

1. Verify the client is in `Projects.client_telegram_id`:
   ```bash
   docker compose exec postgres psql -U foreman -d foreman -c \
     "SELECT * FROM \"Projects\" WHERE client_telegram_id = <CLIENT_TELEGRAM_ID>;"
   ```

2. Verify Updates exist:
   ```bash
   docker compose exec postgres psql -U foreman -d foreman -c \
     "SELECT u.* FROM \"Updates\" u JOIN \"Projects\" p ON u.project_id = p.id WHERE p.client_telegram_id = <CLIENT_TELEGRAM_ID>;"
   ```

3. Check workflow logs for "PG: Fetch Updates" — confirm the dynamic parameter (`$1 days`) is correctly interpolated.

## Voice messages not being transcribed

1. Verify OpenAI credentials work:
   ```bash
   curl https://api.openai.com/v1/models \
     -H "Authorization: Bearer $OPENAI_API_KEY"
   ```

2. Verify Telegram file download succeeds:
   ```bash
   # Get a voice file_id from a recent message, then:
   curl -s "https://api.telegram.org/bot<TOKEN>/getFile?file_id=<FILE_ID>" | jq
   # Should return file_path
   ```

3. Check n8n execution history for the "OpenAI: Whisper" node — failure usually shows 401 (key invalid) or 413 (file too large).

## Videos fail (regular_video branch)

1. Check FFmpeg sidecar is running:
   ```bash
   docker compose ps ffmpeg
   docker compose logs --tail=20 ffmpeg
   ```

2. Check the video file fits in the temp volume:
   ```bash
   docker compose exec ffmpeg df -h /work
   ```

3. Manually trigger FFmpeg on a downloaded video to isolate:
   ```bash
   docker compose exec ffmpeg ffmpeg -i /work/test.mp4 -vn -ac 1 -ar 16000 -b:a 32k /work/test.mp3
   ```

## Postgres out of disk

```bash
# Check volume usage
docker system df -v | grep foreman

# Vacuum (reclaim dead tuple space)
docker compose exec postgres psql -U foreman -d foreman -c "VACUUM FULL;"

# If truly full: extend VPS disk or migrate to managed Postgres (RDS, Neon)
```

## Caddy certificate renewal fails

Caddy auto-renews Let's Encrypt certs. If renewal fails:

```bash
# Check Caddy logs
docker compose logs caddy

# Manual renewal (forces)
docker compose exec caddy caddy reload --config /etc/caddy/Caddyfile --force
```

## n8n UI returns 502

```bash
# n8n healthcheck failing?
docker compose ps n8n
docker compose logs --tail=50 n8n

# Restart
docker compose restart n8n

# If persistent: check Postgres health (n8n won't start without DB)
docker compose ps postgres
```

