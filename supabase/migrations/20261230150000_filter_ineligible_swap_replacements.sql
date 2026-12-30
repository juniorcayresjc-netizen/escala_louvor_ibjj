-- Impede oferecer substitutos já ocupados ou indisponíveis no evento.
-- A validação de aprovação permanece em admin_review_member_request.
begin;

create or replace function public.get_active_members_for_swap_role(
  p_event_id uuid,
  p_role_id uuid
)
returns table(id uuid, name text)
language sql
stable
security definer
set search_path = ''
as $function$
  select distinct m.id, m.name
  from public.user_profiles up
  join public.assignments own_a
    on own_a.member_id = up.member_id
   and own_a.event_id = p_event_id
   and own_a.role_id = p_role_id
  join public.member_roles mr
    on mr.role_id = own_a.role_id
  join public.members m
    on m.id = mr.member_id
  join public.events e
    on e.id = p_event_id
  where up.id = (select auth.uid())
    and up.access_role = 'member'
    and m.status = 'Ativo'
    and m.id <> up.member_id
    -- Um integrante só pode ocupar uma função por evento.
    and not exists (
      select 1
      from public.assignments occupied
      where occupied.event_id = p_event_id
        and occupied.member_id = m.id
    )
    -- Exclui ausências prolongadas aprovadas que abrangem a data.
    and not exists (
      select 1
      from public.absence_period_requests absence
      where absence.member_id = m.id
        and absence.status = 'approved'
        and e.event_date between absence.start_date and absence.end_date
    )
    -- Exclui ausências aprovadas especificamente para este evento.
    and not exists (
      select 1
      from public.absence_swap_requests absence
      where absence.member_id = m.id
        and absence.event_id = p_event_id
        and absence.request_type = 'absence'
        and absence.status = 'approved'
        and absence.deleted_at is null
    )
  order by m.name;
$function$;

revoke all on function public.get_active_members_for_swap_role(uuid,uuid) from public, anon;
grant execute on function public.get_active_members_for_swap_role(uuid,uuid) to authenticated;

commit;
