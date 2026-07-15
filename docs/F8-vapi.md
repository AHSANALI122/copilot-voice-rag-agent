# F8 — Voice Agent (Vapi) — DEFERRED

**Status: not built.** F7 (free, browser Web Speech) is the shipping voice path. F8 is the
optional phone-quality upgrade from `spec.md` and is intentionally deferred until F7 is
verified end-to-end. This file is the build plan for when we pick it up — no workflow or
frontend changes have been made for it yet.

## Why deferred
- F7 already satisfies the core "ask by voice, get a cited answer" requirement at $0.
- Vapi runs on **$10 of free credits** (Deepgram STT + professional TTS) — a finite budget
  better spent once the RAG loop and judge (F5) are proven, not during iteration.
- It adds a second, external moving part (Vapi ↔ our webhook contract) whose payload shape
  must be adapted; not worth carrying until the thing it wraps is stable.

## What it adds over F7
- Professional STT (Deepgram) + natural TTS instead of the browser's built-in engines.
- Phone-call quality and, optionally, an actual phone number.
- Handles barge-in / turn-taking that Web Speech does not.

## Build outline (when resumed)
1. **[you]** Create an account at vapi.ai and a new **Assistant**.
2. **[you]** Point the assistant's **Custom LLM / Server URL** at our RAG webhook via the F6
   tunnel. Vapi expects an LLM-style contract, **not** our `{ question, session_id }` shape —
   so add a thin adapter rather than pointing it straight at `/ask`:
   - New n8n webhook **`/ask-vapi`** that:
     - maps Vapi's request (its `messages[]` / last user turn, and call/session id) →
       `{ question, session_id, tenant_id }`,
     - calls the same retrieval + agent + judge path as `/ask` (reuse the F4/F5 subgraph, or
       `Execute Workflow` into it),
     - maps `{ answer, sources[] }` back into the response shape Vapi expects (streamed or
       single message per Vapi's Custom LLM spec).
   - Keep `session_id = {tenant}:{vapi_call_id}` so memory continuity (F5/F14) still works.
3. **[you]** Set the assistant's system prompt to defer entirely to our returned answer (Vapi
   should not re-reason over the content — grounding + the F5 judge already happened upstream).
4. **CORS / auth:** `/ask-vapi` is server-to-server (Vapi → tunnel), so the browser CORS
   allow-list from F7 does not apply; instead protect it with a shared secret / header-auth
   credential on the webhook node.

## Fallback story (acceptance criterion)
When Vapi credits run out, the system falls back to **F7** (free browser voice) — a UI/config
switch, no data migration: both paths hit the same retrieval + answer pipeline. Document the
switch wherever the voice entry point is surfaced.

## Acceptance criteria (from `spec.md`, deferred)
- [ ] A Vapi web call returns RAG answers as voice.
- [ ] On credit exhaustion, the system falls back to the F7 free option.

## Confirm before building
- Vapi's current **Custom LLM / Server URL** request & response schema (and whether streaming
  is required) — verify against Vapi's live docs at build time; it drives the `/ask-vapi`
  adapter mapping.
