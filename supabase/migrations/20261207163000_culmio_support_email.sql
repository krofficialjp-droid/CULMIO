alter table public.support_messages
  add column if not exists emailed_at timestamptz;
