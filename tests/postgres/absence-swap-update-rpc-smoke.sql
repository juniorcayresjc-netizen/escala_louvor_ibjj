\set ON_ERROR_STOP on

-- Testa as RPCs e a revogação de UPDATE somente no PostgreSQL descartável.
begin;

insert into public.absence_swap_requests
  (id,user_id,member_id,event_id,request_type,status,replacement_member_id,
   replacement_response,replacement_responded_at,admin_response)
values
  ('5a000000-0000-4000-8000-000000000001',
   '10000000-0000-4000-8000-000000000002',
   '20000000-0000-4000-8000-000000000001',
   '40000000-0000-4000-8000-000000000001',
   'swap','awaiting_substitute',
   '20000000-0000-4000-8000-000000000002',
   null,null,null),
  ('5a000000-0000-4000-8000-000000000002',
   '10000000-0000-4000-8000-000000000002',
   '20000000-0000-4000-8000-000000000001',
   '40000000-0000-4000-8000-000000000001',
   'absence','pending',null,
   null,null,null),
  ('5a000000-0000-4000-8000-000000000003',
   '10000000-0000-4000-8000-000000000002',
   '20000000-0000-4000-8000-000000000001',
   '40000000-0000-4000-8000-000000000001',
   'swap','pending',
   '20000000-0000-4000-8000-000000000002',
   'accepted',now(),'Solicitação analisada.'),
  ('5a000000-0000-4000-8000-000000000004',
   '10000000-0000-4000-8000-000000000002',
   '20000000-0000-4000-8000-000000000001',
   '40000000-0000-4000-8000-000000000001',
   'absence','rejected',null,
   null,null,'Solicitação recusada.'),
  ('5a000000-0000-4000-8000-000000000005',
   '10000000-0000-4000-8000-000000000002',
   '20000000-0000-4000-8000-000000000001',
   '40000000-0000-4000-8000-000000000001',
   'absence','rejected',null,
   null,null,'Solicitação recusada.');

-- A role authenticated não pode mais executar UPDATE direto.
set local role authenticated;
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000002',true);

do $$
begin
  begin
    update public.absence_swap_requests
    set status='approved'
    where id='5a000000-0000-4000-8000-000000000001';
    raise exception 'UPDATE direto inesperadamente permitido.';
  exception
    when insufficient_privilege then
      null;
  end;
end;
$$;

-- UPDATE, DELETE e TRUNCATE devem falhar para authenticated e anon.
do $$
begin
  begin
    delete from public.absence_swap_requests
    where id='5a000000-0000-4000-8000-000000000001';
    raise exception 'DELETE direto inesperadamente permitido para authenticated.';
  exception when insufficient_privilege then null;
  end;
  begin
    truncate table public.absence_swap_requests;
    raise exception 'TRUNCATE inesperadamente permitido para authenticated.';
  exception when insufficient_privilege then null;
  end;
end;
$$;

reset role;
set local role anon;
do $$
begin
  begin
    delete from public.absence_swap_requests;
    raise exception 'DELETE direto inesperadamente permitido para anon.';
  exception when insufficient_privilege then null;
  end;
  begin
    truncate table public.absence_swap_requests;
    raise exception 'TRUNCATE inesperadamente permitido para anon.';
  exception when insufficient_privilege then null;
  end;
end;
$$;
reset role;
set local role authenticated;
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000002',true);

-- Um integrante que não é o substituto não pode responder.
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000004',true);
do $$
begin
  begin
    perform public.respond_to_absence_swap_request(
      '5a000000-0000-4000-8000-000000000001','accepted'
    );
    raise exception 'Integrante não autorizado conseguiu responder.';
  exception
    when raise_exception then
      if sqlerrm <> 'A solicitação não está aguardando sua resposta ou não pertence a este integrante.' then
        raise;
      end if;
  end;
end;
$$;

-- O substituto vinculado pode aceitar; a RPC define status e timestamps.
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000003',true);
select public.respond_to_absence_swap_request(
  '5a000000-0000-4000-8000-000000000001','accepted'
);

-- O solicitante pode retirar a própria solicitação não tratada.
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000002',true);
select public.soft_delete_absence_swap_request(
  '5a000000-0000-4000-8000-000000000002'
);

-- O substituto pode excluir logicamente após registrar a resposta.
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000003',true);
select public.soft_delete_absence_swap_request(
  '5a000000-0000-4000-8000-000000000003'
);

-- O solicitante não pode excluir uma solicitação já tratada.
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000002',true);
do $$
begin
  begin
    perform public.soft_delete_absence_swap_request(
      '5a000000-0000-4000-8000-000000000005'
    );
    raise exception 'Solicitante conseguiu excluir solicitação tratada.';
  exception
    when raise_exception then
      if sqlerrm <> 'O solicitante só pode retirar a própria solicitação enquanto ela não foi tratada.' then
        raise;
      end if;
  end;
end;
$$;

-- O administrador pode excluir uma solicitação tratada, sem ocultar ausência aprovada.
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',true);
select public.soft_delete_absence_swap_request(
  '5a000000-0000-4000-8000-000000000004'
);

reset role;

do $$
begin
  if has_table_privilege('authenticated','public.absence_swap_requests','UPDATE')
     or has_table_privilege('authenticated','public.absence_swap_requests','DELETE')
     or has_table_privilege('authenticated','public.absence_swap_requests','TRUNCATE') then
    raise exception 'authenticated ainda possui UPDATE/DELETE/TRUNCATE direto.';
  end if;
  if has_table_privilege('anon','public.absence_swap_requests','UPDATE')
     or has_table_privilege('anon','public.absence_swap_requests','DELETE')
     or has_table_privilege('anon','public.absence_swap_requests','TRUNCATE') then
    raise exception 'anon ainda possui UPDATE/DELETE/TRUNCATE direto.';
  end if;
  if not has_table_privilege('authenticated','public.absence_swap_requests','INSERT') then
    raise exception 'INSERT de solicitações deixou de estar disponível.';
  end if;
  if has_table_privilege('service_role','public.absence_swap_requests','TRUNCATE') then
    raise exception 'service_role ainda possui TRUNCATE direto.';
  end if;
  if not has_table_privilege('authenticated','public.absence_swap_requests','SELECT') then
    raise exception 'SELECT de solicitações deixou de estar disponível.';
  end if;
  if has_function_privilege('anon','public.respond_to_absence_swap_request(uuid,text)','EXECUTE')
     or has_function_privilege('anon','public.soft_delete_absence_swap_request(uuid)','EXECUTE') then
    raise exception 'anon recebeu EXECUTE em uma RPC protegida.';
  end if;

  if not exists (
    select 1 from public.absence_swap_requests
    where id='5a000000-0000-4000-8000-000000000001'
      and status='pending'
      and replacement_response='accepted'
      and replacement_responded_at is not null
      and deleted_at is null
  ) then
    raise exception 'A resposta aceita do substituto não foi registrada corretamente.';
  end if;

  if not exists (
    select 1 from public.absence_swap_requests
    where id='5a000000-0000-4000-8000-000000000002'
      and status='cancelled'
      and deleted_at is not null
      and deleted_by_role='creator'
  ) then
    raise exception 'A retirada pelo solicitante não foi preservada corretamente.';
  end if;

  if not exists (
    select 1 from public.absence_swap_requests
    where id='5a000000-0000-4000-8000-000000000003'
      and status='pending'
      and deleted_at is not null
      and deleted_by_role='replacement'
  ) then
    raise exception 'A exclusão lógica pelo substituto não foi preservada corretamente.';
  end if;

  if not exists (
    select 1 from public.absence_swap_requests
    where id='5a000000-0000-4000-8000-000000000004'
      and status='rejected'
      and deleted_at is not null
      and deleted_by_role='admin'
  ) then
    raise exception 'A exclusão lógica administrativa não foi preservada corretamente.';
  end if;
end;
$$;

rollback;

select 'RPCs de solicitações e revogação de UPDATE aprovadas no PostgreSQL descartável.' as result;
