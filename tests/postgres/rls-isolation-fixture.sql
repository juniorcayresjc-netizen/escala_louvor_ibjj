\set ON_ERROR_STOP on
create role anon nologin;
create role authenticated nologin;
create schema auth;
create table auth.users(id uuid primary key);
create or replace function auth.uid()
returns uuid language sql stable
as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
grant usage on schema auth to authenticated;
grant execute on function auth.uid() to authenticated;

create table public.members(id uuid primary key, name text not null);
create table public.roles(id uuid primary key, name text not null);
create table public.events(id uuid primary key, name text not null);
create table public.assignments(id uuid primary key, event_id uuid not null, member_id uuid not null, role_id uuid not null);
create table public.member_roles(member_id uuid not null, role_id uuid not null, primary key(member_id,role_id));
create table public.user_profiles(
  id uuid primary key references auth.users(id),
  member_id uuid,
  access_role text not null check(access_role in ('admin','member'))
);
create table public.absence_period_requests(
  id uuid primary key, user_id uuid not null, member_id uuid not null, status text not null
);
create table public.absence_swap_requests(
  id uuid primary key,
  user_id uuid not null,
  member_id uuid not null,
  event_id uuid,
  request_type text not null,
  replacement_member_id uuid,
  status text not null,
  admin_response text,
  deleted_at timestamptz,
  role_id uuid,
  role_snapshot_name text
);

insert into auth.users values
('10000000-0000-4000-8000-000000000001'),
('10000000-0000-4000-8000-000000000002'),
('10000000-0000-4000-8000-000000000003');
insert into public.members values
('20000000-0000-4000-8000-000000000001','Membro A'),
('20000000-0000-4000-8000-000000000002','Membro B');
insert into public.roles values ('30000000-0000-4000-8000-000000000001','Guitarra');
insert into public.events values ('40000000-0000-4000-8000-000000000001','Culto A');
insert into public.assignments values
('50000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000001');
insert into public.user_profiles values
('10000000-0000-4000-8000-000000000001',null,'admin'),
('10000000-0000-4000-8000-000000000002','20000000-0000-4000-8000-000000000001','member'),
('10000000-0000-4000-8000-000000000003','20000000-0000-4000-8000-000000000002','member');
insert into public.absence_period_requests values
('60000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000002','20000000-0000-4000-8000-000000000001','pending'),
('60000000-0000-4000-8000-000000000002','10000000-0000-4000-8000-000000000003','20000000-0000-4000-8000-000000000002','pending');
insert into public.absence_swap_requests values
('70000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000002','20000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000001','absence',null,'pending',null,null,null,null),
('70000000-0000-4000-8000-000000000002','10000000-0000-4000-8000-000000000003','20000000-0000-4000-8000-000000000002','40000000-0000-4000-8000-000000000001','swap','20000000-0000-4000-8000-000000000001','pending',null,null,null,null);

create or replace function public.is_admin()
returns boolean language sql stable security definer set search_path=''
as $$ select exists(select 1 from public.user_profiles where id=(select auth.uid()) and access_role='admin') $$;
create or replace function public.member_is_assigned_to_event(p_event_id uuid)
returns boolean language sql stable security definer set search_path=''
as $$ select exists(select 1 from public.user_profiles up join public.assignments a on a.member_id=up.member_id where up.id=(select auth.uid()) and up.access_role='member' and a.event_id=p_event_id) $$;
create or replace function public.member_is_assigned_to_event_role(p_event_id uuid,p_role_id uuid)
returns boolean language sql stable security definer set search_path=''
as $$ select exists(select 1 from public.user_profiles up join public.assignments a on a.member_id=up.member_id where up.id=(select auth.uid()) and up.access_role='member' and a.event_id=p_event_id and a.role_id=p_role_id) $$;

alter table public.members enable row level security;
alter table public.roles enable row level security;
alter table public.events enable row level security;
alter table public.assignments enable row level security;
alter table public.member_roles enable row level security;
alter table public.user_profiles enable row level security;
alter table public.absence_period_requests enable row level security;
alter table public.absence_swap_requests enable row level security;

create policy "Admin gerencia integrantes" on public.members for all to authenticated using (is_admin()) with check (is_admin());
create policy "Admin gerencia funcoes" on public.roles for all to authenticated using (is_admin()) with check (is_admin());
create policy "Integrantes consultam funcoes" on public.roles for select to authenticated using (true);
create policy "Admin gerencia eventos" on public.events for all to authenticated using (is_admin()) with check (is_admin());
create policy "Integrantes consultam eventos" on public.events for select to authenticated using (true);
create policy "Admin gerencia escalas" on public.assignments for all to authenticated using (is_admin()) with check (is_admin());
create policy "Admin gerencia funcoes dos integrantes" on public.member_roles for all to authenticated using (is_admin()) with check (is_admin());
create policy "Admin gerencia perfis" on public.user_profiles for all to authenticated using (is_admin()) with check (is_admin());
create policy "Ver proprio perfil ou admin" on public.user_profiles for select to authenticated using (id=(select auth.uid()) or is_admin());
create policy "absence period participants read" on public.absence_period_requests for select to authenticated using (user_id=auth.uid() or exists(select 1 from public.user_profiles up where up.id=auth.uid() and up.access_role='admin'));
create policy "Integrante solicita ausencia ou troca" on public.absence_swap_requests for insert to authenticated with check (
 user_id=(select auth.uid()) and admin_response is null and
 (((request_type='absence') and replacement_member_id is null and status='pending' and role_id is null and role_snapshot_name is null)
 or ((request_type='swap') and replacement_member_id is not null and replacement_member_id<>member_id and status=any(array['pending','awaiting_substitute']) and ((role_id is null) or member_is_assigned_to_event_role(event_id,role_id)))) and
 exists(select 1 from public.user_profiles up where up.id=(select auth.uid()) and up.member_id=absence_swap_requests.member_id and up.access_role='member') and
 member_is_assigned_to_event(event_id)
);
create policy "Participantes atualizam solicitacoes" on public.absence_swap_requests for update to authenticated using (
 is_admin() or user_id=(select auth.uid()) or exists(select 1 from public.user_profiles up where up.id=(select auth.uid()) and up.member_id=absence_swap_requests.replacement_member_id)
) with check (
 is_admin() or user_id=(select auth.uid()) or exists(select 1 from public.user_profiles up where up.id=(select auth.uid()) and up.member_id=absence_swap_requests.replacement_member_id)
);
create policy "Participantes consultam solicitacoes" on public.absence_swap_requests for select to authenticated using (
 is_admin() or user_id=(select auth.uid()) or ((deleted_at is null) and exists(select 1 from public.user_profiles up where up.id=(select auth.uid()) and up.member_id=absence_swap_requests.replacement_member_id))
);

grant select,insert,update,delete on public.members,public.roles,public.events,public.assignments,public.member_roles,public.user_profiles,public.absence_period_requests,public.absence_swap_requests to authenticated;
grant usage on schema public to authenticated;
