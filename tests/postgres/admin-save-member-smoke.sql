\set ON_ERROR_STOP on

-- Criação: os dados e os dois vínculos devem aparecer juntos.
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',false);
select public.admin_save_member(
  null,'Cadastro atômico','11999990000','Ativo','Criado pelo teste',
  array['30000000-0000-4000-8000-000000000001'::uuid,
        '30000000-0000-4000-8000-000000000002'::uuid]
) as created_member \gset

select (:'created_member'::jsonb->>'id')::uuid as created_id \gset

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


-- Falha forçada no INSERT de member_roles deve reverter também o UPDATE
-- de members e o DELETE dos vínculos anteriores.
create or replace function public.test_fail_member_role_insert()
returns trigger language plpgsql as $body$
begin
  if current_setting('test.fail_member_role_insert',true)='on' then
    raise exception 'Falha simulada ao inserir função.';
  end if;
  return new;
end $body$;
create trigger test_fail_member_role_insert
before insert on public.member_roles
for each row execute function public.test_fail_member_role_insert();

select set_config('test.fail_member_role_insert','on',false);
do $test$
declare blocked boolean := false;
begin
  begin
    perform public.admin_save_member(
      current_setting('test.created_member_id')::uuid,
      'Nome parcial não pode persistir','11777776666','Ativo','',
      array['30000000-0000-4000-8000-000000000001'::uuid]
    );
  exception when raise_exception then
    if sqlerrm like 'Falha simulada ao inserir função%' then blocked:=true; else raise; end if;
  end;
  if not blocked then raise exception 'Falha simulada não foi propagada.'; end if;
  if (select name from public.members where id=current_setting('test.created_member_id')::uuid) <> 'Cadastro editado' then
    raise exception 'A transação não restaurou os dados anteriores.';
  end if;
  if (select count(*) from public.member_roles where member_id=current_setting('test.created_member_id')::uuid) <> 1
     or not exists (
       select 1 from public.member_roles
       where member_id=current_setting('test.created_member_id')::uuid
         and role_id='30000000-0000-4000-8000-000000000002'
     ) then
    raise exception 'A transação não restaurou os vínculos anteriores.';
  end if;
end $test$;
-- Falha durante a criação também deve reverter a linha recém-inserida.
do $test$
declare blocked boolean := false;
begin
  begin
    perform public.admin_save_member(
      null,'Cadastro que deve sofrer rollback','11666665555','Ativo','',
      array['30000000-0000-4000-8000-000000000001'::uuid]
    );
  exception when raise_exception then
    if sqlerrm like 'Falha simulada ao inserir função%' then blocked:=true; else raise; end if;
  end;
  if not blocked then raise exception 'A falha de vínculo na criação não foi propagada.'; end if;
  if exists(select 1 from public.members where name='Cadastro que deve sofrer rollback') then
    raise exception 'A falha deixou um integrante criado sem vínculo.';
  end if;
end $test$;
select set_config('test.fail_member_role_insert','off',false);
drop trigger test_fail_member_role_insert on public.member_roles;
drop function public.test_fail_member_role_insert();

-- IDs repetidos também são rejeitados antes de qualquer mutação.
do $test$
declare blocked boolean := false;
begin
  begin
    perform public.admin_save_member(
      current_setting('test.created_member_id')::uuid,
      'Nome duplicado','11777776666','Ativo','',
      array['30000000-0000-4000-8000-000000000001'::uuid,
            '30000000-0000-4000-8000-000000000001'::uuid]
    );
  exception when raise_exception then
    if sqlerrm like 'A lista de funções contém duplicidades%' then blocked:=true; else raise; end if;
  end;
  if not blocked then raise exception 'IDs de função duplicados foram aceitos.'; end if;
  if (select name from public.members where id=current_setting('test.created_member_id')::uuid) <> 'Cadastro editado' then
    raise exception 'Validação de duplicidade alterou os dados.';
  end if;
end $test$;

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

-- Sem identidade autenticada, a RPC deve falhar fechada.
select set_config('request.jwt.claim.sub','',false);
do $test$
declare blocked boolean := false;
begin
  begin
    perform public.admin_save_member(
      current_setting('test.created_member_id')::uuid,
      'Tentativa sem sessão','', 'Ativo','',
      array['30000000-0000-4000-8000-000000000001'::uuid]
    );
  exception when raise_exception then
    if sqlerrm like 'Somente um administrador%' then blocked:=true; else raise; end if;
  end;
  if not blocked then raise exception 'A RPC aceitou chamada sem identidade autenticada.'; end if;
end $test$;

-- Um integrante excluído logicamente não pode ser reativado pela edição.
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',false);
update public.members
set deleted_at=clock_timestamp()
where id=current_setting('test.created_member_id')::uuid;
do $test$
declare blocked boolean := false;
begin
  begin
    perform public.admin_save_member(
      current_setting('test.created_member_id')::uuid,
      'Tentativa de reativação','', 'Ativo','',
      array['30000000-0000-4000-8000-000000000001'::uuid]
    );
  exception when raise_exception then
    if sqlerrm like 'O integrante não existe ou foi excluído%' then blocked:=true; else raise; end if;
  end;
  if not blocked then raise exception 'A RPC editou integrante excluído logicamente.'; end if;
  if not exists(
    select 1 from public.members
    where id=current_setting('test.created_member_id')::uuid
      and deleted_at is not null and name='Cadastro editado'
  ) then
    raise exception 'A tentativa de reativação alterou os dados preservados.';
  end if;
  if (select count(*) from public.member_roles
      where member_id=current_setting('test.created_member_id')::uuid) <> 1 then
    raise exception 'A tentativa de reativação alterou os vínculos preservados.';
  end if;
end $test$;

delete from public.members where id=current_setting('test.created_member_id')::uuid;
select 'admin-save-member-smoke: PASS' as result;
