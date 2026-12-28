-- Run this in Supabase SQL Editor. Safe to rerun after the previous personal-sync setup.
create table if not exists public.redang_trips (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  invite_code text not null unique,
  created_by uuid not null references auth.users (id) on delete cascade,
  created_at timestamptz not null default now()
);

create table if not exists public.redang_trip_members (
  trip_id uuid not null references public.redang_trips (id) on delete cascade,
  user_id uuid not null references auth.users (id) on delete cascade,
  joined_at timestamptz not null default now(),
  primary key (trip_id, user_id)
);

alter table public.redang_expenses
  add column if not exists trip_id uuid references public.redang_trips (id) on delete cascade;
alter table public.redang_expenses alter column user_id drop not null;

-- Preserve existing synced expenses by placing each existing account's records in its own trip.
do $$
declare
  existing_user uuid;
  new_trip uuid;
begin
  for existing_user in select distinct user_id from public.redang_expenses where trip_id is null loop
    insert into public.redang_trips (name, invite_code, created_by)
    values ('Redang Trip', upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 16)), existing_user)
    returning id into new_trip;
    insert into public.redang_trip_members (trip_id, user_id) values (new_trip, existing_user)
      on conflict do nothing;
    update public.redang_expenses set trip_id = new_trip where user_id = existing_user and trip_id is null;
  end loop;
end $$;

-- Use longer bearer codes for invite-only guest access.
update public.redang_trips
set invite_code = upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 16))
where length(invite_code) < 16;

create index if not exists redang_expenses_trip_date_idx
  on public.redang_expenses (trip_id, expense_date);

alter table public.redang_trips enable row level security;
alter table public.redang_trip_members enable row level security;
alter table public.redang_expenses enable row level security;

grant select on public.redang_trips to authenticated;
grant select on public.redang_trip_members to authenticated;
grant select, insert, update, delete on public.redang_expenses to authenticated;

drop policy if exists "Users manage their own Redang expenses" on public.redang_expenses;
drop policy if exists "Trip members read expenses" on public.redang_expenses;
drop policy if exists "Trip members add expenses" on public.redang_expenses;
drop policy if exists "Trip members update expenses" on public.redang_expenses;
drop policy if exists "Trip members delete expenses" on public.redang_expenses;
create policy "Trip members read expenses" on public.redang_expenses
  for select to authenticated using (
    exists (select 1 from public.redang_trip_members m where m.trip_id = redang_expenses.trip_id and m.user_id = auth.uid())
  );
create policy "Trip members add expenses" on public.redang_expenses
  for insert to authenticated with check (
    user_id = auth.uid() and exists (select 1 from public.redang_trip_members m where m.trip_id = redang_expenses.trip_id and m.user_id = auth.uid())
  );
create policy "Trip members update expenses" on public.redang_expenses
  for update to authenticated using (
    exists (select 1 from public.redang_trip_members m where m.trip_id = redang_expenses.trip_id and m.user_id = auth.uid())
  ) with check (
    exists (select 1 from public.redang_trip_members m where m.trip_id = redang_expenses.trip_id and m.user_id = auth.uid())
  );
create policy "Trip members delete expenses" on public.redang_expenses
  for delete to authenticated using (
    exists (select 1 from public.redang_trip_members m where m.trip_id = redang_expenses.trip_id and m.user_id = auth.uid())
  );

drop policy if exists "Members can view their trips" on public.redang_trips;
create policy "Members can view their trips" on public.redang_trips
  for select to authenticated using (
    exists (select 1 from public.redang_trip_members m where m.trip_id = redang_trips.id and m.user_id = auth.uid())
  );
drop policy if exists "Users can view their memberships" on public.redang_trip_members;
create policy "Users can view their memberships" on public.redang_trip_members
  for select to authenticated using (user_id = auth.uid());

create or replace function public.create_redang_trip(trip_name text)
returns public.redang_trips
language plpgsql security definer set search_path = public
as $$
declare
  new_trip public.redang_trips;
begin
  if auth.uid() is null then raise exception 'Please sign in first'; end if;
  insert into public.redang_trips (name, invite_code, created_by)
  values (left(coalesce(nullif(trim(trip_name), ''), 'Redang Trip'), 80), upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 16)), auth.uid())
  returning * into new_trip;
  insert into public.redang_trip_members (trip_id, user_id) values (new_trip.id, auth.uid());
  return new_trip;
end $$;

create or replace function public.join_redang_trip(invite_code_input text)
returns public.redang_trips
language plpgsql security definer set search_path = public
as $$
declare
  found_trip public.redang_trips;
begin
  if auth.uid() is null then raise exception 'Please sign in first'; end if;
  select * into found_trip from public.redang_trips where invite_code = upper(trim(invite_code_input));
  if found_trip.id is null then raise exception '加入码无效，请确认后再试'; end if;
  insert into public.redang_trip_members (trip_id, user_id) values (found_trip.id, auth.uid()) on conflict do nothing;
  return found_trip;
end $$;

revoke all on function public.create_redang_trip(text) from public;
revoke all on function public.join_redang_trip(text) from public;
grant execute on function public.create_redang_trip(text) to authenticated;
grant execute on function public.join_redang_trip(text) to authenticated;

-- Guests can only use these narrowly scoped RPCs. The tables remain unavailable to anon.
create or replace function public.get_redang_trip_by_code(invite_code_input text)
returns public.redang_trips
language plpgsql security definer set search_path = public
as $$
declare found_trip public.redang_trips;
begin
  select * into found_trip from public.redang_trips where invite_code = upper(trim(invite_code_input));
  if found_trip.id is null then raise exception '邀请码无效，请确认后再试'; end if;
  return found_trip;
end $$;

create or replace function public.list_redang_trip_expenses(invite_code_input text)
returns setof public.redang_expenses
language plpgsql security definer set search_path = public
as $$
declare trip_id_found uuid;
begin
  select id into trip_id_found from public.redang_trips where invite_code = upper(trim(invite_code_input));
  if trip_id_found is null then raise exception '邀请码无效，请确认后再试'; end if;
  return query select * from public.redang_expenses where trip_id = trip_id_found order by expense_date, created_at;
end $$;

create or replace function public.save_redang_trip_expense(invite_code_input text, expense_data jsonb)
returns public.redang_expenses
language plpgsql security definer set search_path = public
as $$
declare
  trip_id_found uuid;
  saved_expense public.redang_expenses;
begin
  select id into trip_id_found from public.redang_trips where invite_code = upper(trim(invite_code_input));
  if trip_id_found is null then raise exception '邀请码无效，请确认后再试'; end if;
  if coalesce((expense_data->>'amount')::numeric, 0) <= 0 then raise exception '金额必须大于 0'; end if;
  insert into public.redang_expenses (
    id, user_id, trip_id, expense_date, description, amount, payer,
    split_mode, split_count, allocations, receipt, updated_at
  ) values (
    coalesce(nullif(expense_data->>'id',''), gen_random_uuid()::text), auth.uid(), trip_id_found,
    (expense_data->>'expense_date')::date, coalesce(expense_data->>'description',''),
    (expense_data->>'amount')::numeric, coalesce(expense_data->>'payer',''),
    coalesce(expense_data->>'split_mode','equal'), coalesce((expense_data->>'split_count')::integer,5),
    coalesce(expense_data->'allocations','[]'::jsonb), expense_data->>'receipt', now()
  ) on conflict (id) do update set
    trip_id = excluded.trip_id,
    expense_date = excluded.expense_date,
    description = excluded.description,
    amount = excluded.amount,
    payer = excluded.payer,
    split_mode = excluded.split_mode,
    split_count = excluded.split_count,
    allocations = excluded.allocations,
    receipt = excluded.receipt,
    updated_at = now()
  where public.redang_expenses.trip_id = trip_id_found
  returning * into saved_expense;
  if saved_expense.id is null then raise exception '这笔账单不属于当前旅行'; end if;
  return saved_expense;
end $$;

create or replace function public.delete_redang_trip_expense(invite_code_input text, expense_id text)
returns boolean
language plpgsql security definer set search_path = public
as $$
declare trip_id_found uuid;
begin
  select id into trip_id_found from public.redang_trips where invite_code = upper(trim(invite_code_input));
  if trip_id_found is null then raise exception '邀请码无效，请确认后再试'; end if;
  delete from public.redang_expenses where id = expense_id and trip_id = trip_id_found;
  return found;
end $$;

revoke all on function public.get_redang_trip_by_code(text) from public;
revoke all on function public.list_redang_trip_expenses(text) from public;
revoke all on function public.save_redang_trip_expense(text, jsonb) from public;
revoke all on function public.delete_redang_trip_expense(text, text) from public;
grant execute on function public.get_redang_trip_by_code(text) to anon, authenticated;
grant execute on function public.list_redang_trip_expenses(text) to anon, authenticated;
grant execute on function public.save_redang_trip_expense(text, jsonb) to anon, authenticated;
grant execute on function public.delete_redang_trip_expense(text, text) to anon, authenticated;
