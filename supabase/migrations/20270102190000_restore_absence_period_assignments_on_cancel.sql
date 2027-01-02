begin;

-- Restaura as participações arquivadas ao cancelar uma ausência por período.
-- Esta migration apenas define a função; sua aplicação no Supabase requer autorização separada.

alter table public.absence_period_assignment_archive
  add column if not exists original_created_at timestamptz;

-- Garante os snapshots usados pelo arquivo histórico em ambientes que ainda
-- não tenham recebido a migração de snapshots de assignments.
alter table public.assignments
  add column if not exists member_name_snapshot text;
alter table public.assignments
  add column if not exists role_name_snapshot text;

update public.assignments a
set member_name_snapshot = coalesce(a.member_name_snapshot, m.name),
    role_name_snapshot = coalesce(a.role_name_snapshot, r.name)
from public.members m, public.roles r
where m.id = a.member_id
  and r.id = a.role_id
  and (a.member_name_snapshot is null or a.role_name_snapshot is null);

alter table public.assignments
  alter column member_name_snapshot set not null;
alter table public.assignments
  alter column role_name_snapshot set not null;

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

  if p_decision is null or p_decision not in ('approved','rejected') then
    raise exception 'Decisão inválida.';
  end if;

  if p_admin_response is null
     or char_length(trim(p_admin_response)) > 2000
     or nullif(trim(p_admin_response), '') is null then
    raise exception 'Registre uma resposta administrativa com no máximo 2.000 caracteres.';
  end if;

  select * into v_request
  from public.absence_period_requests
  where id = p_request_id
  for update;

  if not found or v_request.status <> 'pending' then
    raise exception 'Este pedido não existe ou já foi analisado.';
  end if;

  if p_decision = 'approved' then
    perform 1 from public.members
    where id = v_request.member_id
    for update;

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
      member_id, member_name, role_id, role_name, original_created_at
    )
    select
      v_request.id, a.id, a.event_id,
      coalesce(e.name, '[evento indisponível]'),
      e.event_type, e.event_date, e.event_time, e.location,
      a.member_id, a.member_name_snapshot,
      a.role_id, a.role_name_snapshot, a.created_at
    from public.assignments a
    join public.events e on e.id = a.event_id
    where a.member_id = v_request.member_id
      and e.event_date between v_request.start_date and v_request.end_date
    on conflict (absence_request_id, original_assignment_id) do nothing;

    if (
      select count(*)
      from public.assignments a
      join public.events e on e.id = a.event_id
      where a.member_id = v_request.member_id
        and e.event_date between v_request.start_date and v_request.end_date
    ) <> (
      select count(*)
      from public.absence_period_assignment_archive ar
      where ar.absence_request_id = v_request.id
    ) then
      raise exception 'Falha ao preservar o histórico das escalas; aprovação cancelada.';
    end if;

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

-- Permite que a RPC de restauração insira os snapshots históricos originais,
-- sem desativar os demais gatilhos de integridade da tabela assignments.
create or replace function public.set_assignment_history_snapshots()
returns trigger
language plpgsql
set search_path = ''
as $function$
begin
  if current_setting('app.full_backup_restore',true) = 'on' then
    return new;
  end if;

  if tg_op = 'INSERT' then
    -- Ao restaurar um ID arquivado, recupera os snapshots do histórico original.
    -- A solicitação já foi marcada como cancelled dentro da mesma transação.
    select ar.member_name, ar.role_name
      into new.member_name_snapshot, new.role_name_snapshot
    from public.absence_period_assignment_archive ar
    join public.absence_period_requests apr
      on apr.id = ar.absence_request_id
    where ar.original_assignment_id = new.id
      and ar.event_id = new.event_id
      and ar.member_id = new.member_id
      and ar.role_id = new.role_id
      and apr.status = 'cancelled'
    order by ar.archived_at desc
    limit 1;

    if found then
      return new;
    end if;

    select m.name into new.member_name_snapshot
    from public.members m
    where m.id = new.member_id;

    if not found then
      raise exception 'Integrante não encontrado para registrar o histórico.';
    end if;

    select r.name into new.role_name_snapshot
    from public.roles r
    where r.id = new.role_id;

    if not found then
      raise exception 'Função não encontrada para registrar o histórico.';
    end if;
  else
    if new.member_id is distinct from old.member_id then
      select m.name into new.member_name_snapshot
      from public.members m
      where m.id = new.member_id;

      if not found then
        raise exception 'Integrante não encontrado para atualizar o histórico.';
      end if;
    else
      new.member_name_snapshot := old.member_name_snapshot;
    end if;

    if new.role_id is distinct from old.role_id then
      select r.name into new.role_name_snapshot
      from public.roles r
      where r.id = new.role_id;

      if not found then
        raise exception 'Função não encontrada para atualizar o histórico.';
      end if;
    else
      new.role_name_snapshot := old.role_name_snapshot;
    end if;
  end if;

  return new;
end;
$function$;

do $migration$
begin
  if not exists (
    select 1
    from pg_trigger t
    where t.tgrelid = 'public.assignments'::regclass
      and t.tgname = 'trg_set_assignment_history_snapshot'
      and not t.tgisinternal
  ) then
    create trigger trg_set_assignment_history_snapshot
    before insert or update of member_id, role_id, member_name_snapshot, role_name_snapshot
    on public.assignments
    for each row execute function public.set_assignment_history_snapshots();
  end if;
end;
$migration$;

create or replace function public.cancel_approved_absence_period_and_restore(
  p_request_id uuid,
  p_cancellation_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_request public.absence_period_requests%rowtype;
  v_archive_count integer := 0;
  v_restored_count integer := 0;
  v_invalid_count integer := 0;
begin
  if auth.uid() is null or not exists (
    select 1 from public.user_profiles up
    where up.id = auth.uid() and up.access_role = 'admin'
  ) then
    raise exception 'Somente um administrador pode cancelar uma ausência aprovada.';
  end if;

  if p_request_id is null then
    raise exception 'Identificador da ausência inválido.';
  end if;

  if p_cancellation_reason is null
     or nullif(trim(p_cancellation_reason), '') is null
     or char_length(trim(p_cancellation_reason)) > 2000 then
    raise exception 'Informe o motivo do cancelamento, com no máximo 2.000 caracteres.';
  end if;

  select * into v_request
  from public.absence_period_requests
  where id = p_request_id
  for update;

  if not found or v_request.status <> 'approved' then
    raise exception 'Esta ausência não existe ou não está aprovada.';
  end if;

  perform 1
  from public.members m
  where m.id = v_request.member_id
  for update;

  if not found or exists (
    select 1 from public.members m
    where m.id = v_request.member_id and m.deleted_at is not null
  ) then
    raise exception 'O integrante original não existe mais ou foi excluído; o cancelamento foi revertido.';
  end if;

  select count(*) into v_archive_count
  from public.absence_period_assignment_archive ar
  where ar.absence_request_id = v_request.id;

  -- Bloqueia a operação inteira se qualquer vínculo arquivado não puder ser restaurado.
  select count(*) into v_invalid_count
  from public.absence_period_assignment_archive ar
  left join public.events e on e.id = ar.event_id
  left join public.members m on m.id = ar.member_id
  left join public.roles r on r.id = ar.role_id
  where ar.absence_request_id = v_request.id
    and (
      ar.member_id <> v_request.member_id
      or e.id is null
      or e.event_date is distinct from ar.event_date
      or e.event_date < v_request.start_date
      or e.event_date > v_request.end_date
      or m.id is null
      or m.deleted_at is not null
      or r.id is null
    );

  if v_invalid_count > 0 then
    raise exception 'Restauração cancelada: % participação(ões) arquivada(s) têm evento, integrante, função ou data incompatível. Nenhuma alteração foi mantida.', v_invalid_count;
  end if;

  -- Serializa alterações nos eventos e funções que serão usados na restauração.
  perform 1
  from public.events e
  join public.absence_period_assignment_archive ar on ar.event_id = e.id
  where ar.absence_request_id = v_request.id
  order by e.id
  for update of e;

  perform 1
  from public.roles r
  join public.absence_period_assignment_archive ar on ar.role_id = r.id
  where ar.absence_request_id = v_request.id
  order by r.id
  for key share of r;

  -- Impede duplicação por ID original ou pela chave lógica evento/integrante/função.
  if exists (
    select 1
    from public.absence_period_assignment_archive ar
    join public.assignments a
      on a.id = ar.original_assignment_id
      or (a.event_id = ar.event_id
          and a.member_id = ar.member_id
          and a.role_id = ar.role_id)
    where ar.absence_request_id = v_request.id
  ) then
    raise exception 'Restauração cancelada: uma ou mais participações já existem ou o identificador original está ocupado. Nenhuma alteração foi mantida.';
  end if;

  -- A ausência deixa de estar ativa dentro da mesma transação, permitindo que os
  -- gatilhos de atribuição validem cada participação com as demais ausências vigentes.
  update public.absence_period_requests
  set status = 'cancelled',
      cancelled_at = now(),
      cancelled_by = auth.uid(),
      cancellation_reason = trim(p_cancellation_reason),
      updated_at = now()
  where id = v_request.id;

  insert into public.assignments (
    id, event_id, member_id, role_id, created_at,
    member_name_snapshot, role_name_snapshot
  )
  select
    ar.original_assignment_id,
    ar.event_id,
    ar.member_id,
    ar.role_id,
    coalesce(ar.original_created_at, ar.archived_at),
    ar.member_name,
    ar.role_name
  from public.absence_period_assignment_archive ar
  where ar.absence_request_id = v_request.id
  order by ar.event_date, ar.event_time, ar.event_id, ar.role_id;

  get diagnostics v_restored_count = row_count;

  if v_restored_count <> v_archive_count then
    raise exception 'Restauração incompleta: esperadas % participação(ões), restauradas %. Toda a operação foi revertida.', v_archive_count, v_restored_count;
  end if;

  return jsonb_build_object(
    'success', true,
    'archived_assignments', v_archive_count,
    'restored_assignments', v_restored_count
  );
end;
$function$;

-- Mantém compatibilidade com versões já publicadas do aplicativo: a RPC antiga
-- passa a executar a mesma operação atômica, sem oferecer um caminho de cancelamento
-- que ignore a restauração.
create or replace function public.cancel_approved_absence_period(
  p_request_id uuid,
  p_cancellation_reason text
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
begin
  perform public.cancel_approved_absence_period_and_restore(
    p_request_id,
    p_cancellation_reason
  );
end;
$function$;

revoke all on function public.cancel_approved_absence_period_and_restore(uuid,text) from public, anon;
grant execute on function public.cancel_approved_absence_period_and_restore(uuid,text) to authenticated;

comment on function public.cancel_approved_absence_period_and_restore(uuid,text) is
  'Cancela ausência aprovada e restaura todas as participações arquivadas em uma única transação; qualquer inconsistência reverte tudo.';
comment on function public.cancel_approved_absence_period(uuid,text) is
  'Compatibilidade: delega ao cancelamento atômico com restauração integral das participações arquivadas.';

commit;
