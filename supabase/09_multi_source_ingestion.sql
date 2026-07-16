-- VoiceRAG Automation — F18: Multi-source ingestion (URL + Google Drive, not just PDF).
-- Run in the Supabase SQL Editor after 01-08.

alter table ingestion_jobs
  add column if not exists source_type text not null default 'pdf'
    check (source_type in ('pdf', 'url', 'gdrive'));

-- Sitemap crawls (workflows/ingestion_url.json) are capped at 50 pages -- quota protection.
-- pages_skipped records how many pages beyond the cap were skipped (0 for single-page
-- ingests and PDF/Drive jobs), so the 51st+ page is visibly logged, not silently dropped.
alter table ingestion_jobs
  add column if not exists pages_skipped int not null default 0;

-- documents.metadata needs no schema change (already jsonb) -- each ingestion workflow now
-- writes a "source_type" key alongside the existing tenant_id/source/job_id/uploaded_at.
