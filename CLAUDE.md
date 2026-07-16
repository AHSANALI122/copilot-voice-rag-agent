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
  table, F0–F5/F9/F10 quickstart) and this file brought current.
- **F14 (multi-tenancy):** built in source, **not yet deployed/verified live**. New
  `supabase/06_tenants.sql`: `tenants` table (`id uuid`, `name`, `api_key_hash` — SHA-256 hex
  digest, never plaintext — `voice_slug`, `voice_proxy_key`, `revoked_at`, `created_at`) and a
  scalar `resolve_tenant_id(p_api_key text) returns text` function (always exactly one row,
  NULL on no-match/revoked — mirrors the `check_and_increment_rate_limit()` gate-check
  convention). Every webhook workflow (`ingestion.json`, `ingestion_status.json`,
  `rag_query.json`) gained a `Resolve Tenant Key` → `IF Tenant Resolved` → `Respond 403
  (Invalid Tenant Key)` gate right after `Check Webhook Secret` — **additive** to F10's shared
  `X-Webhook-Secret`, not a replacement. `tenant_id` is no longer read from the request
  body/query anywhere; every node that used to do `wh.body.tenant_id || wh.query.tenant_id ||
  'default'` now reads the resolved value instead (`Validate Input`, `Prep`, `Prep Fail` in
  ingestion; `Validate Input`, `Prep Judge` in rag_query — `Prep Judge` gets it via `Build
  Context`, which now also threads `tenant_id` forward). `Postgres Chat Memory`'s `sessionKey`
  is now `{tenant_id}:{session_id}` (was `session_id` alone). Voice path
  (`ask_public_proxy.json`): a **separate**, lower-privilege `voice_proxy_key` (not the
  tenant's real key) is looked up by a public `voice_slug` and forwarded as `X-Tenant-Key` — a
  DB compromise can't leak a real tenant's live credential through the proxy path.
  `frontend/voice.html` reads `?tenant=<voice_slug>` from the URL (persisted in
  `localStorage`), sends it as a query param, and no longer sends a `tenant_id` body field.
  **Breaking change handled:** `eval/run_eval.py` now calls `/ask` directly (not
  `/ask-public`) with `WEBHOOK_SECRET`/`EVAL_TENANT_KEY` env vars, since the unauthenticated
  `'default'`-tenant fallback it relied on no longer exists.

- **F15 (data lifecycle):** built in source, **not yet deployed/verified live**. New
  `supabase/07_data_lifecycle.sql`: `offboard_tenant(p_tenant_id uuid)` (hard-deletes every row
  for a tenant — `documents`, `ingestion_jobs`, `judgements`, `usage`, chat-history rows, and
  the `tenants` row itself — distinct from F14's `revoked_at` soft-suspend; `errors` rows are
  deliberately kept as an operational log) and `prune_chat_memory(p_days default 30)` (deletes
  aged `n8n_chat_histories` rows — since that table's schema isn't governed by any SQL file
  here, the function auto-detects a timestamp column and raises a `NOTICE` instead of guessing
  if none is found; verify against the live table before trusting it). New
  `workflows/document_delete.json` (`DELETE /document`, reuses F14's tenant-resolution gate and
  the exact delete-by-`{tenant_id,source}` query already proven in `ingestion.json`'s
  `PG - Delete Old Chunks (dedup)` — document *update* needed no new work, that existing node
  already deletes-then-reinserts). New `workflows/data_lifecycle_maintenance.json` (weekly
  Schedule Trigger; one branch prunes chat memory, the other sequentially dumps every critical
  table to JSON and writes it via `BACKUP_DIR` — an n8n-native SELECT-to-JSON export, **not** a
  real `pg_dump`; the sequential chain, not a fan-in, is deliberate — n8n has no built-in
  "wait for N parallel branches" join without a Merge node, so the dumps run one after another
  into a single Code node that assembles the final payload). New env var `BACKUP_DIR`
  (default `/home/node/backups`, bind-mounted to `./backups` on the host, already git-ignored).

- **F13 (observability):** built in source, **not yet deployed/verified live**. Core tracing is
  just env vars (`LANGCHAIN_TRACING_V2` etc., already staged in `docker-compose.yml`/
  `.env.example` with safe off-by-default fallbacks) — n8n's AI nodes are LangChain-based, so
  every `AI Agent`/`Judge Chain` call traces automatically once `LANGCHAIN_API_KEY` is set, no
  workflow change needed for that part. What *did* need workflow changes: a `channel` field
  (`'voice'` | `'text'`) threaded through `rag_query.json`'s `Validate Input` → `Build Context`
  → `Prep Judge` → `Parse Verdict`/`Judge Error`/`Apply Verdict` (`ask_public_proxy.json`'s
  `Proxy to /ask` now tags forwarded requests `channel: 'voice'` by default, overridable by the
  caller's own body — `frontend/voice.html` tags spoken input `'voice'` and typed input
  `'text'` explicitly); and a best-effort `IF LangSmith Enabled` → `LangSmith - Find Run` →
  `LangSmith - Post Feedback` branch off `Log Verdict` that tries to attach the F5 judge's
  verdict as LangSmith feedback. **This feedback-attachment path is explicitly unverified** —
  there's no confirmed way to retrieve a LangSmith `run_id` from inside the same n8n execution,
  so it guesses at the `/runs/query` request shape (see the `notes` on the `LangSmith - Find
  Run` node); it fails open (`onError: continueErrorOutput`, never blocks `/ask`) and has a
  fallback: F14's tenant-prefixed `session_id` already makes traces tenant-filterable in the
  LangSmith UI even if this feedback call never finds a match. New `eval/
  upload_langsmith_dataset.py` (first non-stdlib dependency in `eval/` — the `langsmith`
  package; justified as a one-time admin script, not part of the live pipeline) uploads the F11
  golden dataset as a LangSmith Dataset.

- **F16 (uptime monitoring & health):** built in source, **not yet deployed/verified live**.
  New `workflows/health_check.json` (`GET /health`, intentionally unauthenticated like
  `/ask-public` — must be publicly pingable by UptimeRobot; pings Supabase (`select 1`) and
  Gemini in parallel via a `Merge` node — a genuine 2-input join, unlike F15's sequential
  N-table dump chain, since a `Merge` node's whole purpose is waiting on exactly its defined
  inputs before firing once; returns HTTP 503 + `{"status":"degraded",...}` if either dependency
  is down, 200 + `{"status":"ok"}` otherwise, so a plain UptimeRobot HTTP monitor catches
  "degraded" without needing its keyword-match feature). New
  `workflows/daily_usage_summary.json` (per-tenant request/error counts over the last 24h,
  emailed via a new Gmail OAuth2 credential to `OPS_EMAIL_TO`). New
  `workflows/workflow_git_backup.json` (calls n8n's own REST API — `GET /api/v1/workflows`,
  `X-N8N-API-KEY` header reusing the F1 `N8N_API_KEY` — to export every workflow, sanitizes
  real credential IDs back to this repo's `REPLACE_WITH_..._ID` placeholder convention, and
  writes to `WORKFLOW_EXPORT_DIR`, a **staging** directory, deliberately not the tracked
  `workflows/` itself, since a raw automated export would clobber hand-tuned committed JSON).
  **n8n cannot run `git commit`** (no native git/shell-exec node) — the actual commit of a
  reviewed export into `workflows/` is a deliberate manual/external step (host script or
  Claude-Code-driven), not something this workflow does itself. New env vars `OPS_EMAIL_TO` and
  `WORKFLOW_EXPORT_DIR`, each with a matching bind mount (`./workflows-export`, git-ignored,
  alongside F15's `./backups`).

All of F13–F16 are now built in source this pass, in the order actually used in this repo
(F14 → F15 → F13 → F16 — F14 first since F15/F13 both build on the authenticated tenant model
it introduces), not `spec.md`'s original numbering. None have been deployed/verified live yet —
same "built vs. deployed" gap F1–F4 originally had before F1–F4 were verified.

- **F17 (embeddable chat widget):** built in source, **not yet deployed/verified live**. New
  `supabase/08_widget_config.sql` adds `tenants.widget_config jsonb` (title/color/welcome_message,
  editable by the tenant's admin via a plain `update` — no workflow/code change needed to
  re-brand a widget). Two new public webhooks: `workflows/widget_config.json` (`GET
  /widget-config?tenant=<voice_slug>`, returns that tenant's `widget_config`) and
  `workflows/widget_proxy.json` (`POST /widget-ask?tenant=<voice_slug>`, modeled directly on
  F10's `ask_public_proxy.json` — same `Resolve Voice Tenant` → `IF` → `Proxy to /ask` shape,
  reusing the same lower-privilege `voice_proxy_key`, never a tenant's real key). **Both widget
  endpoints deliberately set `allowedOrigins: "*"`** — a scoped, documented exception to F10's
  "never `*`" CORS rule: unlike `voice.html` (hosted by us, one known origin), the whole point
  of an embeddable widget is running on arbitrary third-party domains we can't pin in advance;
  no secret is exposed by either endpoint (tenant key resolution stays server-side, same as
  `/ask-public`), so the trade-off is scoped to these two new endpoints only —
  `/ask-public`'s existing origin-restricted CORS is untouched. `widget_proxy.json` also fixes a
  latent bug in `ask_public_proxy.json`'s `channel`-tagging: it forces `channel: 'widget'` by
  merging the client body *first* and the override *last* (`Object.assign({}, body, {channel:
  'widget'})`), so a widget page can't spoof its F13 trace channel the way `/ask-public` today
  technically allows (`ask_public_proxy.json` merges its default first, letting a client-sent
  `channel` field win — not fixed here, out of scope for F17, worth a follow-up). New
  `frontend/widget.js` (single vanilla-JS file, ~12KB, no deps, no build step): renders inside a
  Shadow DOM (so host-page CSS can never leak in or out — a real risk `voice.html`, a page we
  host ourselves, never faced), reads `data-tenant`/`data-color`/`data-title`/`data-welcome`/
  `data-endpoint` off its own `<script>` tag, fetches `/widget-config` once on load and lets the
  DB value override the script-tag defaults, ports `voice.html`'s STT (`webkitSpeechRecognition`)
  logic for the mic button, and speaks answers via TTS only when the question came from voice
  input (typed chat stays silent, unlike `voice.html`, so an embedded widget never surprises a
  host page with unsolicited audio). Sources render as a collapsible `<details>` — filename-level
  only, matching what `Build Context` in `rag_query.json` has always produced (no page-number
  metadata exists anywhere in this codebase yet, so the spec's "yeh jawab is document ke page se
  aya" framing is aspirational beyond what F4 already returns).

- **F18 (multi-source ingestion):** built in source, **not yet deployed/verified live**. New
  `supabase/09_multi_source_ingestion.sql` adds `ingestion_jobs.source_type` (`'pdf'|'url'|
  'gdrive'`, default `'pdf'`) and `ingestion_jobs.pages_skipped` (default 0). `workflows/
  ingestion.json` (F3) gets a one-line touch: `source_type: 'pdf'` added to its `Default Data
  Loader` metadata and `PG - Insert Job (pending)` insert — no other change to that
  already-verified-in-source workflow. New `workflows/ingestion_url.json` (`POST /ingest-url`):
  same async-202 gate chain as `ingestion.json` (duplicated, not shared via `Execute Workflow` —
  matches this repo's existing convention of self-contained workflow files, e.g.
  `document_delete.json` already duplicates the same gate chain rather than factoring it out);
  a single URL is fetched (`HTTP Request`, `responseFormat: text`) and text-extracted (`HTML
  Extract`, CSS selector `body`); `crawl_sitemap: true` instead parses `<loc>` entries from the
  fetched XML, **caps at 50 pages** (`pages_skipped` records the overflow so the 51st+ page is
  logged, not silently dropped), and loops per-page via `Split In Batches` (output 0 = done,
  output 1 = loop — n8n's own docs call this ordering counterintuitive) with `onError:
  continueErrorOutput` on the per-page fetch and vector-insert steps so one broken page in a
  50-page crawl doesn't abort the whole job. New `workflows/ingestion_drive.json`: `Google
  Drive Trigger` (`n8n-nodes-base.googleDriveTrigger`, `specificFolder`/`fileCreated`, 5-min
  poll) → download → same extract/chunk/embed/dedup/insert chain as `ingestion.json`. **Known
  scope limit:** a Drive Trigger fires per-folder, not per-request, so there's no `X-Tenant-Key`
  to resolve a tenant from — this workflow is a **single-tenant template**: `tenant_id` is
  hardcoded in its `Prep` node (`REPLACE_WITH_TENANT_ID`), and onboarding a tenant for Drive
  sync means importing a separate copy of this workflow pointed at that tenant's own folder
  (never share one folder across two tenants' copies). Needs a new `googleDriveOAuth2Api`
  credential (manual n8n UI setup, same "placeholder in git, real cred in n8n" convention as
  F16's Gmail credential).

- **F19 (tenant admin dashboard, Lite):** built in source, **not yet deployed/verified live**.
  New `supabase/10_admin.sql`: `create_tenant(name, voice_slug?)` (generates both the real
  `api_key` and, if a slug is given, a `voice_proxy_key`, returning both **once** as plaintext —
  same "show once, hash forever after" pattern as every other secret in this system) and
  `admin_tenant_overview()` (per-tenant doc count/usage/errors, read-only aggregation over
  existing F3/F9 tables). New env var `ADMIN_API_TOKEN` (no default, fails closed, same
  convention as `WEBHOOK_SECRET`) gates a new `workflows/admin_dashboard.json` — three webhook
  triggers in one file (`GET /admin/tenants`, `POST /admin/tenants`, `POST
  /admin/tenants/revoke`), each behind a `Check Admin Secret` gate on `X-Admin-Token`; grouped
  together since they share one trust boundary distinct from every tenant-facing endpoint.
  **Security correction made while building this:** the plan had `workflows/tenant_dashboard
  .json`'s `/my/*` endpoints reuse `document_delete.json`'s full gate chain (`X-Webhook-Secret`
  *and* `X-Tenant-Key`) — but `/my/*` is meant to be called directly by a tenant's own browser
  (that's the entire point of a self-service dashboard), and `WEBHOOK_SECRET` is an
  operator-only secret that must never reach a tenant's browser (the same reasoning F10 already
  used to justify `/ask-public` existing at all). Fixed before implementation: `tenant_dashboard
  .json`'s four endpoints (`GET /my/documents`, `GET /my/jobs`, `GET /my/usage`, and a new
  `DELETE /my/documents` — a **separate, X-Tenant-Key-only** copy of `document_delete.json`'s
  delete query, not a call to that endpoint, precisely so `document_delete.json` itself can stay
  on the stricter server-to-server gate) authenticate with `X-Tenant-Key` alone. Both
  `admin_dashboard.json` and `tenant_dashboard.json` set `allowedOrigins` (placeholders
  `REPLACE_WITH_ADMIN_PAGE_ORIGIN` / `REPLACE_WITH_TENANT_PAGE_ORIGIN`) to a **specific** origin,
  not `*` — unlike F17's widget, these are authenticated pages hosted on a known domain, so
  F10's original CORS rule applies. New `frontend/admin.html` (master-token gated, session-only
  storage, tenant list + create-tenant form showing the plaintext key **once**) and `frontend/
  tenant.html` (tenant's-own-key gated, session-only storage, documents/jobs/usage views +
  delete button wired to the new endpoint).

**⚠️ Bug found while building F17, now fully fixed repo-wide:** `mcp__n8n-mcp__validate_workflow`
caught that n8n's IF node does not actually support an `isNotEmpty` string operation — the valid
name is `notEmpty`. Fixed in every file touched during F17–F19 (`ingestion.json`, and every node
in `widget_config.json`/`widget_proxy.json`/`ingestion_url.json`/`ingestion_drive.json`/
`admin_dashboard.json`/`tenant_dashboard.json`, which were all authored with the correct
operator from the start), and in a follow-up pass, the remaining four pre-existing occurrences:
`rag_query.json`'s `IF Tenant Resolved` and `IF LangSmith Enabled`, `document_delete.json`'s
`IF Tenant Resolved`, `ask_public_proxy.json`'s `IF Voice Tenant Resolved`, and
`ingestion_status.json`'s `IF Tenant Resolved`. Every workflow in `workflows/` now uses the
correct `notEmpty` operator; all four re-fixed files were re-validated via
`mcp__n8n-mcp__validate_workflow` (each `errorCount:0`, aside from a pre-existing, unrelated
validator false-positive on `rag_query.json`'s `Apply Verdict` node — its heuristic misreads a
legitimate fan-out to two success-path nodes, `Respond` and `Log Verdict`, as a misplaced error
handler; connections were not touched by this fix).

**Known TODOs in F3/F4:** F3's vector-insert error branch is wired but only the bad-file
branch has been exercised.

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
- **Query (F4/F10/F14):** `POST /ask` → (F10: `X-Webhook-Secret` gate; F14: `X-Tenant-Key` →
  `resolve_tenant_id()` gate; F9: validate input, rate-limit) →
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
- **Voice (F7/F10/F14):** static HTML using browser Web Speech API → `/ask-public` webhook (a
  thin, unauthenticated-to-the-browser proxy that resolves the page's public `?tenant=` slug to
  a separate, lower-privilege `voice_proxy_key` and injects both it and `WEBHOOK_SECRET`
  server-side before relaying to `/ask` — the page itself never holds any secret, only a public
  slug). Requires CORS Allowed Origins set on the `/ask-public` Webhook node (specific domains,
  never `*`); `/ask` itself sets no CORS since it's not meant to be called from a browser
  directly.
- **Claude Code ↔ n8n (F1):** the `n8n-mcp` server lets Claude list/create/manage workflows.
- **Monitoring (F16):** `GET /health` (intentionally unauthenticated, no tenant data leaked)
  pings Supabase + Gemini and returns 200 `{"status":"ok"}` or 503 `{"status":"degraded"}` —
  UptimeRobot polls it every 5 min. A daily email and a weekly self-export of every workflow's
  JSON (sanitized, staged outside `workflows/` for manual review) round out F16.

Cross-cutting invariants (these are hard-won "critic findings" — do not regress them):
- **Multi-tenancy (F14, done):** every chunk carries `tenant_id` in metadata;
  `match_documents()` takes `tenant_id` as a **separate required SQL param** (not just a jsonb
  filter) so isolation survives an app-layer bug (`supabase/05_security_hardening.sql`).
  `tenant_id` is now **authenticated**: a `tenants` table (`supabase/06_tenants.sql`) maps a
  SHA-256-hashed `X-Tenant-Key` to a real tenant, resolved server-side by
  `resolve_tenant_id()` — the client can no longer just declare which tenant it is. Chat memory
  key is `{tenant_id}:{session_id}`, not `session_id` alone, so two tenants can never collide
  on the same session. The voice path never holds a tenant's real key — only a public
  `voice_slug`, mapped server-side to a separate `voice_proxy_key`.
- **Prompt-injection defense (F10):** retrieved chunks are wrapped in `<context>…</context>`
  and the system prompt treats context as DATA, not INSTRUCTIONS. The F5 judge's prompt also
  explicitly flags an answer that appears to follow an instruction embedded in context as
  unfaithful (not just factually unsupported).
- **Hallucination guard (F5):** an LLM-as-judge verifies faithfulness. `JUDGE_MODE` env
  switches `blocking` vs `async` (async is default — voice can't afford double latency; a
  judge 429/timeout must never block the user's answer).
- **Observability (F13, done, feedback-attachment best-effort):** every AI Agent/judge call
  traces to LangSmith automatically once `LANGCHAIN_API_KEY` is set (env-var-only, no workflow
  change). A `channel` field (`voice`/`text`) rides alongside `tenant_id` through the whole
  request for trace metadata. Attaching the judge's verdict as LangSmith feedback is unverified
  (no confirmed way to fetch a run's `run_id` from inside the same execution) and fails open —
  the tenant-prefixed `session_id` from F14 is the fallback debugging trail either way.
- **Rate limiting (F9):** per-tenant request counting in a Supabase `usage` table (atomic
  `check_and_increment_rate_limit()`) so one tenant can't exhaust the shared Gemini quota.
  Gemini 429s use n8n Retry-on-Fail (3x, fixed interval — documented deviation from "exponential").
- **Webhook auth (F10):** `/ingest`, `/ingest/status`, `/ask` require an `X-Webhook-Secret`
  header (`WEBHOOK_SECRET` env, no default — fails closed). The only unauthenticated webhook
  is `/ask-public`, a deliberate thin proxy that injects the secret server-side.
- **Data lifecycle (F15, done):** re-ingesting a source deletes its old chunks first; failed
  ingestion jobs clean up their partial chunks. No orphan/duplicate chunks allowed. A tenant can
  be fully deleted (`offboard_tenant()`, hard delete, everywhere) or an individual document
  removed (`DELETE /document`). Chat memory older than 30 days is pruned weekly. A weekly
  JSON export of critical tables backs up outside the n8n Docker volume — a logical export, not
  a real `pg_dump`/`pg_restore` pair; restore is a manual re-insert procedure (see `SETUP.md`
  F15), and it must actually be exercised at least once — an untested backup isn't a backup.

Supabase is the single datastore: `documents` (pgvector), `ingestion_jobs`, `errors`, `usage`,
`judgements`, `tenants`, and Postgres chat memory — all defined via SQL in the SQL Editor.

## Key files

- `README.md` — entry point: overview, architecture diagrams, env var table, quickstart.
  Start here; it points to `SETUP.md` for detail.
- `spec.md` — the source of truth for all features and acceptance criteria. Read the
  relevant F-section before implementing or changing anything.
- `SETUP.md` — interactive build runbook, one section per feature (F1–F19 so far); run SQL
  files and re-import/attach-credentials steps in order.
- `supabase/01_schema.sql` … `10_admin.sql` — run in the Supabase SQL Editor, in
  numeric order (later files alter/replace objects the earlier ones create).
- `workflows/*.json` — importable n8n workflow scaffolds (credential IDs are placeholders to
  reattach after import; `settings.errorWorkflow` is a placeholder workflow-ID reference to the
  F9 error handler; node typeVersions target n8n 2.11.x and may need UI tweaks). Includes F15's
  `document_delete.json`/`data_lifecycle_maintenance.json`, F16's `health_check.json`/
  `daily_usage_summary.json`/`workflow_git_backup.json`, F17's `widget_config.json`/
  `widget_proxy.json` (the only two workflows in this repo with `allowedOrigins: "*"` —
  deliberate, see F17's note above), F18's `ingestion_url.json`/`ingestion_drive.json`
  (`ingestion_drive.json` is a single-tenant template — import one copy per tenant), and F19's
  `admin_dashboard.json`/`tenant_dashboard.json` (both use a specific-origin `allowedOrigins`
  placeholder, not `*` — see F19's note above for why this differs from F17's widget).
- `frontend/widget.js` — F17's embeddable chat widget (single vanilla-JS file, Shadow-DOM
  isolated); embed via `<script src=".../widget.js" data-tenant="..." data-color="..."
  data-title="..." data-endpoint="https://rag.yourdomain.com/webhook"></script>`.
- `frontend/admin.html` / `frontend/tenant.html` — F19's Lite dashboards; each is a
  session-storage-only login (master admin token / tenant's own API key respectively) against
  `admin_dashboard.json` / `tenant_dashboard.json`.
- `docker-compose.yml` — n8n container. Env vars are placeholders to be uncommented as
  features land (WEBHOOK_URL for F6); `RATE_LIMIT_PER_MINUTE` (F9), `WEBHOOK_SECRET` (F10, no
  default), `BACKUP_DIR` (F15, `./backups` bind mount), `LANGCHAIN_*` (F13, safe defaults),
  `N8N_API_KEY`/`WORKFLOW_EXPORT_DIR` (F16, `./workflows-export` bind mount), `OPS_EMAIL_TO`
  (F16), and `ADMIN_API_TOKEN` (F19, no default) are already active.
- `.env` (git-ignored) / `.env.example` — real vs template config.
- `./backups/` (git-ignored, F15) — weekly backup JSON exports; secret-bearing, never commit.
- `./workflows-export/` (git-ignored, F16) — weekly workflow-JSON export staging area; review
  and merge into `workflows/` by hand before committing (n8n cannot `git commit` itself).
- `eval/` — F11 golden-dataset testing harness (`golden_dataset.json`, `run_eval.py`,
  `generate_sample_pdf.py` + the fixture it produces); `upload_langsmith_dataset.py` (F13).

## Conventions

- Secrets live only in `.env` and n8n credentials — never in frontend code or committed
  files. Supabase service-role key stays server-side (n8n) only.
- n8n AI Agent node parameter names drift between versions — set all parameters explicitly
  rather than relying on defaults.
- Free-tier caveats that shape design (see spec.md "Important Notes"): Gemini free tier may
  use data for model improvement (privacy risk for real clients); Web Speech API is
  Chrome/Edge-only; single n8n instance = single point of failure — F16's UptimeRobot monitor
  now gives fast *detection* of that failure mode, not true HA (still needs a paid queue-mode
  setup for that).
