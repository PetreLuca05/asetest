-- Material from all classes, by study year and semester. What was there belongs to one class.
alter table public.documents
  add column course text not null default 'Tehnica operațiunilor de comerț exterior',
  add column year smallint not null default 2,
  add column semester smallint not null default 1,
  -- Whole books and magazines: only used when they are chosen by name.
  add column optional boolean not null default false;
alter table public.documents
  alter column course drop default, alter column year drop default, alter column semester drop default;

-- Different classes can have files with the same name.
alter table public.documents drop constraint documents_pkey, add primary key (course, file);

create function public.page_characters(pages jsonb) returns int
language sql immutable set search_path = '' as $$
  select coalesce(sum(length(p)), 0)::int from jsonb_array_elements_text(pages) p
$$;
revoke execute on function public.page_characters(jsonb) from public, anon, authenticated;
grant execute on function public.page_characters(jsonb) to service_role;
alter table public.documents add column characters int generated always as (public.page_characters(pages)) stored;

-- For the app's list, without loading the pages.
create view public.courses with (security_invoker = true) as
  select year, semester, course, chapter, optional, count(*)::int as files,
         sum(jsonb_array_length(pages))::int as pages, sum(characters)::int as characters
  from public.documents group by year, semester, course, chapter, optional;
revoke all on public.courses from anon, authenticated;
grant select on public.courses to service_role;
