-- Restore integral do backup: merge-only, validado por SHA-256 no servidor.
-- Esta migration será aplicada inicialmente somente em PostgreSQL descartável pelo CI.
begin;

create schema if not exists private;
revoke all on schema private from public, anon, authenticated;

create or replace function private.restore_insert_if_missing(
  p_table text,
  p_key_columns text[],
  p_compare_row jsonb,
  p_insert_row jsonb
)
returns boolean
language plpgsql
set search_path = ''
as $function$
declare
  v_rel regclass;
  v_predicate text;
  v_existing jsonb;
  v_normalized jsonb;
  v_column_count integer;
  v_key_count integer;
begin
  if p_table not in (
    'roles','members','events','user_profiles','member_roles','assignments',
    'absence_period_requests','absence_swap_requests',
    'absence_event_assignment_archive','absence_period_assignment_archive',
    'assignment_write_operations'
  ) then
    raise exception 'RESTORE_INVALID: tabela não permitida.';
  end if;

  if p_key_columns is distinct from (case p_table
    when 'member_roles' then array['member_id','role_id']::text[]
    when 'assignment_write_operations' then array['operation_id']::text[]
    else array['id']::text[]
  end) then
    raise exception 'RESTORE_INVALID: chave da tabela não permitida.';
  end if;

  v_rel := to_regclass(format('public.%I',p_table));
  if v_rel is null then
    raise exception 'RESTORE_INVALID: tabela ausente no banco.';
  end if;

  if jsonb_typeof(p_compare_row) <> 'object'
     or jsonb_typeof(p_insert_row) <> 'object' then
    raise exception 'RESTORE_INVALID: cada registro deve ser um objeto.';
  end if;

  select count(*) into v_column_count
  from pg_attribute
  where attrelid=v_rel and attnum>0 and not attisdropped;

  if (select count(*) from jsonb_object_keys(p_compare_row)) <> v_column_count
     or (select count(*) from jsonb_object_keys(p_insert_row)) <> v_column_count
     or exists (
       select 1 from jsonb_object_keys(p_compare_row) k
       where not exists (
         select 1 from pg_attribute a
         where a.attrelid=v_rel and a.attnum>0 and not a.attisdropped
           and a.attname=k
       )
     )
     or exists (
       select 1 from jsonb_object_keys(p_insert_row) k
       where not exists (
         select 1 from pg_attribute a
         where a.attrelid=v_rel and a.attnum>0 and not a.attisdropped
           and a.attname=k
       )
     ) then
    raise exception 'RESTORE_INVALID: colunas do registro não correspondem ao schema.';
  end if;

  select count(*) into v_key_count
  from unnest(p_key_columns) k
  where p_compare_row ? k and p_compare_row->k is not null
    and p_compare_row->k <> 'null'::jsonb;

  if v_key_count <> cardinality(p_key_columns) then
    raise exception 'RESTORE_INVALID: chave primária ausente.';
  end if;

  select string_agg(
    format('(to_jsonb(t)->>%L) IS NOT DISTINCT FROM ($1->>%L)',k,k),
    ' AND ' order by ord
  )
  into v_predicate
  from unnest(p_key_columns) with ordinality as keys(k,ord);

  execute format('select to_jsonb(t) from public.%I t where %s',p_table,v_predicate)
    into v_existing using p_compare_row;

  if v_existing is not null then
    execute format(
      'select to_jsonb(jsonb_populate_record(null::public.%I,$1))',
      p_table
    ) into v_normalized using p_compare_row;

    if v_existing is distinct from v_normalized then
      raise exception 'RESTORE_CONFLICT: mesmo identificador com conteúdo diferente na tabela %.',p_table;
    end if;
    return false;
  end if;

  execute format(
    'insert into public.%I select (jsonb_populate_record(null::public.%I,$1)).*',
    p_table,p_table
  ) using p_insert_row;

  return true;
exception
  when unique_violation then
    raise exception 'RESTORE_CONFLICT: chave única conflitante na tabela %.',p_table;
end;
$function$;

revoke all on function private.restore_insert_if_missing(text,text[],jsonb,jsonb)
  from public, anon, authenticated, service_role;

-- Durante a restauração administrativa, preserva os valores do backup
-- sem permitir que gatilhos de criação normal reescrevam snapshots ou rejeitem
-- referências históricas a integrantes excluídos logicamente. FKs e CHECKs seguem ativos.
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
  if current_setting('app.full_backup_restore',true) = 'on' then
    return new;
  end if;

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

create or replace function public.guard_assignment_absence_period()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_event_date date;
begin
  if current_setting('app.full_backup_restore',true) = 'on' then
    return new;
  end if;

  if tg_op = 'UPDATE' and old.member_id is distinct from new.member_id then
    perform 1 from public.members m
    where m.id in (old.member_id, new.member_id)
    order by m.id
    for update;
  else
    perform 1 from public.members m where m.id = new.member_id for update;
  end if;

  select e.event_date into v_event_date
  from public.events e where e.id = new.event_id;

  if v_event_date is null then
    raise exception 'A escala informada não foi encontrada.';
  end if;

  if public.member_has_approved_absence(new.member_id,new.event_id,v_event_date) then
    raise exception 'Este integrante possui ausência aprovada nesta data e não pode ser escalado.';
  end if;

  return new;
end;
$function$;

create or replace function public.set_assignment_history_snapshots()
returns trigger
language plpgsql
set search_path = ''
as $function$
begin
  if current_setting('app.full_backup_restore',true) = 'on' then
    return new;
  end if;

  if tg_op = 'INSERT' then
    select m.name into new.member_name_snapshot
    from public.members m
    where m.id = new.member_id;

    if not found then
      raise exception 'Integrante não encontrado para registrar o histórico.';
    end if;

    select r.name into new.role_name_snapshot
    from public.roles r
    where r.id = new.role_id;

    if not found then
      raise exception 'Função não encontrada para registrar o histórico.';
    end if;
  else
    if new.member_id is distinct from old.member_id then
      select m.name into new.member_name_snapshot
      from public.members m
      where m.id = new.member_id;

      if not found then
        raise exception 'Integrante não encontrado para atualizar o histórico.';
      end if;
    else
      new.member_name_snapshot := old.member_name_snapshot;
    end if;

    if new.role_id is distinct from old.role_id then
      select r.name into new.role_name_snapshot
      from public.roles r
      where r.id = new.role_id;

      if not found then
        raise exception 'Função não encontrada para atualizar o histórico.';
      end if;
    else
      new.role_name_snapshot := old.role_name_snapshot;
    end if;
  end if;

  return new;
end;
$function$;

create or replace function public.set_absence_swap_request_role_snapshot()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_member_id uuid;
  v_role_name text;
begin
  if current_setting('app.full_backup_restore',true) = 'on' then
    return new;
  end if;

  if new.request_type = 'absence' then
    if new.role_id is not null or new.role_snapshot_name is not null then
      raise exception 'Solicitações de ausência não podem conter função específica.';
    end if;
    return new;
  end if;

  if new.request_type <> 'swap' then
    raise exception 'Tipo de solicitação inválido.';
  end if;

  if new.role_id is null then
    new.role_snapshot_name := null;
    return new;
  end if;

  select up.member_id into v_member_id
  from public.user_profiles up
  where up.id = (select auth.uid())
    and up.access_role = 'member';

  if v_member_id is null
     or new.user_id is distinct from (select auth.uid())
     or new.member_id is distinct from v_member_id then
    raise exception 'Solicitante inválido para esta troca.';
  end if;

  select r.name into v_role_name
  from public.assignments a
  join public.roles r on r.id = a.role_id
  where a.event_id = new.event_id
    and a.member_id = new.member_id
    and a.role_id = new.role_id;

  if v_role_name is null then
    raise exception 'Você não está escalado nesta função para este evento.';
  end if;

  new.role_snapshot_name := v_role_name;
  return new;
end;
$function$;

create or replace function public.admin_restore_full_backup(
  p_payload_text text,
  p_checksum text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_payload jsonb;
  v_tables jsonb;
  v_counts jsonb;
  v_table text;
  v_row jsonb;
  v_insert_row jsonb;
  v_count integer;
  v_expected_tables text[] := array[
    'absence_event_assignment_archive',
    'absence_period_assignment_archive',
    'absence_period_requests',
    'absence_swap_requests',
    'assignment_write_operations',
    'assignments',
    'events',
    'member_roles',
    'members',
    'roles',
    'user_profiles'
  ];
  v_table_keys text[];
  v_count_keys text[];
  v_top_keys text[];
  v_inserted integer := 0;
  v_deleted_by uuid;
  v_member_id uuid;
  v_previous_restore_mode text;
begin
  if auth.uid() is null or not exists (
    select 1 from public.user_profiles up
    where up.id=auth.uid() and up.access_role='admin'
  ) then
    raise exception 'Somente um administrador pode restaurar backup.';
  end if;

  if p_payload_text is null or length(p_payload_text)=0
     or p_checksum is null or p_checksum !~ '^[0-9a-fA-F]{64}$' then
    raise exception 'RESTORE_INVALID: payload ou checksum ausente.';
  end if;

  if encode(
    extensions.digest(convert_to(p_payload_text,'UTF8'),'sha256'),
    'hex'
  ) <> lower(p_checksum) then
    raise exception 'RESTORE_CHECKSUM: a integridade SHA-256 não confere.';
  end if;

  begin
    v_payload := p_payload_text::jsonb;
  exception when others then
    raise exception 'RESTORE_INVALID: JSON inválido.';
  end;

  if jsonb_typeof(v_payload) is distinct from 'object' then
    raise exception 'RESTORE_INVALID: o envelope deve ser um objeto JSON.';
  end if;

  if (select count(*) from jsonb_object_keys(v_payload)) <> 6
     or v_payload->>'format' is distinct from 'escala-louvor-full-backup'
     or v_payload->>'schema_version' is distinct from '1'
     or jsonb_typeof(v_payload->'generated_at') is distinct from 'string'
     or jsonb_typeof(v_payload->'tables') is distinct from 'object'
     or jsonb_typeof(v_payload->'counts') is distinct from 'object'
     or jsonb_typeof(v_payload->'authentication') is distinct from 'object'
     or v_payload->'authentication'->>'included' is distinct from 'false' then
    raise exception 'RESTORE_INVALID: envelope, versão ou autenticação inválidos.';
  end if;

  select array_agg(k order by k) into v_top_keys
  from jsonb_object_keys(v_payload) k;
  if cardinality(v_top_keys) <> 6
     or not (v_top_keys @> array[
       'authentication','counts','format','generated_at','schema_version','tables'
     ]::text[]) then
    raise exception 'RESTORE_INVALID: campos inesperados no envelope.';
  end if;

  v_tables := v_payload->'tables';
  v_counts := v_payload->'counts';

  select array_agg(k order by k) into v_table_keys
  from jsonb_object_keys(v_tables) k;
  select array_agg(k order by k) into v_count_keys
  from jsonb_object_keys(v_counts) k;

  if cardinality(v_table_keys) <> cardinality(v_expected_tables)
     or cardinality(v_count_keys) <> cardinality(v_expected_tables)
     or not (v_table_keys @> v_expected_tables)
     or not (v_count_keys @> v_expected_tables) then
    raise exception 'RESTORE_INVALID: o backup deve conter exatamente as 11 tabelas e contagens.';
  end if;

  foreach v_table in array v_expected_tables loop
    if jsonb_typeof(v_tables->v_table) <> 'array'
       or jsonb_typeof(v_counts->v_table) <> 'number' then
      raise exception 'RESTORE_INVALID: tabela ou contagem inválida (%).',v_table;
    end if;
    select count(*) into v_count
    from jsonb_array_elements(v_tables->v_table);
    if (v_counts->>v_table)::numeric <> v_count then
      raise exception 'RESTORE_INVALID: contagem divergente (%).',v_table;
    end if;
  end loop;

  -- Identidades Auth nunca são importadas. Perfis e solicitações só podem
  -- referenciar contas já existentes; as FKs também revalidam durante INSERT.
  if exists (
    select 1
    from jsonb_array_elements(v_tables->'user_profiles') r
    where not exists (
      select 1 from auth.users u where u.id=(r->>'id')::uuid
    )
  ) then
    raise exception 'RESTORE_AUTH_MISSING: há perfil sem conta Auth existente.';
  end if;

  -- Eventos guardam funções requeridas em array (sem FK no schema).
  for v_row in select value from jsonb_array_elements(v_tables->'events') loop
    if jsonb_typeof(v_row->'required_role_ids') is distinct from 'array'
       and jsonb_typeof(v_row->'required_role_ids') is distinct from 'null' then
      raise exception 'RESTORE_INVALID: required_role_ids inválido.';
    end if;
    if jsonb_typeof(v_row->'required_role_ids')='array'
       and exists (
         select 1
         from jsonb_array_elements_text(v_row->'required_role_ids') role_id
         where not exists (
           select 1 from public.roles r where r.id=role_id::uuid
         )
         and not exists (
           select 1 from jsonb_array_elements(v_tables->'roles') backup_role
           where backup_role->>'id'=role_id
         )
       ) then
      raise exception 'RESTORE_INVALID: evento referencia função inexistente.';
    end if;
  end loop;

  -- A relação members.deleted_by <-> user_profiles.member_id é circular e
  -- ambas as FKs são imediatas. Só os membros novos são inseridos com
  -- deleted_by temporariamente nulo; depois o vínculo é concluído.
  v_previous_restore_mode := current_setting('app.full_backup_restore',true);
  perform set_config('app.full_backup_restore','on',true);

  drop table if exists pg_temp.restore_new_members;
  create temporary table restore_new_members(
    id uuid primary key,
    deleted_by uuid
  ) on commit drop;

  for v_row in select value from jsonb_array_elements(v_tables->'roles') loop
    if private.restore_insert_if_missing('roles',array['id'],v_row,v_row) then
      v_inserted := v_inserted+1;
    end if;
  end loop;

  for v_row in select value from jsonb_array_elements(v_tables->'members') loop
    v_member_id := (v_row->>'id')::uuid;
    v_deleted_by := nullif(v_row->>'deleted_by','')::uuid;
    v_insert_row := jsonb_set(v_row,'{deleted_by}','null'::jsonb,true);
    if private.restore_insert_if_missing('members',array['id'],v_row,v_insert_row) then
      insert into pg_temp.restore_new_members(id,deleted_by)
      values(v_member_id,v_deleted_by);
      v_inserted := v_inserted+1;
    end if;
  end loop;

  for v_row in select value from jsonb_array_elements(v_tables->'events') loop
    if private.restore_insert_if_missing('events',array['id'],v_row,v_row) then
      v_inserted := v_inserted+1;
    end if;
  end loop;

  for v_row in select value from jsonb_array_elements(v_tables->'user_profiles') loop
    if private.restore_insert_if_missing('user_profiles',array['id'],v_row,v_row) then
      v_inserted := v_inserted+1;
    end if;
  end loop;

  update public.members m
  set deleted_by=n.deleted_by
  from pg_temp.restore_new_members n
  where m.id=n.id and n.deleted_by is not null;

  for v_row in select value from jsonb_array_elements(v_tables->'member_roles') loop
    if private.restore_insert_if_missing('member_roles',array['member_id','role_id'],v_row,v_row) then
      v_inserted := v_inserted+1;
    end if;
  end loop;
  for v_row in select value from jsonb_array_elements(v_tables->'absence_period_requests') loop
    if private.restore_insert_if_missing('absence_period_requests',array['id'],v_row,v_row) then
      v_inserted := v_inserted+1;
    end if;
  end loop;
  for v_row in select value from jsonb_array_elements(v_tables->'assignments') loop
    if private.restore_insert_if_missing('assignments',array['id'],v_row,v_row) then
      v_inserted := v_inserted+1;
    end if;
  end loop;
  for v_row in select value from jsonb_array_elements(v_tables->'absence_swap_requests') loop
    if private.restore_insert_if_missing('absence_swap_requests',array['id'],v_row,v_row) then
      v_inserted := v_inserted+1;
    end if;
  end loop;
  for v_row in select value from jsonb_array_elements(v_tables->'absence_event_assignment_archive') loop
    if private.restore_insert_if_missing('absence_event_assignment_archive',array['id'],v_row,v_row) then
      v_inserted := v_inserted+1;
    end if;
  end loop;
  for v_row in select value from jsonb_array_elements(v_tables->'absence_period_assignment_archive') loop
    if private.restore_insert_if_missing('absence_period_assignment_archive',array['id'],v_row,v_row) then
      v_inserted := v_inserted+1;
    end if;
  end loop;
  for v_row in select value from jsonb_array_elements(v_tables->'assignment_write_operations') loop
    if private.restore_insert_if_missing('assignment_write_operations',array['operation_id'],v_row,v_row) then
      v_inserted := v_inserted+1;
    end if;
  end loop;

  perform set_config(
    'app.full_backup_restore',
    coalesce(v_previous_restore_mode,''),
    true
  );

  return jsonb_build_object(
    'success',true,
    'inserted_records',v_inserted,
    'mode','merge_missing_only',
    'preserved_existing',true
  );
end;
$function$;

alter function public.admin_restore_full_backup(text,text) owner to postgres;
revoke all on function public.admin_restore_full_backup(text,text)
  from public, anon, authenticated, service_role;
grant execute on function public.admin_restore_full_backup(text,text) to authenticated;

comment on function public.admin_restore_full_backup(text,text) is
  'Restauração administrativa merge-only. Valida SHA-256 no servidor; nunca atualiza ou apaga registros existentes; falha integralmente em conflitos.';

commit;
