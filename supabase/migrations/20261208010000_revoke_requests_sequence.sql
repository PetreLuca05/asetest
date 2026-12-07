-- The public roles never use the request log, so they don't need its ID counter.
revoke all on sequence public.requests_id_seq from anon, authenticated;
