\set ON_ERROR_STOP on

insert into public.absence_swap_requests(
  id,user_id,member_id,event_id,request_type,status,admin_response
) values (
  '50000000-0000-4000-8000-000000000001',
  '10000000-0000-4000-8000-000000000002',
  '20000000-0000-4000-8000-000000000001',
  '40000000-0000-4000-8000-000000000001',
  'absence','approved','Ausência aprovada'
);

-- Somente administrador pode cancelar; o registro e sua resposta original permanecem.
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',false);
select public.cancel_approved_event_absence_request(
  '50000000-0000-4000-8000-000000000001',
  'Integrante voltou a ficar disponível'
);

do $$
declare
  v_request public.absence_swap_requests%rowtype;
begin
  select * into v_request from public.absence_swap_requests
  where id='50000000-0000-4000-8000-000000000001';
  if v_request.status <> 'cancelled' then
    raise exception 'A ausência pontual não foi marcada como cancelada.';
  end if;
  if v_request.cancelled_at is null
     or v_request.cancelled_by <> '10000000-0000-4000-8000-000000000001'
     or v_request.cancellation_reason <> 'Integrante voltou a ficar disponível' then
    raise exception 'Os dados de auditoria do cancelamento não foram preservados.';
  end if;
  if v_request.admin_response <> 'Ausência aprovada' then
    raise exception 'A resposta administrativa original foi alterada.';
  end if;
  if exists (
    select 1 from public.absence_swap_requests
    where id=v_request.id and status='approved'
  ) then
    raise exception 'A ausência cancelada ainda está marcada como aprovada.';
  end if;
end $$;

-- Usuário integrante não pode cancelar uma ausência aprovada.
insert into public.absence_swap_requests(
  id,user_id,member_id,event_id,request_type,status,admin_response
) values (
  '50000000-0000-4000-8000-000000000002',
  '10000000-0000-4000-8000-000000000003',
  '20000000-0000-4000-8000-000000000002',
  '40000000-0000-4000-8000-000000000001',
  'absence','approved','Ausência aprovada'
);
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000003',false);

do $$
declare blocked boolean := false;
begin
  begin
    perform public.cancel_approved_event_absence_request(
      '50000000-0000-4000-8000-000000000002',
      'Tentativa indevida'
    );
  exception when raise_exception then
    if sqlerrm like 'Somente um administrador%' then
      blocked := true;
    else
      raise;
    end if;
  end;
  if not blocked then
    raise exception 'Um integrante conseguiu cancelar uma ausência aprovada.';
  end if;
  if (select status from public.absence_swap_requests
      where id='50000000-0000-4000-8000-000000000002') <> 'approved' then
    raise exception 'A tentativa não autorizada alterou a solicitação.';
  end if;
end $$;

-- Remove apenas a linha de teste que permaneceu aprovada após a tentativa negada.
delete from public.absence_swap_requests
where id='50000000-0000-4000-8000-000000000002';

select 'event-absence-cancellation-smoke: PASS' as result;
