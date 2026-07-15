-- VoiceRAG Automation — F5: Hallucination Guard verdict log.
-- Run this in the Supabase SQL Editor (once per project).
--
-- The F4 /ask workflow gains an LLM-as-judge that scores each answer's faithfulness
-- to the retrieved context. Every verdict is written here regardless of JUDGE_MODE:
--   - blocking: verdict is applied (answer swapped for a safe fallback on faithful=false)
--     BEFORE the response, and also logged here.
--   - async (default): the answer is returned immediately and the judge runs on a parallel
--     branch whose ONLY side effect is a row in this table (never user-facing).
-- This keeps F5 self-contained until F13 (LangSmith) lands; the table stays a cheap,
-- durable record either way.

create table if not exists judgements (
  id          bigserial primary key,
  tenant_id   text        not null default 'default',
  session_id  text,
  question    text,
  answer      text,
  faithful    boolean,                    -- judge verdict; NULL only if never parsed
  reason      text,                       -- judge's short justification
  mode        text        not null,       -- 'blocking' | 'async' (JUDGE_MODE at request time)
  parse_error boolean     not null default false,  -- judge returned non-JSON -> failed open
  judge_error boolean     not null default false,  -- judge call itself failed (429/timeout) -> failed open
  created_at  timestamptz not null default now()
);

-- Recent-verdicts-per-tenant is the common read (dashboards, spot checks).
create index if not exists judgements_tenant_created
  on judgements (tenant_id, created_at desc);
