# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

VoiceRAG Automation — a $0/free-tier, multi-tenant RAG system built as **n8n workflows**
(not a conventional app codebase). Documents are ingested into a Supabase pgvector store;
questions are answered over chat and voice with citations; and Claude Code manages the n8n
workflows via the `n8n-mcp` MCP server. The authoritative product spec is `spec.md`
(feature units F0–F19, written in Roman-Urdu/English).

Almost all logic lives inside n8n workflows and Supabase SQL, not in files in this repo.
This git repo holds infrastructure config, Supabase SQL, exported workflow JSON, and the
later static frontends (voice page, embeddable widget, admin dashboard).

## Current state

- **F0 (environment setup):** done.
- **F1–F4:** built, deployed, and verified end-to-end against live Supabase + Gemini.
  - F1: `n8n-mcp` registered/connected; n8n driven via REST API (`X-N8N-API-KEY` from `.env`).
  - F2: `supabase/*.sql` applied; three n8n credentials created (Supabase API, Postgres, Gemini).
  - F3: `/webhook/ingest` async (202+job_id), dedup, and both failure branches tested.
  - F4: `/webhook/ask` returns grounded, cited answers; out-of-scope refusal + session memory work.
  - Workflow source of truth: `workflows/*.json` (credential IDs are placeholders; deployed
    copies live inside n8n, wired to the real credential IDs).

Everything from F5 onward in `spec.md` is not started. Follow the build order in `spec.md`
("Suggested Build Order") — Phase 1 core before Phase 2 polish before Phase 3.

**Known TODOs in F3/F4:** F3's vector-insert error branch is wired but only the bad-file
branch has been exercised. Free-tier Gemini chat quota is tight — rapid `/ask` calls 429
(F9 retry-logic is the future fix).

## Commands

```bash
# Start / stop n8n (loads sibling .env automatically)
docker compose up -d
docker compose down

# Validate compose + env interpolation without starting
docker compose config

# Logs
docker compose logs -f n8n

# Generate a new n8n encryption key (back the value up — losing it locks all credentials)
openssl rand -hex 16

# Register the n8n MCP server with Claude Code (F1). Check for duplicates first.
claude mcp list
claude mcp add n8n-mcp -e N8N_API_URL=http://localhost:5678 -e N8N_API_KEY=<key> -- npx n8n-mcp
```

n8n UI: http://localhost:5678. There is no build/lint/test tooling; "tests" are the
per-feature Acceptance Criteria checklists in `spec.md`, verified with `curl` against
webhooks and the golden-dataset evals (F11).

## Architecture

Data & control flow:
- **Ingestion (F3):** `POST /ingest` returns **202 + job_id immediately**, then processes
  async: extract → split (chunk 1000 / overlap 150) → Gemini `gemini-embedding-001`
  (3072-dim) → Supabase vector insert → update `ingestion_jobs`. Never make ingestion
  synchronous (large PDFs time out the webhook and leave half-indexed data).
- **Query (F4):** `POST /ask` → explicit Supabase vector store retrieval (load mode, top 5,
  `gemini-embedding-001`) → `Build Context` Code node (assembles `<context>` + de-duplicated
  `sources[]`, relevance-score floor) → n8n AI Agent (`gemini-flash-latest` + Postgres chat
  memory, answers only from context) → `{ answer, sources[] }`. `sources[]` is emptied on an
  out-of-scope refusal so citations only appear when grounded.
- **Gemini model gotcha (this key):** `text-embedding-004` and `gemini-2.0/2.5-flash` are
  unavailable/quota-blocked on the current AI Studio key. Use `gemini-embedding-001` (3072-dim,
  no ANN index — pgvector caps indexes at 2000 dims) and `gemini-flash-latest`. The n8n
  embeddings node exposes `modelName` but not `outputDimensionality`. First call to a Gemini
  3.x "thinking" model may transiently "fetch failed"; retry.
- **Voice (F7):** static HTML using browser Web Speech API → `/ask` webhook. Requires CORS
  Allowed Origins set on the n8n Webhook node (specific domains, never `*`).
- **Claude Code ↔ n8n (F1):** the `n8n-mcp` server lets Claude list/create/manage workflows.

Cross-cutting invariants (these are hard-won "critic findings" — do not regress them):
- **Multi-tenancy (F14):** every chunk carries `tenant_id` in metadata; every query filters
  by it. `match_documents()` takes `tenant_id` as a **separate required SQL param** (not just
  a jsonb filter) so isolation survives an app-layer bug. Chat memory key is
  `{tenant_id}:{session_id}`. Tenant keys are stored as SHA-256 hashes, never plaintext.
- **Prompt-injection defense (F10):** retrieved chunks are wrapped in `<context>…</context>`
  and the system prompt treats context as DATA, not INSTRUCTIONS.
- **Hallucination guard (F5):** an LLM-as-judge verifies faithfulness. `JUDGE_MODE` env
  switches `blocking` vs `async` (async is default — voice can't afford double latency; a
  judge 429/timeout must never block the user's answer).
- **Rate limiting (F9):** per-tenant request counting in a Supabase `usage` table so one
  tenant can't exhaust the shared Gemini quota. Gemini 429s use n8n Retry-on-Fail (3x, exp).
- **Data lifecycle (F15):** re-ingesting a source deletes its old chunks first; failed
  ingestion jobs clean up their partial chunks. No orphan/duplicate chunks allowed.

Supabase is the single datastore: `documents` (pgvector), `ingestion_jobs`, `tenants`,
`usage`, `errors`, and Postgres chat memory — all defined via SQL in the SQL Editor.

## Key files

- `spec.md` — the source of truth for all features and acceptance criteria. Read the
  relevant F-section before implementing or changing anything.
- `SETUP.md` — F1–F4 interactive build runbook (accounts, credentials, import + test).
- `supabase/01_schema.sql`, `supabase/02_ingestion_jobs.sql` — run in the Supabase SQL Editor.
- `workflows/*.json` — importable n8n workflow scaffolds (credential IDs are placeholders to
  reattach after import; node typeVersions target n8n 2.11.x and may need UI tweaks).
- `docker-compose.yml` — n8n container. Env vars are placeholders to be uncommented as
  features land (WEBHOOK_URL for F6, LANGCHAIN_* for F13).
- `.env` (git-ignored) / `.env.example` — real vs template config.

## Conventions

- Secrets live only in `.env` and n8n credentials — never in frontend code or committed
  files. Supabase service-role key stays server-side (n8n) only.
- n8n AI Agent node parameter names drift between versions — set all parameters explicitly
  rather than relying on defaults.
- Free-tier caveats that shape design (see spec.md "Important Notes"): Gemini free tier may
  use data for model improvement (privacy risk for real clients); Web Speech API is
  Chrome/Edge-only; single n8n instance = single point of failure.
