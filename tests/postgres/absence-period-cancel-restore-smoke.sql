\set ON_ERROR_STOP on

-- Restauração bem-sucedida: preserva IDs, datas de criação e snapshots históricos.
insert into public.events(id,name,event_type,event_date,event_time,location,notes) values
('40000000-0000-4000-8000-000000000005','Evento para restaurar','Culto','2099-04-15','19:00','Local teste',null),
('40000000-0000-4000-8000-000000000006','Evento para falha atômica A','Culto','2099-05-15','19:00','Local teste',null),
('40000000-0000-4000-8000-000000000007','Evento para falha atômica B','Culto','2099-05-17','19:00','Local teste',null);

select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000002',false);
select public.create_absence_period_request(
  '2099-04-10','2099-04-20','Teste de restauração atômica'
) as restore_request_id \gset
select set_config('test.restore_request_id', :'restore_request_id', false);

insert into public.assignments(event_id,member_id,role_id)
values (
  '40000000-0000-4000-8000-000000000005',
  '20000000-0000-4000-8000-000000000001',
  '30000000-0000-4000-8000-000000000001'
);

select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',false);
select public.review_absence_period_request(
  current_setting('test.restore_request_id')::uuid,
  'approved',
  'Aprovada para teste de restauração'
);

update public.members set name='Membro A renomeado'
where id='20000000-0000-4000-8000-000000000001';
update public.roles set name='Guitarra renomeada'
where id='30000000-0000-4000-8000-000000000001';

select public.cancel_approved_absence_period_and_restore(
  current_setting('test.restore_request_id')::uuid,
  'Teste de cancelamento e restauração'
);

do $$
declare
  v_request_id uuid := current_setting('test.restore_request_id')::uuid;
begin
  if not exists (
    select 1
    from public.absence_period_requests apr
    where apr.id=v_request_id
      and apr.status='cancelled'
      and apr.cancelled_at is not null
      and apr.cancelled_by='10000000-0000-4000-8000-000000000001'
      and apr.cancellation_reason='Teste de cancelamento e restauração'
  ) then
    raise exception 'O cancelamento não preservou o estado e a auditoria esperados.';
  end if;

  if not exists (
    select 1
    from public.assignments a
    join public.absence_period_assignment_archive ar
      on ar.original_assignment_id=a.id
     and ar.absence_request_id=v_request_id
    where a.event_id='40000000-0000-4000-8000-000000000005'
      and a.member_id='20000000-0000-4000-8000-000000000001'
      and a.role_id='30000000-0000-4000-8000-000000000001'
      and a.member_name_snapshot='Membro A'
      and a.role_name_snapshot='Guitarra'
      and a.created_at=ar.original_created_at
  ) then
    raise exception 'A participação restaurada não preservou ID, created_at ou snapshots originais.';
  end if;

  if (select count(*) from public.absence_period_assignment_archive
      where absence_request_id=v_request_id) <> 1 then
    raise exception 'O arquivo histórico foi removido ou alterado durante a restauração.';
  end if;
end;
$$;

-- Reverte os nomes da fixture sem alterar os snapshots já restaurados.
update public.members set name='Membro A'
where id='20000000-0000-4000-8000-000000000001';
update public.roles set name='Guitarra'
where id='30000000-0000-4000-8000-000000000001';

-- Falha atômica: dois vínculos arquivados, mas um evento deixa de existir.
-- Nenhuma participação deve ser restaurada e o pedido deve continuar aprovado.
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000003',false);
select public.create_absence_period_request(
  '2099-05-10','2099-05-20','Teste de rollback integral'
) as rollback_request_id \gset
select set_config('test.rollback_request_id', :'rollback_request_id', false);

insert into public.assignments(event_id,member_id,role_id) values
('40000000-0000-4000-8000-000000000006','20000000-0000-4000-8000-000000000002','30000000-0000-4000-8000-000000000001'),
('40000000-0000-4000-8000-000000000007','20000000-0000-4000-8000-000000000002','30000000-0000-4000-8000-000000000001');

select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',false);
select public.review_absence_period_request(
  current_setting('test.rollback_request_id')::uuid,
  'approved',
  'Aprovada para teste de rollback'
);

delete from public.events
where id='40000000-0000-4000-8000-000000000006';

do $$
declare
  v_failed boolean := false;
  v_request_id uuid := current_setting('test.rollback_request_id')::uuid;
  v_message text;
begin
  begin
    perform public.cancel_approved_absence_period_and_restore(
      v_request_id,
      'Deve falhar por evento excluído'
    );
  exception when others then
    v_failed := true;
    get stacked diagnostics v_message = message_text;
  end;

  if not v_failed or v_message not like 'Restauração cancelada:%evento, integrante, função ou data incompatível%' then
    raise exception 'A restauração não falhou pelo evento ausente como esperado. Mensagem: %', coalesce(v_message,'sem erro');
  end if;

  if not exists (
    select 1 from public.absence_period_requests
    where id=v_request_id and status='approved' and cancelled_at is null
  ) then
    raise exception 'O pedido foi parcialmente cancelado apesar da falha; rollback integral não ocorreu.';
  end if;

  if exists (
    select 1 from public.assignments
    where event_id='40000000-0000-4000-8000-000000000007'
      and member_id='20000000-0000-4000-8000-000000000002'
  ) then
    raise exception 'Uma participação foi restaurada parcialmente apesar da falha.';
  end if;

  if (select count(*) from public.absence_period_assignment_archive
      where absence_request_id=v_request_id) <> 2 then
    raise exception 'O histórico arquivado não foi preservado após o rollback.';
  end if;
end;
$$;

select 'absence-period-cancel-restore-smoke: PASS' as result;
