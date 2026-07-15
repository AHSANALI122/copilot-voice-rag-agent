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

## F5 — Hallucination guard (verify loop, in `workflows/rag_query.json`)

A second Gemini call (LLM-as-judge) scores each answer's faithfulness to the retrieved
context. `JUDGE_MODE` (env) switches behaviour:

- **`async` (default)** — the answer is returned immediately; the judge runs on a parallel
  branch that only writes a `judgements` row. Zero added user latency (voice-safe).
- **`blocking`** — the judge runs *before* the response; if it rules the answer unfaithful,
  the answer is replaced with a safe fallback and `sources[]` is emptied. Also logged.

The judge **fails open**: a judge 429/timeout (`Judge Error` path) or a non-JSON reply
(`Parse Verdict` try/catch) is treated as faithful, so a judge problem is never user-facing.

1. **[you]** In the Supabase **SQL Editor**, run `supabase/03_judgements.sql`.
2. **[you]** Set `JUDGE_MODE` in `.env` (`async` or `blocking`) and recreate the container so
   n8n picks it up: `docker compose up -d` (the compose file already passes `JUDGE_MODE`,
   defaulting to `async`). Confirm inside n8n that `{{ $env.JUDGE_MODE }}` resolves.
3. **[you/claude]** Re-import `workflows/rag_query.json` (it now contains the judge subgraph:
   `Prep Judge → Mode Switch → Judge Chain → Parse Verdict / Judge Error → Verdict Router →
   Apply Verdict → Respond / Log Verdict`). Re-attach credentials to the **new** nodes:
   - `Judge Model` → **Google Gemini (PaLM) API**
   - `Log Verdict` → **Supabase Postgres**
   (`Judge Chain` has no credential — it borrows the connected `Judge Model`.)

Test:
```bash
# async (default): answer returns fast; a judgements row appears shortly after
curl -s -X POST http://localhost:5678/webhook/ask \
  -H "Content-Type: application/json" \
  -d '{"question":"What does the document say about X?","session_id":"judge-async","tenant_id":"default"}'
# then in Supabase: select * from judgements order by created_at desc limit 5;

# blocking: flip JUDGE_MODE=blocking in .env, docker compose up -d, then ask again.
# A well-grounded question -> normal cited answer; a deliberately unsupported answer ->
# the safe fallback string with empty sources[].
```
Done when: **[async]** answer latency ≈ the pre-F5 latency and a verdict row is logged after
the response; **[blocking]** an unfaithful answer is replaced by the fallback; **[both]** a
forced judge failure (e.g. temporarily break `Judge Model`'s model name) still returns the
user's answer and logs `judge_error=true`.

> Verify at deploy: with `responseMode: responseNode`, n8n flushes the HTTP response the
> moment the `Respond` node runs and keeps executing the async judge branch after. Confirm the
> async `/ask` returns before the judge finishes (watch the execution timeline). If this
> instance instead holds the response until the whole workflow completes, split the judge into
> a fire-and-forget `Execute Workflow` sub-workflow (see plan "Notes / risks").

---

## F6 — Public tunnel (Cloudflare)

Goal: reach n8n's `/webhook/ask` over stable HTTPS from the public internet (the voice page
in F7 can't call a `localhost` webhook), and make n8n emit **production** webhook URLs.

> **[you]** First activate the `/ask` workflow (toggle **Active** in the n8n UI). The
> production path `/webhook/ask` only exists while the workflow is active; the `/webhook-test/`
> path is one-shot for the editor. All tunnel testing below hits the production path.

**Install cloudflared** (Windows):
```powershell
winget install --id Cloudflare.cloudflared
# or download cloudflared.exe from github.com/cloudflare/cloudflared/releases
cloudflared --version
```

### Option A (quick tunnel — interim testing only)
```bash
cloudflared tunnel --url http://localhost:5678
```
Prints `https://<random>.trycloudflare.com`. Use it to smoke-test end-to-end **now**. The URL
changes on every restart, so it is not the final answer — do not bake it into the voice page.

### Option B (named tunnel — stable URL, satisfies the acceptance criteria)
Requires a free Cloudflare account and a domain managed by Cloudflare (a cheap domain is fine).
```bash
cloudflared tunnel login                         # opens browser; authorize your domain
cloudflared tunnel create voicerag               # creates a tunnel + credentials JSON, prints the tunnel UUID
cloudflared tunnel route dns voicerag rag.yourdomain.com
```
Create a config file so the tunnel forwards to n8n. On Windows it lives at
`C:\Users\<you>\.cloudflared\config.yml`:
```yaml
tunnel: voicerag
credentials-file: C:\Users\<you>\.cloudflared\<TUNNEL-UUID>.json
ingress:
  - hostname: rag.yourdomain.com
    service: http://localhost:5678
  - service: http_status:404
```
Run it in the foreground to verify:
```bash
cloudflared tunnel run voicerag
```

**Auto-start on reboot** (the acceptance-criteria line item) — install as a Windows service so
the tunnel survives a restart:
```powershell
# Run PowerShell as Administrator. Uses the config.yml above.
cloudflared service install
Start-Service cloudflared
Get-Service cloudflared        # should show Running
```

### Point n8n at the tunnel
1. **[you]** In `.env`, set `WEBHOOK_URL=https://rag.yourdomain.com` (named) or the
   `trycloudflare.com` URL (quick), then recreate the container:
   ```bash
   docker compose up -d
   ```
   The compose file already passes `WEBHOOK_URL` (defaulting to `http://localhost:5678` when
   unset), so this just overrides the base URL n8n prints.
2. **[you]** In the n8n UI, open the `/ask` webhook node — the **Production URL** should now
   read `https://rag.yourdomain.com/webhook/ask`, not a `localhost` URL.

**Test** (from a device off your LAN — e.g. a phone on cellular, or any external host):
```bash
curl -X POST https://rag.yourdomain.com/webhook/ask \
  -H "Content-Type: application/json" \
  -d '{"question":"What does the document say about X?","session_id":"tunnel-1"}'
```
Done when: the external HTTPS call returns a grounded, cited answer; the n8n UI shows the
production (not `-test`) webhook URL built from `WEBHOOK_URL`; and after a machine reboot the
`cloudflared` service is Running and the same URL still resolves (named tunnel).

---

## F7 — Voice agent (`frontend/voice.html`)

A single self-contained page (no external scripts/fonts/images): 🎤 → browser **Web Speech**
STT → POST to the `/ask` webhook → answer rendered with source chips and spoken back via
`speechSynthesis`. Includes an **EN / اردو** toggle (default EN — Urdu STT is weaker), a
per-browser `session_id` in `localStorage` (memory continuity), a mute toggle, and a text box
that always works as a fallback when the mic is denied or unsupported (non-Chromium).

### 1. Set the webhook CORS origin (the demo-day bug)
`workflows/rag_query.json` ships with the `/ask` webhook's **Allowed Origins (CORS)** set to
the placeholder `REPLACE_WITH_VOICE_PAGE_ORIGIN`. Replace it with the **exact origin** the page
is served from — scheme + host + optional port, no path — and re-import / save the workflow:
- hosted: `https://<user>.github.io` or your Cloudflare Pages origin
- local testing via a static server: `http://localhost:8000`
- multiple: comma-separate them, e.g. `https://<user>.github.io,http://localhost:8000`

Never use `*` — it defeats the point and is the exact bug the spec calls out.

> `file://` has origin `null` and can't be safely allow-listed. To test locally, serve the
> folder instead: `python -m http.server 8000` then open `http://localhost:8000/voice.html`.

### 2. Host the page
Deploy `frontend/voice.html` to any static host (GitHub Pages, Cloudflare Pages, Netlify). Its
public origin is what you put in step 1.

### 3. Point the page at your tunnel
Open the page, click **⚙**, and paste the F6 `/ask` URL (e.g.
`https://rag.yourdomain.com/webhook/ask`). It's saved in `localStorage`, so quick-tunnel URL
churn (F6) is a one-field fix — no redeploy. (You can also edit `DEFAULT_ENDPOINT` at the top
of the file before hosting.)

**Test** (in Chrome or Edge):
```
1. EN toggle → 🎤 → ask a question about an ingested doc → hear the spoken answer + see chips.
2. اردو toggle → repeat (expect lower STT accuracy).
3. Deny the mic permission → the hint appears and the text box still sends questions.
4. End-to-end under ~8s with JUDGE_MODE=async (F5).
```
Done when: spoken question → spoken, cited answer in both languages; a follow-up on the same
browser (same `session_id`) remembers context; mic-deny degrades to text. **Verify the CORS
guard:** from the devtools console of a *different*, non-allow-listed site, run
`fetch("https://rag.yourdomain.com/webhook/ask",{method:"POST",headers:{"Content-Type":"application/json"},body:"{}"})`
— the browser must block it with a CORS error, proving the allow-list is specific, not `*`.

---

## F8 — Voice agent (Vapi) — DEFERRED

Optional phone-quality voice (Deepgram STT + pro TTS on Vapi's $10 free credits). **Not
built** — F7 is the shipping voice path. The build plan (assistant setup, the `/ask-vapi`
adapter that maps Vapi's Custom-LLM contract to our `{question, session_id}` shape, and the
F7 fallback) lives in [`docs/F8-vapi.md`](docs/F8-vapi.md). Pick it up only after F7 is
verified end-to-end.

---

## Commit the workflows

After building/verifying, export each workflow from n8n (or via n8n-mcp) and commit the JSON
under `workflows/` so the logic lives in git, not only inside the n8n Docker volume.
