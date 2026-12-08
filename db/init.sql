-- Dedicated application schema isolated from n8n internal tables (public schema)
CREATE SCHEMA IF NOT EXISTS automation;

-- 1. Knowledge Base chunk registry for incremental SHA-256 hash-based sync to Qdrant
CREATE TABLE IF NOT EXISTS automation.kb_chunks (
    point_id        UUID PRIMARY KEY,
    doc_id          TEXT NOT NULL,
    chunk_index     INTEGER NOT NULL,
    category        TEXT NOT NULL,
    access_level    TEXT NOT NULL DEFAULT 'internal',
    content_hash    TEXT NOT NULL,
    char_count      INTEGER NOT NULL,
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    UNIQUE (doc_id, chunk_index)
);

CREATE INDEX IF NOT EXISTS idx_kb_chunks_doc_id ON automation.kb_chunks (doc_id);
CREATE INDEX IF NOT EXISTS idx_kb_chunks_hash ON automation.kb_chunks (content_hash);

-- 2. Webhook idempotency registry (prevents duplicate processing on retries)
CREATE TABLE IF NOT EXISTS automation.processed_events (
    event_id        TEXT PRIMARY KEY,
    source          TEXT NOT NULL DEFAULT 'webhook',
    payload_hash    TEXT NOT NULL,
    status          TEXT NOT NULL DEFAULT 'processing',
    decision        TEXT,
    received_at     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    completed_at    TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_processed_events_status ON automation.processed_events (status);

-- 3. LLM Audit, Governance & Cost Ledger
CREATE TABLE IF NOT EXISTS automation.audit_runs (
    id                  BIGSERIAL PRIMARY KEY,
    event_id            TEXT NOT NULL,
    execution_id        TEXT,
    category            TEXT,
    priority            TEXT,
    decision            TEXT NOT NULL,
    confidence          NUMERIC(4, 3),
    pii_redacted_count  INTEGER NOT NULL DEFAULT 0,
    rag_hits            INTEGER NOT NULL DEFAULT 0,
    rag_top_score       NUMERIC(5, 4),
    model               TEXT,
    prompt_tokens       INTEGER NOT NULL DEFAULT 0,
    completion_tokens   INTEGER NOT NULL DEFAULT 0,
    cost_usd            NUMERIC(12, 8) NOT NULL DEFAULT 0,
    latency_ms          INTEGER,
    retry_used          BOOLEAN NOT NULL DEFAULT FALSE,
    citations           JSONB NOT NULL DEFAULT '[]'::jsonb,
    created_at          TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_audit_runs_event_id ON automation.audit_runs (event_id);
CREATE INDEX IF NOT EXISTS idx_audit_runs_decision ON automation.audit_runs (decision);
CREATE INDEX IF NOT EXISTS idx_audit_runs_created_at ON automation.audit_runs (created_at DESC);

-- 4. Dead-Letter Queue (DLQ) populated by the global Error Trigger workflow
CREATE TABLE IF NOT EXISTS automation.dlq_events (
    id                  BIGSERIAL PRIMARY KEY,
    workflow_id         TEXT,
    workflow_name       TEXT NOT NULL,
    execution_id        TEXT,
    failed_node         TEXT,
    error_message       TEXT NOT NULL,
    payload             JSONB NOT NULL DEFAULT '{}'::jsonb,
    status              TEXT NOT NULL DEFAULT 'pending', -- pending | replayed | resolved | dead
    retry_count         INTEGER NOT NULL DEFAULT 0,
    max_retries         INTEGER NOT NULL DEFAULT 3,
    last_error_at       TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    replayed_at         TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_dlq_events_status ON automation.dlq_events (status, retry_count);
