# VoiceRAG Automation

A $0/free-tier, multi-tenant-leaning RAG system built as **n8n workflows** — documents go in
via `/ingest`, questions come out grounded and cited via `/ask` (chat) or a browser voice page
(F7). Claude Code manages the n8n workflows and Supabase SQL that make up almost all of the
actual logic; this repo holds that source (workflow JSON, SQL, static frontends), not a
conventional app codebase.

The full feature spec (F0–F19, with acceptance criteria) lives in [`spec.md`](spec.md). This
file is the entry point; [`SETUP.md`](SETUP.md) is the detailed, one-section-per-feature build
runbook — read this first, then follow `SETUP.md` for the feature you're deploying.

**Current state:** F0–F16 built in source (F13–F16 all landed this pass, out of spec order —
see `CLAUDE.md` for why). F0–F4 have been deployed and verified against live Supabase + Gemini;
F5–F16 are built but not yet deployed live (see `CLAUDE.md` "Current state" for the exact
per-feature breakdown). F17–F19 not started.

## Architecture

**Ingestion** (`POST /ingest` → async 202 + job_id, F3/F9/F10):

```mermaid
flowchart LR
  A[Client] -->|"POST /ingest\n+ X-Webhook-Secret\n+ X-Tenant-Key"| B{Auth OK?}
  B -->|no| B1[403]
  B -->|yes| T{"Tenant key\nresolved?"}
  T -->|no| T1[403]
  T -->|yes| C{Valid input?}
  C -->|no| C1[400]
  C -->|yes| D{Under rate limit?}
  D -->|no| D1[429]
  D -->|yes| E[Respond 202 + job_id]
  E --> F[Extract PDF text]
  F --> G["Split (chunk 1000 / overlap 150)"]
  G --> H[Gemini embeddings]
  H --> I[(Supabase: documents)]
  I --> J["ingestion_jobs: done"]
  H -.failure.-> K[Cleanup partial chunks]
  K --> L["ingestion_jobs: failed"]
```

**Query** (`POST /ask-public` → proxy → `POST /ask`, F4/F5/F9/F10/F14):

```mermaid
flowchart LR
  A["Client / voice.html\n(?tenant=slug)"] -->|"POST /ask-public"| PT["Proxy: resolves\nvoice_slug -> proxy key"]
  PT -->|"X-Webhook-Secret\n+ X-Tenant-Key"| B{Auth OK?}
  B -->|no| B1[403]
  B -->|yes| T{"Tenant key\nresolved?"}
  T -->|no| T1[403]
  T -->|yes| C{"Valid input +\nunder rate limit?"}
  C -->|no| C1["400 / 429"]
  C -->|yes| D["Embed question\n(Gemini embedContent)"]
  D --> E["match_documents(embedding, tenant_id)\ntenant_id is a required SQL param"]
  E --> F[Build Context]
  F --> G["AI Agent (gemini-flash-latest)\n+ Postgres chat memory\n(session key: tenant_id:session_id)"]
  G --> H["Hallucination judge (F5)\nasync or blocking"]
  H --> I["Respond: { answer, sources[] }"]
```

Cross-cutting invariants that shape both flows (rate limiting, header auth, prompt-injection
defense, tenant isolation, the hallucination guard) are documented in `CLAUDE.md`'s
"Architecture" section — read that before changing any workflow.

## Environment variables

Copy `.env.example` to `.env` and fill these in. n8n *credentials* (Supabase API, Postgres,
Google Gemini) are stored inside n8n itself, not in `.env` — see the Quickstart below.

| Variable | Feature | Default | Notes |
|---|---|---|---|
| `N8N_ENCRYPTION_KEY` | F0 | *(required)* | `openssl rand -hex 16`. Back this up — losing it locks all n8n credentials. |
| `GENERIC_TIMEZONE` | F0 | `Asia/Karachi` | Used by schedule/cron nodes. |
| `N8N_API_KEY` | F1 | *(required)* | n8n **Settings → n8n API → Create an API key**. |
| `JUDGE_MODE` | F5 | `async` | `blocking` swaps in a safe fallback when the hallucination judge flags an answer unfaithful; `async` logs the verdict without adding latency (voice-safe). |
| `RATE_LIMIT_PER_MINUTE` | F9 | `10` | Max requests per `tenant_id` per 60s window (`check_and_increment_rate_limit()`). |
| `WEBHOOK_SECRET` | F10 | *(required, no default)* | Sent as `X-Webhook-Secret` on `/ingest`, `/ingest/status`, `/ask`. Unset = every request 403s (fails closed, not open). |
| `WEBHOOK_URL` | F6 | `http://localhost:5678` | Set to your tunnel's HTTPS URL once F6 is stood up, so n8n generates correct production webhook URLs. |
| `BACKUP_DIR` | F15 | `/home/node/backups` | Where the weekly backup workflow writes its JSON export inside the container; bind-mounted to `./backups` on the host. Treat like `.env` — secret-bearing, git-ignored. |
| `LANGCHAIN_TRACING_V2` / `LANGCHAIN_ENDPOINT` / `LANGCHAIN_API_KEY` / `LANGCHAIN_PROJECT` | F13 | `false` / `https://api.smith.langchain.com` / unset / `voicerag-automation` | LangSmith observability. Safe to leave unset — `docker-compose.yml` passes safe defaults so tracing stays off until `LANGCHAIN_API_KEY` is set and tracing is flipped to `true`. |
| `OPS_EMAIL_TO` | F16 | unset | Operator inbox for the daily usage-summary email (Gmail node). |
| `WORKFLOW_EXPORT_DIR` | F16 | `/home/node/workflows-export` | Staging directory for the weekly workflow-JSON export; bind-mounted to `./workflows-export` on the host, git-ignored — review/merge into `workflows/` by hand before committing. |

## Quickstart

Gets the current system (F0–F5, F9, F10, F14 baked into the same workflow files — there's no
"core only" subset to deploy separately) running end-to-end. Voice (F7), the tunnel (F6), and
the eval harness (F11) are optional add-ons on top; see `SETUP.md` for those.

1. **n8n:** `docker compose up -d`, open <http://localhost:5678>, create the owner account.
2. **Supabase:** create a free project, then run `supabase/01_schema.sql` through
   `06_tenants.sql` **in numeric order** in the SQL Editor (later files alter objects the
   earlier ones create).
3. **n8n credentials** (**Settings → Credentials → New**): Supabase API (project URL +
   `service_role` key), Postgres (Supabase connection string, SSL required), Google
   Gemini(PaLM) API (Google AI Studio key).
4. **`.env`:** set `N8N_ENCRYPTION_KEY`, `N8N_API_KEY` (Settings → n8n API), `JUDGE_MODE`,
   `RATE_LIMIT_PER_MINUTE`, and `WEBHOOK_SECRET` (`openssl rand -hex 16`), then
   `docker compose up -d` again so the container picks them up.
5. **Onboard a tenant** (F14 — required, `/ingest` and `/ask` 403 without one): pick a random
   key (`openssl rand -hex 24`), then in the Supabase SQL Editor:
   ```sql
   insert into tenants (name, api_key_hash, voice_slug, voice_proxy_key)
   values ('Quickstart', encode(digest('<your raw key>', 'sha256'), 'hex'), 'quickstart', null);
   ```
6. **Import workflows**, in this order, attaching credentials to each import and setting
   `settings.errorWorkflow` on the last three to the first one's real ID:
   `error_handler.json` → `ingestion.json` → `ingestion_status.json` → `rag_query.json` →
   `ask_public_proxy.json`. Activate all five.
7. **Test:**
   ```bash
   curl -i -X POST http://localhost:5678/webhook/ingest \
     -H "X-Webhook-Secret: <your WEBHOOK_SECRET>" -H "X-Tenant-Key: <your raw key>" \
     -F "file=@eval/sample_docs/ma_enterprises_handbook.pdf" \
     -F "source=ma_enterprises_handbook.pdf"
   # poll http://localhost:5678/webhook/ingest/status?job_id=<job_id> until status=done

   curl -s -X POST http://localhost:5678/webhook/ask \
     -H "Content-Type: application/json" -H "X-Webhook-Secret: <your WEBHOOK_SECRET>" \
     -H "X-Tenant-Key: <your raw key>" \
     -d '{"question":"How many days of PTO do full-time employees get?","session_id":"quickstart-1"}'
   ```
   Expect a grounded, cited answer mentioning 18 days.

Done when that `/ask` call returns a real answer. From here, `SETUP.md` has full sections for
F6 (tunnel), F7 (voice page), F8 (Vapi, deferred), F9–F11 (already in the workflows you just
imported, but with their own test/verify steps), F12+, F14 (tenant isolation testing), and F15
(document delete, tenant offboarding, backups — run `07_data_lifecycle.sql` and import
`document_delete.json` + `data_lifecycle_maintenance.json` when you get there).

## Repo layout

- `spec.md` — full feature spec (F0–F19) with acceptance criteria; the source of truth.
- `SETUP.md` — detailed build runbook, one section per feature.
- `CLAUDE.md` — session context for Claude Code: current state, architecture, conventions.
- `supabase/*.sql` — run in numeric order in the Supabase SQL Editor.
- `workflows/*.json` — importable n8n workflow scaffolds (credential IDs are placeholders).
- `frontend/voice.html` — the F7 voice page.
- `eval/` — F11 golden-dataset testing harness; `upload_langsmith_dataset.py` (F13) uploads it
  to LangSmith.
- `docker-compose.yml`, `.env.example` — n8n container + config template.
- `./backups/` (git-ignored, F15) — weekly data export; `./workflows-export/` (git-ignored,
  F16) — weekly workflow-JSON export staging area, reviewed/merged into `workflows/` by hand.
