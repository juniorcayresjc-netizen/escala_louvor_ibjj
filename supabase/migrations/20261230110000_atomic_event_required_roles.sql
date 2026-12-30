-- Atomic save of event metadata and its required-role configuration.
-- Keep the seven-argument RPC intact for the currently deployed production app.
create or replace function public.admin_upsert_event(
  p_event_id uuid,
  p_name text,
  p_event_type text,
  p_event_date date,
  p_event_time time without time zone,
  p_location text,
  p_notes text,
  p_required_role_ids uuid[]
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_event_id uuid;
  v_required_role_ids uuid[] := coalesce(p_required_role_ids, array[]::uuid[]);
begin
  -- The original RPC performs the authoritative administrator check,
  -- validates the event and applies the event/pair business rules.
  v_event_id := public.admin_upsert_event(
    p_event_id,
    p_name,
    p_event_type,
    p_event_date,
    p_event_time,
    p_location,
    p_notes
  );

  if exists (
    select 1
    from unnest(v_required_role_ids) as selected(role_id)
    left join public.roles r on r.id = selected.role_id
    where r.id is null
  ) then
    raise exception 'Uma das funções obrigatórias selecionadas não existe.';
  end if;

  update public.events
  set required_role_ids = v_required_role_ids
  where id = v_event_id;

  if not found then
    raise exception 'A escala foi salva, mas não foi possível salvar as funções obrigatórias.';
  end if;

  return v_event_id;
end;
$function$;

alter function public.admin_upsert_event(uuid,text,text,date,time without time zone,text,text,uuid[]) owner to postgres;
revoke all on function public.admin_upsert_event(uuid,text,text,date,time without time zone,text,text,uuid[]) from public, anon, authenticated;
grant execute on function public.admin_upsert_event(uuid,text,text,date,time without time zone,text,text,uuid[]) to authenticated;
