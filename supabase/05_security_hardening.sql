-- VoiceRAG Automation — F10: SQL-level tenant isolation hardening.
-- Run after 01-04. This REPLACES the F2 match_documents() signature: tenant_id becomes a
-- required, separate parameter (not just an optional jsonb filter key), so isolation
-- survives an app-layer bug that forgets to include tenant_id in the filter. A call without
-- it now fails outright (undefined function), instead of silently searching across all
-- tenants' documents.
--
-- The old 3-arg signature is dropped, not just superseded, so no caller can accidentally
-- keep using the soft/optional form — "two walls" only works if the weak wall is gone.

drop function if exists match_documents(vector(3072), int, jsonb);

create or replace function match_documents (
  query_embedding vector(3072),
  tenant_id text,
  match_count int default 5,
  filter jsonb default '{}'
) returns table (
  id         bigint,
  content    text,
  metadata   jsonb,
  similarity float
)
language plpgsql
as $$
begin
  return query
  select
    d.id,
    d.content,
    d.metadata,
    1 - (d.embedding <=> query_embedding) as similarity
  from documents d
  where d.metadata->>'tenant_id' = tenant_id
    and d.metadata @> filter
  order by d.embedding <=> query_embedding
  limit match_count;
end;
$$;

-- NOTE: the n8n Supabase Vector Store node's built-in "load" (retrieve) mode calls this RPC
-- with a fixed (query_embedding, match_count, filter) arg shape and cannot pass a 4th param,
-- so `workflows/rag_query.json` no longer uses that node for retrieval — it calls Gemini's
-- embedContent REST API directly, then this function via an explicit Postgres query. The
-- insert-mode vector store node (ingestion) does not call match_documents at all, so
-- `workflows/ingestion.json` is unaffected by this change.
