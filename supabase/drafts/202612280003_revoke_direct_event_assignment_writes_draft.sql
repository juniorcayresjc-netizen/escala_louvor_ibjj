-- RASCUNHO — restringir escritas diretas de clientes em eventos e participações.
-- NÃO EXECUTAR no Supabase compartilhado até concluir frontend, auditoria e autorização.
-- Depende das migrations draft 0001 (ausências) e 0002 (API centralizada).
-- As RPCs SECURITY DEFINER verificam auth.uid()/perfil admin e passam a ser
-- a única superfície de escrita para authenticated. service_role é preservado
-- para operações confiáveis de backend; esta mudança não deve revogar seus grants.

begin;

revoke all on table public.assignments from public, anon, authenticated;
revoke all on table public.events from public, anon, authenticated;

grant select on table public.assignments to authenticated;
grant select on table public.events to authenticated;

commit;

-- Verificações obrigatórias antes de aplicar:
-- 1. Confirmar que todos os fluxos do frontend chamam somente as RPCs centrais.
-- 2. Confirmar que nenhum cliente authenticated depende de DML direto nessas
--    tabelas. service_role permanece intacto para backend confiável.
-- 3. Confirmar RLS SELECT e EXECUTE das RPCs para authenticated.
-- 4. Revisar owner, SECURITY DEFINER, search_path vazio e EXECUTE restrito.
-- 5. Aplicar apenas após autorização específica no projeto compartilhado.
