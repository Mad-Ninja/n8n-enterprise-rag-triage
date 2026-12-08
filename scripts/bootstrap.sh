#!/usr/bin/env bash
set -euo pipefail

# Bootstrap n8n credentials and workflows into the running Docker stack.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${ROOT_DIR}"

if [[ ! -f .env ]]; then
  echo "ERROR: .env not found. Copy .env.example to .env and fill LLM_API_KEY."
  exit 1
fi

set -a
# shellcheck disable=SC1091
source .env
set +a

echo "[1/4] Generating ephemeral Postgres credential JSON inside n8n-main..."
TMP_CRED="/tmp/pg_cred.json"
docker compose exec -T n8n-main sh -c "cat > ${TMP_CRED}" <<EOF
[
  {
    "id": "pg-automation-cred",
    "name": "Postgres Automation DB",
    "type": "postgres",
    "data": {
      "host": "postgres",
      "port": 5432,
      "database": "${POSTGRES_DB}",
      "user": "${POSTGRES_USER}",
      "password": "${POSTGRES_PASSWORD}",
      "ssl": "disable"
    }
  }
]
EOF

docker compose exec -T n8n-main n8n import:credentials --input="${TMP_CRED}"
docker compose exec -T n8n-main rm -f "${TMP_CRED}"

echo "[2/4] Importing workflows from /files/workflows..."
docker compose exec -T n8n-main n8n import:workflow --input=/files/workflows/03_error_dlq_handler.json
docker compose exec -T n8n-main n8n import:workflow --input=/files/workflows/01_kb_ingest_sync.json
docker compose exec -T n8n-main n8n import:workflow --input=/files/workflows/02_triage_rag_agent.json

echo "[3/4] Publishing all 3 workflows..."
docker compose exec -T n8n-main n8n publish:workflow --id=wf-error-dlq-handler
docker compose exec -T n8n-main n8n publish:workflow --id=wf-kb-ingest-sync
docker compose exec -T n8n-main n8n publish:workflow --id=wf-triage-rag-agent

echo "[4/4] Restarting n8n-main & n8n-worker so webhooks register cleanly..."
docker compose restart n8n-main n8n-worker

echo "Waiting for n8n-main healthz..."
for i in $(seq 1 30); do
  if curl -sf http://localhost:5678/healthz >/dev/null 2>&1; then
    echo "n8n-main is healthy at http://localhost:5678"
    exit 0
  fi
  sleep 2
done

echo "ERROR: n8n-main did not become healthy in time"
exit 1
