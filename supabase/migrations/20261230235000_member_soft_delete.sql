-- Exclusão lógica de integrantes: preserva vínculos e histórico, mas bloqueia
-- novas operações com cadastros excluídos.
-- Esta migration é versionada no Git; NÃO é aplicada automaticamente ao Supabase.

begin;

alter table public.members
  add column if not exists deleted_at timestamptz,
  add column if not exists deleted_by uuid references public.user_profiles(id) on delete set null;

create index if not exists members_not_deleted_name_idx
  on public.members (name)
  where deleted_at is null;

-- Uma referência nova não pode apontar para integrante excluído.
-- Atualizações de status/decisão em solicitações antigas continuam permitidas,
-- pois os triggers só disparam quando as colunas de identidade são alteradas.
create or replace function public.reject_deleted_member_reference()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_member_id uuid;
  v_replacement_id uuid;
  v_deleted_at timestamptz;
begin
  v_member_id := nullif(to_jsonb(new)->>'member_id','')::uuid;
  if v_member_id is not null then
    select m.deleted_at into v_deleted_at
    from public.members m where m.id=v_member_id
    for share;
    if v_deleted_at is not null then
      raise exception 'Este integrante foi excluído e não pode receber novos vínculos ou solicitações.';
    end if;
  end if;

  if tg_table_name='absence_swap_requests' then
    v_replacement_id := nullif(to_jsonb(new)->>'replacement_member_id','')::uuid;
    if v_replacement_id is not null then
      select m.deleted_at into v_deleted_at
      from public.members m where m.id=v_replacement_id
      for share;
      if v_deleted_at is not null then
        raise exception 'O substituto selecionado foi excluído e não está mais disponível.';
      end if;
    end if;
  end if;
  return new;
end;
$function$;

alter function public.reject_deleted_member_reference() owner to postgres;
revoke all on function public.reject_deleted_member_reference() from public, anon, authenticated, service_role;

drop trigger if exists reject_deleted_member_assignments on public.assignments;
create trigger reject_deleted_member_assignments
before insert or update of member_id on public.assignments
for each row execute function public.reject_deleted_member_reference();

drop trigger if exists reject_deleted_member_roles on public.member_roles;
create trigger reject_deleted_member_roles
before insert or update of member_id on public.member_roles
for each row execute function public.reject_deleted_member_reference();

drop trigger if exists reject_deleted_member_absence_periods on public.absence_period_requests;
create trigger reject_deleted_member_absence_periods
before insert or update of member_id on public.absence_period_requests
for each row execute function public.reject_deleted_member_reference();

drop trigger if exists reject_deleted_member_swap_requests on public.absence_swap_requests;
create trigger reject_deleted_member_swap_requests
before insert or update of member_id, replacement_member_id on public.absence_swap_requests
for each row execute function public.reject_deleted_member_reference();

-- Atualização atômica do cadastro não pode ressuscitar um integrante excluído.
create or replace function public.admin_save_member(
  p_member_id uuid,
  p_name text,
  p_phone text,
  p_status text,
  p_notes text,
  p_role_ids uuid[]
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_member_id uuid;
  v_name text;
  v_role_count integer;
  v_distinct_role_count integer;
begin
  if auth.uid() is null then
    raise exception 'Somente um administrador pode salvar integrantes.';
  end if;

  perform 1
  from public.user_profiles up
  where up.id = auth.uid()
    and up.access_role = 'admin'
  for share;
  if not found then
    raise exception 'Somente um administrador pode salvar integrantes.';
  end if;

  v_name := nullif(trim(p_name), '');
  if v_name is null then raise exception 'Informe o nome do integrante.'; end if;
  if p_status is null or p_status not in ('Ativo','Inativo') then
    raise exception 'Status de integrante inválido.';
  end if;
  if p_role_ids is null or cardinality(p_role_ids)=0 then
    raise exception 'Selecione pelo menos uma função.';
  end if;
  if array_position(p_role_ids,null) is not null then
    raise exception 'A lista de funções contém um identificador inválido.';
  end if;

  select count(*),count(distinct role_id)
    into v_role_count,v_distinct_role_count
  from unnest(p_role_ids) as supplied(role_id);
  if v_role_count<>v_distinct_role_count then
    raise exception 'A lista de funções contém duplicidades.';
  end if;

  select count(*) into v_role_count
  from public.roles r where r.id=any(p_role_ids);
  if v_role_count<>cardinality(p_role_ids) then
    raise exception 'Uma ou mais funções não existem no cadastro.';
  end if;

  if p_member_id is null then
    insert into public.members(name,phone,status,notes)
    values(v_name,nullif(trim(p_phone),''),p_status,nullif(trim(p_notes),''))
    returning id into v_member_id;
  else
    select m.id into v_member_id
    from public.members m
    where m.id=p_member_id and m.deleted_at is null
    for update;
    if not found then
      raise exception 'O integrante não existe ou foi excluído. Cadastros excluídos não podem ser reativados pela edição.';
    end if;

    update public.members
    set name=v_name,phone=nullif(trim(p_phone),''),status=p_status,
        notes=nullif(trim(p_notes),'')
    where id=v_member_id;
  end if;

  delete from public.member_roles where member_id=v_member_id;
  insert into public.member_roles(member_id,role_id)
  select v_member_id,supplied.role_id
  from unnest(p_role_ids) as supplied(role_id);

  return jsonb_build_object(
    'id',v_member_id,'name',v_name,
    'phone',nullif(trim(p_phone),''),'status',p_status,
    'notes',nullif(trim(p_notes),''),'deleted_at',null
  );
end;
$function$;

alter function public.admin_save_member(uuid,text,text,text,text,uuid[]) owner to postgres;
revoke all on function public.admin_save_member(uuid,text,text,text,text,uuid[])
  from public, anon, authenticated, service_role;
grant execute on function public.admin_save_member(uuid,text,text,text,text,uuid[])
  to authenticated;

-- A operação agora marca o cadastro; não remove linha, conta, função ou histórico.
create or replace function public.admin_delete_member(p_member_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_member_id uuid;
begin
  if auth.uid() is null then
    raise exception 'Somente um administrador pode excluir integrantes.';
  end if;

  perform 1
  from public.user_profiles up
  where up.id=auth.uid() and up.access_role='admin'
  for share;
  if not found then
    raise exception 'Somente um administrador pode excluir integrantes.';
  end if;
  if p_member_id is null then
    raise exception 'Informe um integrante válido.';
  end if;

  select m.id into v_member_id
  from public.members m
  where m.id=p_member_id and m.deleted_at is null
  for update;
  if not found then return false; end if;

  update public.members
  set deleted_at=clock_timestamp(),deleted_by=auth.uid()
  where id=v_member_id and deleted_at is null;
  if not found then
    raise exception 'O integrante mudou durante a exclusão. Atualize a tela e tente novamente.';
  end if;
  return true;
end;
$function$;

alter function public.admin_delete_member(uuid) owner to postgres;
revoke all on function public.admin_delete_member(uuid)
  from public, anon, authenticated, service_role;
grant execute on function public.admin_delete_member(uuid) to authenticated;

-- Impede que clientes continuem usando DELETE físico pela API REST.
-- As exclusões passam exclusivamente pela RPC administrativa acima.
revoke delete on table public.members from public, anon, authenticated, service_role;

-- Substitutos excluídos nunca aparecem na lista, mesmo que ainda tenham status Ativo.
create or replace function public.get_active_members_for_swap_role(
  p_event_id uuid,
  p_role_id uuid
)
returns table(id uuid,name text)
language sql
stable
security definer
set search_path = ''
as $function$
  select distinct m.id,m.name
  from public.user_profiles up
  join public.assignments own_a
    on own_a.member_id=up.member_id
   and own_a.event_id=p_event_id
   and own_a.role_id=p_role_id
  join public.member_roles mr on mr.role_id=own_a.role_id
  join public.members m on m.id=mr.member_id
  join public.events e on e.id=p_event_id
  where up.id=(select auth.uid())
    and up.access_role='member'
    and m.status='Ativo'
    and m.deleted_at is null
    and m.id<>up.member_id
    and not exists (
      select 1 from public.assignments occupied
      where occupied.event_id=p_event_id and occupied.member_id=m.id
    )
    and not exists (
      select 1 from public.absence_period_requests absence
      where absence.member_id=m.id and absence.status='approved'
        and e.event_date between absence.start_date and absence.end_date
    )
    and not exists (
      select 1 from public.absence_swap_requests absence
      where absence.member_id=m.id and absence.event_id=p_event_id
        and absence.request_type='absence' and absence.status='approved'
        and absence.deleted_at is null
    )
  order by m.name;
$function$;

revoke all on function public.get_active_members_for_swap_role(uuid,uuid) from public, anon;
grant execute on function public.get_active_members_for_swap_role(uuid,uuid) to authenticated;

commit;
