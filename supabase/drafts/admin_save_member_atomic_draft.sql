-- RASCUNHO — cadastro e atualização atômicos de integrante e funções.
-- NÃO EXECUTAR no Supabase compartilhado sem revisão e autorização explícita.
-- Substitui o fluxo frontend members + member_roles por uma única transação.
-- A função recebe role IDs já resolvidos pelo frontend; o banco revalida todos.
-- p_member_id NULL cria; UUID informado atualiza o registro existente.

begin;

create or replace function public.admin_save_member(
  p_member_id uuid,
  p_name text,
  p_phone text,
  p_status text,
  p_notes text,
  p_role_ids uuid[]
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_member_id uuid;
  v_name text;
  v_role_count integer;
  v_distinct_role_count integer;
begin
  if auth.uid() is null then
    raise exception 'Somente um administrador pode salvar integrantes.';
  end if;

  -- Mantém a autorização estável durante toda a transação.
  perform 1
  from public.user_profiles up
  where up.id = auth.uid()
    and up.access_role = 'admin'
  for share;

  if not found then
    raise exception 'Somente um administrador pode salvar integrantes.';
  end if;

  v_name := nullif(trim(p_name), '');
  if v_name is null then
    raise exception 'Informe o nome do integrante.';
  end if;
  if p_status is null or p_status not in ('Ativo','Inativo') then
    raise exception 'Status de integrante inválido.';
  end if;
  if p_role_ids is null or cardinality(p_role_ids) = 0 then
    raise exception 'Selecione pelo menos uma função.';
  end if;
  if array_position(p_role_ids, null) is not null then
    raise exception 'A lista de funções contém um identificador inválido.';
  end if;

  select count(*), count(distinct role_id)
    into v_role_count, v_distinct_role_count
  from unnest(p_role_ids) as supplied(role_id);

  if v_role_count <> v_distinct_role_count then
    raise exception 'A lista de funções contém duplicidades.';
  end if;

  select count(*) into v_role_count
  from public.roles r
  where r.id = any(p_role_ids);

  if v_role_count <> cardinality(p_role_ids) then
    raise exception 'Uma ou mais funções não existem no cadastro.';
  end if;

  if p_member_id is null then
    insert into public.members(name,phone,status,notes)
    values(v_name,nullif(trim(p_phone),''),p_status,nullif(trim(p_notes),''))
    returning id into v_member_id;
  else
    -- Mesmo mutex usado pela exclusão transacional. Se a exclusão ganhar,
    -- a edição encontra zero linhas; se a edição ganhar, a exclusão aguarda.
    select m.id into v_member_id
    from public.members m
    where m.id = p_member_id
    for update;

    if not found then
      raise exception 'O integrante não existe mais. Atualize a lista antes de salvar.';
    end if;

    update public.members
    set name=v_name,
        phone=nullif(trim(p_phone),''),
        status=p_status,
        notes=nullif(trim(p_notes),'')
    where id=v_member_id;
  end if;

  -- Os dados e os vínculos são confirmados juntos ou revertidos juntos.
  delete from public.member_roles
  where member_id=v_member_id;

  insert into public.member_roles(member_id,role_id)
  select v_member_id, supplied.role_id
  from unnest(p_role_ids) as supplied(role_id);

  return jsonb_build_object(
    'id',v_member_id,
    'name',v_name,
    'phone',nullif(trim(p_phone),''),
    'status',p_status,
    'notes',nullif(trim(p_notes),'')
  );
end;
$function$;

alter function public.admin_save_member(uuid,text,text,text,text,uuid[]) owner to postgres;

revoke all on function public.admin_save_member(uuid,text,text,text,text,uuid[])
  from public, anon, authenticated, service_role;

grant execute on function public.admin_save_member(uuid,text,text,text,text,uuid[])
  to authenticated;

commit;

-- Testar em PostgreSQL descartável antes de qualquer aplicação:
-- admin/member, criação, edição, substituição de funções, função inexistente,
-- UUID repetido, lista vazia, falha no INSERT de member_roles e rollback integral.
