.PHONY: up down logs bootstrap ingest test psql reset

up:
	docker compose up -d

down:
	docker compose down

logs:
	docker compose logs -f n8n-main n8n-worker

bootstrap:
	./scripts/bootstrap.sh

ingest:
	curl -sS -X POST http://localhost:5678/webhook/kb-ingest \
		-H "X-Webhook-Secret: $$(grep -E '^WEBHOOK_SECRET=' .env | cut -d= -f2)" \
		-H "Content-Type: application/json" \
		-d '{}' | python3 -m json.tool

test:
	python3 scripts/smoke_test.py

psql:
	docker compose exec postgres psql -U $$(grep -E '^POSTGRES_USER=' .env | cut -d= -f2) -d $$(grep -E '^POSTGRES_DB=' .env | cut -d= -f2)

reset:
	docker compose down -v
