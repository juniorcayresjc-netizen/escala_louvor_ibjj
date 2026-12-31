\set ON_ERROR_STOP on
create role anon nologin;
create role authenticated nologin;
create role service_role nologin;
create schema auth;
create schema extensions;
create extension pgcrypto with schema extensions;
create table auth.users(id uuid primary key);
create or replace function auth.uid()
returns uuid language sql stable
as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
grant usage on schema auth to authenticated;
grant execute on function auth.uid() to authenticated;

-- Fixture alinhada ao schema real do projeto (dados inteiramente fictícios).
create table public.roles(
  id uuid primary key,
  name text not null unique,
  created_at timestamptz default now()
);
create table public.members(
  id uuid primary key,
  name text not null,
  phone text,
  status text not null default 'active',
  notes text,
  created_at timestamptz default now(),
  deleted_at timestamptz,
  deleted_by uuid
);
create table public.events(
  id uuid primary key,
  name text not null,
  event_type text,
  event_date date not null,
  event_time time,
  location text,
  notes text,
  created_at timestamptz default now(),
  required_role_ids uuid[]
);
create table public.user_profiles(
  id uuid primary key,
  full_name text,
  access_role text not null default 'member' check(access_role in ('admin','member')),
  created_at timestamptz default now(),
  member_id uuid
);
alter table public.user_profiles
  add constraint user_profiles_id_fkey foreign key(id) references auth.users(id);
alter table public.user_profiles
  add constraint user_profiles_member_id_fkey foreign key(member_id) references public.members(id);
alter table public.members
  add constraint members_deleted_by_fkey foreign key(deleted_by) references public.user_profiles(id);

create table public.member_roles(
  member_id uuid not null references public.members(id),
  role_id uuid not null references public.roles(id),
  primary key(member_id,role_id)
);
create table public.assignments(
  id uuid primary key,
  event_id uuid not null references public.events(id),
  member_id uuid not null references public.members(id),
  role_id uuid not null references public.roles(id),
  created_at timestamptz default now(),
  member_name_snapshot text not null,
  role_name_snapshot text not null,
  constraint assignments_event_member_role_unique unique(event_id,member_id,role_id)
);
create table public.absence_period_requests(
  id uuid primary key,
  user_id uuid not null references auth.users(id),
  member_id uuid not null references public.members(id),
  start_date date not null,
  end_date date not null,
  reason text,
  status text not null default 'pending'
    check(status in ('pending','approved','rejected','cancelled')),
  admin_response text,
  reviewed_by uuid references auth.users(id),
  reviewed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  cancelled_at timestamptz,
  cancelled_by uuid references auth.users(id),
  cancellation_reason text
);
create table public.absence_swap_requests(
  id uuid primary key,
  user_id uuid not null references auth.users(id),
  member_id uuid not null references public.members(id),
  event_id uuid references public.events(id),
  request_type text not null,
  replacement_member_id uuid references public.members(id),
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
  deleted_by uuid references auth.users(id),
  deleted_by_role text,
  deletion_reason text,
  role_id uuid references public.roles(id),
  role_snapshot_name text
);
create table public.absence_event_assignment_archive(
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
  archived_at timestamptz not null default now(),
  unique(absence_request_id,original_assignment_id)
);
create table public.absence_period_assignment_archive(
  id uuid primary key,
  absence_request_id uuid not null references public.absence_period_requests(id),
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
  archived_at timestamptz not null default now(),
  unique(absence_request_id,original_assignment_id)
);
create table public.assignment_write_operations(
  operation_id uuid primary key,
  operation_kind text not null,
  request_hash text not null,
  result jsonb,
  created_at timestamptz not null default now()
);

insert into auth.users(id) values
('10000000-0000-4000-8000-000000000001'),
('10000000-0000-4000-8000-000000000002'),
('10000000-0000-4000-8000-000000000003');
insert into public.roles values
('40000000-0000-4000-8000-000000000001','Guitarra',now());
insert into public.members(id,name,phone,status,notes,created_at,deleted_at,deleted_by)
values ('20000000-0000-4000-8000-000000000001','Membro teste',null,'active',null,now(),null,null);
insert into public.events(id,name,event_type,event_date,event_time,location,notes,created_at,required_role_ids)
values ('30000000-0000-4000-8000-000000000001','Culto teste','culto',current_date,'19:00','Templo teste',null,now(),array['40000000-0000-4000-8000-000000000001'::uuid]);
insert into public.user_profiles(id,full_name,access_role,created_at,member_id) values
('10000000-0000-4000-8000-000000000001','Administrador teste','admin',now(),null),
('10000000-0000-4000-8000-000000000002','Integrante teste','member',now(),'20000000-0000-4000-8000-000000000001');
insert into public.assignments values
('50000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000001',now(),'Membro teste','Guitarra');
insert into public.member_roles values
('20000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000001');
insert into public.absence_period_requests(
  id,user_id,member_id,start_date,end_date,reason,status,created_at,updated_at
) values (
  '60000000-0000-4000-8000-000000000001',
  '10000000-0000-4000-8000-000000000001',
  '20000000-0000-4000-8000-000000000001',
  current_date,current_date + 1,'Motivo fictício','approved',now(),now()
);
insert into public.absence_swap_requests(
  id,user_id,member_id,event_id,request_type,replacement_member_id,reason,status,
  created_at,updated_at,event_snapshot_name,event_snapshot_type,event_snapshot_date,
  event_snapshot_time,event_snapshot_location,replacement_response,role_id,role_snapshot_name
) values (
  '70000000-0000-4000-8000-000000000001',
  '10000000-0000-4000-8000-000000000001',
  '20000000-0000-4000-8000-000000000001',
  '30000000-0000-4000-8000-000000000001',
  'swap',null,'Motivo fictício','approved',now(),now(),
  'Culto teste','culto',current_date,'19:00','Templo teste','accepted',
  '40000000-0000-4000-8000-000000000001','Guitarra'
);
insert into public.absence_event_assignment_archive(
  id,absence_request_id,original_assignment_id,event_id,event_name,event_type,event_date,
  event_time,event_location,member_id,member_name,role_id,role_name,reason,archived_at
) values (
  '80000000-0000-4000-8000-000000000001',
  '70000000-0000-4000-8000-000000000001',
  '50000000-0000-4000-8000-000000000001',
  '30000000-0000-4000-8000-000000000001','Culto snapshot','culto',current_date,
  '19:00','Local snapshot','20000000-0000-4000-8000-000000000001',
  'Nome histórico','40000000-0000-4000-8000-000000000001','Função histórica',
  'Snapshot fictício',now()
);
insert into public.absence_period_assignment_archive(
  id,absence_request_id,original_assignment_id,event_id,event_name,event_type,event_date,
  event_time,event_location,member_id,member_name,role_id,role_name,archived_at
) values (
  '90000000-0000-4000-8000-000000000001',
  '60000000-0000-4000-8000-000000000001',
  '91000000-0000-4000-8000-000000000001',
  '30000000-0000-4000-8000-000000000001','Culto histórico','culto',current_date,
  '19:00','Local histórico','20000000-0000-4000-8000-000000000001',
  'Nome histórico','40000000-0000-4000-8000-000000000001','Função histórica',now()
);
insert into public.assignment_write_operations values
('a0000000-0000-4000-8000-000000000001','assignment_upsert','hash-fictício','{"result":"ok"}'::jsonb,now());
