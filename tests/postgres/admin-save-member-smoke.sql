\set ON_ERROR_STOP on

-- Criação: os dados e os dois vínculos devem aparecer juntos.
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',false);
select public.admin_save_member(
  null,'Cadastro atômico','11999990000','Ativo','Criado pelo teste',
  array['30000000-0000-4000-8000-000000000001'::uuid,
        '30000000-0000-4000-8000-000000000002'::uuid]
) as created_member \gset

select (:'created_member'::jsonb->>'id')::uuid as created_id \gset

do $$
begin
  if (select count(*) from public.members where id=current_setting('test.created_member_id',true)::uuid) <> 0 then
    raise exception 'Fixture inesperada.';
  end if;
end $$;

select set_config('test.created_member_id', :'created_id', false);

do $$
begin
  if (select count(*) from public.member_roles where member_id=current_setting('test.created_member_id')::uuid) <> 2 then
    raise exception 'A criação não gravou todas as funções.';
  end if;
  if (select name from public.members where id=current_setting('test.created_member_id')::uuid) <> 'Cadastro atômico' then
    raise exception 'A criação não gravou os dados do integrante.';
  end if;
end $$;

-- Edição: troca os dados e substitui os vínculos na mesma chamada.
select public.admin_save_member(
  current_setting('test.created_member_id')::uuid,
  'Cadastro editado','11888887777','Inativo','Atualizado',
  array['30000000-0000-4000-8000-000000000002'::uuid]
);

do $$
begin
  if (select name from public.members where id=current_setting('test.created_member_id')::uuid) <> 'Cadastro editado' then
    raise exception 'A edição não atualizou o nome.';
  end if;
  if (select count(*) from public.member_roles where member_id=current_setting('test.created_member_id')::uuid) <> 1
     or not exists (
       select 1 from public.member_roles
       where member_id=current_setting('test.created_member_id')::uuid
         and role_id='30000000-0000-4000-8000-000000000002'
     ) then
    raise exception 'A edição não substituiu as funções corretamente.';
  end if;
end $$;

-- Lista vazia e função inexistente falham sem alterar dados nem vínculos.
do $$
declare blocked boolean := false;
begin
  begin
    perform public.admin_save_member(
      current_setting('test.created_member_id')::uuid,
      'Nome que não deve persistir','11888887777','Ativo','',
      array[]::uuid[]
    );
  exception when raise_exception then
    if sqlerrm like 'Selecione pelo menos uma função%' then blocked:=true; else raise; end if;
  end;
  if not blocked then raise exception 'A lista vazia foi aceita.'; end if;
  if (select name from public.members where id=current_setting('test.created_member_id')::uuid) <> 'Cadastro editado' then
    raise exception 'Falha de validação alterou os dados do integrante.';
  end if;
end $$;

do $$
declare blocked boolean := false;
begin
  begin
    perform public.admin_save_member(
      current_setting('test.created_member_id')::uuid,
      'Nome que não deve persistir','11888887777','Ativo','',
      array['39999999-0000-4000-8000-000000000099'::uuid]
    );
  exception when raise_exception then
    if sqlerrm like 'Uma ou mais funções não existem%' then blocked:=true; else raise; end if;
  end;
  if not blocked then raise exception 'Função inexistente foi aceita.'; end if;
  if (select name from public.members where id=current_setting('test.created_member_id')::uuid) <> 'Cadastro editado' then
    raise exception 'Falha de FK alterou os dados do integrante.';
  end if;
end $$;

-- Perfil sem privilégio administrativo não pode chamar a RPC.
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000002',false);
do $$
declare blocked boolean := false;
begin
  begin
    perform public.admin_save_member(
      current_setting('test.created_member_id')::uuid,
      'Tentativa não autorizada','', 'Ativo','',
      array['30000000-0000-4000-8000-000000000001'::uuid]
    );
  exception when raise_exception then
    if sqlerrm like 'Somente um administrador%' then blocked:=true; else raise; end if;
  end;
  if not blocked then raise exception 'Perfil member conseguiu salvar integrante.'; end if;
end $$;

select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',false);
delete from public.members where id=current_setting('test.created_member_id')::uuid;
select 'admin-save-member-smoke: PASS' as result;
