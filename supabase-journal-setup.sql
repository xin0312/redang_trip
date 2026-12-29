-- Shared Redang trip journal for invite-code guests.
create table if not exists public.redang_trip_journal (
  id text primary key,
  trip_id uuid not null references public.redang_trips (id) on delete cascade,
  entry_date date not null,
  title text not null default '',
  body text not null default '',
  photos jsonb not null default '[]'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists redang_trip_journal_trip_date_idx
  on public.redang_trip_journal (trip_id, entry_date desc, created_at desc);

alter table public.redang_trip_journal enable row level security;
revoke all on public.redang_trip_journal from anon, authenticated;

create or replace function public.list_redang_trip_journal(invite_code_input text)
returns setof public.redang_trip_journal
language plpgsql security definer set search_path = public
as $$
declare trip_id_found uuid;
begin
  select id into trip_id_found from public.redang_trips
  where invite_code = upper(trim(invite_code_input));
  if trip_id_found is null then raise exception '邀请码无效，请确认后再试'; end if;
  return query select * from public.redang_trip_journal
    where trip_id = trip_id_found order by entry_date desc, created_at desc;
end $$;

create or replace function public.save_redang_trip_journal_entry(invite_code_input text, entry_data jsonb)
returns public.redang_trip_journal
language plpgsql security definer set search_path = public
as $$
declare
  trip_id_found uuid;
  saved_entry public.redang_trip_journal;
  photo text;
begin
  select id into trip_id_found from public.redang_trips
  where invite_code = upper(trim(invite_code_input));
  if trip_id_found is null then raise exception '邀请码无效，请确认后再试'; end if;
  if jsonb_typeof(coalesce(entry_data->'photos','[]'::jsonb)) <> 'array' then
    raise exception '照片数据格式无效';
  end if;
  if jsonb_array_length(coalesce(entry_data->'photos','[]'::jsonb)) > 8 then
    raise exception '每篇日记最多上传 8 张照片';
  end if;
  for photo in select jsonb_array_elements_text(coalesce(entry_data->'photos','[]'::jsonb)) loop
    if length(photo) > 3000000 then raise exception '单张照片太大，请重新选择'; end if;
  end loop;
  insert into public.redang_trip_journal (id, trip_id, entry_date, title, body, photos, updated_at)
  values (
    coalesce(nullif(entry_data->>'id',''), gen_random_uuid()::text),
    trip_id_found,
    (entry_data->>'entry_date')::date,
    coalesce(nullif(entry_data->>'title',''), '热浪岛日记'),
    coalesce(entry_data->>'body',''),
    coalesce(entry_data->'photos','[]'::jsonb),
    now()
  ) on conflict (id) do update set
    entry_date = excluded.entry_date,
    title = excluded.title,
    body = excluded.body,
    photos = excluded.photos,
    updated_at = now()
  where public.redang_trip_journal.trip_id = trip_id_found
  returning * into saved_entry;
  if saved_entry.id is null then raise exception '这篇日记不属于当前旅行'; end if;
  return saved_entry;
end $$;

create or replace function public.delete_redang_trip_journal_entry(invite_code_input text, entry_id text)
returns boolean
language plpgsql security definer set search_path = public
as $$
declare trip_id_found uuid;
begin
  select id into trip_id_found from public.redang_trips
  where invite_code = upper(trim(invite_code_input));
  if trip_id_found is null then raise exception '邀请码无效，请确认后再试'; end if;
  delete from public.redang_trip_journal where id = entry_id and trip_id = trip_id_found;
  return found;
end $$;

revoke all on function public.list_redang_trip_journal(text) from public;
revoke all on function public.save_redang_trip_journal_entry(text, jsonb) from public;
revoke all on function public.delete_redang_trip_journal_entry(text, text) from public;
grant execute on function public.list_redang_trip_journal(text) to anon, authenticated;
grant execute on function public.save_redang_trip_journal_entry(text, jsonb) to anon, authenticated;
grant execute on function public.delete_redang_trip_journal_entry(text, text) to anon, authenticated;
