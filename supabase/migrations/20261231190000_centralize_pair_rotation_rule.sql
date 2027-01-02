-- Centraliza o calendário do rodízio Jairo/Tiane.
-- A âncora é o domingo 03/01/2027; a dupla atua a cada 21 dias.
-- A quinta correspondente é a quinta-feira imediatamente posterior ao domingo (quatro dias depois).
create or replace function public.pair_rotation_sunday(p_event_date date)
returns date
language sql
immutable
set search_path = ''
as $function$
  select case
    when p_event_date is null then null
    when extract(isodow from p_event_date)=7
      and mod(p_event_date - date '2027-01-03',21)=0
      then p_event_date
    when extract(isodow from p_event_date)=4
      and mod((p_event_date - 4) - date '2027-01-03',21)=0
      then p_event_date - 4
    else null
  end
$function$;

create or replace function public.is_pair_rotation_date(p_event_date date)
returns boolean
language sql
immutable
set search_path = ''
as $function$
  select public.pair_rotation_sunday(p_event_date) is not null
$function$;

-- O par é resolvido somente entre integrantes não excluídos logicamente (deleted_at IS NULL).
-- Proteção central de qualquer caminho de gravação, inclusive RPC manual,
-- geração em lote e eventual DML administrativo autorizado.
create or replace function public.guard_pair_rotation_assignment()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_event_date date;
  v_member_name text;
  v_partner_id uuid;
  v_partner_absent boolean;
  v_member_name_count integer;
  v_partner_name_count integer;
begin
  -- Restauração mescla snapshots já exportados e preserva registros históricos.
  if current_setting('app.full_backup_restore',true) = 'on' then
    return new;
  end if;

  select e.event_date into v_event_date
  from public.events e where e.id=new.event_id;
  if not found then
    raise exception 'A escala vinculada não foi encontrada.';
  end if;

  select m.name into v_member_name
  from public.members m where m.id=new.member_id;
  if not found then
    raise exception 'O integrante da participação não foi encontrado.';
  end if;

  if lower(trim(v_member_name))='jairo' then
    select count(*) into v_member_name_count from public.members m
    where m.deleted_at is null and lower(trim(m.name))='jairo';
    select count(*) into v_partner_name_count from public.members m
    where m.deleted_at is null and lower(trim(m.name))='tiane';
    if v_member_name_count<>1 or v_partner_name_count<>1 then
      raise exception 'É necessário haver exatamente um Jairo e uma Tiane ativos no cadastro.';
    end if;
    select m.id into v_partner_id from public.members m
    where m.deleted_at is null and lower(trim(m.name))='tiane';
  elsif lower(trim(v_member_name))='tiane' then
    select count(*) into v_member_name_count from public.members m
    where m.deleted_at is null and lower(trim(m.name))='tiane';
    select count(*) into v_partner_name_count from public.members m
    where m.deleted_at is null and lower(trim(m.name))='jairo';
    if v_member_name_count<>1 or v_partner_name_count<>1 then
      raise exception 'É necessário haver exatamente um Jairo e uma Tiane ativos no cadastro.';
    end if;
    select m.id into v_partner_id from public.members m
    where m.deleted_at is null and lower(trim(m.name))='jairo';
  else
    return new;
  end if;

  if public.member_has_approved_absence(new.member_id,new.event_id,v_event_date) then
    raise exception 'O integrante possui ausência aprovada nesta data e não pode ser escalado.';
  end if;

  v_partner_absent := public.member_has_approved_absence(v_partner_id,new.event_id,v_event_date);

  if not v_partner_absent and not public.is_pair_rotation_date(v_event_date) then
    raise exception 'Jairo e Tiane só podem ser escalados juntos no domingo previsto do ciclo e na quinta-feira correspondente.';
  end if;

  return new;
end
$function$;

drop trigger if exists guard_pair_rotation_assignment on public.assignments;
create trigger guard_pair_rotation_assignment
before insert or update on public.assignments
for each row execute function public.guard_pair_rotation_assignment();

create or replace function public.guard_pair_rotation_event_date()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_jairo_id uuid;
  v_tiane_id uuid;
  v_jairo_assigned boolean;
  v_tiane_assigned boolean;
  v_jairo_absent boolean;
  v_tiane_absent boolean;
  v_jairo_count integer;
  v_tiane_count integer;
  v_pair_assigned boolean;
begin
  if new.event_date is not distinct from old.event_date then
    return new;
  end if;

  select count(*) into v_jairo_count from public.members m
  where m.deleted_at is null and lower(trim(m.name))='jairo';
  select count(*) into v_tiane_count from public.members m
  where m.deleted_at is null and lower(trim(m.name))='tiane';

  select exists(
    select 1
    from public.assignments a
    join public.members m on m.id=a.member_id
    where a.event_id=old.id
      and m.deleted_at is null
      and lower(trim(m.name)) in ('jairo','tiane')
  ) into v_pair_assigned;

  if not v_pair_assigned then
    return new;
  end if;

  if v_jairo_count<>1 or v_tiane_count<>1 then
    raise exception 'É necessário haver exatamente um Jairo e uma Tiane ativos para alterar a data desta escala.';
  end if;

  select m.id into v_jairo_id from public.members m
  where m.deleted_at is null and lower(trim(m.name))='jairo';
  select m.id into v_tiane_id from public.members m
  where m.deleted_at is null and lower(trim(m.name))='tiane';

  select exists(select 1 from public.assignments a
    where a.event_id=old.id and a.member_id=v_jairo_id) into v_jairo_assigned;
  select exists(select 1 from public.assignments a
    where a.event_id=old.id and a.member_id=v_tiane_id) into v_tiane_assigned;

  if not v_jairo_assigned and not v_tiane_assigned then
    return new;
  end if;

  v_jairo_absent := public.member_has_approved_absence(v_jairo_id,old.id,new.event_date);
  v_tiane_absent := public.member_has_approved_absence(v_tiane_id,old.id,new.event_date);

  if v_jairo_assigned and v_jairo_absent then
    raise exception 'Jairo possui ausência aprovada na nova data e não pode permanecer escalado.';
  end if;
  if v_tiane_assigned and v_tiane_absent then
    raise exception 'Tiane possui ausência aprovada na nova data e não pode permanecer escalada.';
  end if;

  if v_jairo_assigned and v_tiane_assigned then
    if v_jairo_absent or v_tiane_absent
       or not public.is_pair_rotation_date(new.event_date) then
      raise exception 'Jairo e Tiane não podem permanecer juntos nesta nova data; confira o ciclo e as ausências aprovadas.';
    end if;
  elsif v_jairo_assigned and not v_tiane_absent then
    raise exception 'Jairo e Tiane devem permanecer juntos; a nova data encerra a exceção de ausência.';
  elsif v_tiane_assigned and not v_jairo_absent then
    raise exception 'Jairo e Tiane devem permanecer juntos; a nova data encerra a exceção de ausência.';
  end if;

  return new;
end
$function$;

drop trigger if exists guard_pair_rotation_event_date on public.events;
create trigger guard_pair_rotation_event_date
before update of event_date on public.events
for each row execute function public.guard_pair_rotation_event_date();

-- Confirma a equipe manual completa no encerramento da montagem.
-- A montagem continua incremental; a regra de presença obrigatória é aplicada
-- quando o administrador conclui a equipe, não no primeiro integrante inserido.
create or replace function public.admin_validate_event_pair_rotation(p_event_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_event_date date;
  v_jairo_id uuid;
  v_tiane_id uuid;
  v_pair_count integer;
  v_jairo_absent boolean;
  v_tiane_absent boolean;
  v_jairo_assigned boolean;
  v_tiane_assigned boolean;
  v_jairo_count integer;
  v_tiane_count integer;
begin
  if auth.uid() is null or not exists (
    select 1 from public.user_profiles up
    where up.id=auth.uid() and up.access_role='admin'
  ) then
    raise exception 'Somente um administrador pode concluir a montagem da equipe.';
  end if;

  select e.event_date into v_event_date
  from public.events e where e.id=p_event_id for update;
  if not found then
    raise exception 'A escala não foi encontrada.';
  end if;

  select count(*) into v_jairo_count from public.members m
  where m.deleted_at is null and lower(trim(m.name))='jairo';
  select count(*) into v_tiane_count from public.members m
  where m.deleted_at is null and lower(trim(m.name))='tiane';
  if v_jairo_count<>1 or v_tiane_count<>1 then
    raise exception 'É necessário haver exatamente um Jairo e uma Tiane ativos no cadastro.';
  end if;

  select m.id into v_jairo_id from public.members m
  where m.deleted_at is null and lower(trim(m.name))='jairo';
  select m.id into v_tiane_id from public.members m
  where m.deleted_at is null and lower(trim(m.name))='tiane';

  v_jairo_absent := public.member_has_approved_absence(v_jairo_id,p_event_id,v_event_date);
  v_tiane_absent := public.member_has_approved_absence(v_tiane_id,p_event_id,v_event_date);

  select exists(select 1 from public.assignments a
    where a.event_id=p_event_id and a.member_id=v_jairo_id)
    into v_jairo_assigned;
  select exists(select 1 from public.assignments a
    where a.event_id=p_event_id and a.member_id=v_tiane_id)
    into v_tiane_assigned;

  if v_jairo_absent and v_tiane_absent then
    if v_jairo_assigned or v_tiane_assigned then
      raise exception 'Jairo e Tiane possuem ausência aprovada nesta data e não podem ser escalados.';
    end if;
  elsif v_jairo_absent then
    if v_jairo_assigned or not v_tiane_assigned then
      raise exception 'Com a ausência aprovada de Jairo, somente Tiane deve permanecer escalada.';
    end if;
  elsif v_tiane_absent then
    if v_tiane_assigned or not v_jairo_assigned then
      raise exception 'Com a ausência aprovada de Tiane, somente Jairo deve permanecer escalado.';
    end if;
  elsif public.is_pair_rotation_date(v_event_date) then
    if not v_jairo_assigned or not v_tiane_assigned then
      raise exception 'Jairo e Tiane devem estar escalados juntos nesta data prevista do rodízio.';
    end if;
  elsif v_jairo_assigned or v_tiane_assigned then
    raise exception 'Jairo e Tiane devem descansar fora da data prevista do rodízio.';
  end if;

  return true;
end
$function$;

alter function public.pair_rotation_sunday(date) owner to postgres;
alter function public.is_pair_rotation_date(date) owner to postgres;
alter function public.guard_pair_rotation_assignment() owner to postgres;
alter function public.guard_pair_rotation_event_date() owner to postgres;
alter function public.admin_validate_event_pair_rotation(uuid) owner to postgres;
revoke all on function public.pair_rotation_sunday(date) from public, anon, authenticated;
revoke all on function public.is_pair_rotation_date(date) from public, anon, authenticated;
revoke all on function public.guard_pair_rotation_assignment() from public, anon, authenticated;
revoke all on function public.guard_pair_rotation_event_date() from public, anon, authenticated;
revoke all on function public.admin_validate_event_pair_rotation(uuid) from public, anon;
grant execute on function public.admin_validate_event_pair_rotation(uuid) to authenticated;

create or replace function public.admin_create_schedules_batch(
  p_operation_id uuid,
  p_events jsonb
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_hash text;
  v_operation public.assignment_write_operations%rowtype;
  v_event jsonb;
  v_assignment jsonb;
  v_client_ref text;
  v_event_id uuid;
  v_member_id uuid;
  v_role_id uuid;
  v_member_status text;
  v_event_date date;
  v_event_time time;
  v_event_map jsonb := '[]'::jsonb;
  v_assignment_results jsonb;
  v_seen_refs text[] := array[]::text[];
  v_seen_members text[];
  v_total_assignments integer := 0;
  v_saved_assignment_id uuid;
  v_jairo_id uuid;
  v_tiane_id uuid;
  v_jairo_status text;
  v_tiane_status text;
  v_jairo_absent boolean;
  v_tiane_absent boolean;
  v_pair_count integer;
  v_jairo_count integer;
  v_tiane_count integer;
  v_pair_expected boolean;
begin
  if auth.uid() is null or not exists (
    select 1 from public.user_profiles up
    where up.id=auth.uid() and up.access_role='admin'
  ) then
    raise exception 'Somente um administrador pode criar escalas.';
  end if;

  if p_operation_id is null or p_events is null
     or jsonb_typeof(p_events) is distinct from 'array'
     or jsonb_array_length(p_events)=0 or jsonb_array_length(p_events)>100 then
    raise exception 'Informe uma operação e de 1 a 100 escalas.';
  end if;

  if exists (
    select 1 from jsonb_array_elements(p_events) e
    where (e.value ? 'assignments' and jsonb_typeof(e.value->'assignments') is distinct from 'array')
       or nullif(trim(e.value->>'client_ref'),'') is null
       or nullif(trim(e.value->>'name'),'') is null
       or nullif(trim(e.value->>'event_date'),'') is null
       or nullif(trim(e.value->>'event_time'),'') is null
  ) then
    raise exception 'Cada escala deve conter referência, nome, data, horário e lista de participações válida.';
  end if;

  select coalesce(sum(jsonb_array_length(coalesce(nullif(e.value->'assignments','null'::jsonb),'[]'::jsonb))),0)
    into v_total_assignments
  from jsonb_array_elements(p_events) e;
  if v_total_assignments>2000 then
    raise exception 'O lote excede o limite de 2000 participações.';
  end if;

  if (
    select count(*) from jsonb_array_elements(p_events)
  ) <> (
    select count(distinct e.value->>'client_ref') from jsonb_array_elements(p_events) e
  ) then
    raise exception 'As referências locais das escalas devem ser únicas.';
  end if;

  v_hash := md5(p_events::text);
  insert into public.assignment_write_operations(operation_id,operation_kind,request_hash)
  values(p_operation_id,'create_schedules_batch',v_hash)
  on conflict(operation_id) do nothing;

  select * into v_operation
  from public.assignment_write_operations
  where operation_id=p_operation_id
  for update;

  if v_operation.operation_kind<>'create_schedules_batch'
     or v_operation.request_hash<>v_hash then
    raise exception 'A chave de operação já foi usada com outro conteúdo.';
  end if;
  if v_operation.result is not null then
    return v_operation.result;
  end if;

  -- Create all events inside the same transaction.
  for v_event in select value from jsonb_array_elements(p_events)
  loop
    v_client_ref := v_event->>'client_ref';
    v_event_date := (v_event->>'event_date')::date;
    v_event_time := (v_event->>'event_time')::time;

    insert into public.events(name,event_type,event_date,event_time,location,notes)
    values (
      trim(v_event->>'name'),
      coalesce(nullif(trim(v_event->>'event_type'),''),'Culto'),
      v_event_date,v_event_time,
      nullif(trim(v_event->>'location'),''),
      nullif(trim(v_event->>'notes'),'')
    )
    returning id into v_event_id;

    v_event_map := v_event_map || jsonb_build_array(jsonb_build_object(
      'client_ref',v_client_ref,'event_id',v_event_id,'assignments','[]'::jsonb
    ));
  end loop;

  -- Lock every member in the batch in stable order before validation/writes.
  perform 1
  from public.members m
  where m.id in (
    select distinct (a.value->>'member_id')::uuid
    from jsonb_array_elements(p_events) e
    cross join lateral jsonb_array_elements(coalesce(nullif(e.value->'assignments','null'::jsonb),'[]'::jsonb)) a
  )
  order by m.id
  for update;

  for v_event in select value from jsonb_array_elements(p_events)
  loop
    v_client_ref := v_event->>'client_ref';
    select (m.value->>'event_id')::uuid into v_event_id
    from jsonb_array_elements(v_event_map) m
    where m.value->>'client_ref'=v_client_ref;

    select e.event_date into v_event_date
    from public.events e where e.id=v_event_id;

    v_seen_members := array[]::text[];
    v_assignment_results := '[]'::jsonb;

    for v_assignment in
      select value from jsonb_array_elements(coalesce(nullif(v_event->'assignments','null'::jsonb),'[]'::jsonb))
    loop
      v_member_id := (v_assignment->>'member_id')::uuid;
      v_role_id := (v_assignment->>'role_id')::uuid;

      if v_member_id::text=any(v_seen_members) then
        raise exception 'Um integrante não pode ocupar duas funções na mesma escala.';
      end if;
      v_seen_members := array_append(v_seen_members,v_member_id::text);

      select m.status into v_member_status
      from public.members m where m.id=v_member_id;
      if v_member_status is distinct from 'Ativo' then
        raise exception 'Um integrante do lote não está ativo ou não existe.';
      end if;

      if not exists (select 1 from public.roles r where r.id=v_role_id) then
        raise exception 'Uma função do lote não foi encontrada.';
      end if;
      if not exists (
        select 1 from public.member_roles mr
        where mr.member_id=v_member_id and mr.role_id=v_role_id
      ) then
        raise exception 'Um integrante do lote não possui vínculo com a função selecionada.';
      end if;

      if public.member_has_approved_absence(v_member_id,v_event_id,v_event_date) then
        raise exception 'Um integrante do lote possui ausência aprovada na data da escala.';
      end if;

      insert into public.assignments(event_id,member_id,role_id)
      values(v_event_id,v_member_id,v_role_id)
      returning id into v_saved_assignment_id;

      v_assignment_results := v_assignment_results || jsonb_build_array(jsonb_build_object(
        'member_id',v_member_id,'role_id',v_role_id,'assignment_id',v_saved_assignment_id
      ));
    end loop;

    select count(*) into v_jairo_count
    from public.members m
    where m.deleted_at is null and lower(trim(m.name))='jairo';
    select count(*) into v_tiane_count
    from public.members m
    where m.deleted_at is null and lower(trim(m.name))='tiane';
    if v_jairo_count<>1 or v_tiane_count<>1 then
      raise exception 'É necessário haver exatamente um Jairo e uma Tiane ativos no cadastro.';
    end if;

    select m.id,m.status into v_jairo_id,v_jairo_status
    from public.members m where m.deleted_at is null and lower(trim(m.name))='jairo';
    select m.id,m.status into v_tiane_id,v_tiane_status
    from public.members m where m.deleted_at is null and lower(trim(m.name))='tiane';

    v_jairo_absent := public.member_has_approved_absence(v_jairo_id,v_event_id,v_event_date);
    v_tiane_absent := public.member_has_approved_absence(v_tiane_id,v_event_id,v_event_date);

    if not v_jairo_absent and v_jairo_status<>'Ativo' then
      raise exception 'Jairo não está ativo nem possui ausência aprovada nesta data.';
    end if;
    if not v_tiane_absent and v_tiane_status<>'Ativo' then
      raise exception 'Tiane não está ativa nem possui ausência aprovada nesta data.';
    end if;

    -- The pair is expected together only on the anchored rotation Sunday
    -- and its matching Thursday. Other days are rest days for both.
    v_pair_expected := public.is_pair_rotation_date(v_event_date);

    if v_jairo_absent and v_tiane_absent then
      if v_jairo_id::text=any(v_seen_members) or v_tiane_id::text=any(v_seen_members) then
        raise exception 'Jairo e Tiane estão indisponíveis nesta data.';
      end if;
    elsif v_jairo_absent then
      if v_jairo_id::text=any(v_seen_members) then
        raise exception 'Jairo está em ausência aprovada nesta data.';
      end if;
      if not (v_tiane_id::text=any(v_seen_members)) then
        raise exception 'Tiane deve permanecer escalada durante a ausência aprovada de Jairo.';
      end if;
    elsif v_tiane_absent then
      if v_tiane_id::text=any(v_seen_members) then
        raise exception 'Tiane está em ausência aprovada nesta data.';
      end if;
      if not (v_jairo_id::text=any(v_seen_members)) then
        raise exception 'Jairo deve permanecer escalado durante a ausência aprovada de Tiane.';
      end if;
    elsif v_pair_expected then
      if not (v_jairo_id::text=any(v_seen_members))
         or not (v_tiane_id::text=any(v_seen_members)) then
        raise exception 'Jairo e Tiane devem estar escalados juntos na data prevista do ciclo.';
      end if;
    else
      if v_jairo_id::text=any(v_seen_members) or v_tiane_id::text=any(v_seen_members) then
        raise exception 'Jairo e Tiane devem descansar fora do domingo previsto e da quinta-feira correspondente.';
      end if;
    end if;

    select jsonb_agg(
      case when item.value->>'client_ref'=v_client_ref
        then jsonb_set(item.value,'{assignments}',v_assignment_results,true)
        else item.value end
    ) into v_event_map
    from jsonb_array_elements(v_event_map) item;
  end loop;

  update public.assignment_write_operations
  set result=v_event_map
  where operation_id=p_operation_id;

  return v_event_map;
end;
$function$;

revoke all on function public.admin_create_schedules_batch(uuid,jsonb) from public, anon;
grant execute on function public.admin_create_schedules_batch(uuid,jsonb) to authenticated;

-- Atualiza o cache do PostgREST para expor a RPC recém-criada.
notify pgrst, 'reload schema';