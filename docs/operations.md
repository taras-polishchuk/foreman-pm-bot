# Operations

## Backup

Postgres data lives in the `foreman-postgres-data` Docker volume. To back up:

```bash
# Full logical backup (single file)
docker compose exec postgres pg_dump -U foreman -d foreman > backup-$(date +%Y%m%d).sql

# Restore
cat backup-20260101.sql | docker compose exec -T postgres psql -U foreman -d foreman
```

Recommended: nightly `pg_dump` cron + off-site copy (rclone, rsync, etc.). Example:

```cron
# /etc/cron.d/foreman-backup
0 3 * * * user cd /home/user/foreman-bot && /usr/bin/docker compose exec -T postgres pg_dump -U foreman -d foreman | gzip > /backup/foreman-$(date +\%Y\%m\%d).sql.gz
```

## Scaling

**Single-instance design** (current): n8n + Postgres + FFmpeg on one VPS. Handles ~100 updates/day comfortably.

**Vertical scaling**: bump VPS to 4 vCPU / 8GB when:
- Updates/day > 500
- OpenAI API latency starts showing on Whisper (rare)

**Horizontal scaling** (future, not implemented):
- Split n8n into 2 instances behind a queue (Redis/BullMQ)
- Postgres stays single (or move to managed RDS)
- FFmpeg sidecar can stay single (called rarely)

## Logs

```bash
# All services
docker compose logs -f --tail=100

# Just n8n
docker compose logs -f n8n

# Postgres query log (for slow queries)
docker compose exec postgres psql -U foreman -d foreman -c \
  "SELECT pid, query, state, age(clock_timestamp(), query_start) FROM pg_stat_activity WHERE state != 'idle' ORDER BY query_start;"
```

## Version upgrades

```bash
# Pull new images
docker compose pull

# n8n supports rolling restarts
docker compose up -d

# Postgres: backup first, then upgrade
docker compose exec postgres pg_dumpall -U foreman > pre-upgrade-$(date +%Y%m%d).sql
# Edit docker-compose.yml image tag (e.g., postgres:16-alpine → postgres:17-alpine)
docker compose up -d postgres
```

## Disk cleanup

The FFmpeg temp volume can theoretically grow if cleanup fails. Defensive cleanup:

```bash
# Manual cleanup
docker compose exec ffmpeg sh -c 'find /work -mmin +60 -type f -delete'

# Schedule as cron (host)
0 * * * * user cd /home/user/foreman-bot && /usr/bin/docker compose exec -T ffmpeg sh -c 'find /work -mmin +60 -type f -delete'
```

