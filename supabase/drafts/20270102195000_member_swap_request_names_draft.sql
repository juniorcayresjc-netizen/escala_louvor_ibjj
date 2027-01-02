-- RASCUNHO — não aplicar ao Supabase sem autorização específica.
-- Expõe somente os nomes dos participantes das solicitações de troca
-- das quais a conta autenticada é solicitante ou substituta.
create or replace function public.get_my_absence_swap_request_names(
  p_request_ids uuid[]
)
returns table (
  request_id uuid,
  requester_name text,
  replacement_name text
)
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_access_role text;
  v_member_id uuid;
begin
  if auth.uid() is null then
    raise exception 'É necessário estar autenticado.';
  end if;

  select up.access_role, up.member_id
    into v_access_role, v_member_id
  from public.user_profiles up
  where up.id = auth.uid();

  if v_access_role is distinct from 'member' or v_member_id is null then
    raise exception 'Somente integrantes vinculados podem consultar os nomes das trocas.';
  end if;

  if coalesce(cardinality(p_request_ids), 0) > 200 then
    raise exception 'Quantidade de solicitações acima do limite permitido.';
  end if;

  return query
  select
    r.id,
    requester.name,
    replacement.name
  from public.absence_swap_requests r
  join public.members requester on requester.id = r.member_id
  join public.members replacement on replacement.id = r.replacement_member_id
  where r.id = any(coalesce(p_request_ids, array[]::uuid[]))
    and r.request_type = 'swap'
    and r.deleted_at is null
    and (
      r.user_id = auth.uid()
      or r.replacement_member_id = v_member_id
    );
end;
$function$;

revoke all on function public.get_my_absence_swap_request_names(uuid[]) from public;
revoke all on function public.get_my_absence_swap_request_names(uuid[]) from anon;
grant execute on function public.get_my_absence_swap_request_names(uuid[]) to authenticated;
