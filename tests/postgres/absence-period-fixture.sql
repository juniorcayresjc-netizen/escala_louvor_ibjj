\set ON_ERROR_STOP on
create extension if not exists pgcrypto;
create role anon nologin;
create role authenticated nologin;
create schema auth;
create table auth.users (id uuid primary key);
create or replace function auth.uid()
returns uuid language sql stable
as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
grant usage on schema auth to authenticated;
grant execute on function auth.uid() to authenticated;

create table public.members (
  id uuid primary key,
  name text not null,
  status text not null default 'Ativo'
);
create table public.roles (
  id uuid primary key,
  name text not null unique
);
create table public.events (
  id uuid primary key,
  name text not null,
  event_type text,
  event_date date not null,
  event_time time,
  location text,
  notes text
);
create table public.assignments (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events(id) on delete cascade,
  member_id uuid not null references public.members(id) on delete restrict,
  role_id uuid not null references public.roles(id) on delete restrict,
  created_at timestamptz not null default now(),
  constraint assignments_event_member_role_unique unique(event_id,member_id,role_id)
);
create table public.user_profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  member_id uuid references public.members(id),
  access_role text not null check(access_role in ('admin','member'))
);

insert into auth.users(id) values
('10000000-0000-4000-8000-000000000001'),
('10000000-0000-4000-8000-000000000002'),
('10000000-0000-4000-8000-000000000003'),
('10000000-0000-4000-8000-000000000004');

insert into public.members(id,name) values
('20000000-0000-4000-8000-000000000001','Membro A'),
('20000000-0000-4000-8000-000000000002','Membro B'),
('20000000-0000-4000-8000-000000000003','Membro C');

insert into public.roles(id,name) values
('30000000-0000-4000-8000-000000000001','Guitarra');

insert into public.events(id,name,event_type,event_date,event_time,location,notes) values
('40000000-0000-4000-8000-000000000001','Culto teste','Culto','2027-01-15','19:00','Local teste',null),
('40000000-0000-4000-8000-000000000002','Culto fora do período','Culto','2027-01-25','19:00','Local teste',null),
('40000000-0000-4000-8000-000000000003','Concorrência A','Culto','2027-01-15','19:00','Local teste',null),
('40000000-0000-4000-8000-000000000004','Concorrência B','Culto','2027-01-21','19:00','Local teste',null);

insert into public.user_profiles(id,member_id,access_role) values
('10000000-0000-4000-8000-000000000001',null,'admin'),
('10000000-0000-4000-8000-000000000002','20000000-0000-4000-8000-000000000001','member'),
('10000000-0000-4000-8000-000000000003','20000000-0000-4000-8000-000000000002','member'),
('10000000-0000-4000-8000-000000000004','20000000-0000-4000-8000-000000000003','member');
