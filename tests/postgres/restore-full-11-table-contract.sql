\set ON_ERROR_STOP on

-- End-to-end merge contract for all 11 backup tables.
-- Fictional rows only. This is a test harness, NOT production restore code.
drop schema if exists restore_full cascade;
drop schema if exists restore_full_auth cascade;
create schema restore_full;
create schema restore_full_auth;
create table restore_full_auth.users(id uuid primary key);

create table restore_full.roles(id uuid primary key, name text not null unique, created_at timestamptz);
create table restore_full.members(id uuid primary key, name text not null, phone text, status text, notes text, created_at timestamptz, deleted_at timestamptz, deleted_by uuid);
create table restore_full.events(id uuid primary key, name text not null, event_type text, event_date date, event_time time, location text, notes text, created_at timestamptz, required_role_ids uuid[]);
create table restore_full.user_profiles(id uuid primary key references restore_full_auth.users(id), full_name text, access_role text not null check(access_role in ('admin','member')), created_at timestamptz, member_id uuid references restore_full.members(id));
alter table restore_full.members add constraint members_deleted_by_fkey foreign key(deleted_by) references restore_full.user_profiles(id);
create table restore_full.member_roles(member_id uuid not null references restore_full.members(id), role_id uuid not null references restore_full.roles(id), primary key(member_id,role_id));
create table restore_full.assignments(id uuid primary key, event_id uuid not null references restore_full.events(id), member_id uuid not null references restore_full.members(id), role_id uuid not null references restore_full.roles(id), created_at timestamptz, member_name_snapshot text, role_name_snapshot text, unique(event_id,member_id,role_id));
create table restore_full.absence_period_requests(id uuid primary key, user_id uuid not null references restore_full_auth.users(id), member_id uuid not null references restore_full.members(id), start_date date, end_date date, reason text, status text, admin_response text, reviewed_by uuid references restore_full_auth.users(id), reviewed_at timestamptz, created_at timestamptz, updated_at timestamptz, cancelled_at timestamptz, cancelled_by uuid references restore_full_auth.users(id), cancellation_reason text);
create table restore_full.absence_swap_requests(id uuid primary key, user_id uuid not null references restore_full_auth.users(id), member_id uuid not null references restore_full.members(id), event_id uuid references restore_full.events(id), request_type text, replacement_member_id uuid references restore_full.members(id), reason text, status text, admin_response text, created_at timestamptz, updated_at timestamptz, event_snapshot_name text, event_snapshot_type text, event_snapshot_date date, event_snapshot_time time, event_snapshot_location text, replacement_response text check(replacement_response is null or replacement_response in ('accepted','declined')), replacement_responded_at timestamptz, deleted_at timestamptz, deleted_by uuid references restore_full_auth.users(id), deleted_by_role text, deletion_reason text, role_id uuid references restore_full.roles(id), role_snapshot_name text);
create table restore_full.absence_event_assignment_archive(id uuid primary key, absence_request_id uuid, original_assignment_id uuid, event_id uuid, event_name text, event_type text, event_date date, event_time time, event_location text, member_id uuid, member_name text, role_id uuid, role_name text, reason text, archived_at timestamptz, unique(absence_request_id,original_assignment_id));
create table restore_full.absence_period_assignment_archive(id uuid primary key, absence_request_id uuid not null references restore_full.absence_period_requests(id), original_assignment_id uuid, event_id uuid, event_name text, event_type text, event_date date, event_time time, event_location text, member_id uuid, member_name text, role_id uuid, role_name text, archived_at timestamptz, unique(absence_request_id,original_assignment_id));
create table restore_full.assignment_write_operations(operation_id uuid primary key, operation_kind text, request_hash text, result jsonb, created_at timestamptz);

create function restore_full.insert_if_missing(p_table regclass, p_key_columns text[], p_row jsonb)
returns void language plpgsql as $$
declare
  v_where text;
  v_existing jsonb;
  v_normalized jsonb;
begin
  select string_agg(format('%I = ($1->>%L)::uuid', c, c), ' AND ' order by ord)
    into v_where
    from unnest(p_key_columns) with ordinality as k(c,ord);
  execute format('select to_jsonb(t) from %s t where %s', p_table, v_where)
    into v_existing using p_row;
  if v_existing is not null then
    execute format('select to_jsonb(jsonb_populate_record(null::%s,$1))', p_table)
      into v_normalized using p_row;
    if v_existing <> v_normalized then
      raise exception 'RESTORE_CONFLICT: conteúdo divergente em %', p_table;
    end if;
    return;
  end if;
  execute format('insert into %s select (jsonb_populate_record(null::%s,$1)).*', p_table, p_table)
    using p_row;
exception when unique_violation then
  raise exception 'RESTORE_CONFLICT: chave única conflitante em %', p_table;
end $$;

create function restore_full.merge_backup(p_backup jsonb)
returns void language plpgsql as $$
declare v_row jsonb;
begin
  if jsonb_typeof(p_backup) <> 'object' then raise exception 'RESTORE_INVALID: envelope'; end if;
  if jsonb_typeof(p_backup->'tables') <> 'object' then raise exception 'RESTORE_INVALID: tables'; end if;
  -- Parent rows first; Auth identities are fixture-only and never imported.
  for v_row in select value from jsonb_array_elements(coalesce(p_backup->'tables'->'roles','[]'::jsonb)) loop
    perform restore_full.insert_if_missing('restore_full.roles','{id}',v_row);
  end loop;
  for v_row in select value from jsonb_array_elements(coalesce(p_backup->'tables'->'members','[]'::jsonb)) loop
    perform restore_full.insert_if_missing('restore_full.members','{id}',v_row);
  end loop;
  for v_row in select value from jsonb_array_elements(coalesce(p_backup->'tables'->'events','[]'::jsonb)) loop
    perform restore_full.insert_if_missing('restore_full.events','{id}',v_row);
  end loop;
  for v_row in select value from jsonb_array_elements(coalesce(p_backup->'tables'->'user_profiles','[]'::jsonb)) loop
    perform restore_full.insert_if_missing('restore_full.user_profiles','{id}',v_row);
  end loop;
  for v_row in select value from jsonb_array_elements(coalesce(p_backup->'tables'->'member_roles','[]'::jsonb)) loop
    perform restore_full.insert_if_missing('restore_full.member_roles','{member_id,role_id}',v_row);
  end loop;
  for v_row in select value from jsonb_array_elements(coalesce(p_backup->'tables'->'assignments','[]'::jsonb)) loop
    perform restore_full.insert_if_missing('restore_full.assignments','{id}',v_row);
  end loop;
  for v_row in select value from jsonb_array_elements(coalesce(p_backup->'tables'->'absence_period_requests','[]'::jsonb)) loop
    perform restore_full.insert_if_missing('restore_full.absence_period_requests','{id}',v_row);
  end loop;
  for v_row in select value from jsonb_array_elements(coalesce(p_backup->'tables'->'absence_swap_requests','[]'::jsonb)) loop
    perform restore_full.insert_if_missing('restore_full.absence_swap_requests','{id}',v_row);
  end loop;
  for v_row in select value from jsonb_array_elements(coalesce(p_backup->'tables'->'absence_event_assignment_archive','[]'::jsonb)) loop
    perform restore_full.insert_if_missing('restore_full.absence_event_assignment_archive','{id}',v_row);
  end loop;
  for v_row in select value from jsonb_array_elements(coalesce(p_backup->'tables'->'absence_period_assignment_archive','[]'::jsonb)) loop
    perform restore_full.insert_if_missing('restore_full.absence_period_assignment_archive','{id}',v_row);
  end loop;
  for v_row in select value from jsonb_array_elements(coalesce(p_backup->'tables'->'assignment_write_operations','[]'::jsonb)) loop
    perform restore_full.insert_if_missing('restore_full.assignment_write_operations','{operation_id}',v_row);
  end loop;
end $$;

insert into restore_full_auth.users values
('10000000-0000-4000-8000-000000000001'),
('10000000-0000-4000-8000-000000000002');

-- Full fictional backup: one row for each of the 11 exported tables.
select restore_full.merge_backup($backup$
{"tables":{
"roles":[{"id":"40000000-0000-4000-8000-000000000001","name":"Guitarra","created_at":"2026-01-01T00:00:00Z"}],
"members":[{"id":"20000000-0000-4000-8000-000000000001","name":"Membro fictício","phone":null,"status":"active","notes":null,"created_at":"2026-01-01T00:00:00Z","deleted_at":null,"deleted_by":null}],
"events":[{"id":"30000000-0000-4000-8000-000000000001","name":"Culto fictício","event_type":"culto","event_date":"2026-12-06","event_time":"19:00:00","location":"Templo fictício","notes":null,"created_at":"2026-01-01T00:00:00Z","required_role_ids":["40000000-0000-4000-8000-000000000001"]}],
"user_profiles":[{"id":"10000000-0000-4000-8000-000000000001","full_name":"Admin fictício","access_role":"admin","created_at":"2026-01-01T00:00:00Z","member_id":null}],
"member_roles":[{"member_id":"20000000-0000-4000-8000-000000000001","role_id":"40000000-0000-4000-8000-000000000001"}],
"assignments":[{"id":"50000000-0000-4000-8000-000000000001","event_id":"30000000-0000-4000-8000-000000000001","member_id":"20000000-0000-4000-8000-000000000001","role_id":"40000000-0000-4000-8000-000000000001","created_at":"2026-01-01T00:00:00Z","member_name_snapshot":"Membro snapshot","role_name_snapshot":"Guitarra snapshot"}],
"absence_period_requests":[{"id":"60000000-0000-4000-8000-000000000001","user_id":"10000000-0000-4000-8000-000000000001","member_id":"20000000-0000-4000-8000-000000000001","start_date":"2026-12-01","end_date":"2026-12-07","reason":"Motivo fictício","status":"cancelled","admin_response":"Resposta fictícia","reviewed_by":"10000000-0000-4000-8000-000000000001","reviewed_at":"2026-11-20T10:00:00Z","created_at":"2026-11-18T10:00:00Z","updated_at":"2026-11-20T10:00:00Z","cancelled_at":"2026-11-21T10:00:00Z","cancelled_by":"10000000-0000-4000-8000-000000000001","cancellation_reason":"Cancelamento fictício"}],
"absence_swap_requests":[{"id":"70000000-0000-4000-8000-000000000001","user_id":"10000000-0000-4000-8000-000000000001","member_id":"20000000-0000-4000-8000-000000000001","event_id":"30000000-0000-4000-8000-000000000001","request_type":"swap","replacement_member_id":null,"reason":"Troca fictícia","status":"approved","admin_response":"Aprovada","created_at":"2026-11-01T10:00:00Z","updated_at":"2026-11-02T10:00:00Z","event_snapshot_name":"Culto snapshot","event_snapshot_type":"culto","event_snapshot_date":"2026-12-06","event_snapshot_time":"19:00:00","event_snapshot_location":"Templo snapshot","replacement_response":"accepted","replacement_responded_at":"2026-11-01T11:00:00Z","deleted_at":"2026-11-03T10:00:00Z","deleted_by":"10000000-0000-4000-8000-000000000001","deleted_by_role":"admin","deletion_reason":"Retirada fictícia","role_id":"40000000-0000-4000-8000-000000000001","role_snapshot_name":"Guitarra snapshot"}],
"absence_event_assignment_archive":[{"id":"80000000-0000-4000-8000-000000000001","absence_request_id":"81000000-0000-4000-8000-000000000001","original_assignment_id":"82000000-0000-4000-8000-000000000001","event_id":"30000000-0000-4000-8000-000000000001","event_name":"Evento snapshot","event_type":"culto","event_date":"2026-12-06","event_time":"19:00:00","event_location":"Local snapshot","member_id":"20000000-0000-4000-8000-000000000001","member_name":"Nome histórico","role_id":"40000000-0000-4000-8000-000000000001","role_name":"Função histórica","reason":"Snapshot independente","archived_at":"2026-11-01T12:00:00Z"}],
"absence_period_assignment_archive":[{"id":"90000000-0000-4000-8000-000000000001","absence_request_id":"60000000-0000-4000-8000-000000000001","original_assignment_id":"91000000-0000-4000-8000-000000000001","event_id":"30000000-0000-4000-8000-000000000001","event_name":"Evento histórico","event_type":"culto","event_date":"2026-12-06","event_time":"19:00:00","event_location":"Local histórico","member_id":"20000000-0000-4000-8000-000000000001","member_name":"Nome histórico","role_id":"40000000-0000-4000-8000-000000000001","role_name":"Função histórica","archived_at":"2026-11-01T12:00:00Z"}],
"assignment_write_operations":[{"operation_id":"a0000000-0000-4000-8000-000000000001","operation_kind":"assignment_upsert","request_hash":"hash-fictício","result":{"outcome":"created"},"created_at":"2026-11-01T12:00:00Z"}]
}}$backup$::jsonb);

do $$
begin
  if (select count(*) from restore_full.roles) <> 1
  or (select count(*) from restore_full.members) <> 1
  or (select count(*) from restore_full.events) <> 1
  or (select count(*) from restore_full.user_profiles) <> 1
  or (select count(*) from restore_full.member_roles) <> 1
  or (select count(*) from restore_full.assignments) <> 1
  or (select count(*) from restore_full.absence_period_requests) <> 1
  or (select count(*) from restore_full.absence_swap_requests) <> 1
  or (select count(*) from restore_full.absence_event_assignment_archive) <> 1
  or (select count(*) from restore_full.absence_period_assignment_archive) <> 1
  or (select count(*) from restore_full.assignment_write_operations) <> 1 then
    raise exception 'RST-01: não inseriu uma linha em cada uma das 11 tabelas';
  end if;
  if (select deleted_at from restore_full.members limit 1) is not null
     or (select deleted_at from restore_full.absence_swap_requests limit 1) is null
     or (select status from restore_full.absence_period_requests limit 1) <> 'cancelled'
     or (select member_name from restore_full.absence_event_assignment_archive limit 1) <> 'Nome histórico' then
    raise exception 'RST-10: estado histórico ou exclusão lógica não preservado';
  end if;
end $$;

-- Idempotent replay: same rows are accepted without changing or duplicating them.
select restore_full.merge_backup($backup$
{"tables":{
"roles":[{"id":"40000000-0000-4000-8000-000000000001","name":"Guitarra","created_at":"2026-01-01T00:00:00Z"}],
"members":[{"id":"20000000-0000-4000-8000-000000000001","name":"Membro fictício","phone":null,"status":"active","notes":null,"created_at":"2026-01-01T00:00:00Z","deleted_at":null,"deleted_by":null}],
"events":[{"id":"30000000-0000-4000-8000-000000000001","name":"Culto fictício","event_type":"culto","event_date":"2026-12-06","event_time":"19:00:00","location":"Templo fictício","notes":null,"created_at":"2026-01-01T00:00:00Z","required_role_ids":["40000000-0000-4000-8000-000000000001"]}],
"user_profiles":[{"id":"10000000-0000-4000-8000-000000000001","full_name":"Admin fictício","access_role":"admin","created_at":"2026-01-01T00:00:00Z","member_id":null}],
"member_roles":[{"member_id":"20000000-0000-4000-8000-000000000001","role_id":"40000000-0000-4000-8000-000000000001"}],
"assignments":[{"id":"50000000-0000-4000-8000-000000000001","event_id":"30000000-0000-4000-8000-000000000001","member_id":"20000000-0000-4000-8000-000000000001","role_id":"40000000-0000-4000-8000-000000000001","created_at":"2026-01-01T00:00:00Z","member_name_snapshot":"Membro snapshot","role_name_snapshot":"Guitarra snapshot"}],
"absence_period_requests":[{"id":"60000000-0000-4000-8000-000000000001","user_id":"10000000-0000-4000-8000-000000000001","member_id":"20000000-0000-4000-8000-000000000001","start_date":"2026-12-01","end_date":"2026-12-07","reason":"Motivo fictício","status":"cancelled","admin_response":"Resposta fictícia","reviewed_by":"10000000-0000-4000-8000-000000000001","reviewed_at":"2026-11-20T10:00:00Z","created_at":"2026-11-18T10:00:00Z","updated_at":"2026-11-20T10:00:00Z","cancelled_at":"2026-11-21T10:00:00Z","cancelled_by":"10000000-0000-4000-8000-000000000001","cancellation_reason":"Cancelamento fictício"}],
"absence_swap_requests":[{"id":"70000000-0000-4000-8000-000000000001","user_id":"10000000-0000-4000-8000-000000000001","member_id":"20000000-0000-4000-8000-000000000001","event_id":"30000000-0000-4000-8000-000000000001","request_type":"swap","replacement_member_id":null,"reason":"Troca fictícia","status":"approved","admin_response":"Aprovada","created_at":"2026-11-01T10:00:00Z","updated_at":"2026-11-02T10:00:00Z","event_snapshot_name":"Culto snapshot","event_snapshot_type":"culto","event_snapshot_date":"2026-12-06","event_snapshot_time":"19:00:00","event_snapshot_location":"Templo snapshot","replacement_response":"accepted","replacement_responded_at":"2026-11-01T11:00:00Z","deleted_at":"2026-11-03T10:00:00Z","deleted_by":"10000000-0000-4000-8000-000000000001","deleted_by_role":"admin","deletion_reason":"Retirada fictícia","role_id":"40000000-0000-4000-8000-000000000001","role_snapshot_name":"Guitarra snapshot"}],
"absence_event_assignment_archive":[{"id":"80000000-0000-4000-8000-000000000001","absence_request_id":"81000000-0000-4000-8000-000000000001","original_assignment_id":"82000000-0000-4000-8000-000000000001","event_id":"30000000-0000-4000-8000-000000000001","event_name":"Evento snapshot","event_type":"culto","event_date":"2026-12-06","event_time":"19:00:00","event_location":"Local snapshot","member_id":"20000000-0000-4000-8000-000000000001","member_name":"Nome histórico","role_id":"40000000-0000-4000-8000-000000000001","role_name":"Função histórica","reason":"Snapshot independente","archived_at":"2026-11-01T12:00:00Z"}],
"absence_period_assignment_archive":[{"id":"90000000-0000-4000-8000-000000000001","absence_request_id":"60000000-0000-4000-8000-000000000001","original_assignment_id":"91000000-0000-4000-8000-000000000001","event_id":"30000000-0000-4000-8000-000000000001","event_name":"Evento histórico","event_type":"culto","event_date":"2026-12-06","event_time":"19:00:00","event_location":"Local histórico","member_id":"20000000-0000-4000-8000-000000000001","member_name":"Nome histórico","role_id":"40000000-0000-4000-8000-000000000001","role_name":"Função histórica","archived_at":"2026-11-01T12:00:00Z"}],
"assignment_write_operations":[{"operation_id":"a0000000-0000-4000-8000-000000000001","operation_kind":"assignment_upsert","request_hash":"hash-fictício","result":{"outcome":"created"},"created_at":"2026-11-01T12:00:00Z"}]
}}$backup$::jsonb);

do $$
begin
  if (select count(*) from restore_full.assignments) <> 1
  or (select count(*) from restore_full.absence_swap_requests) <> 1 then
    raise exception 'RST-15: repetição duplicou linhas';
  end if;
end $$;

-- Different content for an existing ID: abort and roll back the earlier new role.
do $$
declare rejected boolean := false;
begin
  begin
    perform restore_full.merge_backup('{"tables":{
      "roles":[{"id":"40000000-0000-4000-8000-000000000009","name":"Baixo","created_at":"2026-01-01T00:00:00Z"}],
      "members":[{"id":"20000000-0000-4000-8000-000000000001","name":"Nome adulterado","phone":null,"status":"active","notes":null,"created_at":"2026-01-01T00:00:00Z","deleted_at":null,"deleted_by":null}]
    }}'::jsonb);
  exception when others then
    if sqlerrm like 'RESTORE_CONFLICT:%' then rejected := true; else raise; end if;
  end;
  if not rejected then raise exception 'RST-04: divergência por ID foi aceita'; end if;
  if exists(select 1 from restore_full.roles where id='40000000-0000-4000-8000-000000000009') then
    raise exception 'RST-11: rollback integral falhou após conflito';
  end if;
end $$;

-- Unique role name conflict under a different ID must also roll back.
do $$
declare rejected boolean := false;
begin
  begin
    perform restore_full.merge_backup('{"tables":{"roles":[{"id":"40000000-0000-4000-8000-000000000008","name":"Guitarra","created_at":"2026-01-01T00:00:00Z"}]}}'::jsonb);
  exception when others then
    if sqlerrm like 'RESTORE_CONFLICT:%' then rejected := true; else raise; end if;
  end;
  if not rejected then raise exception 'RST-05: unique roles.name foi aceito'; end if;
end $$;

-- Missing Auth identity: no user is ever created from the backup.
do $$
declare rejected boolean := false;
begin
  begin
    perform restore_full.merge_backup('{"tables":{"user_profiles":[{"id":"10000000-0000-4000-8000-000000000099","full_name":"Sem Auth","access_role":"member","created_at":"2026-01-01T00:00:00Z","member_id":null}]}}'::jsonb);
  exception when foreign_key_violation then rejected := true;
  end;
  if not rejected then raise exception 'RST-09: perfil sem Auth foi aceito'; end if;
  if exists(select 1 from restore_full_auth.users where id='10000000-0000-4000-8000-000000000099') then
    raise exception 'RST-09: conta Auth foi criada indevidamente';
  end if;
end $$;

-- Missing parent for period archive must fail; event archive is a standalone snapshot.
do $$
declare rejected boolean := false;
begin
  begin
    perform restore_full.merge_backup('{"tables":{"absence_period_assignment_archive":[{"id":"90000000-0000-4000-8000-000000000099","absence_request_id":"60000000-0000-4000-8000-000000000099","original_assignment_id":"91000000-0000-4000-8000-000000000099","event_id":"30000000-0000-4000-8000-000000000001","event_name":"Evento","event_type":null,"event_date":"2026-12-06","event_time":null,"event_location":null,"member_id":"20000000-0000-4000-8000-000000000001","member_name":"Membro","role_id":"40000000-0000-4000-8000-000000000001","role_name":"Função","archived_at":"2026-11-01T12:00:00Z"}]}}'::jsonb);
  exception when foreign_key_violation then rejected := true;
  end;
  if not rejected then raise exception 'RST-08: arquivo de período sem pedido foi aceito'; end if;
end $$;


-- RST-02 / RST-03 / RST-16: partial merge, identical existing row, and DB-only data.
insert into restore_full.roles(id,name,created_at)
values ('40000000-0000-4000-8000-000000000010','Percussão','2026-01-02T00:00:00Z');
select restore_full.merge_backup('{"tables":{"roles":[
 {"id":"40000000-0000-4000-8000-000000000001","name":"Guitarra","created_at":"2026-01-01T00:00:00Z"},
 {"id":"40000000-0000-4000-8000-000000000011","name":"Piano","created_at":"2026-01-03T00:00:00Z"}
]}}'::jsonb);
do $$
begin
  if (select count(*) from restore_full.roles) <> 3
     or not exists(select 1 from restore_full.roles where name='Percussão')
     or not exists(select 1 from restore_full.roles where name='Piano') then
    raise exception 'RST-02/RST-16: mesclagem parcial ou preservação de dado adicional falhou';
  end if;
  if (select created_at from restore_full.roles where id='40000000-0000-4000-8000-000000000001') <> '2026-01-01T00:00:00Z'::timestamptz then
    raise exception 'RST-03: registro idêntico existente foi alterado';
  end if;
end $$;

-- RST-06: a mesma atribuição natural key with a different primary key must abort.
do $$
declare rejected boolean := false;
begin
  begin
    perform restore_full.merge_backup('{"tables":{"assignments":[{
      "id":"50000000-0000-4000-8000-000000000099",
      "event_id":"30000000-0000-4000-8000-000000000001",
      "member_id":"20000000-0000-4000-8000-000000000001",
      "role_id":"40000000-0000-4000-8000-000000000001",
      "created_at":"2026-01-02T00:00:00Z",
      "member_name_snapshot":"Membro snapshot",
      "role_name_snapshot":"Guitarra snapshot"
    }]}}'::jsonb);
  exception when others then
    if sqlerrm like 'RESTORE_CONFLICT:%' then rejected := true; else raise; end if;
  end;
  if not rejected then raise exception 'RST-06: conflito de chave natural de assignment foi aceito'; end if;
  if exists(select 1 from restore_full.assignments where id='50000000-0000-4000-8000-000000000099') then
    raise exception 'RST-06: atribuição conflitante deixou registro parcial';
  end if;
end $$;

-- RST-07: existing member_roles composite key is treated as identical and not duplicated.
select restore_full.merge_backup('{"tables":{"member_roles":[{
  "member_id":"20000000-0000-4000-8000-000000000001",
  "role_id":"40000000-0000-4000-8000-000000000001"
}]}}'::jsonb);
do $$
begin
  if (select count(*) from restore_full.member_roles) <> 1 then
    raise exception 'RST-07: vínculo composto foi duplicado ou alterado';
  end if;
end $$;

select 'restore-full-11-table-contract: PASS (contrato fictício isolado; não é restauração de produção)' as result;
