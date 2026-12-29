\set ON_ERROR_STOP on

-- Fixture adicional isolada para testar admin_delete_member.
insert into auth.users(id) values
('10000000-0000-4000-8000-000000000007'),
('10000000-0000-4000-8000-000000000008'),
('10000000-0000-4000-8000-000000000009'),
('10000000-0000-4000-8000-000000000010'),
('10000000-0000-4000-8000-000000000011'),
('10000000-0000-4000-8000-000000000012'),
('10000000-0000-4000-8000-000000000013'),
('10000000-0000-4000-8000-000000000014'),
('10000000-0000-4000-8000-000000000015');

insert into auth.users(id) values
('10000000-0000-4000-8000-000000000007'),
('10000000-0000-4000-8000-000000000008'),
('10000000-0000-4000-8000-000000000009'),
('10000000-0000-4000-8000-000000000010');

insert into public.members(id,name) values
('20000000-0000-4000-8000-000000000007','Teste exclusão assignment'),
('20000000-0000-4000-8000-000000000008','Teste exclusão profile'),
('20000000-0000-4000-8000-000000000009','Teste exclusão ausência'),
('20000000-0000-4000-8000-000000000010','Teste exclusão arquivo'),
('20000000-0000-4000-8000-000000000011','Teste exclusão troca'),
('20000000-0000-4000-8000-000000000012','Teste exclusão livre'),
('20000000-0000-4000-8000-000000000013','Teste autorização integrante'),
('20000000-0000-4000-8000-000000000014','Teste corrida assignment'),
('20000000-0000-4000-8000-000000000015','Teste corrida delete'),
('20000000-0000-4000-8000-000000000016','Teste corrida revogação admin'),
('20000000-0000-4000-8000-000000000017','Teste corrida exclusão autorizada'),
('20000000-0000-4000-8000-000000000018','Corrida FK member_roles'),
('20000000-0000-4000-8000-000000000019','Corrida FK user_profiles'),
('20000000-0000-4000-8000-000000000020','Corrida FK absence period'),
('20000000-0000-4000-8000-000000000021','Corrida FK swap member'),
('20000000-0000-4000-8000-000000000022','Corrida FK swap replacement');

insert into public.user_profiles(id,member_id,access_role) values
('10000000-0000-4000-8000-000000000008','20000000-0000-4000-8000-000000000008','member'),
('10000000-0000-4000-8000-000000000009','20000000-0000-4000-8000-000000000009','member'),
('10000000-0000-4000-8000-000000000013','20000000-0000-4000-8000-000000000013','member');

insert into public.member_roles(member_id,role_id) values
('20000000-0000-4000-8000-000000000007','30000000-0000-4000-8000-000000000001'),
('20000000-0000-4000-8000-000000000014','30000000-0000-4000-8000-000000000001'),
('20000000-0000-4000-8000-000000000015','30000000-0000-4000-8000-000000000001');

insert into public.assignments(event_id,member_id,role_id) values
('40000000-0000-4000-8000-000000000001',
 '20000000-0000-4000-8000-000000000007',
 '30000000-0000-4000-8000-000000000001');

insert into public.absence_period_requests(user_id,member_id,start_date,end_date,reason)
values ('10000000-0000-4000-8000-000000000009',
        '20000000-0000-4000-8000-000000000009',
        '2027-02-01','2027-02-05','Teste de bloqueio');

insert into public.absence_period_requests(id,user_id,member_id,start_date,end_date,reason,status)
values ('60000000-0000-4000-8000-000000000001',
        '10000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000010',
        '2027-02-01','2027-02-05','Snapshot de teste','approved');

insert into public.absence_period_assignment_archive(
  absence_request_id,original_assignment_id,event_id,event_name,event_type,
  event_date,event_time,event_location,member_id,member_name,role_id,role_name
) values (
  '60000000-0000-4000-8000-000000000001',
  '70000000-0000-4000-8000-000000000001',
  '40000000-0000-4000-8000-000000000001',
  'Evento arquivado','Culto','2027-01-15','19:00','Local teste',
  '20000000-0000-4000-8000-000000000010',
  'Teste exclusão arquivo',
  '30000000-0000-4000-8000-000000000001','Guitarra'
);

insert into public.absence_swap_requests(
  user_id,member_id,event_id,request_type,status,replacement_member_id
) values (
  '10000000-0000-4000-8000-000000000001',
  '20000000-0000-4000-8000-000000000011',
  '40000000-0000-4000-8000-000000000001',
  'swap','pending','20000000-0000-4000-8000-000000000002'
);

select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',false);

-- ACL: somente authenticated recebe EXECUTE; a função valida admin internamente.
do $$
begin
  if has_function_privilege('anon','public.admin_delete_member(uuid)','EXECUTE') then
    raise exception 'anon recebeu EXECUTE indevido em admin_delete_member.';
  end if;
  if not has_function_privilege('authenticated','public.admin_delete_member(uuid)','EXECUTE') then
    raise exception 'authenticated não recebeu EXECUTE em admin_delete_member.';
  end if;
  if has_function_privilege('service_role','public.admin_delete_member(uuid)','EXECUTE') then
    raise exception 'service_role recebeu EXECUTE desnecessário em admin_delete_member.';
  end if;
  if (select pg_get_userbyid(proowner) from pg_proc
      where oid='public.admin_delete_member(uuid)'::regprocedure) <> 'postgres' then
    raise exception 'admin_delete_member não pertence explicitamente a postgres.';
  end if;
end $$;

-- Cada uma das cinco categorias de referência bloqueia a exclusão isoladamente.
do $$
declare blocked boolean:=false;
begin
  begin perform public.admin_delete_member('20000000-0000-4000-8000-000000000007');
  exception when raise_exception then
    if sqlerrm like 'Exclusão bloqueada:%' then blocked:=true; else raise; end if;
  end;
  if not blocked or not exists(select 1 from public.members where id='20000000-0000-4000-8000-000000000007') then
    raise exception 'A exclusão com assignment não foi bloqueada com preservação.';
  end if;
end $$;

do $$
declare blocked boolean:=false;
begin
  begin perform public.admin_delete_member('20000000-0000-4000-8000-000000000008');
  exception when raise_exception then
    if sqlerrm like 'Exclusão bloqueada:%' then blocked:=true; else raise; end if;
  end;
  if not blocked or not exists(select 1 from public.members where id='20000000-0000-4000-8000-000000000008') then
    raise exception 'A exclusão com perfil vinculado não foi bloqueada com preservação.';
  end if;
end $$;

do $$
declare blocked boolean:=false;
begin
  begin perform public.admin_delete_member('20000000-0000-4000-8000-000000000009');
  exception when raise_exception then
    if sqlerrm like 'Exclusão bloqueada:%' then blocked:=true; else raise; end if;
  end;
  if not blocked or not exists(select 1 from public.members where id='20000000-0000-4000-8000-000000000009') then
    raise exception 'A exclusão com pedido de ausência não foi bloqueada com preservação.';
  end if;
end $$;

do $$
declare blocked boolean:=false;
begin
  begin perform public.admin_delete_member('20000000-0000-4000-8000-000000000010');
  exception when raise_exception then
    if sqlerrm like 'Exclusão bloqueada:%' then blocked:=true; else raise; end if;
  end;
  if not blocked or not exists(select 1 from public.members where id='20000000-0000-4000-8000-000000000010') then
    raise exception 'A exclusão com snapshot arquivado não foi bloqueada com preservação.';
  end if;
end $$;

do $$
declare blocked boolean:=false;
begin
  begin perform public.admin_delete_member('20000000-0000-4000-8000-000000000011');
  exception when raise_exception then
    if sqlerrm like 'Exclusão bloqueada:%' then blocked:=true; else raise; end if;
  end;
  if not blocked or not exists(select 1 from public.members where id='20000000-0000-4000-8000-000000000011') then
    raise exception 'A exclusão com solicitação de troca não foi bloqueada com preservação.';
  end if;
end $$;

-- UUID inexistente retorna false; integrante sem referências pode ser excluído.
do $$
begin
  if public.admin_delete_member('20000000-0000-4000-8000-000000000099') is distinct from false then
    raise exception 'UUID inexistente não retornou false.';
  end if;
  if public.admin_delete_member('20000000-0000-4000-8000-000000000012') is distinct from true then
    raise exception 'Integrante sem referências não foi excluído.';
  end if;
  if exists(select 1 from public.members where id='20000000-0000-4000-8000-000000000012') then
    raise exception 'Integrante elegível permaneceu no cadastro.';
  end if;
end $$;

-- Perfil member não pode executar a função administrativa.
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000013',false);
do $$
declare blocked boolean:=false;
begin
  begin perform public.admin_delete_member('20000000-0000-4000-8000-000000000013');
  exception when raise_exception then
    if sqlerrm like 'Somente um administrador%' then blocked:=true; else raise; end if;
  end;
  if not blocked or not exists(select 1 from public.members where id='20000000-0000-4000-8000-000000000013') then
    raise exception 'Perfil member conseguiu excluir integrante ou perdeu seu cadastro.';
  end if;
end $$;

select 'admin-delete-member-smoke: PASS' as result;
