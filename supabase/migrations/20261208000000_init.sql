-- Converted course material: one row per PDF, one Markdown string per page.
create table public.documents (
  file text primary key,
  sha256 text not null,
  chapter text not null,
  pages jsonb not null check (jsonb_typeof(pages) = 'array'),
  updated_at timestamptz not null default now()
);

-- One row per request that can cost money, for the hourly limit.
create table public.requests (
  id bigint generated always as identity primary key,
  kind text not null,
  at timestamptz not null default now()
);
create index requests_kind_at on public.requests (kind, at);

-- No policies: only the server function (secret key) can read or write.
alter table public.documents enable row level security;
alter table public.requests enable row level security;
revoke all on public.documents, public.requests from anon, authenticated;
grant select, insert, update, delete on public.documents, public.requests to service_role;

-- Counts the request if there is room in the last hour. The lock stops two
-- requests from taking the last place at the same time.
create function public.take_request(p_kind text, p_limit int) returns boolean
language plpgsql security invoker set search_path = '' as $$
begin
  perform pg_advisory_xact_lock(hashtext('take_request'));
  delete from public.requests where at < now() - interval '1 day';
  if (select count(*) from public.requests where kind = p_kind and at > now() - interval '1 hour') >= p_limit then
    return false;
  end if;
  insert into public.requests (kind) values (p_kind);
  return true;
end $$;
revoke execute on function public.take_request(text, int) from public, anon, authenticated;
grant execute on function public.take_request(text, int) to service_role;

-- Chapter names for the app's picker, without loading the pages.
create view public.chapters with (security_invoker = true) as
  select chapter, count(*)::int as files, sum(jsonb_array_length(pages))::int as pages
  from public.documents group by chapter;
revoke all on public.chapters from anon, authenticated;
grant select on public.chapters to service_role;
