-- RASCUNHO — centraliza alterações de absence_swap_requests em RPCs específicas.
-- NÃO EXECUTAR no Supabase compartilhado sem revisão e autorização explícita.
-- A aplicação no banco real permanece separada desta preparação.
--
-- O frontend mantém INSERT para criar solicitações e SELECT para leitura.
-- UPDATE, DELETE e TRUNCATE diretos de PUBLIC/anon/authenticated são revogados;
-- TRUNCATE também é removido de service_role, que não precisa truncar esta tabela.
-- INSERT/SELECT necessários permanecem; alterações passam pelas RPCs protegidas.
-- A RPC administrativa admin_review_member_request permanece como única via
-- de aprovação/recusa administrativa.
--
-- O trigger guard_absence_swap_request_update() continua ativo e valida as
-- transições/campos permitidos, inclusive a exceção GUC usada para preservar
-- solicitações ao excluir um evento dentro da RPC administrativa existente.

begin;

create or replace function public.respond_to_absence_swap_request(
  p_request_id uuid,
  p_response text
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_member_id uuid;
begin
  if auth.uid() is null then
    raise exception 'É necessário estar autenticado.';
  end if;

  if p_response is null or p_response not in ('accepted','declined') then
    raise exception 'Resposta de substituição inválida.';
  end if;

  select up.member_id
    into v_member_id
  from public.user_profiles up
  where up.id = auth.uid()
    and up.access_role = 'member';

  if v_member_id is null then
    raise exception 'Somente o integrante substituto pode responder à solicitação.';
  end if;

  update public.absence_swap_requests r
  set replacement_response = p_response,
      replacement_responded_at = now(),
      status = case
        when p_response = 'accepted' then 'pending'
        else 'declined_by_substitute'
      end,
      updated_at = now()
  where r.id = p_request_id
    and r.replacement_member_id = v_member_id
    and r.deleted_at is null
    and r.status = 'awaiting_substitute'
    and r.replacement_response is null;

  if not found then
    raise exception 'A solicitação não está aguardando sua resposta ou não pertence a este integrante.';
  end if;
end;
$function$;

create or replace function public.soft_delete_absence_swap_request(
  p_request_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_access_role text;
  v_member_id uuid;
  v_request public.absence_swap_requests%rowtype;
  v_deleted_by_role text;
  v_next_status text;
  v_reason text;
begin
  if auth.uid() is null then
    raise exception 'É necessário estar autenticado.';
  end if;

  select up.access_role, up.member_id
    into v_access_role, v_member_id
  from public.user_profiles up
  where up.id = auth.uid();

  if v_access_role is null then
    raise exception 'Perfil de usuário não encontrado.';
  end if;

  select r.*
    into v_request
  from public.absence_swap_requests r
  where r.id = p_request_id
  for update;

  if not found or v_request.deleted_at is not null then
    raise exception 'A solicitação não foi encontrada ou já foi excluída.';
  end if;

  if v_access_role = 'admin' then
    if v_request.status not in ('approved','rejected')
       or nullif(btrim(v_request.admin_response),'') is null
       or (v_request.request_type = 'absence' and v_request.status = 'approved') then
      raise exception 'O administrador só pode excluir solicitações tratadas que não mantenham uma ausência aprovada ativa.';
    end if;
    v_deleted_by_role := 'admin';
    v_next_status := v_request.status;
    v_reason := 'Excluída pelo administrador após tratativa';

  elsif v_access_role = 'member'
        and v_request.user_id = auth.uid() then
    if v_request.status not in ('pending','awaiting_substitute','declined_by_substitute') then
      raise exception 'O solicitante só pode retirar a própria solicitação enquanto ela não foi tratada.';
    end if;
    v_deleted_by_role := 'creator';
    v_next_status := 'cancelled';
    v_reason := 'Retirada pelo autor';

  elsif v_access_role = 'member'
        and v_request.replacement_member_id = v_member_id then
    if v_request.replacement_response is null then
      raise exception 'O substituto só pode excluir a solicitação depois de registrar sua resposta.';
    end if;
    v_deleted_by_role := 'replacement';
    v_next_status := v_request.status;
    v_reason := 'Excluída pelo substituto após resposta';

  else
    raise exception 'Você não tem permissão para excluir esta solicitação.';
  end if;

  update public.absence_swap_requests
  set status = v_next_status,
      deleted_at = now(),
      deleted_by = auth.uid(),
      deleted_by_role = v_deleted_by_role,
      deletion_reason = v_reason,
      updated_at = now()
  where id = p_request_id
    and deleted_at is null;

  if not found then
    raise exception 'A solicitação mudou durante a operação. Atualize a tela e tente novamente.';
  end if;
end;
$function$;

alter function public.respond_to_absence_swap_request(uuid,text) owner to postgres;
alter function public.soft_delete_absence_swap_request(uuid) owner to postgres;

revoke all on function public.respond_to_absence_swap_request(uuid,text)
  from public, anon, authenticated;
revoke all on function public.soft_delete_absence_swap_request(uuid)
  from public, anon, authenticated;

grant execute on function public.respond_to_absence_swap_request(uuid,text)
  to authenticated;
grant execute on function public.soft_delete_absence_swap_request(uuid)
  to authenticated;

-- Remove a superfície de UPDATE direto dos clientes. Não concede nem revoga
-- privilégios de service_role; a RPC administrativa continua operando no banco.
revoke update, delete, truncate on table public.absence_swap_requests
  from public, anon, authenticated;
revoke truncate on table public.absence_swap_requests from service_role;

do $$
declare
  v_role text;
  v_privilege text;
begin
  foreach v_role in array array['anon','authenticated']
  loop
    foreach v_privilege in array array['UPDATE','DELETE','TRUNCATE']
    loop
      if has_table_privilege(v_role,'public.absence_swap_requests',v_privilege) then
        raise exception '% ainda possui % direto em absence_swap_requests.', v_role, v_privilege;
      end if;
    end loop;
  end loop;

  if has_table_privilege('service_role','public.absence_swap_requests','TRUNCATE') then
    raise exception 'service_role ainda possui TRUNCATE em absence_swap_requests.';
  end if;

  if not has_table_privilege('authenticated','public.absence_swap_requests','SELECT')
     or not has_table_privilege('authenticated','public.absence_swap_requests','INSERT') then
    raise exception 'SELECT/INSERT necessários foram removidos de authenticated.';
  end if;

  if not has_function_privilege(
    'authenticated',
    'public.respond_to_absence_swap_request(uuid,text)',
    'EXECUTE'
  ) or has_function_privilege(
    'anon',
    'public.respond_to_absence_swap_request(uuid,text)',
    'EXECUTE'
  ) then
    raise exception 'Privilégios inesperados na RPC de resposta do substituto.';
  end if;

  if not has_function_privilege(
    'authenticated',
    'public.soft_delete_absence_swap_request(uuid)',
    'EXECUTE'
  ) or has_function_privilege(
    'anon',
    'public.soft_delete_absence_swap_request(uuid)',
    'EXECUTE'
  ) then
    raise exception 'Privilégios inesperados na RPC de exclusão lógica.';
  end if;
end;
$$;

commit;

-- A exceção de preservação de histórico app.preserve_requests_before_event_delete
-- não é removida: a RPC admin_delete_event existente continua sendo responsável
-- por definir o GUC e atualizar snapshots/status dentro da sua própria transação.
--
-- Antes de qualquer aplicação no Supabase compartilhado:
-- 1. executar o workflow PostgreSQL descartável;
-- 2. confirmar que todos os fluxos de resposta e exclusão usam estas RPCs;
-- 3. confirmar que admin_review_member_request e admin_delete_event permanecem funcionais;
-- 4. revisar grants/owners e a ACL real no Supabase;
-- 5. obter autorização específica para aplicar a mudança no banco real.
