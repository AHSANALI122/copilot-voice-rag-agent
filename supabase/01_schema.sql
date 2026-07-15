-- VoiceRAG Automation — F2: Vector store schema
-- Run this in the Supabase SQL Editor (once per project).
--
-- Embedding dim = 3072 to match Gemini `gemini-embedding-001` (its default output).
-- NOTE: the original spec targeted `text-embedding-004` (768 dims), but that model is
-- not available on current Google AI Studio keys. `gemini-embedding-001` is used instead.
-- The n8n embeddings node cannot set `outputDimensionality`, so we store the native 3072.
-- pgvector ANN indexes (hnsw/ivfflat) cap at 2000 dims, so there is intentionally NO ANN
-- index on `embedding` — cosine search runs as an exact scan (higher quality, fine at the
-- free-tier / demo scale here). If the corpus grows large, switch to `halfvec(3072)` with
-- an hnsw `halfvec_cosine_ops` index.

create extension if not exists vector;

create table if not exists documents (
  id        bigserial primary key,
  content   text,
  metadata  jsonb,
  embedding vector(3072)
);

-- Speeds up the metadata @> filter (tenant_id / source lookups, dedup deletes).
create index if not exists documents_metadata_gin
  on documents using gin (metadata);

-- Similarity search used by the n8n Supabase Vector Store node (retrieve mode).
-- `filter` supports metadata containment, e.g. {"tenant_id":"default","source":"policy.pdf"}.
create or replace function match_documents (
  query_embedding vector(3072),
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
  where d.metadata @> filter
  order by d.embedding <=> query_embedding
  limit match_count;
end;
$$;

-- NOTE (deferred to F14): a hardened variant will add `tenant_id` as a separate
-- REQUIRED parameter with a hard WHERE clause, so tenant isolation survives an
-- app-layer bug. For F1–F4 the jsonb `filter` form above is sufficient.
