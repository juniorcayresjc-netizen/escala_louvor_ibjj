\set ON_ERROR_STOP on

do $$
declare
  v_backup jsonb;
  v_table_count integer;
  v_volatility "char";
begin
  select p.provolatile into v_volatility
  from pg_proc p
  where p.oid = 'public.admin_export_full_backup()'::regprocedure;
  if v_volatility <> 's' then
    raise exception 'A função de backup deve ser STABLE para usar um snapshot consistente.';
  end if;
  if has_function_privilege('anon', 'public.admin_export_full_backup()', 'EXECUTE') then
    raise exception 'Usuário anon não deve executar a exportação.';
  end if;

  if not has_function_privilege('authenticated', 'public.admin_export_full_backup()', 'EXECUTE') then
    raise exception 'Usuário autenticado deve ter permissão de chamada para a RPC protegida.';
  end if;

  perform set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',true);
  v_backup := public.admin_export_full_backup();

  if v_backup->>'format' <> 'escala-louvor-full-backup'
     or (v_backup->>'schema_version')::integer <> 1 then
    raise exception 'Formato ou versão do backup incorretos.';
  end if;

  if (select count(*) from jsonb_object_keys(v_backup->'tables')) <> 11 then
    raise exception 'O backup deve conter exatamente as 11 tabelas previstas.';
  end if;

  select count(*) into v_table_count
  from jsonb_each(v_backup->'tables') item
  where jsonb_typeof(item.value) <> 'array';
  if v_table_count <> 0 then
    raise exception 'Uma ou mais tabelas não foram exportadas como listas.';
  end if;

  if v_backup->'counts'->>'members' <> '1'
     or v_backup->'counts'->>'assignments' <> '1'
     or v_backup->'counts'->>'absence_period_requests' <> '1'
     or v_backup->'counts'->>'absence_swap_requests' <> '1'
     or v_backup->'counts'->>'assignment_write_operations' <> '1'
     or v_backup->'counts'->>'user_profiles' <> '2'
     or v_backup->'counts'->>'absence_event_assignment_archive' <> '1'
     or v_backup->'counts'->>'absence_period_assignment_archive' <> '1' then
    raise exception 'Contagens de registros semeados no teste não conferem.';
  end if;

  if coalesce((v_backup->'authentication'->>'included')::boolean,true) then
    raise exception 'Credenciais de autenticação não podem ser incluídas.';
  end if;

  if v_backup ? 'auth_users' or v_backup->'tables' ? 'auth.users' then
    raise exception 'O backup não deve exportar auth.users.';
  end if;

  -- Uma conta autenticada sem papel administrativo deve ser recusada.
  perform set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000002',true);
  begin
    perform public.admin_export_full_backup();
    raise exception 'A exportação aceitou uma conta sem papel administrativo.';
  exception
    when others then
      if sqlerrm = 'A exportação aceitou uma conta sem papel administrativo.' then
        raise;
      end if;
      if position('Somente um administrador' in sqlerrm) = 0 then
        raise;
      end if;
  end;
end;
$$;

select 'Backup integral: estrutura, 11 tabelas, contagens e autorização aprovadas.' as result;
