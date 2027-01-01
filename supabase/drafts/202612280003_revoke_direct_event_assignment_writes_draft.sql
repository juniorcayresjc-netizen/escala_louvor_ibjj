-- RASCUNHO — restringir escritas diretas de clientes em eventos e participações.
-- NÃO EXECUTAR no Supabase compartilhado até concluir frontend, auditoria e autorização.
-- Depende das migrations draft 0001 (ausências) e 0002 (API centralizada).
-- As RPCs SECURITY DEFINER verificam auth.uid()/perfil admin e passam a ser
-- a única superfície de escrita para authenticated.
--
-- Importante: os grants explícitos atuais de service_role (TRUNCATE, REFERENCES
-- e TRIGGER) são preservados: os REVOKE abaixo não o incluem. Não concedemos
-- privilégios novos a service_role. O teste abaixo falha e reverte a transação
-- se os privilégios esperados não forem preservados.

begin;

revoke all on table public.assignments from public, anon, authenticated;
revoke all on table public.events from public, anon, authenticated;

grant select on table public.assignments to authenticated;
grant select on table public.events to authenticated;

do $$
declare
  v_table text;
begin
  foreach v_table in array array['public.assignments', 'public.events']
  loop
    if not has_table_privilege('authenticated', v_table, 'SELECT')
       or has_table_privilege('authenticated', v_table, 'INSERT')
       or has_table_privilege('authenticated', v_table, 'UPDATE')
       or has_table_privilege('authenticated', v_table, 'DELETE')
       or has_table_privilege('authenticated', v_table, 'TRUNCATE')
       or has_table_privilege('anon', v_table, 'SELECT')
       or has_table_privilege('anon', v_table, 'INSERT')
       or has_table_privilege('anon', v_table, 'UPDATE')
       or has_table_privilege('anon', v_table, 'DELETE')
       or has_table_privilege('anon', v_table, 'TRUNCATE') then
      raise exception 'Privilege verification failed for %', v_table;
    end if;
  end loop;

  -- Preserve only the service_role privileges already present in the live ACL.
  if not has_table_privilege('service_role', 'public.assignments', 'TRUNCATE')
     or not has_table_privilege('service_role', 'public.assignments', 'REFERENCES')
     or not has_table_privilege('service_role', 'public.assignments', 'TRIGGER')
     or not has_table_privilege('service_role', 'public.events', 'TRUNCATE')
     or not has_table_privilege('service_role', 'public.events', 'REFERENCES')
     or not has_table_privilege('service_role', 'public.events', 'TRIGGER') then
    raise exception 'service_role privilege preservation verification failed';
  end if;
end;
$$;

commit;

-- Verificações obrigatórias antes de aplicar:
-- 1. Confirmar que todos os fluxos do frontend chamam somente as RPCs centrais.
-- 2. Confirmar que nenhum cliente authenticated depende de DML direto nessas
--    tabelas. As RPCs devem continuar validando auth.uid() e perfil admin.
-- 3. Confirmar RLS SELECT e EXECUTE das RPCs para authenticated.
-- 4. Revisar owner, SECURITY DEFINER, search_path vazio e EXECUTE restrito.
-- 5. Aplicar apenas após autorização específica no projeto compartilhado.
