-- The PDFs themselves, for reading in the app. Private: the server function hands out links that expire.
insert into storage.buckets (id, name, public, allowed_mime_types)
values ('pdfs', 'pdfs', false, array['application/pdf']);

-- Size of the PDF in the bucket, where it is called <sha256>.pdf. null = not there.
alter table public.documents add column pdf_bytes int;

create view public.files with (security_invoker = true) as
  select course, chapter, optional, file, sha256, jsonb_array_length(pages) as pages, pdf_bytes from public.documents;
revoke all on public.files from anon, authenticated;
grant select on public.files to service_role;
