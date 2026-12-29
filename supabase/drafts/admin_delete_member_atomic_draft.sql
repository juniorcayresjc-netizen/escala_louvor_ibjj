-- RASCUNHO — exclusão transacional e protegida de integrante.
-- NÃO EXECUTAR no Supabase compartilhado sem revisão e autorização explícita.
--
-- Objetivo:
--   Substituir o preflight seguido de DELETE direto do frontend por uma única
--   transação no banco, eliminando a janela entre verificar vínculos e excluir.
--
-- Concorrência:
--   1. Bloqueia o perfil do administrador com FOR SHARE para impedir revogação concorrente.
--   2. Bloqueia a linha de members com FOR UPDATE antes de contar referências.
--   3. As rotinas centrais de assignments e ausência também bloqueiam a mesma
--      linha de members antes de gravar/arquivar participações.
--   4. As FKs de requests e profiles impedem novas referências durante o DELETE;
--      a linha bloqueada também serializa inserts que dependem da FK.
--   5. Se qualquer histórico/vínculo protegido existir, aborta sem excluir.
--
-- Dependências revisadas:
--   assignments.member_id -> members.id ON DELETE CASCADE
--   user_profiles.member_id -> members.id ON DELETE SET NULL
--   absence_period_requests.member_id -> members.id ON DELETE RESTRICT
--   absence_swap_requests.member_id/replacement_member_id -> members.id NO ACTION
--   absence_period_assignment_archive.member_id não possui FK.
--   member_roles.member_id -> members.id ON DELETE CASCADE (permitido somente
--   quando não houver nenhum dos vínculos/históricos bloqueadores abaixo).
--
-- Antes de aplicar:
--   - Confirmar que TODAS as rotas de escrita de assignments usam as RPCs
--     centralizadas e que os triggers de ausência estão ativos.
--   - Confirmar que nenhum outro escritor cria snapshots sem bloquear members.
--   - Rever owner, SECURITY DEFINER, search_path, grants, RLS e advisors.
--   - Só então adaptar o frontend para chamar admin_delete_member e remover
--     o DELETE direto. Não revogar grants legados nesta etapa.
--
-- Contrato: retorna false se o integrante não existir; true se excluído;
-- levanta exceção se houver vínculo/histórico ou falha de autorização.

begin;

create or replace function public.admin_delete_member(p_member_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_member_id uuid;
  v_assignments integer;
  v_profiles integer;
  v_period_requests integer;
  v_archived_assignments integer;
  v_swap_requests integer;
begin
  -- Mantém a autorização estável até o fim da transação. Uma revogação
  -- concorrente de access_role ou a remoção do perfil aguardará este lock.
  if auth.uid() is null then
    raise exception 'Somente um administrador pode excluir integrantes.';
  end if;

  perform 1
  from public.user_profiles up
  where up.id = auth.uid()
    and up.access_role = 'admin'
  for share;

  if not found then
    raise exception 'Somente um administrador pode excluir integrantes.';
  end if;

  if p_member_id is null then
    raise exception 'Informe um integrante válido.';
  end if;

  -- Mutex comum às rotinas que escrevem participações/ausências.
  -- A contagem só acontece depois da aquisição do bloqueio.
  select m.id into v_member_id
  from public.members m
  where m.id = p_member_id
  for update;

  if not found then
    return false;
  end if;

  select count(*) into v_assignments
  from public.assignments a
  where a.member_id = v_member_id;

  select count(*) into v_profiles
  from public.user_profiles up
  where up.member_id = v_member_id;

  select count(*) into v_period_requests
  from public.absence_period_requests apr
  where apr.member_id = v_member_id;

  select count(*) into v_archived_assignments
  from public.absence_period_assignment_archive ar
  where ar.member_id = v_member_id;

  select count(*) into v_swap_requests
  from public.absence_swap_requests sr
  where sr.member_id = v_member_id
     or sr.replacement_member_id = v_member_id;

  if v_assignments > 0
     or v_profiles > 0
     or v_period_requests > 0
     or v_archived_assignments > 0
     or v_swap_requests > 0 then
    raise exception
      'Exclusão bloqueada: escalas %, contas vinculadas %, pedidos de ausência %, escalas arquivadas %, solicitações de troca %.',
      v_assignments, v_profiles, v_period_requests,
      v_archived_assignments, v_swap_requests;
  end if;

  delete from public.members m
  where m.id = v_member_id;

  if not found then
    raise exception 'O integrante mudou durante a exclusão. Atualize a tela e tente novamente.';
  end if;

  return true;
end;
$function$;

-- Owner explícito e privilégios mínimos. service_role não precisa chamar esta RPC.
alter function public.admin_delete_member(uuid) owner to postgres;

revoke all on function public.admin_delete_member(uuid)
  from public, anon, authenticated, service_role;

grant execute on function public.admin_delete_member(uuid)
  to authenticated;

commit;

-- TESTES OBRIGATÓRIOS ANTES DE QUALQUER APLICAÇÃO:
-- 1. Não autenticado / perfil member: chamada negada.
-- 2. UUID inexistente: retorna false.
-- 3. Integrante sem referências: excluído e retorna true.
-- 4. Cada uma das cinco categorias acima, isoladamente: bloqueia e preserva.
-- 5. Duas chamadas simultâneas para o mesmo integrante: apenas uma conclui.
-- 6. Inclusão de assignment simultânea à exclusão: operações serializadas;
--    nunca apagar silenciosamente uma participação criada concorrentemente.
-- 7. Criação/aprovação de ausência e troca simultânea: sem perda de snapshot.
-- 8. Falha em qualquer SELECT/DELETE: rollback integral da transação.
