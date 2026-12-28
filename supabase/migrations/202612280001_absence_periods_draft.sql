-- RASCUNHO — Ausência prolongada
-- NÃO EXECUTAR no Supabase compartilhado sem revisão e autorização explícita.
-- Projeto alvo: Supabase existente do Escala de Louvor.
-- Este arquivo é uma proposta inicial para revisão; ainda requer integração
-- com a interface, geração de escalas, consultas de agenda e histórico.

begin;

create table if not exists public.absence_period_requests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete restrict,
  member_id uuid not null references public.members(id) on delete restrict,
  start_date date not null,
  end_date date not null,
  reason text,
  status text not null default 'pending'
    check (status in ('pending','approved','rejected')),
  admin_response text,
  reviewed_by uuid references auth.users(id) on delete set null,
  reviewed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint absence_period_valid_dates check (start_date <= end_date)
);

create index if not exists absence_period_member_dates_idx
  on public.absence_period_requests(member_id, start_date, end_date)
  where status = 'approved';

create index if not exists absence_period_status_created_idx
  on public.absence_period_requests(status, created_at desc);

-- Arquivo histórico das participações liberadas por uma ausência aprovada.
-- Não há FK para assignments: o registro ativo será removido após o snapshot.
-- event_id/member_id/role_id também são snapshots sem FK para preservar auditoria.
create table if not exists public.absence_period_assignment_archive (
  id uuid primary key default gen_random_uuid(),
  absence_request_id uuid not null
    references public.absence_period_requests(id) on delete restrict,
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
  unique (absence_request_id, original_assignment_id)
);

create index if not exists absence_archive_event_date_idx
  on public.absence_period_assignment_archive(event_date, event_id);

alter table public.absence_period_requests enable row level security;
alter table public.absence_period_assignment_archive enable row level security;

-- Integrante consulta apenas os próprios pedidos; admin consulta todos.
drop policy if exists "absence period participants read" on public.absence_period_requests;
create policy "absence period participants read"
on public.absence_period_requests
for select to authenticated
using (
  user_id = auth.uid()
  or exists (
    select 1 from public.user_profiles up
    where up.id = auth.uid() and up.access_role = 'admin'
  )
);

-- Integrante só cria pedido para o próprio vínculo.
drop policy if exists "members create own absence period" on public.absence_period_requests;
create policy "members create own absence period"
on public.absence_period_requests
for insert to authenticated
with check (
  user_id = auth.uid()
  and status = 'pending'
  and reviewed_by is null
  and reviewed_at is null
  and exists (
    select 1 from public.user_profiles up
    where up.id = auth.uid()
      and up.access_role = 'member'
      and up.member_id = absence_period_requests.member_id
  )
);

-- Somente administradores consultam o arquivo histórico.
drop policy if exists "admins read absence assignment archive" on public.absence_period_assignment_archive;
create policy "admins read absence assignment archive"
on public.absence_period_assignment_archive
for select to authenticated
using (
  exists (
    select 1 from public.user_profiles up
    where up.id = auth.uid() and up.access_role = 'admin'
  )
);

grant select, insert on public.absence_period_requests to authenticated;
grant select on public.absence_period_assignment_archive to authenticated;

-- API de criação: valida o vínculo e mantém a solicitação pendente.
create or replace function public.create_absence_period_request(
  p_start_date date,
  p_end_date date,
  p_reason text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_member_id uuid;
  v_request_id uuid;
begin
  if auth.uid() is null then
    raise exception 'É necessário estar autenticado.';
  end if;

  if p_start_date is null or p_end_date is null or p_start_date > p_end_date then
    raise exception 'Informe um período válido, com início até o término.';
  end if;

  select up.member_id
    into v_member_id
  from public.user_profiles up
  where up.id = auth.uid()
    and up.access_role = 'member';

  if v_member_id is null then
    raise exception 'Não foi encontrado um vínculo de integrante para este usuário.';
  end if;

  insert into public.absence_period_requests
    (user_id, member_id, start_date, end_date, reason)
  values
    (auth.uid(), v_member_id, p_start_date, p_end_date, nullif(trim(p_reason), ''))
  returning id into v_request_id;

  return v_request_id;
end;
$function$;

-- Bloqueia novas atribuições em datas cobertas por ausência aprovada.
create or replace function public.guard_assignment_absence_period()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_event_date date;
begin
  select e.event_date into v_event_date
  from public.events e
  where e.id = new.event_id;

  if v_event_date is null then
    raise exception 'A escala informada não foi encontrada.';
  end if;

  if exists (
    select 1
    from public.absence_period_requests apr
    where apr.member_id = new.member_id
      and apr.status = 'approved'
      and v_event_date between apr.start_date and apr.end_date
  ) then
    raise exception 'Este integrante possui ausência aprovada nesta data e não pode ser escalado.';
  end if;

  return new;
end;
$function$;

drop trigger if exists trg_guard_assignment_absence_period on public.assignments;
create trigger trg_guard_assignment_absence_period
before insert or update of event_id, member_id
on public.assignments
for each row execute function public.guard_assignment_absence_period();

-- Decisão administrativa atômica:
-- aprovar = arquivar participações, liberar vagas e concluir pedido na mesma transação;
-- recusar = apenas registrar a decisão.
create or replace function public.review_absence_period_request(
  p_request_id uuid,
  p_decision text,
  p_admin_response text
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_request public.absence_period_requests%rowtype;
begin
  if auth.uid() is null or not exists (
    select 1 from public.user_profiles up
    where up.id = auth.uid() and up.access_role = 'admin'
  ) then
    raise exception 'Somente um administrador pode analisar este pedido.';
  end if;

  if p_decision not in ('approved','rejected') then
    raise exception 'Decisão inválida.';
  end if;

  if nullif(trim(p_admin_response), '') is null then
    raise exception 'Registre uma resposta administrativa.';
  end if;

  select * into v_request
  from public.absence_period_requests
  where id = p_request_id
  for update;

  if not found or v_request.status <> 'pending' then
    raise exception 'Este pedido não existe ou já foi analisado.';
  end if;

  if p_decision = 'approved' then
    -- Serializa decisões para o mesmo integrante e impede períodos aprovados sobrepostos.
    perform 1 from public.members where id = v_request.member_id for update;

    if exists (
      select 1
      from public.absence_period_requests other_request
      where other_request.member_id = v_request.member_id
        and other_request.id <> v_request.id
        and other_request.status = 'approved'
        and daterange(other_request.start_date, other_request.end_date, '[]')
            && daterange(v_request.start_date, v_request.end_date, '[]')
    ) then
      raise exception 'Já existe uma ausência aprovada que se sobrepõe a este período.';
    end if;

    insert into public.absence_period_assignment_archive (
      absence_request_id, original_assignment_id, event_id,
      event_name, event_type, event_date, event_time, event_location,
      member_id, member_name, role_id, role_name
    )
    select
      v_request.id, a.id, e.id,
      e.name, e.event_type, e.event_date, e.event_time, e.location,
      m.id, m.name, r.id, r.name
    from public.assignments a
    join public.events e on e.id = a.event_id
    join public.members m on m.id = a.member_id
    join public.roles r on r.id = a.role_id
    where a.member_id = v_request.member_id
      and e.event_date between v_request.start_date and v_request.end_date
    on conflict (absence_request_id, original_assignment_id) do nothing;

    delete from public.assignments a
    using public.events e
    where e.id = a.event_id
      and a.member_id = v_request.member_id
      and e.event_date between v_request.start_date and v_request.end_date;
  end if;

  update public.absence_period_requests
  set status = p_decision,
      admin_response = trim(p_admin_response),
      reviewed_by = auth.uid(),
      reviewed_at = now(),
      updated_at = now()
  where id = v_request.id;
end;
$function$;

revoke all on function public.create_absence_period_request(date,date,text) from public;
revoke all on function public.review_absence_period_request(uuid,text,text) from public;
grant execute on function public.create_absence_period_request(date,date,text) to authenticated;
grant execute on function public.review_absence_period_request(uuid,text,text) to authenticated;

commit;

-- REVISÃO OBRIGATÓRIA ANTES DA APLICAÇÃO:
-- 1. Integrar ausência aprovada às consultas de disponibilidade e geração automática.
-- 2. Atualizar get_my_schedule_details e a agenda administrativa para não exibir
--    participações arquivadas como escalas ativas.
-- 3. Exibir o arquivo de participações no histórico administrativo.
-- 4. Revisar todas as policies atuais, inclusive privilégios de execução das RPCs.
-- 5. Testar cenários de concorrência, exclusão de escala e mudanças de data de evento.
-- 6. Confirmar se a exclusão das assignments é compatível com todas as rotinas atuais.
-- Nenhuma dessas alterações é aplicada por este arquivo enquanto ele permanecer na branch.
