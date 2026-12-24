-- Escala de Louvor - estrutura inicial do banco (Supabase/PostgreSQL)
-- Execute no SQL Editor do projeto Supabase depois de criá-lo.

create extension if not exists pgcrypto;

create table if not exists public.members (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  phone text,
  status text not null default 'Ativo' check (status in ('Ativo','Inativo')),
  notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.roles (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  created_at timestamptz not null default now()
);

create table if not exists public.member_roles (
  member_id uuid not null references public.members(id) on delete cascade,
  role_id uuid not null references public.roles(id) on delete cascade,
  primary key (member_id, role_id)
);

create table if not exists public.events (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  event_type text not null default 'Culto',
  event_date date not null,
  event_time time not null,
  location text,
  notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.assignments (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events(id) on delete cascade,
  member_id uuid not null references public.members(id) on delete restrict,
  role_id uuid not null references public.roles(id) on delete restrict,
  created_at timestamptz not null default now(),
  unique (event_id, member_id, role_id)
);

-- Cada usuário autenticado recebe um perfil. O administrador é definido
-- manualmente pelo responsável após criar a conta no Supabase.
create table if not exists public.profiles (
  user_id uuid primary key references auth.users(id) on delete cascade,
  member_id uuid unique references public.members(id) on delete set null,
  display_name text,
  access_role text not null default 'member'
    check (access_role in ('admin','member')),
  created_at timestamptz not null default now()
);

create index if not exists assignments_member_id_idx on public.assignments(member_id);
create index if not exists assignments_event_id_idx on public.assignments(event_id);
create index if not exists events_date_time_idx on public.events(event_date, event_time);

create or replace function public.is_ministry_admin()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.profiles
    where user_id = auth.uid() and access_role = 'admin'
  );
$$;

create or replace function public.current_member_id()
returns uuid
language sql
stable
security definer
set search_path = public
as $$
  select member_id from public.profiles where user_id = auth.uid()
$$;

create or replace function public.member_has_event(p_event_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $
  select exists (
    select 1 from public.assignments
    where event_id = p_event_id
      and member_id = public.current_member_id()
  );
$;

alter table public.profiles enable row level security;
alter table public.members enable row level security;
alter table public.roles enable row level security;
alter table public.member_roles enable row level security;
alter table public.events enable row level security;
alter table public.assignments enable row level security;

-- Perfis: cada pessoa vê o próprio perfil; administradores gerenciam todos.
drop policy if exists "profile self or admin read" on public.profiles;
create policy "profile self or admin read" on public.profiles
for select to authenticated
using (user_id = auth.uid() or public.is_ministry_admin());

drop policy if exists "admin manages profiles" on public.profiles;
create policy "admin manages profiles" on public.profiles
for all to authenticated
using (public.is_ministry_admin())
with check (public.is_ministry_admin());

-- Integrantes e funções: membros autenticados podem consultar o diretório;
-- somente administradores podem cadastrar, alterar ou excluir.
drop policy if exists "authenticated reads members" on public.members;
create policy "authenticated reads members" on public.members
for select to authenticated using (true);

drop policy if exists "admin manages members" on public.members;
create policy "admin manages members" on public.members
for all to authenticated
using (public.is_ministry_admin())
with check (public.is_ministry_admin());

drop policy if exists "authenticated reads roles" on public.roles;
create policy "authenticated reads roles" on public.roles
for select to authenticated using (true);

drop policy if exists "admin manages roles" on public.roles;
create policy "admin manages roles" on public.roles
for all to authenticated
using (public.is_ministry_admin())
with check (public.is_ministry_admin());

drop policy if exists "authenticated reads member roles" on public.member_roles;
create policy "authenticated reads member roles" on public.member_roles
for select to authenticated using (true);

drop policy if exists "admin manages member roles" on public.member_roles;
create policy "admin manages member roles" on public.member_roles
for all to authenticated
using (public.is_ministry_admin())
with check (public.is_ministry_admin());

-- Escalas: administrador gerencia tudo; integrante vê escalas nas quais participa.
drop policy if exists "admin or assigned member reads events" on public.events;
create policy "admin or assigned member reads events" on public.events
for select to authenticated
using (
  public.is_ministry_admin()
  or public.member_has_event(events.id)
);

drop policy if exists "admin manages events" on public.events;
create policy "admin manages events" on public.events
for all to authenticated
using (public.is_ministry_admin())
with check (public.is_ministry_admin());

drop policy if exists "admin or assigned member reads assignments" on public.assignments;
create policy "admin or assigned member reads assignments" on public.assignments
for select to authenticated
using (
  public.is_ministry_admin()
  or member_id = public.current_member_id()
  or public.member_has_event(assignments.event_id)
);

drop policy if exists "admin manages assignments" on public.assignments;
create policy "admin manages assignments" on public.assignments
for all to authenticated
using (public.is_ministry_admin())
with check (public.is_ministry_admin());

grant usage on schema public to authenticated;
grant select, insert, update, delete on public.profiles to authenticated;
grant select, insert, update, delete on public.members to authenticated;
grant select, insert, update, delete on public.roles to authenticated;
grant select, insert, update, delete on public.member_roles to authenticated;
grant select, insert, update, delete on public.events to authenticated;
grant select, insert, update, delete on public.assignments to authenticated;
