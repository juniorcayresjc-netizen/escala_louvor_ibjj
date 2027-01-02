\set ON_ERROR_STOP on

-- Contract tests only: isolated schema and fictional rows.
-- This is NOT the production restore implementation.
drop schema if exists restore_contract cascade;
create schema restore_contract;

create table restore_contract.roles (
  id uuid primary key,
  name text not null unique
);
create table restore_contract.members (
  id uuid primary key,
  name text not null,
  deleted_at timestamptz
);
create table restore_contract.events (
  id uuid primary key,
  name text not null
);
create table restore_contract.member_roles (
  member_id uuid not null references restore_contract.members(id),
  role_id uuid not null references restore_contract.roles(id),
  primary key(member_id, role_id)
);
create table restore_contract.assignments (
  id uuid primary key,
  event_id uuid not null references restore_contract.events(id),
  member_id uuid not null references restore_contract.members(id),
  role_id uuid not null references restore_contract.roles(id),
  unique(event_id, member_id, role_id)
);

create function restore_contract.merge_backup(p_backup jsonb)
returns void
language plpgsql
as $$
declare
  v_row jsonb;
  v_existing jsonb;
  v_record restore_contract.roles%rowtype;
begin
  for v_row in select value from jsonb_array_elements(coalesce(p_backup->'roles','[]'::jsonb))
  loop
    select to_jsonb(t) into v_existing from restore_contract.roles t where id=(v_row->>'id')::uuid;
    if found then
      if v_existing <> v_row then raise exception 'RESTORE_CONFLICT: roles id'; end if;
    else
      if exists(select 1 from restore_contract.roles where name=v_row->>'name') then
        raise exception 'RESTORE_CONFLICT: roles unique name';
      end if;
      insert into restore_contract.roles select (jsonb_populate_record(null::restore_contract.roles,v_row)).*;
    end if;
  end loop;

  for v_row in select value from jsonb_array_elements(coalesce(p_backup->'members','[]'::jsonb))
  loop
    select to_jsonb(t) into v_existing from restore_contract.members t where id=(v_row->>'id')::uuid;
    if found then
      if v_existing <> v_row then raise exception 'RESTORE_CONFLICT: members id'; end if;
    else
      insert into restore_contract.members select (jsonb_populate_record(null::restore_contract.members,v_row)).*;
    end if;
  end loop;

  for v_row in select value from jsonb_array_elements(coalesce(p_backup->'events','[]'::jsonb))
  loop
    select to_jsonb(t) into v_existing from restore_contract.events t where id=(v_row->>'id')::uuid;
    if found then
      if v_existing <> v_row then raise exception 'RESTORE_CONFLICT: events id'; end if;
    else
      insert into restore_contract.events select (jsonb_populate_record(null::restore_contract.events,v_row)).*;
    end if;
  end loop;

  for v_row in select value from jsonb_array_elements(coalesce(p_backup->'member_roles','[]'::jsonb))
  loop
    if exists(select 1 from restore_contract.member_roles
              where member_id=(v_row->>'member_id')::uuid and role_id=(v_row->>'role_id')::uuid) then
      null;
    else
      insert into restore_contract.member_roles
      select (jsonb_populate_record(null::restore_contract.member_roles,v_row)).*;
    end if;
  end loop;

  for v_row in select value from jsonb_array_elements(coalesce(p_backup->'assignments','[]'::jsonb))
  loop
    select to_jsonb(t) into v_existing from restore_contract.assignments t where id=(v_row->>'id')::uuid;
    if found then
      if v_existing <> v_row then raise exception 'RESTORE_CONFLICT: assignments id'; end if;
    else
      if exists(select 1 from restore_contract.assignments
                where event_id=(v_row->>'event_id')::uuid
                  and member_id=(v_row->>'member_id')::uuid
                  and role_id=(v_row->>'role_id')::uuid) then
        raise exception 'RESTORE_CONFLICT: assignments unique relationship';
      end if;
      insert into restore_contract.assignments
      select (jsonb_populate_record(null::restore_contract.assignments,v_row)).*;
    end if;
  end loop;
end;
$$;

-- Existing data must remain untouched. One member is soft-deleted.
insert into restore_contract.roles values
('40000000-0000-4000-8000-000000000001','Guitarra');
insert into restore_contract.members values
('20000000-0000-4000-8000-000000000001','Integrante existente','2026-12-01T10:00:00Z');

-- New rows plus an identical existing row: only missing records are inserted.
select restore_contract.merge_backup(
'{
 "roles":[
   {"id":"40000000-0000-4000-8000-000000000001","name":"Guitarra"},
   {"id":"40000000-0000-4000-8000-000000000002","name":"Teclado"}
 ],
 "members":[
   {"id":"20000000-0000-4000-8000-000000000001","name":"Integrante existente","deleted_at":"2026-12-01T10:00:00+00:00"},
   {"id":"20000000-0000-4000-8000-000000000002","name":"Integrante novo","deleted_at":null}
 ],
 "events":[{"id":"30000000-0000-4000-8000-000000000001","name":"Culto fictício"}],
 "member_roles":[{"member_id":"20000000-0000-4000-8000-000000000002","role_id":"40000000-0000-4000-8000-000000000002"}],
 "assignments":[{"id":"50000000-0000-4000-8000-000000000001","event_id":"30000000-0000-4000-8000-000000000001","member_id":"20000000-0000-4000-8000-000000000002","role_id":"40000000-0000-4000-8000-000000000002"}]
}'::jsonb);

do $$
begin
  if (select count(*) from restore_contract.members) <> 2 then
    raise exception 'RST-01/RST-02: contagem de integrantes inesperada';
  end if;
  if (select deleted_at from restore_contract.members where id='20000000-0000-4000-8000-000000000001') is null then
    raise exception 'RST-10: exclusão lógica existente não foi preservada';
  end if;
  if (select count(*) from restore_contract.assignments) <> 1 then
    raise exception 'RST-01: atribuição ausente não foi inserida';
  end if;
end $$;

-- Repeating the same backup is idempotent.
select restore_contract.merge_backup(
'{
 "roles":[{"id":"40000000-0000-4000-8000-000000000002","name":"Teclado"}],
 "members":[{"id":"20000000-0000-4000-8000-000000000002","name":"Integrante novo","deleted_at":null}],
 "events":[{"id":"30000000-0000-4000-8000-000000000001","name":"Culto fictício"}],
 "member_roles":[{"member_id":"20000000-0000-4000-8000-000000000002","role_id":"40000000-0000-4000-8000-000000000002"}],
 "assignments":[{"id":"50000000-0000-4000-8000-000000000001","event_id":"30000000-0000-4000-8000-000000000001","member_id":"20000000-0000-4000-8000-000000000002","role_id":"40000000-0000-4000-8000-000000000002"}]
}'::jsonb);

-- Same ID with different content: fail and roll back earlier inserts in the same batch.
do $$
declare rejected boolean := false;
begin
  begin
    perform restore_contract.merge_backup(
    '{
      "roles":[{"id":"40000000-0000-4000-8000-000000000003","name":"Baixo"}],
      "members":[{"id":"20000000-0000-4000-8000-000000000001","name":"Nome divergente","deleted_at":"2026-12-01T10:00:00Z"}]
    }'::jsonb);
  exception when others then
    if sqlerrm like 'RESTORE_CONFLICT:%' then rejected := true; else raise; end if;
  end;
  if not rejected then raise exception 'RST-04: conflito de conteúdo foi aceito'; end if;
  if exists(select 1 from restore_contract.roles where id='40000000-0000-4000-8000-000000000003') then
    raise exception 'RST-11: inserção anterior ao conflito não sofreu rollback';
  end if;
end $$;

-- Unique value conflict under a different primary key.
do $$
declare rejected boolean := false;
begin
  begin
    perform restore_contract.merge_backup(
      '{"roles":[{"id":"40000000-0000-4000-8000-000000000009","name":"Guitarra"}]}'::jsonb);
  exception when others then
    if sqlerrm like 'RESTORE_CONFLICT:%' then rejected := true; else raise; end if;
  end;
  if not rejected then raise exception 'RST-05: conflito de nome único foi aceito'; end if;
end $$;

-- Missing FK must fail; any preceding new role in the same call must roll back.
do $$
declare rejected boolean := false;
begin
  begin
    perform restore_contract.merge_backup(
    '{
      "roles":[{"id":"40000000-0000-4000-8000-000000000004","name":"Percussão"}],
      "member_roles":[{"member_id":"20000000-0000-4000-8000-000000000099","role_id":"40000000-0000-4000-8000-000000000004"}]
    }'::jsonb);
  exception when foreign_key_violation then rejected := true;
  end;
  if not rejected then raise exception 'RST-08: relacionamento sem integrante foi aceito'; end if;
  if exists(select 1 from restore_contract.roles where id='40000000-0000-4000-8000-000000000004') then
    raise exception 'RST-11: falha de FK não desfez inserção anterior';
  end if;
end $$;

-- Unique assignment relationship with a different ID must be rejected.
do $$
declare rejected boolean := false;
begin
  begin
    perform restore_contract.merge_backup(
    '{
      "assignments":[{"id":"50000000-0000-4000-8000-000000000099","event_id":"30000000-0000-4000-8000-000000000001","member_id":"20000000-0000-4000-8000-000000000002","role_id":"40000000-0000-4000-8000-000000000002"}]
    }'::jsonb);
  exception when others then
    if sqlerrm like 'RESTORE_CONFLICT:%' then rejected := true; else raise; end if;
  end;
  if not rejected then raise exception 'RST-06: conflito de atribuição foi aceito'; end if;
end $$;

select 'restore-merge-contract: PASS (somente contrato de teste isolado)' as result;
