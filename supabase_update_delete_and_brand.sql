-- Non-destructive update for an already configured Supabase project.
-- Run this in Supabase Dashboard -> SQL Editor.
-- It preserves existing meetings.

update public.employees
set role = 'Руководитель'
where name = 'Светлана';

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
