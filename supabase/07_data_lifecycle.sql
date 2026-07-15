-- VoiceRAG Automation — F15: Data lifecycle (offboarding + chat-memory pruning).
-- Run in the Supabase SQL Editor after 01-06.
--
-- Document delete-by-source and re-ingest dedup are NOT here -- they already exist
-- (ingestion.json's "PG - Delete Old Chunks (dedup)" node, reused verbatim by the new
-- document_delete.json workflow). This file only adds tenant offboarding and chat-memory
-- pruning, which had no home yet.

-- Hard-deletes every row associated with a tenant, including the tenants row itself --
-- distinct from F14's tenants.revoked_at (a temporary suspend/rotate-key mechanism). Spec's
-- own framing ("client ka data rakhna legal risk hai") calls for the account record itself to
-- go too, not just be marked revoked, so this is irreversible by design.
--
-- Design choice: `errors` rows are KEPT (operational/system log, not the tenant's own content,
-- low legal-retention risk) -- only `judgements` (stores the tenant's actual Q&A content) is
-- deleted alongside the tenant's documents/jobs/usage/chat-history rows. Flip this if a
-- stricter interpretation is wanted.
create or replace function offboard_tenant (p_tenant_id uuid) returns void
language plpgsql
as $$
declare
  v_tenant_text text := p_tenant_id::text;
begin
  delete from documents where metadata->>'tenant_id' = v_tenant_text;
  delete from ingestion_jobs where tenant_id = v_tenant_text;
  delete from judgements where tenant_id = v_tenant_text;
  delete from usage where tenant_id = v_tenant_text;

  -- n8n_chat_histories is auto-created by n8n's Postgres Chat Memory node (memoryPostgresChat),
  -- not governed by any SQL file in this repo. Its session_id column is certain (it's the
  -- field the node explicitly manages, keyed here as '{tenant_id}:{session_id}' since F14) --
  -- only guard against the table not existing yet (e.g. no /ask request has ever run).
  if to_regclass('public.n8n_chat_histories') is not null then
    execute format(
      'delete from n8n_chat_histories where session_id like %L',
      v_tenant_text || ':%'
    );
  end if;

  delete from tenants where id = p_tenant_id;
end;
$$;
-- Usage: select offboard_tenant('<tenant uuid>');

-- Prunes chat-memory rows older than p_days. CAVEAT (verify before relying on this in
-- production): n8n_chat_histories' exact columns are not controlled by this repo's SQL and can
-- vary by n8n version. This function looks for a timestamp-like column itself
-- (created_at / createdAt / timestamp, in that order) and prunes on whichever it finds; if none
-- exist, it raises a clear NOTICE instead of silently doing nothing or guessing wrong, so a
-- missing timestamp column is visible in n8n's execution log rather than a silent no-op.
create or replace function prune_chat_memory (p_days int default 30) returns void
language plpgsql
as $$
declare
  v_col text;
begin
  if to_regclass('public.n8n_chat_histories') is null then
    raise notice 'prune_chat_memory: n8n_chat_histories does not exist yet, nothing to prune';
    return;
  end if;

  select column_name into v_col
  from information_schema.columns
  where table_schema = 'public'
    and table_name = 'n8n_chat_histories'
    and column_name in ('created_at', 'createdAt', 'timestamp')
  order by array_position(array['created_at','createdAt','timestamp'], column_name)
  limit 1;

  if v_col is null then
    raise notice 'prune_chat_memory: no timestamp-like column found on n8n_chat_histories -- '
      'inspect the live schema (\d n8n_chat_histories) and adjust this function before relying '
      'on age-based pruning';
    return;
  end if;

  execute format(
    'delete from n8n_chat_histories where %I < now() - (%L || '' days'')::interval',
    v_col, p_days
  );
end;
$$;
-- Usage: select prune_chat_memory(30);
