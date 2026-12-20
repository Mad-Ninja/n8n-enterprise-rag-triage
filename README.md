# n8n Enterprise RAG Triage & Data Governance Stand

Production-oriented self-hosted **n8n** stand demonstrating enterprise AI workflow orchestration on a realistic banking **Corporate Data Management (DWH / Data Governance)** use case.

> **Clean-room reference architecture:** an open-source implementation of the production self-hosted `n8n + Qdrant` ticket triage patterns built on synthetic DWH/Data Governance policies (no proprietary code or client data).

![Main Triage Workflow in n8n](docs/workflow-triage.jpg)

## Architecture

```mermaid
flowchart LR
    Client["Webhook Client / Portal"] -->|POST + X-Webhook-Secret| Main["n8n-main (Webhook/API)"]
    Main -->|BullMQ Job| Redis[("Redis")]
    Redis --> Worker["n8n-worker (Queue Mode, concurrency=4)"]

    Worker -->|Idempotency, Audit, Cost, DLQ| PG[("PostgreSQL 16 (automation.*)")]
    Worker -->|Embeddings & Vector Search| Qdrant[("Qdrant (corp_data_kb)")]
    Worker -->|OpenAI-compatible API| LLM["LLM / Embeddings Gateway (OpenRouter / Ollama / GigaChat)"]
    Worker -.->|Unhandled Error| ErrWF["03 - Error Trigger & Postgres DLQ"]
    ErrWF --> PG
```

## Key Engineering Features

- **Production Queue Mode (`n8n-main` + `n8n-worker` + `Redis`):** decouples webhook ingestion from heavy LLM/RAG execution (`EXECUTIONS_MODE=queue`, `OFFLOAD_MANUAL_EXECUTIONS_TO_WORKERS=true`).
- **Incremental Hash-Based KB Sync (`01_kb_ingest_sync.json`):** chunks Markdown policies, computes deterministic UUIDs + SHA-256 content hashes, diffs against `automation.kb_chunks`, and only calls the Embeddings API + Qdrant upsert for new/modified chunks (second run = 0 API calls).
- **Webhook Security & Idempotency Gate (`02_triage_rag_agent.json`):** validates `X-Webhook-Secret` header and enforces deduplication via `INSERT ... ON CONFLICT (event_id) DO NOTHING`.
- **PII Redaction Before External LLM:** masks phone numbers, emails, 16-digit card numbers, and passport/personal IDs (`[REDACTED_*]`) inside a `Code` node before any external embedding or LLM call.
- **Strict JSON Output + Self-Healing Fallback Repair:** validates LLM JSON schema; on malformed output, automatically retries via a fallback model (`LLM_FALLBACK_MODEL`) with the exact validation error.
- **Deterministic Governance Guardrails + 3-Way `Switch` Routing:** overrides LLM optimism using hard policy rules (`P1` / `needs_escalation` → `escalate_l2`; `confidence < 0.75` or `rag_hits == 0` → `human_review`; otherwise `auto_resolve`).
- **Audit & Cost Ledger (`automation.audit_runs`):** tracks `execution_id`, `pii_redacted_count`, `rag_hits`, `rag_top_score`, `model`, `prompt_tokens`, `completion_tokens`, `cost_usd`, `latency_ms`, and `citations`.
- **Global `Error Trigger` + Postgres DLQ & Replay (`03_error_dlq_handler.json`):** captures unhandled workflow failures into `automation.dlq_events`, optionally alerts Telegram, and exposes `/webhook/dlq-replay` with `retry_count` / `max_retries` dead-letter transitions.
- **Provider-Agnostic LLM Layer:** works with OpenRouter, local Ollama, vLLM, or a GigaChat OpenAI-compatible proxy by changing `LLM_BASE_URL` and `LLM_MODEL` in `.env`.

## Quickstart

```bash
cp .env.example .env
# Set LLM_API_KEY (and random POSTGRES_PASSWORD, N8N_ENCRYPTION_KEY, WEBHOOK_SECRET)

make up         # Start Postgres, Redis, Qdrant, n8n-main, n8n-worker
make bootstrap  # Import credentials & 3 workflows, activate, restart
make test       # Run full E2E smoke test suite (ingest, noop, RAG, dedup, PII, DLQ)
```

## Endpoints

| Endpoint | Method | Purpose |
|---|---|---|
| `http://localhost:5678` | GET | n8n Visual Editor UI |
| `http://localhost:6333/dashboard` | GET | Qdrant Collection Dashboard |
| `/webhook/kb-ingest` | POST | Incremental SHA-256 sync of `kb/*.md` into Qdrant + Postgres |
| `/webhook/triage` | POST | PII-safe RAG triage pipeline with idempotency & audit ledger |
| `/webhook/dlq-replay` | POST | Replay pending rows from `automation.dlq_events` |

## Repository Layout

```text
├── docker-compose.yml       # n8n-main, n8n-worker, Redis, Postgres 16, Qdrant
├── db/init.sql              # Isolated automation.* schema (kb_chunks, processed_events, audit_runs, dlq_events)
├── kb/                      # Synthetic corporate DWH/PII/DQ/BI governance policies
├── workflows/
│   ├── 01_kb_ingest_sync.json
│   ├── 02_triage_rag_agent.json
│   └── 03_error_dlq_handler.json
└── scripts/
    ├── bootstrap.sh         # CLI import of credentials + workflows
    └── smoke_test.py        # 10-step E2E verification script
```
