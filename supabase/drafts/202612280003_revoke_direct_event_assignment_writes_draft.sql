-- RASCUNHO — restringir escritas diretas em eventos e participações.
-- NÃO EXECUTAR no Supabase compartilhado até concluir frontend, auditoria e autorização.
-- Depende das migrations draft 0001 (ausências) e 0002 (API centralizada).
-- As RPCs SECURITY DEFINER verificam auth.uid()/perfil admin e passam a ser
-- a única superfície de escrita para authenticated.

begin;

revoke all on table public.assignments from public, anon, authenticated, service_role;
revoke all on table public.events from public, anon, authenticated, service_role;

grant select on table public.assignments to authenticated;
grant select on table public.events to authenticated;

commit;

-- Verificações obrigatórias antes de aplicar:
-- 1. Confirmar que todos os fluxos do frontend chamam somente as RPCs centrais.
-- 2. Confirmar que nenhuma outra função, Edge Function ou integração precisa
--    de INSERT/UPDATE/DELETE direto nessas tabelas.
-- 3. Confirmar RLS SELECT e EXECUTE das RPCs para authenticated.
-- 4. Revisar owner, SECURITY DEFINER, search_path vazio e EXECUTE restrito.
-- 5. Aplicar apenas após autorização específica no projeto compartilhado.
