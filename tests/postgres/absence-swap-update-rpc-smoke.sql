\set ON_ERROR_STOP on

-- Testa as RPCs e a revogação de privilégios diretos somente no PostgreSQL descartável.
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
   null,null,'Solicitação recusada.'),

  ('5a000000-0000-4000-8000-000000000006',
   '10000000-0000-4000-8000-000000000002',
   '20000000-0000-4000-8000-000000000001',
   '40000000-0000-4000-8000-000000000001',
   'swap','awaiting_substitute',
   '20000000-0000-4000-8000-000000000002',
   null,null,null),
  ('5a000000-0000-4000-8000-000000000008',
   '10000000-0000-4000-8000-000000000002',
   '20000000-0000-4000-8000-000000000001',
   '40000000-0000-4000-8000-000000000001',
   'absence','approved',null,
   null,null,'Ausência aprovada; deve permanecer ativa.'),
  ('5a000000-0000-4000-8000-000000000009',
   '10000000-0000-4000-8000-000000000002',
   '20000000-0000-4000-8000-000000000001',
   '40000000-0000-4000-8000-000000000001',
   'swap','approved','20000000-0000-4000-8000-000000000002',
   'accepted',now(),'Troca aprovada pela administração.'),
  ('5a000000-0000-4000-8000-000000000010',
   '10000000-0000-4000-8000-000000000002',
   '20000000-0000-4000-8000-000000000001',
   '40000000-0000-4000-8000-000000000001',
   'swap','rejected','20000000-0000-4000-8000-000000000002',
   'accepted',now(),'Troca recusada pela administração.');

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

-- RPCs devem rejeitar chamadas sem identidade autenticada.
select set_config('request.jwt.claim.sub','',true);
do $$
begin
  begin
    perform public.respond_to_absence_swap_request(
      '5a000000-0000-4000-8000-000000000006','accepted'
    );
    raise exception 'RPC de resposta aceitou usuário não autenticado.';
  exception when raise_exception then
    if sqlerrm <> 'É necessário estar autenticado.' then raise; end if;
  end;
  begin
    perform public.soft_delete_absence_swap_request(
      '5a000000-0000-4000-8000-000000000006'
    );
    raise exception 'RPC de exclusão aceitou usuário não autenticado.';
  exception when raise_exception then
    if sqlerrm <> 'É necessário estar autenticado.' then raise; end if;
  end;
end;
$$;
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000004',true);

-- Outro integrante não pode excluir solicitação alheia.
do $$
begin
  begin
    perform public.soft_delete_absence_swap_request(
      '5a000000-0000-4000-8000-000000000006'
    );
    raise exception 'Integrante alheio conseguiu excluir solicitação.';
  exception when raise_exception then
    if sqlerrm <> 'Você não tem permissão para excluir esta solicitação.' then raise; end if;
  end;
end;
$$;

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

-- O substituto também pode recusar; status e timestamp são definidos pela RPC.
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000003',true);
select public.respond_to_absence_swap_request(
  '5a000000-0000-4000-8000-000000000006','declined'
);

-- O solicitante pode retirar a própria solicitação não tratada.
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000002',true);
select public.soft_delete_absence_swap_request(
  '5a000000-0000-4000-8000-000000000002'
);

-- Responder não basta: o substituto não pode excluir antes da aprovação administrativa.
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000003',true);
do $$
begin
  begin
    perform public.soft_delete_absence_swap_request(
      '5a000000-0000-4000-8000-000000000003'
    );
    raise exception 'Substituto excluiu troca aceita antes da aprovação administrativa.';
  exception when raise_exception then
    if sqlerrm <> 'O substituto só pode excluir a solicitação depois da aprovação administrativa da troca.' then raise; end if;
  end;
  begin
    perform public.soft_delete_absence_swap_request(
      '5a000000-0000-4000-8000-000000000006'
    );
    raise exception 'Substituto excluiu troca recusada antes da decisão administrativa.';
  exception when raise_exception then
    if sqlerrm <> 'O substituto só pode excluir a solicitação depois da aprovação administrativa da troca.' then raise; end if;
  end;
end;
$$;

-- O administrador pode cancelar antes da tratativa sem preencher resposta ou registrar recusa.
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',true);
select public.soft_delete_absence_swap_request(
  '5a000000-0000-4000-8000-000000000006'
);

-- Após aprovação administrativa, o substituto pode excluir logicamente.
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000003',true);
select public.soft_delete_absence_swap_request(
  '5a000000-0000-4000-8000-000000000009'
);

-- O substituto não pode excluir uma troca recusada pela administração.
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000003',true);
do $$
begin
  begin
    perform public.soft_delete_absence_swap_request(
      '5a000000-0000-4000-8000-000000000010'
    );
    raise exception 'Substituto excluiu troca recusada pela administração.';
  exception when raise_exception then
    if sqlerrm <> 'O substituto só pode excluir a solicitação depois da aprovação administrativa da troca.' then raise; end if;
  end;
end;
$$;

-- O solicitante pode excluir uma troca já tratada, preservando o registro.
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000002',true);
select public.soft_delete_absence_swap_request(
  '5a000000-0000-4000-8000-000000000010'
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
      if sqlerrm <> 'O solicitante só pode retirar a própria solicitação antes da tratativa ou excluir uma troca já tratada.' then
        raise;
      end if;
  end;
end;
$$;

-- O administrador não pode ocultar uma ausência aprovada.
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',true);
do $$
begin
  begin
    perform public.soft_delete_absence_swap_request(
      '5a000000-0000-4000-8000-000000000008'
    );
    raise exception 'Administrador conseguiu excluir ausência aprovada.';
  exception when raise_exception then
    if sqlerrm <> 'O administrador só pode cancelar solicitações não tratadas ou excluir solicitações tratadas que não mantenham uma ausência aprovada ativa.' then raise; end if;
  end;
end;
$$;

-- Integrante não pode usar o fluxo administrativo para excluir solicitação tratada.
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000004',true);
do $$
begin
  begin
    perform public.soft_delete_absence_swap_request(
      '5a000000-0000-4000-8000-000000000005'
    );
    raise exception 'Integrante não administrador excluiu solicitação tratada.';
  exception when raise_exception then
    if sqlerrm <> 'Você não tem permissão para excluir esta solicitação.' then raise; end if;
  end;
end;
$$;

-- O administrador pode excluir uma solicitação tratada, sem ocultar ausência aprovada.
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',true);
select public.soft_delete_absence_swap_request(
  '5a000000-0000-4000-8000-000000000004'
);

-- Uma segunda exclusão da mesma solicitação deve ser rejeitada.
do $$
begin
  begin
    perform public.soft_delete_absence_swap_request(
      '5a000000-0000-4000-8000-000000000004'
    );
    raise exception 'RPC permitiu excluir novamente uma solicitação já excluída.';
  exception when raise_exception then
    if sqlerrm <> 'A solicitação não foi encontrada ou já foi excluída.' then raise; end if;
  end;
end;
$$;

reset role;

do $$
declare
  v_role text;
  v_privilege text;
begin
  foreach v_role in array array['anon','authenticated','service_role']
  loop
    foreach v_privilege in array array[
      'UPDATE','DELETE','TRUNCATE','REFERENCES','TRIGGER','MAINTAIN'
    ]
    loop
      if has_table_privilege(v_role,'public.absence_swap_requests',v_privilege) then
        raise exception '% ainda possui % direto em absence_swap_requests.',
          v_role, v_privilege;
      end if;
    end loop;
  end loop;
  if not has_table_privilege('authenticated','public.absence_swap_requests','INSERT') then
    raise exception 'INSERT de solicitações deixou de estar disponível.';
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
    where id='5a000000-0000-4000-8000-000000000006'
      and replacement_response='declined'
      and replacement_responded_at is not null
      and status='cancelled'
      and deleted_at is not null
      and deleted_by_role='admin'
  ) then
    raise exception 'A recusa do substituto ou o cancelamento administrativo não foi preservado corretamente.';
  end if;

  if not exists (
    select 1 from public.absence_swap_requests
    where id='5a000000-0000-4000-8000-000000000008'
      and status='approved'
      and deleted_at is null
  ) then
    raise exception 'A ausência aprovada foi alterada indevidamente.';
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
      and deleted_at is null
  ) then
    raise exception 'A solicitação aceita antes da decisão administrativa foi ocultada indevidamente.';
  end if;

  if not exists (
    select 1 from public.absence_swap_requests
    where id='5a000000-0000-4000-8000-000000000006'
      and status='cancelled'
      and deleted_at is not null
      and deleted_by_role='admin'
      and admin_response is null
  ) then
    raise exception 'O cancelamento administrativo antes da tratativa não foi preservado corretamente.';
  end if;

  if not exists (
    select 1 from public.absence_swap_requests
    where id='5a000000-0000-4000-8000-000000000009'
      and status='approved'
      and deleted_at is not null
      and deleted_by_role='replacement'
  ) then
    raise exception 'A exclusão lógica pelo substituto após aprovação não foi preservada corretamente.';
  end if;

  if not exists (
    select 1 from public.absence_swap_requests
    where id='5a000000-0000-4000-8000-000000000010'
      and status='rejected'
      and deleted_at is not null
      and deleted_by_role='creator'
  ) then
    raise exception 'A exclusão lógica pelo solicitante após tratativa não foi preservada corretamente.';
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

select 'RPCs de solicitações e revogação de privilégios diretos aprovadas no PostgreSQL descartável.' as result;
