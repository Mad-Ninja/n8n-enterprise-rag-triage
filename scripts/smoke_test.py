#!/usr/bin/env python3
"""End-to-end smoke test suite for the n8n Enterprise RAG Triage stand."""

from __future__ import annotations

import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def load_env(path: Path) -> dict[str, str]:
    env: dict[str, str] = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        env[k.strip()] = v.strip()
    return env


def post_json(url: str, payload: dict, secret: str) -> tuple[int, dict]:
    data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    req = urllib.request.Request(
        url,
        data=data,
        headers={
            "Content-Type": "application/json",
            "X-Webhook-Secret": secret,
        },
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=60) as resp:
            raw = resp.read().decode("utf-8")
            return resp.status, json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        raw = e.read().decode("utf-8", errors="replace")
        try:
            return e.code, json.loads(raw)
        except json.JSONDecodeError:
            return e.code, {"raw": raw}


def run_psql(env: dict[str, str], sql: str) -> str:
    cmd = [
        "docker", "compose", "exec", "-T", "postgres",
        "psql", "-U", env["POSTGRES_USER"], "-d", env["POSTGRES_DB"],
        "-c", sql,
    ]
    res = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, check=True)
    return res.stdout.strip()


def main() -> int:
    env = load_env(ROOT / ".env")
    base = f"http://localhost:{env.get('N8N_PORT', '5678')}/webhook"
    secret = env["WEBHOOK_SECRET"]
    run_id = str(int(time.time()))

    print("=== 1. KB Incremental Ingest (first run: upsert) ===")
    code, body = post_json(f"{base}/kb-ingest", {}, secret)
    print(f"HTTP {code}: {json.dumps(body, ensure_ascii=False)}")
    assert code == 200 and body.get("status") == "ok", f"Ingest failed: {body}"

    print("\n=== 2. KB Incremental Ingest (second run: must be 0-cost noop) ===")
    code, body = post_json(f"{base}/kb-ingest", {}, secret)
    print(f"HTTP {code}: {json.dumps(body, ensure_ascii=False)}")
    assert code == 200 and body.get("updated_chunks") == 0, f"Expected noop: {body}"

    print("\n=== 3. Triage Case A: Standard DWH Access Question (expect auto_resolve) ===")
    ev_a = f"evt-dwh-{run_id}"
    code, body = post_json(
        f"{base}/triage",
        {
            "event_id": ev_a,
            "source": "jira",
            "text": "Какой срок согласования доступа к обезличенным агрегированным витринам DWH и на какой максимальный срок выдаётся временный доступ?",
        },
        secret,
    )
    print(f"HTTP {code}: {json.dumps(body, ensure_ascii=False, indent=2)}")
    assert code == 200 and body.get("status") == "ok"

    print("\n=== 4. Triage Case B: Duplicate event_id (expect idempotency gate) ===")
    code, body = post_json(
        f"{base}/triage",
        {
            "event_id": ev_a,
            "source": "jira",
            "text": "Повторная доставка вебхука",
        },
        secret,
    )
    print(f"HTTP {code}: {json.dumps(body, ensure_ascii=False)}")
    assert code == 200 and body.get("status") == "duplicate", f"Expected duplicate: {body}"

    print("\n=== 5. Triage Case C: PII Leak Incident with Real-Looking PII (expect masking + escalate_l2) ===")
    ev_c = f"evt-pii-{run_id}"
    code, body = post_json(
        f"{base}/triage",
        {
            "event_id": ev_c,
            "source": "servicedesk",
            "text": "Срочно! В тестовой витрине обнаружены открытые ПДн клиента: телефон +375 29 123-45-67, email ivan.petrov@example.by, карта 4276 1234 5678 9012. Что делать?",
        },
        secret,
    )
    print(f"HTTP {code}: {json.dumps(body, ensure_ascii=False, indent=2)}")
    assert code == 200 and body.get("pii_redacted_count", 0) >= 3, f"PII masking failed: {body}"
    assert body.get("decision") == "escalate_l2", f"Expected escalate_l2: {body}"

    print("\n=== 6. Triage Case D: Out-of-domain question (expect human_review or escalate_l2) ===")
    ev_d = f"evt-ood-{run_id}"
    code, body = post_json(
        f"{base}/triage",
        {
            "event_id": ev_d,
            "source": "portal",
            "text": "Как заказать пропуск на парковку для велосипеда в здании на пр-те Независимости?",
        },
        secret,
    )
    print(f"HTTP {code}: {json.dumps(body, ensure_ascii=False, indent=2)}")
    assert code == 200 and body.get("decision") in ("human_review", "escalate_l2")

    print("\n=== 7. Error Trigger & DLQ Test (simulate_error=true) ===")
    code, body = post_json(
        f"{base}/triage",
        {"event_id": f"evt-err-{run_id}", "text": "trigger error", "simulate_error": True},
        secret,
    )
    print(f"Simulated error HTTP {code}")
    time.sleep(3)

    print("\n=== 8. DLQ Replay Webhook ===")
    code, body = post_json(f"{base}/dlq-replay", {}, secret)
    print(f"HTTP {code}: {json.dumps(body, ensure_ascii=False, indent=2)}")
    assert code == 200 and body.get("replayed_count", 0) >= 1, f"Expected DLQ replay >= 1: {body}"

    print("\n=== 9. Postgres Audit & Cost Ledger Snapshot ===")
    print(
        run_psql(
            env,
            "SELECT event_id, category, priority, decision, confidence, pii_redacted_count, rag_hits, cost_usd, latency_ms FROM automation.audit_runs ORDER BY id DESC LIMIT 5;",
        )
    )
    print("\n=== 10. Postgres DLQ Snapshot ===")
    print(
        run_psql(
            env,
            "SELECT id, workflow_name, failed_node, status, retry_count, left(error_message, 60) AS error FROM automation.dlq_events ORDER BY id DESC LIMIT 5;",
        )
    )
    print("\nALL SMOKE TESTS PASSED.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
