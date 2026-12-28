-- Run this once in the Supabase Dashboard SQL Editor for the Redang trip app.
create table if not exists public.redang_expenses (
  id text primary key,
  user_id uuid not null references auth.users (id) on delete cascade,
  expense_date date not null,
  description text not null default '',
  amount numeric(12, 2) not null check (amount > 0),
  payer text not null,
  split_mode text not null default 'equal' check (split_mode in ('equal', 'custom')),
  split_count integer not null default 5 check (split_count between 1 and 6),
  allocations jsonb not null default '[]'::jsonb,
  receipt text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists redang_expenses_user_date_idx
  on public.redang_expenses (user_id, expense_date);

alter table public.redang_expenses enable row level security;

grant select, insert, update, delete on public.redang_expenses to authenticated;

drop policy if exists "Users manage their own Redang expenses" on public.redang_expenses;
create policy "Users manage their own Redang expenses"
  on public.redang_expenses
  for all
  to authenticated
  using (auth.uid() = user_id)
  with check (auth.uid() = user_id);
