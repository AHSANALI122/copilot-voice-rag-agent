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
- **F5–F7, F9, F10:** built in source (`workflows/*.json`, `supabase/*.sql`,
  `frontend/voice.html`), **not yet deployed/verified live** — same "built vs. deployed" gap
  as F1–F4 originally had.
  - F5: hallucination-guard judge subgraph in `rag_query.json` (`JUDGE_MODE` blocking/async).
  - F6: Cloudflare Tunnel runbook (`WEBHOOK_URL`), not yet stood up.
  - F7: `frontend/voice.html` (Web Speech STT/TTS); calls `/ask-public` (F10), not `/ask`
    directly; CORS origin on the proxy is still a placeholder.
  - F9: `Validate Input` + `Rate Limit Check` nodes added to `ingestion.json`/`rag_query.json`
    (400/429 before any DB call), `retryOnFail` on all Gemini-calling nodes, new
    `workflows/error_handler.json` (Error Trigger → `errors` table) wired via
    `settings.errorWorkflow` (placeholder ID). New `supabase/04_errors_usage.sql`
    (`errors`, `usage` tables + `check_and_increment_rate_limit()`). New env var
    `RATE_LIMIT_PER_MINUTE` (default 10).
  - F10: shared-secret header auth (`WEBHOOK_SECRET`, no safe default — fails closed) on
    `/ingest`, `/ingest/status`, `/ask`; new public `workflows/ask_public_proxy.json`
    (`/ask-public`, unauthenticated, injects the secret server-side — the voice page never
    holds it) which now owns the CORS `allowedOrigins` setting instead of `/ask`. New
    `supabase/05_security_hardening.sql`: `match_documents()` now requires `tenant_id` as a
    separate SQL param (old 3-arg signature dropped, not just superseded). Because that
    signature change breaks the built-in vector-store node's fixed RPC call shape,
    `rag_query.json`'s retrieval was reworked to an explicit `Embed Query` (HTTP Request to
    Gemini's `embedContent`) → `Retrieve Chunks` (Postgres RPC) pair — **this also fixed a real
    gap**: the old retrieval path applied no `tenant_id` filter at all, so `/ask` used to
    search every tenant's documents regardless of the caller's `tenant_id`. Judge (F5) prompt
    also now flags instruction-following-from-context as unfaithful (injection compliance).
- **F8:** deferred (plan only, `docs/F8-vapi.md`).
- **F11:** eval harness built, **not yet run live**. `eval/generate_sample_pdf.py` hand-builds
  a minimal PDF (no PDF library was available in this environment) from an inline "MA
  Enterprises Employee & Client Handbook" fixture text, so the golden dataset is reproducible
  on any machine rather than depending on whatever was left over from earlier manual testing.
  `eval/golden_dataset.json` (8 in-scope + 2 out-of-scope) and `eval/run_eval.py` (Python, not
  bash/jq — jq isn't available here) POST each question to `/ask-public` and print a heuristic
  pass/fail. The "bonus" automated faithfulness score reuses F5's judge/`judgements` table
  (`session_id like 'eval-%'`) instead of a second judge.

- **F12:** `README.md` added (entry point: overview, mermaid architecture diagrams, env var
  table, F0–F5/F9/F10 quickstart) and this file brought current. F13–F19 not started; follow
  the build order in `spec.md` ("Suggested Build Order") — Phase 1 core before Phase 2 polish
  before Phase 3.

**Known TODOs in F3/F4:** F3's vector-insert error branch is wired but only the bad-file
branch has been exercised. **F14 (multi-tenancy) is still not built**: `tenant_id` is a
client-supplied string (default `'default'`), not authenticated by a `tenants`/key-hash table;
F9's rate limiting and F10's SQL isolation wall both work against this unauthenticated string,
which is the best identity primitive available pre-F14. Chat memory is still keyed on
`session_id` alone, not `{tenant_id}:{session_id}`.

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
- **Query (F4/F10):** `POST /ask` → (F9/F10: validate input, rate-limit, header-auth gates) →
  `Embed Query` (HTTP Request straight to Gemini's `embedContent`, top 5) → `Retrieve Chunks`
  (Postgres RPC to `match_documents(embedding, tenant_id, ...)`, `tenant_id` a required SQL
  param — see F10 below) → `Build Context` Code node (assembles `<context>` + de-duplicated
  `sources[]`, relevance-score floor) → n8n AI Agent (`gemini-flash-latest` + Postgres chat
  memory, answers only from context) → `{ answer, sources[] }`. `sources[]` is emptied on an
  out-of-scope refusal so citations only appear when grounded. Retrieval does **not** use the
  built-in Supabase Vector Store node — its RPC call shape can't pass the required `tenant_id`
  param, so the embed + RPC steps are explicit nodes instead (same reasoning as the F4
  `Build Context` rework: drop to explicit nodes when a pre-built LangChain node doesn't give
  enough control).
- **Gemini model gotcha (this key):** `text-embedding-004` and `gemini-2.0/2.5-flash` are
  unavailable/quota-blocked on the current AI Studio key. Use `gemini-embedding-001` (3072-dim,
  no ANN index — pgvector caps indexes at 2000 dims) and `gemini-flash-latest`. The n8n
  embeddings node exposes `modelName` but not `outputDimensionality`. First call to a Gemini
  3.x "thinking" model may transiently "fetch failed"; retry.
- **Voice (F7/F10):** static HTML using browser Web Speech API → `/ask-public` webhook (a
  thin, unauthenticated proxy that injects `WEBHOOK_SECRET` server-side before relaying to
  `/ask` — the page itself never holds a secret). Requires CORS Allowed Origins set on the
  `/ask-public` Webhook node (specific domains, never `*`); `/ask` itself sets no CORS since
  it's not meant to be called from a browser directly.
- **Claude Code ↔ n8n (F1):** the `n8n-mcp` server lets Claude list/create/manage workflows.

Cross-cutting invariants (these are hard-won "critic findings" — do not regress them):
- **Multi-tenancy (F14, partially landed via F10):** every chunk carries `tenant_id` in
  metadata; `match_documents()` takes `tenant_id` as a **separate required SQL param** (not
  just a jsonb filter) so isolation survives an app-layer bug — this part is done
  (`supabase/05_security_hardening.sql`). **Not yet done:** there is no `tenants` table or
  per-tenant key auth, so `tenant_id` is still a client-supplied, unauthenticated string
  (default `'default'`); chat memory key is still `session_id` alone, not
  `{tenant_id}:{session_id}`. Tenant keys as SHA-256 hashes is F14 future work.
- **Prompt-injection defense (F10):** retrieved chunks are wrapped in `<context>…</context>`
  and the system prompt treats context as DATA, not INSTRUCTIONS. The F5 judge's prompt also
  explicitly flags an answer that appears to follow an instruction embedded in context as
  unfaithful (not just factually unsupported).
- **Hallucination guard (F5):** an LLM-as-judge verifies faithfulness. `JUDGE_MODE` env
  switches `blocking` vs `async` (async is default — voice can't afford double latency; a
  judge 429/timeout must never block the user's answer).
- **Rate limiting (F9):** per-tenant request counting in a Supabase `usage` table (atomic
  `check_and_increment_rate_limit()`) so one tenant can't exhaust the shared Gemini quota.
  Gemini 429s use n8n Retry-on-Fail (3x, fixed interval — documented deviation from "exponential").
- **Webhook auth (F10):** `/ingest`, `/ingest/status`, `/ask` require an `X-Webhook-Secret`
  header (`WEBHOOK_SECRET` env, no default — fails closed). The only unauthenticated webhook
  is `/ask-public`, a deliberate thin proxy that injects the secret server-side.
- **Data lifecycle (F15):** re-ingesting a source deletes its old chunks first; failed
  ingestion jobs clean up their partial chunks. No orphan/duplicate chunks allowed.

Supabase is the single datastore: `documents` (pgvector), `ingestion_jobs`, `errors`, `usage`,
`judgements`, and Postgres chat memory — all defined via SQL in the SQL Editor. (`tenants` is
F14 future work, not yet created.)

## Key files

- `README.md` — entry point: overview, architecture diagrams, env var table, quickstart.
  Start here; it points to `SETUP.md` for detail.
- `spec.md` — the source of truth for all features and acceptance criteria. Read the
  relevant F-section before implementing or changing anything.
- `SETUP.md` — interactive build runbook, one section per feature (F1–F11 so far); run SQL
  files and re-import/attach-credentials steps in order.
- `supabase/01_schema.sql` … `05_security_hardening.sql` — run in the Supabase SQL Editor, in
  numeric order (later files alter/replace objects the earlier ones create).
- `workflows/*.json` — importable n8n workflow scaffolds (credential IDs are placeholders to
  reattach after import; `settings.errorWorkflow` is a placeholder workflow-ID reference to the
  F9 error handler; node typeVersions target n8n 2.11.x and may need UI tweaks).
- `docker-compose.yml` — n8n container. Env vars are placeholders to be uncommented as
  features land (WEBHOOK_URL for F6, LANGCHAIN_* for F13); `RATE_LIMIT_PER_MINUTE` (F9) and
  `WEBHOOK_SECRET` (F10, no default) are already active.
- `.env` (git-ignored) / `.env.example` — real vs template config.
- `eval/` — F11 golden-dataset testing harness (`golden_dataset.json`, `run_eval.py`,
  `generate_sample_pdf.py` + the fixture it produces).

## Conventions

- Secrets live only in `.env` and n8n credentials — never in frontend code or committed
  files. Supabase service-role key stays server-side (n8n) only.
- n8n AI Agent node parameter names drift between versions — set all parameters explicitly
  rather than relying on defaults.
- Free-tier caveats that shape design (see spec.md "Important Notes"): Gemini free tier may
  use data for model improvement (privacy risk for real clients); Web Speech API is
  Chrome/Edge-only; single n8n instance = single point of failure.
