-- VoiceRAG Automation — F19: Tenant admin dashboard (Lite).
-- Run in the Supabase SQL Editor after 01-09.
--
-- Replaces "onboard a tenant via raw SQL insert" with a callable function the admin webhook
-- (workflows/admin_dashboard.json) can invoke. Revocation/offboarding already exist
-- (tenants.revoked_at from F14, offboard_tenant() from F15) -- this file only adds tenant
-- creation and an admin overview read, which had no home yet.

create or replace function create_tenant (p_name text, p_voice_slug text default null)
returns table (
  id uuid,
  name text,
  api_key text,
  voice_slug text,
  voice_proxy_key text
)
language plpgsql
as $$
declare
  v_api_key text := encode(gen_random_bytes(24), 'hex');
  v_voice_proxy_key text := case when p_voice_slug is not null
    then encode(gen_random_bytes(24), 'hex') else null end;
  v_id uuid;
begin
  insert into tenants (name, api_key_hash, voice_slug, voice_proxy_key)
  values (p_name, encode(digest(v_api_key, 'sha256'), 'hex'), p_voice_slug, v_voice_proxy_key)
  returning tenants.id into v_id;

  -- v_api_key/v_voice_proxy_key are returned here, ONCE, as plaintext -- the same "show once,
  -- never store" pattern as every other secret in this system (mirrors api_key_hash's own
  -- "hash, never plaintext" comment in 06_tenants.sql). The caller (admin_dashboard.json) must
  -- surface these to the operator immediately; they are not retrievable again afterwards.
  return query select v_id, p_name, v_api_key, p_voice_slug, v_voice_proxy_key;
end;
$$;
-- Usage: select * from create_tenant('Acme Corp', 'acme');

-- Per-tenant summary for the admin overview screen: document count, usage, and error count,
-- each already available from existing tables (F3 ingestion_jobs/documents, F9 usage/errors) --
-- this is purely a read-side aggregation, no new source-of-truth data.
create or replace function admin_tenant_overview ()
returns table (
  tenant_id text,
  name text,
  revoked boolean,
  document_count bigint,
  usage_last_30d bigint,
  errors_last_30d bigint,
  created_at timestamptz
)
language sql
stable
as $$
  select
    t.id::text,
    t.name,
    (t.revoked_at is not null),
    (select count(distinct d.metadata->>'source') from documents d
      where d.metadata->>'tenant_id' = t.id::text),
    (select coalesce(sum(u.request_count), 0) from usage u
      where u.tenant_id = t.id::text and u.window_start > now() - interval '30 days'),
    (select count(*) from errors e
      where e.tenant_id = t.id::text and e.created_at > now() - interval '30 days'),
    t.created_at
  from tenants t
  order by t.created_at desc;
$$;
-- Usage: select * from admin_tenant_overview();
