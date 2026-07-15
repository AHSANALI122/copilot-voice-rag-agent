-- VoiceRAG Automation — F14: Multi-tenancy (authenticated tenant_id).
-- Run in the Supabase SQL Editor after 01-05.
--
-- Closes the gap flagged throughout F9/F10/CLAUDE.md: tenant_id has been a client-supplied,
-- unauthenticated string (default 'default') since F1-F4. From here on, /ingest, /ask, and
-- /ingest/status require a per-tenant X-Tenant-Key header that resolves to a real tenant_id
-- via this table -- the client can no longer just declare which tenant it is.

create extension if not exists pgcrypto; -- for digest(), used to hash keys server-side

create table if not exists tenants (
  id               uuid primary key default gen_random_uuid(),
  name             text not null,
  api_key_hash     text not null,  -- sha-256 hex digest of the real X-Tenant-Key; never plaintext
  -- Voice (F7) path: the browser must never hold a tenant's real key. voice_slug is a
  -- browser-safe public identifier (goes in the voice page's ?tenant= URL param); voice_proxy_key
  -- is a SEPARATE, lower-privilege plaintext secret that only the server-side ask_public_proxy
  -- workflow reads and forwards as X-Tenant-Key -- it authenticates through the exact same
  -- api_key_hash lookup as any other real caller (it's just another tenant-scoped key), so no
  -- new trust model is introduced. This avoids ever storing a tenant's REAL key in plaintext.
  voice_slug       text,
  voice_proxy_key  text,
  revoked_at       timestamptz,   -- non-null = revoked; row kept for audit (see F15 offboarding
                                   -- for the separate hard-delete path)
  created_at       timestamptz not null default now()
);

create unique index if not exists tenants_api_key_hash_idx on tenants (api_key_hash);
create unique index if not exists tenants_voice_slug_idx on tenants (voice_slug) where voice_slug is not null;

-- Onboarding a new tenant is one insert (no trigger needed -- the hash is computed inline):
--   insert into tenants (name, api_key_hash, voice_slug, voice_proxy_key)
--   values (
--     'Acme Corp',
--     encode(digest('<a random key you generated, e.g. openssl rand -hex 24>', 'sha256'), 'hex'),
--     'acme',
--     '<a SEPARATE random key for the voice proxy, e.g. openssl rand -hex 24>'
--   );
-- Give the raw (unhashed) X-Tenant-Key to the tenant out of band -- it is never stored or
-- retrievable again, only its hash.

-- Resolve a caller's raw X-Tenant-Key header to a tenant_id. A scalar function (not a table
-- function) so it ALWAYS returns exactly one row -- NULL on no-match/revoked, the tenant's
-- id::text otherwise -- which keeps the n8n IF-node check simple and mirrors the existing
-- check_and_increment_rate_limit() gate-check convention (one deterministic row, never zero).
create or replace function resolve_tenant_id (p_api_key text) returns text
language sql
stable
as $$
  select id::text
  from tenants
  where api_key_hash = encode(digest(p_api_key, 'sha256'), 'hex')
    and revoked_at is null
  limit 1;
$$;
-- Called from n8n as: select resolve_tenant_id($1) as tenant_id

-- Resolve a voice page's public ?tenant= slug to its proxy key, used only by
-- ask_public_proxy.json:
--   select voice_proxy_key
--   from tenants
--   where voice_slug = $1
--     and revoked_at is null
