\set ON_ERROR_STOP on
create extension if not exists pgcrypto;
create role anon nologin;
create role authenticated nologin;
create role service_role nologin;
create schema auth;
create table auth.users (id uuid primary key);
create or replace function auth.uid()
returns uuid language sql stable
as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
grant usage on schema auth to authenticated;
grant execute on function auth.uid() to authenticated;

create table public.members (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  phone text,
  status text not null default 'Ativo',
  notes text
);
create table public.roles (
  id uuid primary key,
  name text not null unique
);
create table public.member_roles (
  member_id uuid not null references public.members(id) on delete cascade,
  role_id uuid not null references public.roles(id) on delete cascade,
  primary key(member_id,role_id)
);
create table public.events (
  id uuid primary key default gen_random_uuid(),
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
-- Simula o privilégio de TRUNCATE que já existe para service_role no projeto hospedado.
-- O rascunho de revogação não deve alterá-lo.
grant truncate on table public.events, public.assignments to service_role;

create table public.absence_swap_requests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id),
  member_id uuid not null references public.members(id),
  event_id uuid references public.events(id),
  request_type text not null check(request_type in ('absence','swap')),
  status text not null,
  replacement_member_id uuid references public.members(id),
  replacement_response text,
  replacement_responded_at timestamptz,
  admin_response text,
  deleted_at timestamptz,
  deleted_by uuid references auth.users(id),
  deleted_by_role text,
  deletion_reason text,
  role_id uuid references public.roles(id),
  role_snapshot_name text,
  cancelled_at timestamptz,
  cancelled_by uuid references auth.users(id),
  cancellation_reason text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  event_snapshot_name text,
  event_snapshot_type text,
  event_snapshot_date date,
  event_snapshot_time time,
  event_snapshot_location text
);

-- Reproduz no PostgreSQL descartável a função de disponibilidade existente
-- no Supabase hospedado, incluindo ausência por período e por evento.
create or replace function public.member_has_approved_absence(
  p_member_id uuid,
  p_event_id uuid,
  p_event_date date
)
returns boolean
language sql
stable
security definer
set search_path to ''
as $function$
  select
    exists (
      select 1
      from public.absence_period_requests apr
      where apr.member_id = p_member_id
        and apr.status = 'approved'
        and p_event_date between apr.start_date and apr.end_date
    )
    or exists (
      select 1
      from public.absence_swap_requests ar
      where ar.member_id = p_member_id
        and ar.event_id = p_event_id
        and ar.request_type = 'absence'
        and ar.status = 'approved'
        and ar.deleted_at is null
    );
$function$;
create or replace function public.test_preserve_requests_before_event_delete()
returns trigger language plpgsql as $body$
begin
  update public.absence_swap_requests
  set event_snapshot_name=coalesce(event_snapshot_name,old.name),
      event_snapshot_type=coalesce(event_snapshot_type,old.event_type),
      event_snapshot_date=coalesce(event_snapshot_date,old.event_date),
      event_snapshot_time=coalesce(event_snapshot_time,old.event_time),
      event_snapshot_location=coalesce(event_snapshot_location,old.location),
      status=case when status='pending' then 'cancelled' else status end,
      admin_response=case when status='pending'
        then coalesce(nullif(admin_response,''),'Cancelada porque a escala foi excluída.')
        else admin_response end,
      event_id=null
  where event_id=old.id;
  return old;
end $body$;
create trigger preserve_requests_before_event_delete
before delete on public.events
for each row execute function public.test_preserve_requests_before_event_delete();

create table public.user_profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  member_id uuid references public.members(id),
  access_role text not null check(access_role in ('admin','member'))
);

insert into auth.users(id) values
('10000000-0000-4000-8000-000000000001'),
('10000000-0000-4000-8000-000000000002'),
('10000000-0000-4000-8000-000000000003'),
('10000000-0000-4000-8000-000000000004'),
('10000000-0000-4000-8000-000000000005'),
('10000000-0000-4000-8000-000000000006');

insert into public.members(id,name) values
('20000000-0000-4000-8000-000000000001','Membro A'),
('20000000-0000-4000-8000-000000000002','Membro B'),
('20000000-0000-4000-8000-000000000003','Membro C'),
('20000000-0000-4000-8000-000000000004','Membro D sem função'),
('20000000-0000-4000-8000-000000000005','Jairo'),
('20000000-0000-4000-8000-000000000006','Tiane');

insert into public.roles(id,name) values
('30000000-0000-4000-8000-000000000001','Guitarra'),
('30000000-0000-4000-8000-000000000002','Teclado');

insert into public.member_roles(member_id,role_id) values
('20000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000001'),
('20000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000002'),
('20000000-0000-4000-8000-000000000002','30000000-0000-4000-8000-000000000001'),
('20000000-0000-4000-8000-000000000003','30000000-0000-4000-8000-000000000001'),
('20000000-0000-4000-8000-000000000003','30000000-0000-4000-8000-000000000002'),
('20000000-0000-4000-8000-000000000005','30000000-0000-4000-8000-000000000001'),
('20000000-0000-4000-8000-000000000006','30000000-0000-4000-8000-000000000002');


insert into public.events(id,name,event_type,event_date,event_time,location,notes) values
('40000000-0000-4000-8000-000000000001','Culto teste','Culto','2027-01-15','19:00','Local teste',null),
('40000000-0000-4000-8000-000000000002','Culto fora do período','Culto','2027-01-25','19:00','Local teste',null),
('40000000-0000-4000-8000-000000000003','Concorrência A','Culto','2027-01-15','19:00','Local teste',null),
('40000000-0000-4000-8000-000000000004','Concorrência B','Culto','2027-01-21','19:00','Local teste',null);

insert into public.user_profiles(id,member_id,access_role) values
('10000000-0000-4000-8000-000000000001',null,'admin'),
('10000000-0000-4000-8000-000000000002','20000000-0000-4000-8000-000000000001','member'),
('10000000-0000-4000-8000-000000000003','20000000-0000-4000-8000-000000000002','member'),
('10000000-0000-4000-8000-000000000004','20000000-0000-4000-8000-000000000003','member'),
('10000000-0000-4000-8000-000000000005','20000000-0000-4000-8000-000000000005','member'),
('10000000-0000-4000-8000-000000000006','20000000-0000-4000-8000-000000000006','member');
