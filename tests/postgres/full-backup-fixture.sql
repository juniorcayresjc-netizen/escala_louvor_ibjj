\set ON_ERROR_STOP on
create role anon nologin;
create role authenticated nologin;
create role service_role nologin;
create schema auth;
create table auth.users(id uuid primary key);
create or replace function auth.uid()
returns uuid language sql stable
as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
grant usage on schema auth to authenticated;
grant execute on function auth.uid() to authenticated;

create table public.members(id uuid primary key, name text not null, deleted_at timestamptz);
create table public.events(id uuid primary key, name text not null);
create table public.roles(id uuid primary key, name text not null);
create table public.assignments(id uuid primary key, event_id uuid, member_id uuid, role_id uuid);
create table public.member_roles(member_id uuid, role_id uuid);
create table public.absence_period_requests(id uuid primary key, member_id uuid, status text);
create table public.absence_swap_requests(id uuid primary key, member_id uuid, event_id uuid, role_id uuid);
create table public.absence_event_assignment_archive(id uuid primary key, absence_request_id uuid, member_id uuid);
create table public.absence_period_assignment_archive(id uuid primary key, absence_request_id uuid, member_id uuid);
create table public.assignment_write_operations(operation_id uuid primary key, result jsonb);
create table public.user_profiles(id uuid primary key, full_name text, access_role text, member_id uuid);

insert into auth.users(id) values
('10000000-0000-4000-8000-000000000001'),
('10000000-0000-4000-8000-000000000002');
insert into public.members values ('20000000-0000-4000-8000-000000000001','Membro teste',null);
insert into public.events values ('30000000-0000-4000-8000-000000000001','Culto teste');
insert into public.roles values ('40000000-0000-4000-8000-000000000001','Guitarra');
insert into public.assignments values ('50000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000001');
insert into public.member_roles values ('20000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000001');
insert into public.absence_period_requests values ('60000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001','approved');
insert into public.absence_swap_requests values ('70000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000001');
insert into public.absence_event_assignment_archive values ('80000000-0000-4000-8000-000000000001','60000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001');
insert into public.absence_period_assignment_archive values ('90000000-0000-4000-8000-000000000001','60000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001');
insert into public.assignment_write_operations values ('a0000000-0000-4000-8000-000000000001','{"result":"ok"}'::jsonb);
insert into public.user_profiles values
('10000000-0000-4000-8000-000000000001','Administrador teste','admin',null),
('10000000-0000-4000-8000-000000000002','Integrante teste','member','20000000-0000-4000-8000-000000000001');
