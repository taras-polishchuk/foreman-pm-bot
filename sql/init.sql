-- init.sql — Foreman PM Bot database schema
--
-- Auto-runs on first PostgreSQL container boot via /docker-entrypoint-initdb.d/
-- Idempotent: uses IF NOT EXISTS on all tables + indexes so a partial
-- init from a previous run doesn't fail.
--
-- Design notes:
-- - All identifiers stored as plain types (BIGSERIAL / TEXT) — no UUID
--   extension dependency, keeps VPS image minimal
-- - Every timestamp is TIMESTAMPTZ (UTC) so reports work across DST
-- - telegram_id is BIGINT (Telegram IDs fit comfortably; UNIQUE prevents
--   duplicate users from same Telegram account)
-- - ON DELETE CASCADE on Updates → Media, Projects → Updates — keeps
--   referential integrity if a project or update is removed
-- - Indexes on (project_id, timestamp DESC) for fast client report
--   queries on time-bounded windows

BEGIN;

-- ────────────────────────────────────────────────────────────────
-- Users: telegram accounts known to the bot
-- ────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS Users (
    id              BIGSERIAL PRIMARY KEY,
    telegram_id     BIGINT       NOT NULL UNIQUE,
    username        TEXT,
    role            TEXT        NOT NULL CHECK (role IN ('foreman', 'client')),
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    last_seen_at    TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_users_role ON Users(role);

-- ────────────────────────────────────────────────────────────────
-- Projects: a building site / job. Each project belongs to one client.
-- ────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS Projects (
    id                   BIGSERIAL PRIMARY KEY,
    name                 TEXT        NOT NULL,
    client_telegram_id    BIGINT      NOT NULL REFERENCES Users(telegram_id) ON DELETE RESTRICT,
    created_at           TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    closed_at            TIMESTAMPTZ,  -- NULL = active project
    notes                TEXT
);

CREATE INDEX IF NOT EXISTS idx_projects_client ON Projects(client_telegram_id);
CREATE INDEX IF NOT EXISTS idx_projects_active ON Projects(closed_at) WHERE closed_at IS NULL;

-- ────────────────────────────────────────────────────────────────
-- Updates: one row per foreman message (text/voice/photo/video)
-- raw_text holds the transcription / image description
-- summary_text is filled LAZILY by client reporting (NOT by ingestion)
-- ────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS Updates (
    id            BIGSERIAL PRIMARY KEY,
    project_id    BIGINT      NOT NULL REFERENCES Projects(id) ON DELETE CASCADE,
    timestamp     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    raw_text      TEXT,                          -- transcribed text (or photo description, or original text)
    summary_text  TEXT,                          -- filled when client requests AI summary
    message_type  TEXT NOT NULL CHECK (message_type IN ('text','voice','photo','video_note','regular_video')),
    source        TEXT NOT NULL DEFAULT 'telegram'  -- future-proofing for non-Telegram sources
);

-- Composite index optimized for the client report query:
--   WHERE project_id = $1 AND timestamp >= $2 AND timestamp < $3
CREATE INDEX IF NOT EXISTS idx_updates_project_time
    ON Updates(project_id, timestamp DESC);

-- Index for summary_text IS NULL (used to detect "ever summarized" state)
CREATE INDEX IF NOT EXISTS idx_updates_unsummarized
    ON Updates(project_id, timestamp DESC)
    WHERE summary_text IS NULL;

-- ────────────────────────────────────────────────────────────────
-- Media: Telegram file_id storage ONLY (zero-storage policy).
-- NO actual media bytes on VPS. file_id is opaque to us; Telegram
-- uses it server-side to re-deliver on demand.
-- ────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS Media (
    id                 BIGSERIAL PRIMARY KEY,
    update_id          BIGINT      NOT NULL REFERENCES Updates(id) ON DELETE CASCADE,
    telegram_file_id   TEXT        NOT NULL UNIQUE,   -- dedup: Telegram webhook retries would otherwise double-insert
    media_type         TEXT        NOT NULL CHECK (media_type IN ('photo','video_note','voice','regular_video')),
    captured_at        TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_media_update ON Media(update_id);

-- Index used by client "Переглянути медіа" action:
--   SELECT m.* FROM Media m JOIN Updates u ON m.update_id = u.id
--   WHERE u.project_id = $1 AND u.timestamp BETWEEN $2 AND $3
--   ORDER BY u.timestamp DESC
CREATE INDEX IF NOT EXISTS idx_media_captured
    ON Media(captured_at DESC);

-- ────────────────────────────────────────────────────────────────
-- VIEWS: convenience for client reporting (read-only)
-- ────────────────────────────────────────────────────────────────

-- View: every media item with its parent update timestamp + project,
-- so client "media by date range" is a single SELECT.
CREATE OR REPLACE VIEW v_updates_with_media AS
SELECT
    m.id              AS media_id,
    m.telegram_file_id,
    m.media_type,
    m.captured_at,
    u.id              AS update_id,
    u.timestamp       AS update_timestamp,
    u.raw_text,
    u.message_type,
    p.id              AS project_id,
    p.name            AS project_name,
    p.client_telegram_id
FROM Media m
JOIN Updates u ON m.update_id = u.id
JOIN Projects p ON u.project_id = p.id;

-- ────────────────────────────────────────────────────────────────
-- SEED: minimum viable state so first deploy doesn't crash
-- (only runs if Users table is empty — idempotent on re-runs)
-- ────────────────────────────────────────────────────────────────
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM Users LIMIT 1) THEN
        INSERT INTO Users (telegram_id, username, role)
        VALUES
            (0, 'system_foreman_placeholder', 'foreman'),
            (0, 'system_client_placeholder',  'client');
        -- NOTE: Replace telegram_id=0 with real IDs once known.
        -- The foreman bot will refuse to ingest from anyone NOT in Users
        -- (enforced in n8n workflow via DB lookup).
        RAISE NOTICE 'Seeded placeholder Users. Update with real telegram_id values before first run.';
    END IF;
END $$;

COMMIT;