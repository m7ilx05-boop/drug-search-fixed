-- who may use the unreviewed headache interview (clinical-dx function)
create table public.clinical_dx_testers (
  user_id  uuid primary key references auth.users(id) on delete cascade,
  added_at timestamptz not null default now()
);
alter table public.clinical_dx_testers enable row level security;
revoke all on public.clinical_dx_testers from public, anon, authenticated;
