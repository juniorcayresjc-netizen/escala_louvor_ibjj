\set ON_ERROR_STOP on

-- Pedido pendente não bloqueia a escala.
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000002',false);
select public.create_absence_period_request('2027-01-10','2027-01-20','Viagem') as request_id \gset

insert into public.assignments(event_id,member_id,role_id)
values ('40000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000001',
        '30000000-0000-4000-8000-000000000001');

-- Aprovação arquiva e libera a participação dentro do intervalo.
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',false);
select set_config('test.absence_request_id', :'request_id', false);
select public.review_absence_period_request(:'request_id'::uuid,'approved','Ausência aprovada');

do $$
begin
  if (select count(*) from public.assignments
      where event_id='40000000-0000-4000-8000-000000000001'
        and member_id='20000000-0000-4000-8000-000000000001') <> 0 then
    raise exception 'A participação ativa não foi liberada após aprovação.';
  end if;
  if (select count(*) from public.absence_period_assignment_archive
      where absence_request_id=current_setting('test.absence_request_id')::uuid) <> 1 then
    raise exception 'O snapshot histórico da participação não foi preservado.';
  end if;
end $$;

-- Ausência aprovada bloqueia nova participação dentro do intervalo.
do $$
declare blocked boolean := false;
begin
  begin
    insert into public.assignments(event_id,member_id,role_id)
    values ('40000000-0000-4000-8000-000000000001',
            '20000000-0000-4000-8000-000000000001',
            '30000000-0000-4000-8000-000000000001');
  exception when raise_exception then
    if sqlerrm like 'Este integrante possui ausência aprovada%' then
      blocked := true;
    else
      raise;
    end if;
  end;
  if not blocked then raise exception 'Atribuição durante ausência aprovada foi aceita.'; end if;
end $$;

-- Pode escalar fora do período, mas não pode mover o evento para dentro dele.
insert into public.assignments(event_id,member_id,role_id)
values ('40000000-0000-4000-8000-000000000002',
        '20000000-0000-4000-8000-000000000001',
        '30000000-0000-4000-8000-000000000001');

do $$
declare blocked boolean := false;
begin
  begin
    update public.events set event_date='2027-01-18'
    where id='40000000-0000-4000-8000-000000000002';
  exception when raise_exception then
    if sqlerrm like 'A nova data conflita com uma ausência aprovada%' then
      blocked := true;
    else
      raise;
    end if;
  end;
  if not blocked then raise exception 'Alteração de data conflitante foi aceita.'; end if;
end $$;

-- Pedido recusado não bloqueia a participação.
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000003',false);
select public.create_absence_period_request('2027-01-10','2027-01-20','Outro compromisso') as rejected_request_id \gset
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',false);
select public.review_absence_period_request(:'rejected_request_id'::uuid,'rejected','Não aprovado');
insert into public.assignments(event_id,member_id,role_id)
values ('40000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000002',
        '30000000-0000-4000-8000-000000000001');

-- Períodos aprovados sobrepostos para o mesmo integrante são recusados.
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000002',false);
select public.create_absence_period_request('2027-01-12','2027-01-18','Sobreposição') as overlap_request_id \gset
select set_config('test.overlap_request_id', :'overlap_request_id', false);
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',false);
do $$
declare blocked boolean := false;
begin
  begin
    perform public.review_absence_period_request(current_setting('test.overlap_request_id')::uuid,'approved','Tentativa de sobreposição');
  exception when raise_exception then
    if sqlerrm like 'Já existe uma ausência aprovada que se sobrepõe%' then
      blocked := true;
    else
      raise;
    end if;
  end;
  if not blocked then raise exception 'Períodos aprovados sobrepostos foram aceitos.'; end if;
end $$;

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

select 'absence-period-smoke: PASS' as result;
