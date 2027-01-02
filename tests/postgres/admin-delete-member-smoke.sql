\set ON_ERROR_STOP on

-- A migration de exclusão lógica deve preservar registros relacionados.
insert into auth.users(id) values
('10000000-0000-4000-8000-000000000007'),
('10000000-0000-4000-8000-000000000008')
on conflict (id) do nothing;

insert into public.members(id,name,status) values
('20000000-0000-4000-8000-000000000007','Teste soft delete com escala','Ativo'),
('20000000-0000-4000-8000-000000000008','Teste soft delete com conta','Ativo')
on conflict (id) do nothing;

insert into public.user_profiles(id,member_id,access_role)
values ('10000000-0000-4000-8000-000000000008',
        '20000000-0000-4000-8000-000000000008','member')
on conflict (id) do nothing;

insert into public.members(id,name,status) values
('20000000-0000-4000-8000-000000000014','Teste corrida gravação','Ativo'),
('20000000-0000-4000-8000-000000000015','Teste corrida exclusão','Ativo')
on conflict (id) do nothing;

insert into public.member_roles(member_id,role_id) values
('20000000-0000-4000-8000-000000000014','30000000-0000-4000-8000-000000000001'),
('20000000-0000-4000-8000-000000000015','30000000-0000-4000-8000-000000000001')
on conflict do nothing;

insert into public.member_roles(member_id,role_id)
values ('20000000-0000-4000-8000-000000000007',
        '30000000-0000-4000-8000-000000000001')
on conflict do nothing;

insert into public.assignments(event_id,member_id,role_id)
values ('40000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000007',
        '30000000-0000-4000-8000-000000000001')
on conflict do nothing;

select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',false);

-- Somente authenticated recebe EXECUTE; a função valida admin internamente.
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

do $$
begin
  if has_table_privilege('anon','public.members','DELETE')
     or has_table_privilege('authenticated','public.members','DELETE')
     or has_table_privilege('service_role','public.members','DELETE') then
    raise exception 'Uma role de API ainda pode executar DELETE físico em members.';
  end if;
end $$;

-- Exclui logicamente mesmo quando existem escalas, vínculos e conta de acesso.
do $$
begin
  if public.admin_delete_member('20000000-0000-4000-8000-000000000007') is distinct from true then
    raise exception 'O integrante com histórico não foi marcado como excluído.';
  end if;
  if not exists(select 1 from public.members
      where id='20000000-0000-4000-8000-000000000007'
        and deleted_at is not null
        and deleted_by='10000000-0000-4000-8000-000000000001') then
    raise exception 'O cadastro não preservou deleted_at/deleted_by.';
  end if;
  if not exists(select 1 from public.assignments
      where member_id='20000000-0000-4000-8000-000000000007') then
    raise exception 'A escala histórica foi removida.';
  end if;
  if not exists(select 1 from public.member_roles
      where member_id='20000000-0000-4000-8000-000000000007') then
    raise exception 'O vínculo de função foi removido.';
  end if;
end $$;

do $$
begin
  if public.admin_delete_member('20000000-0000-4000-8000-000000000008') is distinct from true then
    raise exception 'O integrante com conta vinculada não foi marcado como excluído.';
  end if;
  if not exists(select 1 from public.user_profiles
      where id='10000000-0000-4000-8000-000000000008'
        and member_id='20000000-0000-4000-8000-000000000008') then
    raise exception 'A conta de acesso ou seu vínculo foi removido.';
  end if;
end $$;

-- Repetição e UUID inexistente não alteram dados.
do $$
begin
  if public.admin_delete_member('20000000-0000-4000-8000-000000000007') is distinct from false then
    raise exception 'A segunda exclusão deveria retornar false.';
  end if;
  if public.admin_delete_member('20000000-0000-4000-8000-000000000099') is distinct from false then
    raise exception 'UUID inexistente deveria retornar false.';
  end if;
end $$;

-- Edição administrativa não pode ressuscitar o cadastro excluído.
do $$
declare blocked boolean:=false;
begin
  begin
    perform public.admin_save_member(
      '20000000-0000-4000-8000-000000000007',
      'Nome que não deve persistir','11999990000','Ativo','',
      array['30000000-0000-4000-8000-000000000001'::uuid]
    );
  exception when raise_exception then
    if sqlerrm like 'O integrante não existe ou foi excluído%' then blocked:=true; else raise; end if;
  end;
  if not blocked then raise exception 'A edição conseguiu ressuscitar um integrante excluído.'; end if;
end $$;

-- Referências novas a integrante excluído são rejeitadas.
do $$
declare blocked boolean:=false;
begin
  begin
    insert into public.assignments(event_id,member_id,role_id)
    values ('40000000-0000-4000-8000-000000000001',
            '20000000-0000-4000-8000-000000000007',
            '30000000-0000-4000-8000-000000000001');
  exception when raise_exception then
    if sqlerrm like 'Este integrante foi excluído%' then blocked:=true; else raise; end if;
  end;
  if not blocked then raise exception 'Nova escala para integrante excluído foi aceita.'; end if;
end $$;

-- Perfil member não pode chamar a operação administrativa.
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000008',false);
do $$
declare blocked boolean:=false;
begin
  begin perform public.admin_delete_member('20000000-0000-4000-8000-000000000007');
  exception when raise_exception then
    if sqlerrm like 'Somente um administrador%' then blocked:=true; else raise; end if;
  end;
  if not blocked then raise exception 'Perfil member conseguiu excluir integrante.'; end if;
end $$;

select 'admin-soft-delete-member-smoke: PASS' as result;
