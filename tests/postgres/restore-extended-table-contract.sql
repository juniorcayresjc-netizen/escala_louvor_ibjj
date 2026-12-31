\set ON_ERROR_STOP on

-- Extended schema contract for the six tables not exercised by the first
-- merge harness. Fictional data only; isolated from public/Supabase.
drop schema if exists restore_extended cascade;
create schema restore_extended;
create schema if not exists restore_extended_auth;
create table restore_extended_auth.users(id uuid primary key);

create table restore_extended.members(id uuid primary key, name text not null);
create table restore_extended.events(id uuid primary key, name text not null);
create table restore_extended.roles(id uuid primary key, name text not null);

create table restore_extended.user_profiles(
  id uuid primary key references restore_extended_auth.users(id),
  full_name text,
  access_role text not null check(access_role in ('admin','member')),
  created_at timestamptz not null default now(),
  member_id uuid references restore_extended.members(id)
);
create table restore_extended.absence_period_requests(
  id uuid primary key,
  user_id uuid not null references restore_extended_auth.users(id),
  member_id uuid not null references restore_extended.members(id),
  start_date date not null,
  end_date date not null,
  reason text,
  status text not null check(status in ('pending','approved','rejected','cancelled')),
  admin_response text,
  reviewed_by uuid references restore_extended_auth.users(id),
  reviewed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  cancelled_at timestamptz,
  cancelled_by uuid references restore_extended_auth.users(id),
  cancellation_reason text
);
create table restore_extended.absence_swap_requests(
  id uuid primary key,
  user_id uuid not null references restore_extended_auth.users(id),
  member_id uuid not null references restore_extended.members(id),
  event_id uuid references restore_extended.events(id),
  request_type text not null,
  replacement_member_id uuid references restore_extended.members(id),
  reason text,
  status text not null default 'pending',
  admin_response text,
  created_at timestamptz default now(),
  updated_at timestamptz default now(),
  event_snapshot_name text,
  event_snapshot_type text,
  event_snapshot_date date,
  event_snapshot_time time,
  event_snapshot_location text,
  replacement_response text check(replacement_response is null or replacement_response in ('accepted','declined')),
  replacement_responded_at timestamptz,
  deleted_at timestamptz,
  deleted_by uuid references restore_extended_auth.users(id),
  deleted_by_role text,
  deletion_reason text,
  role_id uuid references restore_extended.roles(id),
  role_snapshot_name text
);
create table restore_extended.absence_event_assignment_archive(
  id uuid primary key,
  absence_request_id uuid not null,
  original_assignment_id uuid not null,
  event_id uuid not null,
  event_name text not null,
  event_type text,
  event_date date not null,
  event_time time,
  event_location text,
  member_id uuid not null,
  member_name text not null,
  role_id uuid not null,
  role_name text not null,
  reason text,
  archived_at timestamptz not null default now()
);
create table restore_extended.absence_period_assignment_archive(
  id uuid primary key,
  absence_request_id uuid not null references restore_extended.absence_period_requests(id),
  original_assignment_id uuid not null,
  event_id uuid not null,
  event_name text not null,
  event_type text,
  event_date date not null,
  event_time time,
  event_location text,
  member_id uuid not null,
  member_name text not null,
  role_id uuid not null,
  role_name text not null,
  archived_at timestamptz not null default now()
);
create table restore_extended.assignment_write_operations(
  operation_id uuid primary key,
  operation_kind text not null,
  request_hash text not null,
  result jsonb,
  created_at timestamptz not null default now()
);

-- Auth accounts are fictional fixtures, never copied from backup.
insert into restore_extended_auth.users values
('10000000-0000-4000-8000-000000000001'),
('10000000-0000-4000-8000-000000000002');
insert into restore_extended.members values
('20000000-0000-4000-8000-000000000001','Membro fictício');
insert into restore_extended.events values
('30000000-0000-4000-8000-000000000001','Culto fictício');
insert into restore_extended.roles values
('40000000-0000-4000-8000-000000000001','Violão');

-- Profiles can only refer to an already-existing Auth identity.
insert into restore_extended.user_profiles(id,full_name,access_role,member_id)
values ('10000000-0000-4000-8000-000000000001','Admin fictício','admin',null);

-- Preserve every workflow state, timestamp, deletion marker and snapshot.
insert into restore_extended.absence_period_requests(
 id,user_id,member_id,start_date,end_date,reason,status,admin_response,
 reviewed_by,reviewed_at,created_at,updated_at,cancelled_at,cancelled_by,cancellation_reason
) values (
 '60000000-0000-4000-8000-000000000001',
 '10000000-0000-4000-8000-000000000001',
 '20000000-0000-4000-8000-000000000001',
 '2026-12-01','2026-12-07','Compromisso fictício','cancelled','Cancelamento registrado',
 '10000000-0000-4000-8000-000000000001','2026-11-20T10:00:00Z',
 '2026-11-18T10:00:00Z','2026-11-20T10:00:00Z',
 '2026-11-21T10:00:00Z','10000000-0000-4000-8000-000000000001','Solicitação fictícia cancelada'
);
insert into restore_extended.absence_swap_requests(
 id,user_id,member_id,event_id,request_type,replacement_member_id,reason,status,admin_response,
 created_at,updated_at,event_snapshot_name,event_snapshot_type,event_snapshot_date,
 event_snapshot_time,event_snapshot_location,replacement_response,replacement_responded_at,
 deleted_at,deleted_by,deleted_by_role,deletion_reason,role_id,role_snapshot_name
) values (
 '70000000-0000-4000-8000-000000000001',
 '10000000-0000-4000-8000-000000000001',
 '20000000-0000-4000-8000-000000000001',
 '30000000-0000-4000-8000-000000000001','swap',null,'Motivo fictício','approved','Aprovado',
 '2026-11-01T10:00:00Z','2026-11-02T10:00:00Z',
 'Culto snapshot','Culto','2026-12-06','19:00','Templo fictício',
 'accepted','2026-11-01T11:00:00Z',
 '2026-11-03T10:00:00Z','10000000-0000-4000-8000-000000000001','admin',
 'Removido em teste','40000000-0000-4000-8000-000000000001','Violão snapshot'
);
-- Event archive intentionally has no FK to the request: it is a historical snapshot.
insert into restore_extended.absence_event_assignment_archive(
 id,absence_request_id,original_assignment_id,event_id,event_name,event_type,event_date,
 event_time,event_location,member_id,member_name,role_id,role_name,reason,archived_at
) values (
 '80000000-0000-4000-8000-000000000001',
 '81000000-0000-4000-8000-000000000001',
 '82000000-0000-4000-8000-000000000001',
 '30000000-0000-4000-8000-000000000001','Evento preservado','Culto','2026-12-06',
 '19:00','Local preservado','20000000-0000-4000-8000-000000000001',
 'Nome histórico','40000000-0000-4000-8000-000000000001','Função histórica',
 'Snapshot independente','2026-11-01T12:00:00Z'
);
insert into restore_extended.absence_period_assignment_archive(
 id,absence_request_id,original_assignment_id,event_id,event_name,event_type,event_date,
 event_time,event_location,member_id,member_name,role_id,role_name,archived_at
) values (
 '90000000-0000-4000-8000-000000000001',
 '60000000-0000-4000-8000-000000000001',
 '91000000-0000-4000-8000-000000000001',
 '30000000-0000-4000-8000-000000000001','Evento do período','Culto','2026-12-06',
 '19:00','Local histórico','20000000-0000-4000-8000-000000000001',
 'Nome histórico','40000000-0000-4000-8000-000000000001','Função histórica',
 '2026-11-01T12:00:00Z'
);
insert into restore_extended.assignment_write_operations values (
 'a0000000-0000-4000-8000-000000000001','assignment_upsert','hash-ficticio',
 '{"assignment_id":"ficticio","outcome":"created"}','2026-11-01T12:00:00Z'
);

-- Assert exact retention of snapshots and soft-delete/history metadata.
do $$
begin
  if (select status from restore_extended.absence_period_requests
      where id='60000000-0000-4000-8000-000000000001') <> 'cancelled'
     or (select cancellation_reason from restore_extended.absence_period_requests
      where id='60000000-0000-4000-8000-000000000001') <> 'Solicitação fictícia cancelada' then
    raise exception 'RST-10: período/status/cancelamento não preservado';
  end if;
  if (select deleted_at from restore_extended.absence_swap_requests
      where id='70000000-0000-4000-8000-000000000001') is null
     or (select event_snapshot_name from restore_extended.absence_swap_requests
      where id='70000000-0000-4000-8000-000000000001') <> 'Culto snapshot'
     or (select replacement_response from restore_extended.absence_swap_requests
      where id='70000000-0000-4000-8000-000000000001') <> 'accepted' then
    raise exception 'RST-10: troca/status/snapshot/exclusão lógica não preservado';
  end if;
  if (select member_name from restore_extended.absence_event_assignment_archive
      where id='80000000-0000-4000-8000-000000000001') <> 'Nome histórico' then
    raise exception 'RST-10: snapshot do arquivo por evento não preservado';
  end if;
  if (select role_name from restore_extended.absence_period_assignment_archive
      where id='90000000-0000-4000-8000-000000000001') <> 'Função histórica' then
    raise exception 'RST-10: snapshot do arquivo por período não preservado';
  end if;
  if (select result->>'outcome' from restore_extended.assignment_write_operations
      where operation_id='a0000000-0000-4000-8000-000000000001') <> 'created' then
    raise exception 'RST-10: resultado idempotente não preservado';
  end if;
end $$;

-- A missing Auth identity must reject a profile; it must not be created implicitly.
do $$
declare rejected boolean := false;
begin
  begin
    insert into restore_extended.user_profiles(id,full_name,access_role)
    values ('10000000-0000-4000-8000-000000000099','Perfil sem Auth','member');
  exception when foreign_key_violation then rejected := true;
  end;
  if not rejected then raise exception 'RST-09: perfil sem conta Auth foi aceito'; end if;
  if exists(select 1 from restore_extended_auth.users
            where id='10000000-0000-4000-8000-000000000099') then
    raise exception 'RST-09: teste criou conta Auth indevidamente';
  end if;
end $$;

-- A period archive must reject a missing parent request.
do $$
declare rejected boolean := false;
begin
  begin
    insert into restore_extended.absence_period_assignment_archive(
      id,absence_request_id,original_assignment_id,event_id,event_name,event_date,
      member_id,member_name,role_id,role_name
    ) values (
      '90000000-0000-4000-8000-000000000099',
      '60000000-0000-4000-8000-000000000099',
      '91000000-0000-4000-8000-000000000099',
      '30000000-0000-4000-8000-000000000001','Evento','2026-12-06',
      '20000000-0000-4000-8000-000000000001','Membro',
      '40000000-0000-4000-8000-000000000001','Função'
    );
  exception when foreign_key_violation then rejected := true;
  end;
  if not rejected then raise exception 'RST-08: arquivo por período sem solicitação foi aceito'; end if;
end $$;

-- An event archive remains a standalone immutable snapshot by schema design.
select 'restore-extended-table-contract: PASS (6 tabelas, somente fixtures fictícias)' as result;
