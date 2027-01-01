\set ON_ERROR_STOP on

-- Funções privilegiadas devem ter owner conhecido e search_path vazio.
do $block$
begin
  if exists (
    select 1
    from pg_proc p
    join pg_namespace n on n.oid=p.pronamespace
    where n.nspname='public'
      and p.proname in (
        'admin_upsert_event',
        'admin_add_event_assignment',
        'admin_remove_event_assignment',
        'admin_delete_event',
        'admin_review_member_request',
        'admin_create_schedules_batch'
      )
      and (
        not p.prosecdef
        or not (coalesce(p.proconfig,array[]::text[]) @> array['search_path=""']::text[])
        or pg_get_userbyid(p.proowner)<>'postgres'
      )
  ) then
    raise exception 'Uma RPC central não está SECURITY DEFINER, com owner postgres e search_path vazio.';
  end if;
end $block$;

-- O papel authenticated mantém leitura, mas não escrita direta.
do $$
begin
  if not has_table_privilege('authenticated','public.events','SELECT')
     or not has_table_privilege('authenticated','public.assignments','SELECT') then
    raise exception 'authenticated perdeu SELECT em eventos ou participações.';
  end if;
  if has_table_privilege('authenticated','public.events','INSERT')
     or has_table_privilege('authenticated','public.events','UPDATE')
     or has_table_privilege('authenticated','public.events','DELETE')
     or has_table_privilege('authenticated','public.assignments','INSERT')
     or has_table_privilege('authenticated','public.assignments','UPDATE')
     or has_table_privilege('authenticated','public.assignments','DELETE') then
    raise exception 'authenticated ainda possui escrita direta em eventos ou participações.';
  end if;
  if has_table_privilege('anon','public.events','SELECT')
     or has_table_privilege('anon','public.assignments','SELECT') then
    raise exception 'anon recebeu SELECT indevido.';
  end if;
  -- O rascunho não deve revogar nenhum dos privilégios preexistentes
  -- observados para service_role no projeto hospedado.
  if not has_table_privilege('service_role','public.events','TRUNCATE')
     or not has_table_privilege('service_role','public.assignments','TRUNCATE')
     or not has_table_privilege('service_role','public.events','REFERENCES')
     or not has_table_privilege('service_role','public.assignments','REFERENCES')
     or not has_table_privilege('service_role','public.events','TRIGGER')
     or not has_table_privilege('service_role','public.assignments','TRIGGER')
     or not has_table_privilege('service_role','public.events','MAINTAIN')
     or not has_table_privilege('service_role','public.assignments','MAINTAIN') then
    raise exception 'Um privilégio preexistente de service_role foi removido.';
  end if;
end $$;

-- A role autenticada admin ainda consegue gravar usando a RPC central.
set role authenticated;
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',false);
select public.admin_upsert_event(
  '50000000-0000-4000-8000-000000000004',
  'Evento via role authenticated','Culto','2027-02-02','19:00','Salão',null
);
select count(*) from public.events;
select count(*) from public.assignments;

-- Escritas diretas são negadas mesmo para o admin autenticado.
do $$
declare event_blocked boolean:=false; assignment_blocked boolean:=false;
begin
  begin
    insert into public.events(id,name,event_type,event_date,event_time)
    values('50000000-0000-4000-8000-000000000005','Escrita direta','Culto','2027-02-03','19:00');
  exception when insufficient_privilege then event_blocked:=true;
  end;

  begin
    insert into public.assignments(event_id,member_id,role_id)
    values('40000000-0000-4000-8000-000000000002',
           '20000000-0000-4000-8000-000000000002',
           '30000000-0000-4000-8000-000000000001');
  exception when insufficient_privilege then assignment_blocked:=true;
  end;

  if not event_blocked then raise exception 'INSERT direto em events não foi bloqueado.'; end if;
  if not assignment_blocked then raise exception 'INSERT direto em assignments não foi bloqueado.'; end if;
end $$;

reset role;

-- anon não consegue chamar RPC administrativa.
set role anon;
do $$
declare blocked boolean:=false;
begin
  begin
    perform public.admin_upsert_event(
      '50000000-0000-4000-8000-000000000006',
      'Acesso anon','Culto','2027-02-04','19:00',null,null);
  exception when insufficient_privilege then blocked:=true;
  end;
  if not blocked then raise exception 'anon conseguiu chamar RPC administrativa.'; end if;
end $$;
reset role;

select 'assignment-write-api-privileges: PASS' as result;
