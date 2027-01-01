-- RASCUNHO — restringir escritas diretas de clientes em eventos e participações.
-- NÃO EXECUTAR no Supabase compartilhado até concluir frontend, auditoria e autorização.
-- Depende das migrations draft 0001 (ausências) e 0002 (API centralizada).
-- As RPCs SECURITY DEFINER verificam auth.uid()/perfil admin e passam a ser
-- a única superfície de escrita para authenticated.
--
-- O REVOKE ALL remove de PUBLIC, anon e authenticated todos os privilégios
-- de tabela, inclusive MAINTAIN, REFERENCES e TRIGGER. Em seguida, authenticated
-- recebe somente SELECT. service_role não é alvo dos REVOKEs. A verificação abaixo confirma que os
-- quatro privilégios explícitos observados previamente (TRUNCATE, REFERENCES,
-- TRIGGER e MAINTAIN) continuam presentes; ela não compara toda a ACL antes
-- e depois nem afirma que todos os demais privilégios são idênticos.

begin;

revoke all on table public.assignments from public, anon, authenticated;
revoke all on table public.events from public, anon, authenticated;

grant select on table public.assignments to authenticated;
grant select on table public.events to authenticated;

do $$
declare
  v_table text;
  v_privilege text;
begin
  foreach v_table in array array['public.assignments', 'public.events']
  loop
    -- authenticated deve manter apenas SELECT.
    if not has_table_privilege('authenticated', v_table, 'SELECT') then
      raise exception 'authenticated perdeu SELECT em %', v_table;
    end if;

    foreach v_privilege in array array[
      'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE',
      'REFERENCES', 'TRIGGER', 'MAINTAIN'
    ]
    loop
      if has_table_privilege('authenticated', v_table, v_privilege) then
        raise exception 'authenticated ainda possui % em %', v_privilege, v_table;
      end if;
    end loop;

    -- anon não deve manter nenhum privilégio de tabela.
    foreach v_privilege in array array[
      'SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE',
      'REFERENCES', 'TRIGGER', 'MAINTAIN'
    ]
    loop
      if has_table_privilege('anon', v_table, v_privilege) then
        raise exception 'anon ainda possui % em %', v_privilege, v_table;
      end if;
    end loop;
  end loop;

  -- Preserva e verifica os quatro privilégios explícitos já existentes
  -- para service_role em ambas as tabelas; nenhum grant novo é concedido.
  foreach v_table in array array['public.assignments', 'public.events']
  loop
    foreach v_privilege in array array[
      'TRUNCATE', 'REFERENCES', 'TRIGGER', 'MAINTAIN'
    ]
    loop
      if not has_table_privilege('service_role', v_table, v_privilege) then
        raise exception 'service_role perdeu % em %', v_privilege, v_table;
      end if;
    end loop;
  end loop;
end;
$$;

commit;

-- Verificações obrigatórias antes de aplicar:
-- 1. Confirmar que todos os fluxos do frontend chamam somente as RPCs centrais.
-- 2. Confirmar que nenhum cliente authenticated depende de DML direto nessas
--    tabelas. As RPCs devem continuar validando auth.uid() e perfil admin.
-- 3. Confirmar RLS SELECT e EXECUTE das RPCs para authenticated.
-- 4. Revisar owner, SECURITY DEFINER, search_path vazio e EXECUTE restrito.
-- 5. Confirmar que anon não precisa de nenhum privilégio de tabela nessas APIs.
-- 6. Aplicar apenas após autorização específica no projeto compartilhado.
