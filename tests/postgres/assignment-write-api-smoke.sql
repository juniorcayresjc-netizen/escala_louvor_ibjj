\set ON_ERROR_STOP on

select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',false);

-- Apenas authenticated recebe EXECUTE; anon e PUBLIC não recebem.
do $$
begin
  if has_function_privilege('anon','public.admin_create_schedules_batch(uuid,jsonb)','EXECUTE') then
    raise exception 'anon recebeu EXECUTE indevido.';
  end if;
  if not has_function_privilege('authenticated','public.admin_create_schedules_batch(uuid,jsonb)','EXECUTE') then
    raise exception 'authenticated não recebeu EXECUTE.';
  end if;
end $$;

-- Admin pode criar e atualizar evento por uma única RPC.
select public.admin_upsert_event(
  '50000000-0000-4000-8000-000000000003',
  'Evento criado por RPC','Culto','2027-01-26','19:30','Salão','Criado no teste'
) as rpc_event_id \gset
select set_config('test.rpc_event_id', :'rpc_event_id', false);
select public.admin_upsert_event(
  :'rpc_event_id'::uuid,'Evento atualizado por RPC','Culto especial',
  '2027-01-27','20:00','Salão principal','Atualizado no teste'
);

do $block$
begin
  if (select count(*) from public.events where id=current_setting('test.rpc_event_id')::uuid)<>1 then
    raise exception 'A repetição da criação por UUID gerou evento duplicado.';
  end if;
  if not exists(select 1 from public.events
    where id=current_setting('test.rpc_event_id')::uuid
      and name='Evento atualizado por RPC'
      and event_date='2027-01-27') then
    raise exception 'A atualização de evento pela RPC não foi persistida.';
  end if;
end $block$;

-- Integrante A está fora do período aprovado e pode ser escalado no evento 2.
select public.admin_add_event_assignment(
  '40000000-0000-4000-8000-000000000002',
  '20000000-0000-4000-8000-000000000001',
  '30000000-0000-4000-8000-000000000001',null
) as assignment_id \gset
select set_config('test.assignment_id', :'assignment_id', false);

-- A mesma inclusão é idempotente e devolve o mesmo ID.
do $$
declare first_id uuid; second_id uuid;
begin
  first_id := public.admin_add_event_assignment(
    '40000000-0000-4000-8000-000000000002',
    '20000000-0000-4000-8000-000000000001',
    '30000000-0000-4000-8000-000000000001',null);
  second_id := public.admin_add_event_assignment(
    '40000000-0000-4000-8000-000000000002',
    '20000000-0000-4000-8000-000000000001',
    '30000000-0000-4000-8000-000000000001',null);
  if first_id<>second_id then raise exception 'A inclusão manual não foi idempotente.'; end if;
end $$;

-- A regra de uma função por integrante/evento é aplicada no banco.
do $$
declare blocked boolean := false;
begin
  begin
    perform public.admin_add_event_assignment(
      '40000000-0000-4000-8000-000000000002',
      '20000000-0000-4000-8000-000000000001',
      '30000000-0000-4000-8000-000000000002',null);
  exception when raise_exception then
    if sqlerrm like 'Um integrante não pode ocupar duas funções%' then blocked:=true;
    else raise; end if;
  end;
  if not blocked then raise exception 'Duas funções para o mesmo integrante foram aceitas.'; end if;
end $$;

-- A montagem manual inclui Jairo e Tiane juntos numa única operação.
select public.admin_add_event_assignment(
  '40000000-0000-4000-8000-000000000003',
  '20000000-0000-4000-8000-000000000005',
  '30000000-0000-4000-8000-000000000001',
  '30000000-0000-4000-8000-000000000002'
) as pair_assignment_id \gset
select set_config('test.pair_assignment_id', :'pair_assignment_id', false);

do $block$
begin
  if (select count(*) from public.assignments
      where event_id='40000000-0000-4000-8000-000000000003'
        and member_id in ('20000000-0000-4000-8000-000000000005',
                          '20000000-0000-4000-8000-000000000006'))<>2 then
    raise exception 'A inclusão manual não escalou Jairo e Tiane juntos.';
  end if;
end $block$;

-- Uma troca individual não pode separar o par sem ausência aprovada.
insert into public.absence_swap_requests(
  user_id,member_id,event_id,request_type,status,replacement_member_id,replacement_response
) values (
  '10000000-0000-4000-8000-000000000005',
  '20000000-0000-4000-8000-000000000005',
  '40000000-0000-4000-8000-000000000003',
  'swap','pending','20000000-0000-4000-8000-000000000003','accepted'
) returning id as pair_swap_id \gset
select set_config('test.pair_swap_id', :'pair_swap_id', false);

do $block$
declare blocked boolean:=false;
begin
  begin
    perform public.admin_review_member_request(
      current_setting('test.pair_swap_id')::uuid,'approved','Tentativa de separar o par');
  exception when raise_exception then
    if sqlerrm like 'Jairo e Tiane devem permanecer juntos%' then blocked:=true;
    else raise; end if;
  end;
  if not blocked then raise exception 'A troca individual do par foi aprovada sem ausência.'; end if;
  if (select status from public.absence_swap_requests
      where id=current_setting('test.pair_swap_id')::uuid)<>'pending' then
    raise exception 'A recusa da troca do par alterou o status do pedido.';
  end if;
end $block$;

-- Remover um dos dois remove o par inteiro enquanto ambos estão disponíveis.
select public.admin_remove_event_assignment(current_setting('test.pair_assignment_id')::uuid);
do $block$
begin
  if exists(select 1 from public.assignments
    where event_id='40000000-0000-4000-8000-000000000003'
      and member_id in ('20000000-0000-4000-8000-000000000005',
                        '20000000-0000-4000-8000-000000000006')) then
    raise exception 'A remoção manual deixou apenas um integrante do par.';
  end if;
end $block$;

-- Com ausência aprovada de Jairo, Tiane pode ser escalada sozinha.
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000005',false);
select public.create_absence_period_request('2027-01-10','2027-01-30','Teste de ausência aprovada') as jairo_absence_id \gset
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',false);
select public.review_absence_period_request(:'jairo_absence_id'::uuid,'approved','Aprovada para teste');

select public.admin_add_event_assignment(
  '40000000-0000-4000-8000-000000000003',
  '20000000-0000-4000-8000-000000000006',
  '30000000-0000-4000-8000-000000000002',
  null
) as tiane_assignment_id \gset
select set_config('test.tiane_assignment_id', :'tiane_assignment_id', false);

do $block$
begin
  if (select count(*) from public.assignments
      where event_id='40000000-0000-4000-8000-000000000003')<>1
     or not exists(select 1 from public.assignments
       where event_id='40000000-0000-4000-8000-000000000003'
         and member_id='20000000-0000-4000-8000-000000000006') then
    raise exception 'Tiane não foi escalada sozinha durante a ausência aprovada de Jairo.';
  end if;
end $block$;

-- Ao mover a escala para depois do fim da ausência, o par volta a ser obrigatório.
do $block$
declare blocked boolean:=false;
begin
  begin
    perform public.admin_upsert_event(
      '40000000-0000-4000-8000-000000000003',
      'Data após ausência','Culto','2027-02-01','19:00','Local teste',null);
  exception when raise_exception then
    if sqlerrm like 'Jairo e Tiane devem permanecer juntos%' then blocked:=true;
    else raise; end if;
  end;
  if not blocked then raise exception 'A escala permitiu manter apenas Tiane após o fim da ausência de Jairo.'; end if;
  if (select event_date from public.events
      where id='40000000-0000-4000-8000-000000000003')<>'2027-01-15' then
    raise exception 'A alteração de data conflitante não foi revertida.';
  end if;
end $block$;

-- A troca do integrante disponível é permitida enquanto o outro está ausente.
insert into public.absence_swap_requests(
  user_id,member_id,event_id,request_type,status,replacement_member_id,replacement_response
) values (
  '10000000-0000-4000-8000-000000000006',
  '20000000-0000-4000-8000-000000000006',
  '40000000-0000-4000-8000-000000000003',
  'swap','pending','20000000-0000-4000-8000-000000000003','accepted'
) returning id as tiane_swap_id \gset
select public.admin_review_member_request(:'tiane_swap_id'::uuid,'approved','Troca durante ausência aprovada');
select public.admin_remove_event_assignment(current_setting('test.tiane_assignment_id')::uuid);

-- Após o período aprovado, o par volta a ser obrigatório no lote.
do $block$
declare payload jsonb; result jsonb; blocked boolean:=false; event_id uuid;
begin
  payload:=jsonb_build_array(jsonb_build_object(
    'client_ref','pair-missing',
    'name','Lote sem par',
    'event_type','Culto',
    'event_date','2027-02-01',
    'event_time','19:00',
    'assignments',jsonb_build_array(
      jsonb_build_object('member_id','20000000-0000-4000-8000-000000000005','role_id','30000000-0000-4000-8000-000000000001'),
      jsonb_build_object('member_id','20000000-0000-4000-8000-000000000003','role_id','30000000-0000-4000-8000-000000000001')
    )
  ));
  begin
    result:=public.admin_create_schedules_batch('50000000-0000-4000-8000-000000000009',payload);
  exception when raise_exception then
    if sqlerrm like 'Jairo e Tiane devem estar escalados juntos%' then blocked:=true;
    else raise; end if;
  end;
  if not blocked then raise exception 'O lote permitiu escalar Jairo sem Tiane após o fim da ausência.'; end if;
  if exists(select 1 from public.events where name='Lote sem par') then
    raise exception 'O lote inválido não foi revertido.';
  end if;
end $block$;

-- A RPC de atualização também respeita o bloqueio de ausência aprovado.
do $$
declare blocked boolean := false;
begin
  begin
    perform public.admin_upsert_event(
      '40000000-0000-4000-8000-000000000002',
      'Data conflitante','Culto','2027-01-18','19:00','Salão',null);
  exception when raise_exception then
    if sqlerrm like 'A nova data conflita com uma ausência aprovada%' then blocked:=true;
    else raise; end if;
  end;
  if not blocked then raise exception 'A RPC permitiu mover evento para período de ausência.'; end if;
end $$;

-- Uma troca para integrante sem vínculo com a função falha sem transferir
-- a participação nem concluir o pedido.
insert into public.absence_swap_requests(
  user_id,member_id,event_id,request_type,status,replacement_member_id,replacement_response
) values (
  '10000000-0000-4000-8000-000000000002',
  '20000000-0000-4000-8000-000000000001',
  '40000000-0000-4000-8000-000000000002',
  'swap','pending','20000000-0000-4000-8000-000000000004','accepted'
) returning id as failed_swap_id \gset
select set_config('test.failed_swap_id', :'failed_swap_id', false);

do $$
declare blocked boolean := false;
begin
  begin
    perform public.admin_review_member_request(
      current_setting('test.failed_swap_id')::uuid,'approved','Tentativa com função incompatível');
  exception when raise_exception then
    if sqlerrm like 'O substituto não possui vínculo%' then blocked:=true;
    else raise; end if;
  end;
  if not blocked then raise exception 'A troca para substituto inelegível foi aceita.'; end if;
  if (select status from public.absence_swap_requests where id=current_setting('test.failed_swap_id')::uuid)<>'pending' then
    raise exception 'A falha de transferência alterou o status do pedido.';
  end if;
  if not exists(select 1 from public.assignments
    where event_id='40000000-0000-4000-8000-000000000002'
      and member_id='20000000-0000-4000-8000-000000000001') then
    raise exception 'A falha de transferência alterou a participação original.';
  end if;
end $$;

-- Troca válida transfere a função e conclui o pedido na mesma RPC.
insert into public.absence_swap_requests(
  user_id,member_id,event_id,request_type,status,replacement_member_id,replacement_response
) values (
  '10000000-0000-4000-8000-000000000002',
  '20000000-0000-4000-8000-000000000001',
  '40000000-0000-4000-8000-000000000002',
  'swap','pending','20000000-0000-4000-8000-000000000002','accepted'
) returning id as valid_swap_id \gset
select set_config('test.valid_swap_id', :'valid_swap_id', false);

select public.admin_review_member_request(
  :'valid_swap_id'::uuid,'approved','Troca aprovada pelo teste'
);

do $$
begin
  if (select status from public.absence_swap_requests where id=current_setting('test.valid_swap_id')::uuid)<>'approved' then
    raise exception 'O pedido de troca não foi concluído.';
  end if;
  if not exists(select 1 from public.assignments
    where event_id='40000000-0000-4000-8000-000000000002'
      and member_id='20000000-0000-4000-8000-000000000002'
      and role_id='30000000-0000-4000-8000-000000000001') then
    raise exception 'A participação não foi transferida para o substituto.';
  end if;
end $$;

-- Remoção manual usa a RPC central.
select public.admin_remove_event_assignment(:'assignment_id'::uuid);
do $$
begin
  if exists(select 1 from public.assignments where id=current_setting('test.assignment_id')::uuid) then
    raise exception 'A participação não foi removida pela RPC.';
  end if;
end $$;

-- Lote cria eventos e participações atomicamente e repete sem duplicar.
do $$
declare payload jsonb; first_result jsonb; second_result jsonb; created_event_id uuid;
begin
  payload := jsonb_build_array(jsonb_build_object(
    'client_ref','preview-01',
    'name','Lote idempotente',
    'event_type','Culto',
    'event_date','2027-01-28',
    'event_time','19:00',
    'location','Salão',
    'notes','Teste de lote',
    'assignments',jsonb_build_array(
      jsonb_build_object(
        'member_id','20000000-0000-4000-8000-000000000003',
        'role_id','30000000-0000-4000-8000-000000000001'),
      jsonb_build_object(
        'member_id','20000000-0000-4000-8000-000000000006',
        'role_id','30000000-0000-4000-8000-000000000002'))
  ));
  first_result := public.admin_create_schedules_batch(
    '50000000-0000-4000-8000-000000000001',payload);
  second_result := public.admin_create_schedules_batch(
    '50000000-0000-4000-8000-000000000001',payload);
  if first_result<>second_result then raise exception 'Repetição do lote retornou resultado diferente.'; end if;
  created_event_id := (first_result->0->>'event_id')::uuid;
  if (select count(*) from public.events where id=created_event_id)<>1 then
    raise exception 'O evento do lote não foi criado exatamente uma vez.';
  end if;
  if (select count(*) from public.assignments where event_id=created_event_id
      and member_id='20000000-0000-4000-8000-000000000003')<>1 then
    raise exception 'A participação do lote não foi criada exatamente uma vez.';
  end if;
  begin
    perform public.admin_create_schedules_batch(
      '50000000-0000-4000-8000-000000000001',
      jsonb_set(payload,'{0,name}','"Outro nome"'));
    raise exception 'A mesma chave foi aceita com conteúdo diferente.';
  exception when raise_exception then
    if sqlerrm not like 'A chave de operação já foi usada%' then raise; end if;
  end;
end $$;

-- Sem ausência ativa, o lote válido precisa incluir os dois integrantes.
do $block$
declare payload jsonb; result jsonb; created_event_id uuid;
begin
  payload:=jsonb_build_array(jsonb_build_object(
    'client_ref','pair-complete',
    'name','Lote com par completo',
    'event_type','Culto',
    'event_date','2027-02-02',
    'event_time','19:00',
    'assignments',jsonb_build_array(
      jsonb_build_object('member_id','20000000-0000-4000-8000-000000000005','role_id','30000000-0000-4000-8000-000000000001'),
      jsonb_build_object('member_id','20000000-0000-4000-8000-000000000006','role_id','30000000-0000-4000-8000-000000000002'),
      jsonb_build_object('member_id','20000000-0000-4000-8000-000000000003','role_id','30000000-0000-4000-8000-000000000001')
    )
  ));
  result:=public.admin_create_schedules_batch('50000000-0000-4000-8000-000000000010',payload);
  created_event_id:=(result->0->>'event_id')::uuid;
  if (select count(*) from public.assignments
      where event_id=created_event_id
        and member_id in ('20000000-0000-4000-8000-000000000005',
                          '20000000-0000-4000-8000-000000000006'))<>2 then
    raise exception 'O lote válido não preservou Jairo e Tiane juntos.';
  end if;
end $block$;

-- Falha em uma participação desfaz o evento e o registro de idempotência.
do $$
declare payload jsonb; before_count integer; blocked boolean:=false;
begin
  select count(*) into before_count from public.events;
  payload := jsonb_build_array(jsonb_build_object(
    'client_ref','preview-rollback',
    'name','Lote que deve reverter',
    'event_type','Culto',
    'event_date','2027-01-15',
    'event_time','19:00',
    'assignments',jsonb_build_array(jsonb_build_object(
      'member_id','20000000-0000-4000-8000-000000000001',
      'role_id','30000000-0000-4000-8000-000000000001'))
  ));
  begin
    perform public.admin_create_schedules_batch(
      '50000000-0000-4000-8000-000000000002',payload);
  exception when raise_exception then
    if sqlerrm like 'Um integrante do lote possui ausência aprovada%' then blocked:=true;
    else raise; end if;
  end;
  if not blocked then raise exception 'Lote com integrante ausente foi aceito.'; end if;
  if (select count(*) from public.events)<>before_count then
    raise exception 'O evento do lote inválido não foi revertido.';
  end if;
  if exists(select 1 from public.assignment_write_operations
    where operation_id='50000000-0000-4000-8000-000000000002') then
    raise exception 'A chave de idempotência do lote inválido não foi revertida.';
  end if;
end $$;

-- Exclusão central preserva snapshots dos pedidos e remove participações.
do $$
declare batch_event_id uuid;
begin
  select (result->0->>'event_id')::uuid into batch_event_id
  from public.assignment_write_operations
  where operation_id='50000000-0000-4000-8000-000000000001';

  insert into public.absence_swap_requests(
    user_id,member_id,event_id,request_type,status
  ) values (
    '10000000-0000-4000-8000-000000000004',
    '20000000-0000-4000-8000-000000000003',
    batch_event_id,'absence','pending'
  );

  if not public.admin_delete_event(batch_event_id) then
    raise exception 'A RPC de exclusão não encontrou o evento.';
  end if;

  if exists(select 1 from public.events where id=batch_event_id) then
    raise exception 'O evento não foi excluído.';
  end if;
  if exists(select 1 from public.assignments where event_id=batch_event_id) then
    raise exception 'As participações do evento não foram removidas.';
  end if;
  if not exists(select 1 from public.absence_swap_requests
    where event_snapshot_name='Lote idempotente'
      and event_snapshot_date='2027-01-28'
      and event_id is null and status='cancelled') then
    raise exception 'O histórico da solicitação não foi preservado na exclusão.';
  end if;
end $$;

-- Usuário integrante não pode executar funções administrativas.
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000002',false);
do $$
declare blocked boolean:=false;
begin
  begin
    perform public.admin_upsert_event(
      null,'Acesso indevido','Culto','2027-02-01','19:00',null,null);
  exception when raise_exception then
    if sqlerrm like 'Somente um administrador%' then blocked:=true;
    else raise; end if;
  end;
  if not blocked then raise exception 'Integrante executou RPC administrativa.'; end if;
end $$;

select 'assignment-write-api-smoke: PASS' as result;
