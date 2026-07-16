-- VoiceRAG Automation — F17: Embeddable chat widget branding.
-- Run in the Supabase SQL Editor after 01-07.
--
-- Per-tenant widget branding (title/color/welcome message), read by workflows/widget_config.json
-- so a tenant's widget can be re-branded with a DB update alone -- no workflow/code change,
-- per the F17 acceptance criterion.

alter table tenants
  add column if not exists widget_config jsonb not null default '{}'::jsonb;
-- Shape (all optional, widget.js falls back to its own script-tag data-* attributes for any
-- key that's absent): { "title": "...", "color": "#0f766e", "welcome_message": "..." }

-- Set a tenant's widget branding:
--   update tenants set widget_config = '{"title":"Acme Assistant","color":"#0f766e"}'::jsonb
--   where voice_slug = 'acme';
