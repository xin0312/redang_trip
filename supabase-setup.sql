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

-- Preserve existing synced expenses by placing each existing account's records in its own trip.
do $$
declare
  existing_user uuid;
  new_trip uuid;
begin
  for existing_user in select distinct user_id from public.redang_expenses where trip_id is null loop
    insert into public.redang_trips (name, invite_code, created_by)
    values ('Redang Trip', upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 8)), existing_user)
    returning id into new_trip;
    insert into public.redang_trip_members (trip_id, user_id) values (new_trip, existing_user)
      on conflict do nothing;
    update public.redang_expenses set trip_id = new_trip where user_id = existing_user and trip_id is null;
  end loop;
end $$;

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
    user_id = auth.uid() and exists (select 1 from public.redang_trip_members m where m.trip_id = redang_expenses.trip_id and m.user_id = auth.uid())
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
  values (left(coalesce(nullif(trim(trip_name), ''), 'Redang Trip'), 80), upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 8)), auth.uid())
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
