-- VoiceRAG Automation — F3: Async ingestion job tracking
-- Run in the Supabase SQL Editor after 01_schema.sql.

create table if not exists ingestion_jobs (
  job_id       uuid primary key default gen_random_uuid(),
  tenant_id    text not null default 'default',
  source       text not null,                 -- original filename / URL
  status       text not null default 'pending'
                 check (status in ('pending','processing','done','failed')),
  chunks_count int  not null default 0,
  error        text,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);

create index if not exists ingestion_jobs_tenant_status
  on ingestion_jobs (tenant_id, status);

-- Keep updated_at fresh on every status transition.
create or replace function set_updated_at() returns trigger
language plpgsql as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

drop trigger if exists trg_ingestion_jobs_updated_at on ingestion_jobs;
create trigger trg_ingestion_jobs_updated_at
  before update on ingestion_jobs
  for each row execute function set_updated_at();
