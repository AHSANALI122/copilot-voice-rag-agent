# Setup Runbook — F1–F4 (Core RAG Loop)

This is the step-by-step build guide for the core pipeline. Steps marked **[you]** are
interactive (browser / external accounts) and must be done by a human; steps marked
**[claude]** can be driven by Claude Code once the prerequisites exist.

Prerequisite: F0 done — `docker compose up -d` and n8n reachable at http://localhost:5678.

---

## F1 — Connect Claude Code to n8n

1. **[you]** Open http://localhost:5678 and create the owner account (first run only).
2. **[you]** Go to **Settings → n8n API → Create an API key**. Copy the key into `.env` as
   `N8N_API_KEY=...` (git-ignored).
3. **[you/claude]** Check for a duplicate registration, then register the MCP server:
   ```bash
   claude mcp list
   claude mcp add n8n-mcp \
     -e N8N_API_URL=http://localhost:5678 \
     -e N8N_API_KEY=<your-key> \
     -- npx n8n-mcp
   ```
4. **[you]** Restart the Claude Code session so the `n8n-mcp` tools load.

Done when: "list my n8n workflows" works in Claude Code, and Claude can create a workflow
that shows up in the n8n UI.

---

## F2 — Supabase vector store

1. **[you]** Create a free project at supabase.com. From **Project Settings**, record:
   - Project URL (`https://xxxx.supabase.co`)
   - `service_role` key (**Settings → API**)
   - Postgres connection string (**Settings → Database → Connection string / URI**)
2. **[you]** In the **SQL Editor**, run `supabase/01_schema.sql` then
   `supabase/02_ingestion_jobs.sql`.
3. **[you]** In n8n (**Settings → Credentials → New**) create three credentials:
   | Credential type | Fields |
   |---|---|
   | Supabase API | Host = project URL, Service Role Secret = `service_role` key |
   | Postgres | Host/DB/User/Password/Port from the Supabase connection string, SSL = require |
   | Google Gemini (PaLM) API | API key from Google AI Studio |

Done when: the tables + `match_documents` exist and all three credentials are saved.

---

## F3 — Ingestion workflow (`workflows/ingestion.json`)

**[claude via n8n-mcp]** or **[you]** import `workflows/ingestion.json`, then attach the
Supabase / Postgres / Gemini credentials to the credential-bearing nodes.

Flow: `Webhook POST /ingest` → `Code (make job_id)` → `Postgres insert job (pending)` →
`Respond 202 {job_id}` → `Postgres set processing` → `Postgres delete old chunks for source`
→ `Extract From File` → `Supabase Vector Store (insert)` fed by `Default Data Loader` +
`Recursive Character Text Splitter (1000/150)` + `Gemini Embeddings (gemini-embedding-001,
3072-dim)` → `Postgres set done + chunks_count`. **Error branches:** a bad/unreadable file
ends as a `failed` job + HTTP 400; a mid-processing (embedding/insert) failure deletes any
partial chunks for the `job_id` and marks the job `failed`.

Also import `workflows/ingestion_status.json` — `Webhook GET /ingest/status` → `Postgres
select` → `Respond`.

Test:
```bash
# kick off ingestion (returns 202 immediately)
curl -i -X POST http://localhost:5678/webhook/ingest \
  -F "file=@sample.pdf" -F "source=sample.pdf"
# poll status
curl "http://localhost:5678/webhook/ingest/status?job_id=<JOB_ID>"
```
Done when: immediate 202+job_id; status goes pending→processing→done; a bad file ends
`failed` with zero leftover chunks; re-ingesting the same file does not double the chunk count.

---

## F4 — RAG query workflow (`workflows/rag_query.json`)

**[claude via n8n-mcp]** or **[you]** import `workflows/rag_query.json` and attach credentials.

Flow: `Webhook POST /ask` → `Supabase Vector Store (load, top-5)` (with `gemini-embedding-001`
embeddings) → `Build Context` Code node (assembles the `<context>` block + a de-duplicated
`sources[]` list, dropping chunks below a relevance score floor) → `AI Agent`
(`gemini-flash-latest` chat model + Postgres Chat Memory keyed on `session_id`, answers only
from context) → `Respond {answer, sources[]}`. The response returns the structured
`sources[]` array; on an out-of-scope refusal it is emptied so citations only appear when the
answer is actually grounded.

Test:
```bash
curl -X POST http://localhost:5678/webhook/ask \
  -H "Content-Type: application/json" \
  -d '{"question":"What does the document say about X?","session_id":"demo-1"}'
```
Done when: an in-scope question returns a cited answer; an out-of-scope question is refused;
a follow-up on the same `session_id` remembers context.

---

## Commit the workflows

After building/verifying, export each workflow from n8n (or via n8n-mcp) and commit the JSON
under `workflows/` so the logic lives in git, not only inside the n8n Docker volume.
