-- VoiceRAG Automation — F9: Error logging + per-tenant rate limiting.
-- Run in the Supabase SQL Editor after 01-03.

create table if not exists errors (
  id            bigserial primary key,
  tenant_id     text,
  workflow_name text,
  node_name     text,
  message       text,
  execution_id  text,
  created_at    timestamptz not null default now()
);

create index if not exists errors_tenant_created
  on errors (tenant_id, created_at desc);

create table if not exists usage (
  tenant_id     text        not null,
  window_start  timestamptz not null,
  request_count int         not null default 0,
  primary key (tenant_id, window_start)
);

-- Atomic check-and-increment in one statement: a check-then-write done as two separate
-- n8n Postgres nodes would race under concurrent requests (two executions could both read
-- "under limit" before either writes), silently defeating the limit. Fixed-size windows
-- aligned to p_window_seconds (e.g. 60s) — simple, not a sliding window, good enough at
-- this scale.
create or replace function check_and_increment_rate_limit (
  p_tenant_id text,
  p_limit int default 10,
  p_window_seconds int default 60
) returns boolean
language plpgsql
as $$
declare
  v_window_start timestamptz;
  v_count int;
begin
  v_window_start := to_timestamp(floor(extract(epoch from now()) / p_window_seconds) * p_window_seconds);

  insert into usage (tenant_id, window_start, request_count)
  values (p_tenant_id, v_window_start, 1)
  on conflict (tenant_id, window_start)
  do update set request_count = usage.request_count + 1
  returning request_count into v_count;

  return v_count <= p_limit;
end;
$$;
