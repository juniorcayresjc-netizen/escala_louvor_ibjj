-- RASCUNHO — API centralizada de escrita de eventos e participações.
-- NÃO EXECUTAR no Supabase compartilhado sem revisão e autorização explícita.
-- Depende do rascunho 202612280001_absence_periods_draft.sql.
-- Todas as rotinas são SECURITY DEFINER porque as escritas diretas serão revogadas.
-- Cada rotina verifica auth.uid()/perfil admin, usa search_path vazio e nomes qualificados.

begin;

create table if not exists public.assignment_write_operations (
  operation_id uuid primary key,
  operation_kind text not null,
  request_hash text not null,
  result jsonb,
  created_at timestamptz not null default now()
);

alter table public.assignment_write_operations enable row level security;
revoke all on table public.assignment_write_operations from public, anon, authenticated;

-- Atualiza metadados do evento ou cria um novo. Em atualizações, bloqueia
-- primeiro o evento e depois os integrantes já vinculados, em ordem UUID.
create or replace function public.admin_upsert_event(
  p_event_id uuid,
  p_name text,
  p_event_type text,
  p_event_date date,
  p_event_time time,
  p_location text,
  p_notes text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_id uuid;
  v_jairo_id uuid;
  v_tiane_id uuid;
  v_pair_count integer;
  v_jairo_absent boolean;
  v_tiane_absent boolean;
  v_jairo_assigned boolean;
  v_tiane_assigned boolean;
begin
  if auth.uid() is null or not exists (
    select 1 from public.user_profiles up
    where up.id = auth.uid() and up.access_role = 'admin'
  ) then
    raise exception 'Somente um administrador pode salvar escalas.';
  end if;

  if nullif(trim(p_name), '') is null or p_event_date is null or p_event_time is null then
    raise exception 'Nome, data e horário da escala são obrigatórios.';
  end if;

  if p_event_id is null then
    insert into public.events(name,event_type,event_date,event_time,location,notes)
    values (trim(p_name),coalesce(nullif(trim(p_event_type),''),'Culto'),
            p_event_date,p_event_time,nullif(trim(p_location),''),nullif(trim(p_notes),''))
    returning id into v_id;
  else
    -- O advisory lock torna a criação com UUID fornecido idempotente mesmo
    -- quando duas tentativas chegam simultaneamente após um timeout.
    perform pg_advisory_xact_lock(hashtextextended(p_event_id::text,0));

    perform 1 from public.events e where e.id=p_event_id for update;
    if not found then
      insert into public.events(id,name,event_type,event_date,event_time,location,notes)
      values (p_event_id,trim(p_name),coalesce(nullif(trim(p_event_type),''),'Culto'),
              p_event_date,p_event_time,nullif(trim(p_location),''),nullif(trim(p_notes),''))
      returning id into v_id;
    else
      select count(*) into v_pair_count
      from public.members m
      where lower(trim(m.name)) in ('jairo','tiane');
      if v_pair_count=2 then
        select m.id into v_jairo_id from public.members m where lower(trim(m.name))='jairo';
        select m.id into v_tiane_id from public.members m where lower(trim(m.name))='tiane';
      elsif exists (
        select 1 from public.assignments a
        join public.members m on m.id=a.member_id
        where a.event_id=p_event_id and lower(trim(m.name)) in ('jairo','tiane')
      ) then
        raise exception 'Não foi possível validar o par Jairo/Tiane nesta escala.';
      end if;

      perform 1
      from public.members m
      where m.id in (
        select a.member_id from public.assignments a where a.event_id=p_event_id
        union
        select v_jairo_id where v_jairo_id is not null
        union
        select v_tiane_id where v_tiane_id is not null
      )
      order by m.id
      for update;

      update public.events
      set name=trim(p_name),
          event_type=coalesce(nullif(trim(p_event_type),''),'Culto'),
          event_date=p_event_date,
          event_time=p_event_time,
          location=nullif(trim(p_location),''),
          notes=nullif(trim(p_notes),'')
      where id=p_event_id
      returning id into v_id;

      if v_jairo_id is not null and v_tiane_id is not null then
        v_jairo_absent := exists (
          select 1 from public.absence_period_requests apr
          where apr.member_id=v_jairo_id and apr.status='approved'
            and p_event_date between apr.start_date and apr.end_date
        );
        v_tiane_absent := exists (
          select 1 from public.absence_period_requests apr
          where apr.member_id=v_tiane_id and apr.status='approved'
            and p_event_date between apr.start_date and apr.end_date
        );
        select exists(select 1 from public.assignments a
          where a.event_id=p_event_id and a.member_id=v_jairo_id) into v_jairo_assigned;
        select exists(select 1 from public.assignments a
          where a.event_id=p_event_id and a.member_id=v_tiane_id) into v_tiane_assigned;

        if v_jairo_assigned and not v_tiane_assigned and not v_tiane_absent then
          raise exception 'Jairo e Tiane devem permanecer juntos; a nova data encerra a exceção de ausência.';
        end if;
        if v_tiane_assigned and not v_jairo_assigned and not v_jairo_absent then
          raise exception 'Jairo e Tiane devem permanecer juntos; a nova data encerra a exceção de ausência.';
        end if;
      end if;
    end if;
  end if;

  return v_id;
end;
$function$;

-- Inclusão manual de uma participação. Repetir a mesma chamada retorna
-- o ID existente; o mesmo integrante não pode ocupar outra função no evento.
create or replace function public.admin_add_event_assignment(
  p_event_id uuid,
  p_member_id uuid,
  p_role_id uuid,
  p_partner_role_id uuid
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_event_date date;
  v_member_status text;
  v_member_name text;
  v_partner_id uuid;
  v_partner_status text;
  v_partner_absent boolean := false;
  v_existing_id uuid;
  v_existing_role_id uuid;
  v_partner_existing_role_id uuid;
  v_is_pair boolean := false;
begin
  if auth.uid() is null or not exists (
    select 1 from public.user_profiles up
    where up.id=auth.uid() and up.access_role='admin'
  ) then
    raise exception 'Somente um administrador pode montar escalas.';
  end if;

  select e.event_date into v_event_date
  from public.events e where e.id=p_event_id for update;
  if not found then raise exception 'A escala não foi encontrada.'; end if;

  select m.name into v_member_name
  from public.members m where m.id=p_member_id;
  if not found then raise exception 'O integrante não foi encontrado.'; end if;

  if lower(trim(v_member_name))='jairo' then
    v_is_pair := true;
    select m.id into v_partner_id from public.members m
    where lower(trim(m.name))='tiane' order by m.id limit 1;
  elsif lower(trim(v_member_name))='tiane' then
    v_is_pair := true;
    select m.id into v_partner_id from public.members m
    where lower(trim(m.name))='jairo' order by m.id limit 1;
  end if;

  if v_is_pair and v_partner_id is null then
    raise exception 'Não foi possível localizar o outro integrante do par Jairo/Tiane.';
  end if;

  perform 1 from public.members m
  where m.id in (p_member_id,v_partner_id)
  order by m.id
  for update;

  select m.status into v_member_status
  from public.members m where m.id=p_member_id;
  if v_member_status <> 'Ativo' then raise exception 'Somente integrantes ativos podem ser escalados.'; end if;

  if exists (
    select 1 from public.absence_period_requests apr
    where apr.member_id=p_member_id and apr.status='approved'
      and v_event_date between apr.start_date and apr.end_date
  ) then
    raise exception 'Este integrante possui ausência aprovada nesta data e não pode ser escalado.';
  end if;

  if not exists (
    select 1 from public.member_roles mr
    where mr.member_id=p_member_id and mr.role_id=p_role_id
  ) then
    raise exception 'O integrante não está vinculado a esta função.';
  end if;

  if v_partner_id is not null then
    if not exists (select 1 from public.members where id=v_partner_id) then
      raise exception 'Não foi possível localizar o outro integrante do par Jairo/Tiane.';
    end if;

    v_partner_absent := exists (
      select 1 from public.absence_period_requests apr
      where apr.member_id=v_partner_id and apr.status='approved'
        and v_event_date between apr.start_date and apr.end_date
    );

    if v_partner_absent then
      if exists (
        select 1 from public.assignments a
        where a.event_id=p_event_id and a.member_id=v_partner_id
      ) then
        raise exception 'O integrante com ausência aprovada ainda aparece na escala. Atualize a escala antes de continuar.';
      end if;
    else
      select m.status into v_partner_status
      from public.members m where m.id=v_partner_id;
      if v_partner_status is distinct from 'Ativo' then
        raise exception 'Jairo e Tiane devem ser escalados juntos; o outro integrante não está ativo nem possui ausência aprovada.';
      end if;

      select a.role_id into v_partner_existing_role_id
      from public.assignments a
      where a.event_id=p_event_id and a.member_id=v_partner_id;

      if v_partner_existing_role_id is not null then
        if not exists (
          select 1 from public.member_roles mr
          where mr.member_id=v_partner_id and mr.role_id=v_partner_existing_role_id
        ) then
          raise exception 'A função atual do outro integrante não está mais vinculada ao cadastro.';
        end if;
      else
        if p_partner_role_id is null or not exists (
          select 1 from public.member_roles mr
          where mr.member_id=v_partner_id and mr.role_id=p_partner_role_id
        ) then
          raise exception 'Informe uma função válida para o outro integrante do par Jairo/Tiane.';
        end if;

        insert into public.assignments(event_id,member_id,role_id)
        values(p_event_id,v_partner_id,p_partner_role_id);
      end if;
    end if;
  end if;

  select a.id,a.role_id into v_existing_id,v_existing_role_id
  from public.assignments a
  where a.event_id=p_event_id and a.member_id=p_member_id;

  if v_existing_id is not null then
    if v_existing_role_id<>p_role_id then
      raise exception 'Um integrante não pode ocupar duas funções na mesma escala.';
    end if;
    return v_existing_id;
  end if;

  insert into public.assignments(event_id,member_id,role_id)
  values(p_event_id,p_member_id,p_role_id)
  returning id into v_existing_id;

  return v_existing_id;
end;
$function$;

-- Remove participação sob a mesma ordem de bloqueio evento -> integrante.
create or replace function public.admin_remove_event_assignment(p_assignment_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_event_id uuid;
  v_member_id uuid;
  v_rechecked_event_id uuid;
  v_rechecked_member_id uuid;
  v_member_name text;
  v_partner_id uuid;
  v_partner_absent boolean := false;
  v_is_pair boolean := false;
begin
  if auth.uid() is null or not exists (
    select 1 from public.user_profiles up
    where up.id=auth.uid() and up.access_role='admin'
  ) then
    raise exception 'Somente um administrador pode remover participações.';
  end if;

  select a.event_id,a.member_id into v_event_id,v_member_id
  from public.assignments a where a.id=p_assignment_id;
  if not found then return false; end if;

  perform 1 from public.events e where e.id=v_event_id for update;
  if not found then raise exception 'A escala vinculada não foi encontrada.'; end if;

  select m.name into v_member_name
  from public.members m where m.id=v_member_id;
  if lower(trim(v_member_name))='jairo' then
    v_is_pair := true;
    select m.id into v_partner_id from public.members m
    where lower(trim(m.name))='tiane' order by m.id limit 1;
  elsif lower(trim(v_member_name))='tiane' then
    v_is_pair := true;
    select m.id into v_partner_id from public.members m
    where lower(trim(m.name))='jairo' order by m.id limit 1;
  end if;

  if v_is_pair and v_partner_id is null then
    raise exception 'Não foi possível localizar o outro integrante do par Jairo/Tiane.';
  end if;

  perform 1 from public.members m
  where m.id in (v_member_id,v_partner_id)
  order by m.id
  for update;

  select a.event_id,a.member_id into v_rechecked_event_id,v_rechecked_member_id
  from public.assignments a where a.id=p_assignment_id for update;
  if not found then return false; end if;
  if v_rechecked_event_id is distinct from v_event_id
     or v_rechecked_member_id is distinct from v_member_id then
    raise exception 'A participação mudou durante a operação. Atualize a tela e tente novamente.';
  end if;

  if v_partner_id is not null then
    v_partner_absent := exists (
      select 1 from public.absence_period_requests apr
      join public.events e on e.id=v_event_id
      where apr.member_id=v_partner_id and apr.status='approved'
        and e.event_date between apr.start_date and apr.end_date
    );
  end if;

  if v_partner_id is not null and not v_partner_absent then
    delete from public.assignments
    where event_id=v_event_id and member_id in (v_member_id,v_partner_id);
  else
    delete from public.assignments where id=p_assignment_id;
  end if;

  return true;
end;
$function$;

-- Exclusão do evento. O trigger existente preserva snapshots e cancela
-- solicitações pendentes; aqui os integrantes são bloqueados antes da cascata.
create or replace function public.admin_delete_event(p_event_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if auth.uid() is null or not exists (
    select 1 from public.user_profiles up
    where up.id=auth.uid() and up.access_role='admin'
  ) then
    raise exception 'Somente um administrador pode excluir escalas.';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(p_event_id::text,0));
  perform 1 from public.events e where e.id=p_event_id for update;
  if not found then return false; end if;

  perform 1
  from public.members m
  join public.assignments a on a.member_id=m.id
  where a.event_id=p_event_id
  order by m.id
  for update of m;

  delete from public.events where id=p_event_id;
  return true;
end;
$function$;

-- Aprovação/recusa de pedido e transferência de troca numa única transação.
-- Ordem: evento -> solicitação -> integrantes (UUID crescente) -> participação.
create or replace function public.admin_review_member_request(
  p_request_id uuid,
  p_decision text,
  p_admin_response text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_initial record;
  v_request public.absence_swap_requests%rowtype;
  v_event_date date;
  v_assignment_id uuid;
  v_role_id uuid;
  v_member_status text;
  v_assignment_count integer;
  v_original_name text;
  v_replacement_name text;
  v_original_partner_id uuid;
  v_replacement_partner_id uuid;
begin
  if auth.uid() is null or not exists (
    select 1 from public.user_profiles up
    where up.id=auth.uid() and up.access_role='admin'
  ) then
    raise exception 'Somente um administrador pode analisar solicitações.';
  end if;

  if p_decision is null or p_decision not in ('approved','rejected') then
    raise exception 'Decisão administrativa inválida.';
  end if;
  if nullif(trim(p_admin_response),'') is null or char_length(trim(p_admin_response))>2000 then
    raise exception 'Registre uma resposta de até 2000 caracteres.';
  end if;

  select r.id,r.event_id into v_initial
  from public.absence_swap_requests r where r.id=p_request_id;
  if not found then raise exception 'A solicitação não foi encontrada.'; end if;

  if v_initial.event_id is not null then
    select e.event_date into v_event_date
    from public.events e where e.id=v_initial.event_id for update;
    if not found then raise exception 'A escala vinculada não foi encontrada.'; end if;
  end if;

  select * into v_request
  from public.absence_swap_requests r
  where r.id=p_request_id
  for update;

  if v_request.deleted_at is not null
     or v_request.status not in ('pending','awaiting_substitute','declined_by_substitute') then
    raise exception 'Esta solicitação já foi tratada ou não está disponível.';
  end if;
  if v_request.event_id is distinct from v_initial.event_id then
    raise exception 'A solicitação mudou durante a operação. Atualize a tela.';
  end if;
  if v_request.status in ('awaiting_substitute','declined_by_substitute')
     and p_decision <> 'rejected' then
    raise exception 'Esta solicitação não pode ser aprovada neste estado.';
  end if;

  select m.name into v_original_name
  from public.members m where m.id=v_request.member_id;
  if lower(trim(v_original_name))='jairo' then
    select m.id into v_original_partner_id from public.members m
    where lower(trim(m.name))='tiane' order by m.id limit 1;
    if v_original_partner_id is null then
      raise exception 'Não foi possível localizar Tiane para validar a regra conjunta.';
    end if;
  elsif lower(trim(v_original_name))='tiane' then
    select m.id into v_original_partner_id from public.members m
    where lower(trim(m.name))='jairo' order by m.id limit 1;
    if v_original_partner_id is null then
      raise exception 'Não foi possível localizar Jairo para validar a regra conjunta.';
    end if;
  end if;

  if v_request.replacement_member_id is not null then
    select m.name into v_replacement_name
    from public.members m where m.id=v_request.replacement_member_id;
    if lower(trim(v_replacement_name))='jairo' then
      select m.id into v_replacement_partner_id from public.members m
      where lower(trim(m.name))='tiane' order by m.id limit 1;
      if v_replacement_partner_id is null then
        raise exception 'Não foi possível localizar Tiane para validar a regra conjunta.';
      end if;
    elsif lower(trim(v_replacement_name))='tiane' then
      select m.id into v_replacement_partner_id from public.members m
      where lower(trim(m.name))='jairo' order by m.id limit 1;
      if v_replacement_partner_id is null then
        raise exception 'Não foi possível localizar Jairo para validar a regra conjunta.';
      end if;
    end if;
  end if;

  perform 1 from public.members m
  where m.id in (
    v_request.member_id,v_request.replacement_member_id,
    v_original_partner_id,v_replacement_partner_id
  )
  order by m.id
  for update;

  if p_decision='approved' and v_request.request_type='swap' then
    if v_request.status<>'pending'
       or v_request.replacement_response<>'accepted'
       or v_request.event_id is null
       or v_request.replacement_member_id is null then
      raise exception 'A troca ainda não foi aceita pelo substituto.';
    end if;

    if v_original_partner_id is not null and not exists (
      select 1 from public.absence_period_requests apr
      where apr.member_id=v_original_partner_id and apr.status='approved'
        and v_event_date between apr.start_date and apr.end_date
    ) then
      raise exception 'Jairo e Tiane devem permanecer juntos; a troca individual só pode ser aprovada durante ausência aprovada do outro.';
    end if;

    if v_replacement_partner_id is not null and not exists (
      select 1 from public.absence_period_requests apr
      where apr.member_id=v_replacement_partner_id and apr.status='approved'
        and v_event_date between apr.start_date and apr.end_date
    ) then
      raise exception 'O substituto é Jairo ou Tiane; a troca individual só pode ser aprovada durante ausência aprovada do outro.';
    end if;

    select count(*) into v_assignment_count
    from public.assignments a
    where a.event_id=v_request.event_id and a.member_id=v_request.member_id;
    if v_assignment_count<>1 then
      raise exception 'A participação original não existe ou não é única nesta escala.';
    end if;

    select a.id,a.role_id into v_assignment_id,v_role_id
    from public.assignments a
    where a.event_id=v_request.event_id and a.member_id=v_request.member_id
    for update;

    select m.status into v_member_status
    from public.members m where m.id=v_request.replacement_member_id;
    if v_member_status is distinct from 'Ativo' then
      raise exception 'O substituto não está ativo.';
    end if;

    if not exists (
      select 1 from public.member_roles mr
      where mr.member_id=v_request.replacement_member_id and mr.role_id=v_role_id
    ) then
      raise exception 'O substituto não possui vínculo com a função da escala.';
    end if;

    if exists (
      select 1 from public.assignments a
      where a.event_id=v_request.event_id
        and a.member_id=v_request.replacement_member_id
    ) then
      raise exception 'O substituto já ocupa uma função nesta escala.';
    end if;

    if exists (
      select 1 from public.absence_period_requests apr
      where apr.member_id=v_request.replacement_member_id
        and apr.status='approved'
        and v_event_date between apr.start_date and apr.end_date
    ) then
      raise exception 'O substituto possui ausência aprovada nesta data.';
    end if;

    update public.assignments
    set member_id=v_request.replacement_member_id
    where id=v_assignment_id and member_id=v_request.member_id;
    if not found then raise exception 'A transferência da participação não foi concluída.'; end if;
  end if;

  update public.absence_swap_requests
  set status=p_decision,
      admin_response=trim(p_admin_response),
      updated_at=now()
  where id=p_request_id;

  return jsonb_build_object(
    'request_id',p_request_id,
    'status',p_decision,
    'transferred_assignment_id',v_assignment_id
  );
end;
$function$;

-- Cria escalas e todas as participações numa única transação.
-- p_events: [{client_ref,name,event_type,event_date,event_time,location,notes,
--             assignments:[{member_id,role_id}]}]
-- A chave de idempotência impede duplicação após timeout/repetição da chamada.
create or replace function public.admin_create_schedules_batch(
  p_operation_id uuid,
  p_events jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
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

  -- Eventos novos são criados e ficam bloqueados pela transação.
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

  -- Bloqueia todos os integrantes do lote em ordem crescente antes de validar
  -- elegibilidade/ausência e inserir qualquer participação.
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

      if exists (
        select 1 from public.absence_period_requests apr
        where apr.member_id=v_member_id and apr.status='approved'
          and v_event_date between apr.start_date and apr.end_date
      ) then
        raise exception 'Um integrante do lote possui ausência aprovada na data da escala.';
      end if;

      insert into public.assignments(event_id,member_id,role_id)
      values(v_event_id,v_member_id,v_role_id)
      returning id into v_saved_assignment_id;

      v_assignment_results := v_assignment_results || jsonb_build_array(jsonb_build_object(
        'member_id',v_member_id,'role_id',v_role_id,'assignment_id',v_saved_assignment_id
      ));
    end loop;

    select count(*) into v_pair_count
    from public.members m
    where lower(trim(m.name)) in ('jairo','tiane');
    if v_pair_count<>2 then
      raise exception 'Não foi possível localizar exatamente Jairo e Tiane no cadastro.';
    end if;

    select m.id,m.status into v_jairo_id,v_jairo_status
    from public.members m where lower(trim(m.name))='jairo';
    select m.id,m.status into v_tiane_id,v_tiane_status
    from public.members m where lower(trim(m.name))='tiane';

    v_jairo_absent := exists (
      select 1 from public.absence_period_requests apr
      where apr.member_id=v_jairo_id and apr.status='approved'
        and v_event_date between apr.start_date and apr.end_date
    );
    v_tiane_absent := exists (
      select 1 from public.absence_period_requests apr
      where apr.member_id=v_tiane_id and apr.status='approved'
        and v_event_date between apr.start_date and apr.end_date
    );

    if not v_jairo_absent and v_jairo_status<>'Ativo' then
      raise exception 'Jairo não está ativo nem possui ausência aprovada nesta data.';
    end if;
    if not v_tiane_absent and v_tiane_status<>'Ativo' then
      raise exception 'Tiane não está ativa nem possui ausência aprovada nesta data.';
    end if;

    if not v_jairo_absent and not v_tiane_absent then
      if not (v_jairo_id::text=any(v_seen_members))
         or not (v_tiane_id::text=any(v_seen_members)) then
        raise exception 'Jairo e Tiane devem estar escalados juntos, salvo ausência aprovada de um deles.';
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

-- As funções não são endpoints públicos: somente authenticated pode chamá-las.
revoke all on function public.admin_upsert_event(uuid,text,text,date,time,text,text)
  from public,anon,authenticated;
revoke all on function public.admin_add_event_assignment(uuid,uuid,uuid,uuid)
  from public,anon,authenticated;
revoke all on function public.admin_remove_event_assignment(uuid)
  from public,anon,authenticated;
revoke all on function public.admin_delete_event(uuid)
  from public,anon,authenticated;
revoke all on function public.admin_review_member_request(uuid,text,text)
  from public,anon,authenticated;
revoke all on function public.admin_create_schedules_batch(uuid,jsonb)
  from public,anon,authenticated;

grant execute on function public.admin_upsert_event(uuid,text,text,date,time,text,text) to authenticated;
grant execute on function public.admin_add_event_assignment(uuid,uuid,uuid,uuid) to authenticated;
grant execute on function public.admin_remove_event_assignment(uuid) to authenticated;
grant execute on function public.admin_delete_event(uuid) to authenticated;
grant execute on function public.admin_review_member_request(uuid,text,text) to authenticated;
grant execute on function public.admin_create_schedules_batch(uuid,jsonb) to authenticated;

commit;

-- IMPORTANTE:
-- 1. Não revogar grants INSERT/UPDATE/DELETE das tabelas ainda. Primeiro migrar
--    todos os caminhos do frontend, incluindo a importação local inicial.
-- 2. SECURITY DEFINER e grants só podem ser aplicados após revisão de owner,
--    RLS, search_path, auth.uid(), EXECUTE e testes com roles reais.
-- 3. Este rascunho ainda requer testes concorrentes envolvendo mudança de data,
--    exclusão de evento, aprovação de troca e lotes com membros repetidos.
