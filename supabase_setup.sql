-- Supabase setup for demo meeting calendar
-- Run this in Supabase Dashboard -> SQL Editor.

create extension if not exists "pgcrypto";

drop function if exists public.delete_meeting(uuid);
drop function if exists public.create_meeting_checked(date, time, time, text, uuid[]);
drop table if exists public.meeting_participants;
drop table if exists public.meetings;
drop table if exists public.employees;

create table public.employees (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  role text not null
);

create table public.meetings (
  id uuid primary key default gen_random_uuid(),
  date date not null,
  start_time time not null,
  end_time time not null,
  title text not null,
  created_at timestamptz not null default now(),
  created_by text not null default 'demo-user',

  constraint meetings_time_order_check check (start_time < end_time),
  constraint meetings_work_hours_check check (
    start_time >= time '09:00'
    and end_time <= time '18:00'
  ),
  constraint meetings_30_min_step_check check (
    mod(extract(minute from start_time)::int, 30) = 0
    and mod(extract(minute from end_time)::int, 30) = 0
    and extract(second from start_time)::int = 0
    and extract(second from end_time)::int = 0
  )
);

create table public.meeting_participants (
  meeting_id uuid not null references public.meetings(id) on delete cascade,
  employee_id uuid not null references public.employees(id) on delete cascade,
  primary key (meeting_id, employee_id)
);

insert into public.employees (name, role) values
  ('Анна', 'менеджер Wildberries'),
  ('Мария', 'менеджер Ozon'),
  ('Екатерина', 'дизайнер'),
  ('Ольга', 'закупщик'),
  ('Ирина', 'контент-менеджер'),
  ('Светлана', 'Руководитель'),
  ('Дарья', 'маркетолог'),
  ('Полина', 'аналитик');

alter table public.employees enable row level security;
alter table public.meetings enable row level security;
alter table public.meeting_participants enable row level security;

create policy "Public can read employees"
on public.employees
for select
to anon
using (true);

create policy "Public can read meetings"
on public.meetings
for select
to anon
using (true);

create policy "Public can read meeting participants"
on public.meeting_participants
for select
to anon
using (true);

grant usage on schema public to anon;
grant select on public.employees to anon;
grant select on public.meetings to anon;
grant select on public.meeting_participants to anon;

create or replace function public.create_meeting_checked(
  p_date date,
  p_start_time time,
  p_end_time time,
  p_title text,
  p_employee_ids uuid[]
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_meeting_id uuid;
  v_conflict record;
  v_employee_count int;
begin
  if p_date is null then
    return jsonb_build_object('ok', false, 'message', 'Выбери дату встречи.');
  end if;

  if p_start_time is null or p_end_time is null then
    return jsonb_build_object('ok', false, 'message', 'Укажи время начала и окончания.');
  end if;

  if trim(coalesce(p_title, '')) = '' then
    return jsonb_build_object('ok', false, 'message', 'Укажи тему встречи.');
  end if;

  if p_employee_ids is null or array_length(p_employee_ids, 1) < 2 then
    return jsonb_build_object('ok', false, 'message', 'Выбери минимум двух участников.');
  end if;

  if p_start_time >= p_end_time then
    return jsonb_build_object('ok', false, 'message', 'Время окончания должно быть позже времени начала.');
  end if;

  if p_start_time < time '09:00' or p_end_time > time '18:00' then
    return jsonb_build_object('ok', false, 'message', 'Встречи можно создавать только в рабочее время: 09:00–18:00.');
  end if;

  if mod(extract(minute from p_start_time)::int, 30) <> 0
    or mod(extract(minute from p_end_time)::int, 30) <> 0
    or extract(second from p_start_time)::int <> 0
    or extract(second from p_end_time)::int <> 0
  then
    return jsonb_build_object('ok', false, 'message', 'Шаг времени — 30 минут.');
  end if;

  select count(*)
  into v_employee_count
  from public.employees
  where id = any(p_employee_ids);

  if v_employee_count <> array_length(p_employee_ids, 1) then
    return jsonb_build_object('ok', false, 'message', 'Один или несколько участников не найдены.');
  end if;

  select
    e.name as employee_name,
    m.title as meeting_title,
    m.date as meeting_date,
    m.start_time as meeting_start,
    m.end_time as meeting_end
  into v_conflict
  from public.meetings m
  join public.meeting_participants mp on mp.meeting_id = m.id
  join public.employees e on e.id = mp.employee_id
  where m.date = p_date
    and mp.employee_id = any(p_employee_ids)
    and p_start_time < m.end_time
    and p_end_time > m.start_time
  order by m.start_time
  limit 1;

  if found then
    return jsonb_build_object(
      'ok', false,
      'message',
      'Нельзя создать встречу: ' || v_conflict.employee_name ||
      ' уже занят(а) ' || v_conflict.meeting_date::text ||
      ' с ' || to_char(v_conflict.meeting_start, 'HH24:MI') ||
      ' до ' || to_char(v_conflict.meeting_end, 'HH24:MI') ||
      ' на встрече «' || v_conflict.meeting_title || '».'
    );
  end if;

  insert into public.meetings (date, start_time, end_time, title, created_by)
  values (p_date, p_start_time, p_end_time, trim(p_title), 'demo-user')
  returning id into v_meeting_id;

  insert into public.meeting_participants (meeting_id, employee_id)
  select v_meeting_id, unnest(p_employee_ids);

  return jsonb_build_object(
    'ok', true,
    'message', 'Встреча добавлена.',
    'meeting_id', v_meeting_id
  );
end;
$$;

revoke all on function public.create_meeting_checked(date, time, time, text, uuid[]) from public;
grant execute on function public.create_meeting_checked(date, time, time, text, uuid[]) to anon;

create or replace function public.delete_meeting(
  p_meeting_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_deleted_count int;
begin
  if p_meeting_id is null then
    return jsonb_build_object('ok', false, 'message', 'Не передан ID встречи.');
  end if;

  delete from public.meetings
  where id = p_meeting_id;

  get diagnostics v_deleted_count = row_count;

  if v_deleted_count = 0 then
    return jsonb_build_object('ok', false, 'message', 'Встреча не найдена или уже удалена.');
  end if;

  return jsonb_build_object('ok', true, 'message', 'Встреча удалена.');
end;
$$;

revoke all on function public.delete_meeting(uuid) from public;
grant execute on function public.delete_meeting(uuid) to anon;
