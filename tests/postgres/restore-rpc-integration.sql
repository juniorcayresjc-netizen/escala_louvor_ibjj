\set ON_ERROR_STOP on

-- Testes da RPC real contra fixture PostgreSQL descartável.
-- Todas as identidades e registros abaixo são fictícios.
create or replace function pg_temp.make_restore_payload(
  p_roles jsonb default '[]'::jsonb,
  p_members jsonb default '[]'::jsonb,
  p_profiles jsonb default '[]'::jsonb,
  p_events jsonb default '[]'::jsonb,
  p_member_roles jsonb default '[]'::jsonb,
  p_assignments jsonb default '[]'::jsonb,
  p_period_requests jsonb default '[]'::jsonb,
  p_swap_requests jsonb default '[]'::jsonb
) returns text
language sql
as $$
with t as (
  select jsonb_build_object(
    'absence_event_assignment_archive','[]'::jsonb,
    'absence_period_assignment_archive','[]'::jsonb,
    'absence_period_requests',p_period_requests,
    'absence_swap_requests',p_swap_requests,
    'assignment_write_operations','[]'::jsonb,
    'assignments',p_assignments,
    'events',p_events,
    'member_roles',p_member_roles,
    'members',p_members,
    'roles',p_roles,
    'user_profiles',p_profiles
  ) as tables
)
select jsonb_build_object(
  'format','escala-louvor-full-backup',
  'schema_version',1,
  'generated_at','2026-12-31T12:00:00Z',
  'tables',tables,
  'counts',(select jsonb_object_agg(key,jsonb_array_length(value)) from jsonb_each(tables)),
  'authentication',jsonb_build_object('included',false,'note','Fictício; auth.users não é exportado.')
)::text
from t;
$$;

set request.jwt.claim.sub = '10000000-0000-4000-8000-000000000001';

do $$
declare
  v_payload text;
  v_checksum text;
  v_result jsonb;
  v_rejected boolean;
begin
  -- RST-RPC-01: cria simultaneamente membro e perfil com FKs circulares.
  v_payload := pg_temp.make_restore_payload(
    '[]'::jsonb,
    jsonb_build_array(jsonb_build_object(
      'id','20000000-0000-4000-8000-000000000099',
      'name','Novo membro fictício',
      'phone',null,
      'status','active',
      'notes',null,
      'created_at','2026-12-31T12:00:00Z',
      'deleted_at',null,
      'deleted_by','10000000-0000-4000-8000-000000000003'
    )),
    jsonb_build_array(jsonb_build_object(
      'id','10000000-0000-4000-8000-000000000003',
      'full_name','Perfil fictício',
      'access_role','member',
      'created_at','2026-12-31T12:00:00Z',
      'member_id','20000000-0000-4000-8000-000000000099'
    ))
  );
  v_checksum := encode(extensions.digest(convert_to(v_payload,'UTF8'),'sha256'),'hex');
  v_result := public.admin_restore_full_backup(v_payload,v_checksum);
  if (v_result->>'inserted_records')::integer <> 2 then
    raise exception 'RST-RPC-01: esperado inserir exatamente membro e perfil.';
  end if;
  if not exists (
    select 1 from public.members
    where id='20000000-0000-4000-8000-000000000099'
      and deleted_by='10000000-0000-4000-8000-000000000003'
  ) or not exists (
    select 1 from public.user_profiles
    where id='10000000-0000-4000-8000-000000000003'
      and member_id='20000000-0000-4000-8000-000000000099'
  ) then
    raise exception 'RST-RPC-01: vínculo circular não foi restaurado.';
  end if;

  -- RST-RPC-02: repetição idempotente não duplica nem atualiza.
  v_result := public.admin_restore_full_backup(v_payload,v_checksum);
  if (v_result->>'inserted_records')::integer <> 0 then
    raise exception 'RST-RPC-02: repetição deveria inserir zero registros.';
  end if;

  -- RST-RPC-03: mesmo ID com conteúdo diferente é conflito.
  v_payload := pg_temp.make_restore_payload(
    '[]'::jsonb,
    jsonb_build_array(jsonb_build_object(
      'id','20000000-0000-4000-8000-000000000099',
      'name','Nome divergente',
      'phone',null,
      'status','active',
      'notes',null,
      'created_at','2026-12-31T12:00:00Z',
      'deleted_at',null,
      'deleted_by','10000000-0000-4000-8000-000000000003'
    )),
    jsonb_build_array(jsonb_build_object(
      'id','10000000-0000-4000-8000-000000000003',
      'full_name','Perfil fictício',
      'access_role','member',
      'created_at','2026-12-31T12:00:00Z',
      'member_id','20000000-0000-4000-8000-000000000099'
    ))
  );
  v_checksum := encode(extensions.digest(convert_to(v_payload,'UTF8'),'sha256'),'hex');
  v_rejected := false;
  begin
    perform public.admin_restore_full_backup(v_payload,v_checksum);
  exception when others then
    if sqlerrm like 'RESTORE_CONFLICT:%' then v_rejected := true; else raise; end if;
  end;
  if not v_rejected or (select name from public.members where id='20000000-0000-4000-8000-000000000099') <> 'Novo membro fictício' then
    raise exception 'RST-RPC-03: conflito não foi recusado ou dado foi alterado.';
  end if;

  -- RST-RPC-04: checksum inválido bloqueia a operação.
  v_payload := pg_temp.make_restore_payload();
  v_rejected := false;
  begin
    perform public.admin_restore_full_backup(v_payload,repeat('0',64));
  exception when others then
    if sqlerrm like 'RESTORE_CHECKSUM:%' then v_rejected := true; else raise; end if;
  end;
  if not v_rejected then raise exception 'RST-RPC-04: checksum inválido foi aceito.'; end if;

  -- RST-RPC-05: perfil sem identidade Auth não pode ser importado.
  v_payload := pg_temp.make_restore_payload(
    jsonb_build_array(jsonb_build_object(
      'id','40000000-0000-4000-8000-000000000099',
      'name','Função rollback',
      'created_at','2026-12-31T12:00:00Z'
    )),
    '[]'::jsonb,
    jsonb_build_array(jsonb_build_object(
      'id','10000000-0000-4000-8000-000000000099',
      'full_name','Sem Auth',
      'access_role','member',
      'created_at','2026-12-31T12:00:00Z',
      'member_id',null
    ))
  );
  v_checksum := encode(extensions.digest(convert_to(v_payload,'UTF8'),'sha256'),'hex');
  v_rejected := false;
  begin
    perform public.admin_restore_full_backup(v_payload,v_checksum);
  exception when others then
    if sqlerrm like 'RESTORE_AUTH_MISSING:%' then v_rejected := true; else raise; end if;
  end;
  if not v_rejected or exists(select 1 from public.roles where id='40000000-0000-4000-8000-000000000099') then
    raise exception 'RST-RPC-05: perfil sem Auth foi aceito ou deixou gravação parcial.';
  end if;

  -- RST-RPC-06: falha tardia na FK de deleted_by reverte também o role e o member.
  v_payload := pg_temp.make_restore_payload(
    jsonb_build_array(jsonb_build_object(
      'id','40000000-0000-4000-8000-000000000098',
      'name','Função rollback tardio',
      'created_at','2026-12-31T12:00:00Z'
    )),
    jsonb_build_array(jsonb_build_object(
      'id','20000000-0000-4000-8000-000000000098',
      'name','Membro rollback tardio',
      'phone',null,
      'status','active',
      'notes',null,
      'created_at','2026-12-31T12:00:00Z',
      'deleted_at',null,
      'deleted_by','10000000-0000-4000-8000-000000000098'
    )),
    '[]'::jsonb
  );
  v_checksum := encode(extensions.digest(convert_to(v_payload,'UTF8'),'sha256'),'hex');
  v_rejected := false;
  begin
    perform public.admin_restore_full_backup(v_payload,v_checksum);
  exception when foreign_key_violation then
    v_rejected := true;
  end;
  if not v_rejected
     or exists(select 1 from public.roles where id='40000000-0000-4000-8000-000000000098')
     or exists(select 1 from public.members where id='20000000-0000-4000-8000-000000000098') then
    raise exception 'RST-RPC-06: falha não provocou rollback integral.';
  end if;
end $$;

-- RST-RPC-08: gatilhos de operação normal não bloqueiam nem reescrevem
-- vínculos e snapshots que já existiam no backup, inclusive membro excluído.
do $test$
declare
  v_payload text;
  v_checksum text;
  v_result jsonb;
begin
  v_payload := pg_temp.make_restore_payload(
    p_members => jsonb_build_array(jsonb_build_object(
      'id','20000000-0000-4000-8000-000000000098',
      'name','Integrante excluído histórico',
      'phone',null,
      'status','active',
      'notes',null,
      'created_at','2026-12-30T12:00:00Z',
      'deleted_at','2026-12-30T13:00:00Z',
      'deleted_by','10000000-0000-4000-8000-000000000001'
    )),
    p_member_roles => jsonb_build_array(jsonb_build_object(
      'member_id','20000000-0000-4000-8000-000000000098',
      'role_id','40000000-0000-4000-8000-000000000001'
    )),
    p_assignments => jsonb_build_array(jsonb_build_object(
      'id','50000000-0000-4000-8000-000000000098',
      'event_id','30000000-0000-4000-8000-000000000001',
      'member_id','20000000-0000-4000-8000-000000000098',
      'role_id','40000000-0000-4000-8000-000000000001',
      'created_at','2026-12-30T14:00:00Z',
      'member_name_snapshot','Nome antigo no snapshot',
      'role_name_snapshot','Função antiga no snapshot'
    )),
    p_swap_requests => jsonb_build_array(jsonb_build_object(
      'id','70000000-0000-4000-8000-000000000098',
      'user_id','10000000-0000-4000-8000-000000000001',
      'member_id','20000000-0000-4000-8000-000000000098',
      'event_id','30000000-0000-4000-8000-000000000001',
      'request_type','swap',
      'replacement_member_id',null,
      'reason','Troca histórica fictícia',
      'status','approved',
      'admin_response','Aprovada',
      'created_at','2026-12-30T12:00:00Z',
      'updated_at','2026-12-30T12:00:00Z',
      'event_snapshot_name','Evento preservado',
      'event_snapshot_type','culto',
      'event_snapshot_date',current_date,
      'event_snapshot_time','19:00',
      'event_snapshot_location','Local preservado',
      'replacement_response',null,
      'replacement_responded_at',null,
      'deleted_at',null,
      'deleted_by',null,
      'deleted_by_role',null,
      'deletion_reason',null,
      'role_id','40000000-0000-4000-8000-000000000001',
      'role_snapshot_name','Função histórica preservada'
    ))
  );
  v_checksum := encode(extensions.digest(convert_to(v_payload,'UTF8'),'sha256'),'hex');
  v_result := public.admin_restore_full_backup(v_payload,v_checksum);

  if (v_result->>'inserted_records')::integer <> 4
     or not exists(select 1 from public.members where id='20000000-0000-4000-8000-000000000098' and deleted_at is not null)
     or not exists(select 1 from public.member_roles where member_id='20000000-0000-4000-8000-000000000098' and role_id='40000000-0000-4000-8000-000000000001')
     or not exists(select 1 from public.assignments where id='50000000-0000-4000-8000-000000000098' and member_name_snapshot='Nome antigo no snapshot' and role_name_snapshot='Função antiga no snapshot')
     or not exists(select 1 from public.absence_swap_requests where id='70000000-0000-4000-8000-000000000098' and role_snapshot_name='Função histórica preservada') then
    raise exception 'RST-RPC-08: gatilhos alteraram ou bloquearam dados históricos.';
  end if;
end $test$;

-- RST-RPC-10: conflito com ausência aprovada mantém a regra de negócio
-- e reverte todas as inserções feitas antes da atribuição conflitante.
do $test$
declare
  v_payload text;
  v_checksum text;
  v_rejected boolean := false;
begin
  v_payload := pg_temp.make_restore_payload(
    p_members => jsonb_build_array(jsonb_build_object(
      'id','20000000-0000-4000-8000-000000000095',
      'name','Membro com ausência aprovada',
      'phone',null,'status','active','notes',null,
      'created_at','2026-12-30T12:00:00Z',
      'deleted_at',null,'deleted_by',null
    )),
    p_assignments => jsonb_build_array(jsonb_build_object(
      'id','50000000-0000-4000-8000-000000000095',
      'event_id','30000000-0000-4000-8000-000000000001',
      'member_id','20000000-0000-4000-8000-000000000095',
      'role_id','40000000-0000-4000-8000-000000000001',
      'created_at','2026-12-30T14:00:00Z',
      'member_name_snapshot','Snapshot',
      'role_name_snapshot','Guitarra'
    )),
    p_period_requests => jsonb_build_array(jsonb_build_object(
      'id','60000000-0000-4000-8000-000000000095',
      'user_id','10000000-0000-4000-8000-000000000001',
      'member_id','20000000-0000-4000-8000-000000000095',
      'start_date',current_date,'end_date',current_date,
      'reason','Ausência aprovada fictícia','status','approved',
      'admin_response',null,'reviewed_by',null,'reviewed_at',null,
      'created_at','2026-12-30T12:00:00Z',
      'updated_at','2026-12-30T12:00:00Z',
      'cancelled_at',null,'cancelled_by',null,'cancellation_reason',null
    ))
  );
  v_checksum := encode(extensions.digest(convert_to(v_payload,'UTF8'),'sha256'),'hex');
  begin
    perform public.admin_restore_full_backup(v_payload,v_checksum);
  exception when others then
    if sqlerrm='Este integrante possui ausência aprovada nesta data e não pode ser escalado.' then
      v_rejected := true;
    else
      raise;
    end if;
  end;
  if not v_rejected
     or exists(select 1 from public.members where id='20000000-0000-4000-8000-000000000095')
     or exists(select 1 from public.absence_period_requests where id='60000000-0000-4000-8000-000000000095')
     or exists(select 1 from public.assignments where id='50000000-0000-4000-8000-000000000095') then
    raise exception 'RST-RPC-10: conflito de ausência não abortou a mesclagem integralmente.';
  end if;
end $test$;

-- RST-RPC-11: backup não pode criar um novo perfil administrador,
-- mesmo que a identidade Auth já exista.
do $test$
declare
  v_payload text;
  v_checksum text;
  v_rejected boolean := false;
begin
  v_payload := pg_temp.make_restore_payload(
    p_profiles => jsonb_build_array(jsonb_build_object(
      'id','10000000-0000-4000-8000-000000000004',
      'full_name','Tentativa de admin fictício',
      'access_role','admin',
      'created_at','2026-12-31T12:00:00Z',
      'member_id',null
    ))
  );
  v_checksum := encode(extensions.digest(convert_to(v_payload,'UTF8'),'sha256'),'hex');
  begin
    perform public.admin_restore_full_backup(v_payload,v_checksum);
  exception when others then
    if sqlerrm like 'RESTORE_PRIVILEGE:%' then v_rejected := true; else raise; end if;
  end;
  if not v_rejected
     or exists(select 1 from public.user_profiles where id='10000000-0000-4000-8000-000000000004') then
    raise exception 'RST-RPC-11: a restauração concedeu novo acesso de administrador.';
  end if;

  if has_function_privilege('anon','public.admin_restore_full_backup(text,text)','EXECUTE')
     or not has_function_privilege('authenticated','public.admin_restore_full_backup(text,text)','EXECUTE')
     or has_function_privilege('service_role','public.admin_restore_full_backup(text,text)','EXECUTE')
     or has_schema_privilege('authenticated','backup_private','USAGE')
     or has_schema_privilege('service_role','backup_private','USAGE')
     or has_function_privilege('authenticated','backup_private.restore_insert_if_missing(text,text[],jsonb,jsonb)','EXECUTE')
     or has_function_privilege('service_role','backup_private.restore_insert_if_missing(text,text[],jsonb,jsonb)','EXECUTE') then
    raise exception 'RST-RPC-11: permissões da RPC ou do schema privado estão incorretas.';
  end if;
end $test$;

-- RST-RPC-12: envelope, contagens e colunas são validados no servidor;
-- falha após uma primeira inserção também precisa reverter tudo.
do $test$
declare
  v_payload text;
  v_checksum text;
  v_rejected boolean;
begin
  v_payload := (pg_temp.make_restore_payload()::jsonb - 'tables')::text;
  v_checksum := encode(extensions.digest(convert_to(v_payload,'UTF8'),'sha256'),'hex');
  v_rejected := false;
  begin
    perform public.admin_restore_full_backup(v_payload,v_checksum);
  exception when others then
    if sqlerrm like 'RESTORE_INVALID:%' then v_rejected := true; else raise; end if;
  end;
  if not v_rejected then raise exception 'RST-RPC-12: envelope incompleto foi aceito.'; end if;

  v_payload := jsonb_set(
    pg_temp.make_restore_payload()::jsonb,
    '{counts,roles}',
    '1'::jsonb
  )::text;
  v_checksum := encode(extensions.digest(convert_to(v_payload,'UTF8'),'sha256'),'hex');
  v_rejected := false;
  begin
    perform public.admin_restore_full_backup(v_payload,v_checksum);
  exception when others then
    if sqlerrm like 'RESTORE_INVALID:%' then v_rejected := true; else raise; end if;
  end;
  if not v_rejected then raise exception 'RST-RPC-12: contagem divergente foi aceita.'; end if;

  v_payload := pg_temp.make_restore_payload(
    p_roles => jsonb_build_array(
      jsonb_build_object(
        'id','40000000-0000-4000-8000-000000000097',
        'name','Role temporária rollback',
        'created_at','2026-12-31T12:00:00Z'
      ),
      jsonb_build_object(
        'id','40000000-0000-4000-8000-000000000096',
        'name','Role inválida',
        'created_at','2026-12-31T12:00:00Z',
        'unexpected_column','não permitido'
      )
    )
  );
  v_checksum := encode(extensions.digest(convert_to(v_payload,'UTF8'),'sha256'),'hex');
  v_rejected := false;
  begin
    perform public.admin_restore_full_backup(v_payload,v_checksum);
  exception when others then
    if sqlerrm like 'RESTORE_INVALID:%' then v_rejected := true; else raise; end if;
  end;
  if not v_rejected
     or exists(select 1 from public.roles where id='40000000-0000-4000-8000-000000000097') then
    raise exception 'RST-RPC-12: colunas inválidas foram aceitas ou houve gravação parcial.';
  end if;
end $test$;

-- RST-RPC-09: o modo especial termina com a chamada; gatilhos normais
-- continuam protegendo novos vínculos e calculando snapshots em operações comuns.
do $test$
declare
  v_rejected boolean := false;
begin
  insert into public.members(
    id,name,phone,status,notes,created_at,deleted_at,deleted_by
  ) values (
    '20000000-0000-4000-8000-000000000097',
    'Membro excluído para teste',null,'active',null,now(),now(),null
  );

  begin
    insert into public.member_roles(member_id,role_id)
    values('20000000-0000-4000-8000-000000000097','40000000-0000-4000-8000-000000000001');
  exception when others then
    if sqlerrm='Este integrante foi excluído e não pode receber novos vínculos ou solicitações.' then v_rejected := true; else raise; end if;
  end;
  if not v_rejected then
    raise exception 'RST-RPC-09: gatilho deixou criar vínculo comum com membro excluído.';
  end if;

  insert into public.members(
    id,name,phone,status,notes,created_at,deleted_at,deleted_by
  ) values (
    '20000000-0000-4000-8000-000000000096',
    'Membro ativo pós-restauração',null,'active',null,now(),null,null
  );

  insert into public.assignments(
    id,event_id,member_id,role_id,created_at,member_name_snapshot,role_name_snapshot
  ) values (
    '50000000-0000-4000-8000-000000000096',
    '30000000-0000-4000-8000-000000000001',
    '20000000-0000-4000-8000-000000000096',
    '40000000-0000-4000-8000-000000000001',
    now(),'snapshot incorreto','snapshot incorreto'
  );

  perform set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000002',true);

  insert into public.absence_swap_requests(
    id,user_id,member_id,event_id,request_type,replacement_member_id,reason,status,
    admin_response,created_at,updated_at,event_snapshot_name,event_snapshot_type,
    event_snapshot_date,event_snapshot_time,event_snapshot_location,
    replacement_response,replacement_responded_at,deleted_at,deleted_by,
    deleted_by_role,deletion_reason,role_id,role_snapshot_name
  ) values (
    '70000000-0000-4000-8000-000000000096',
    '10000000-0000-4000-8000-000000000002',
    '20000000-0000-4000-8000-000000000001',
    '30000000-0000-4000-8000-000000000001',
    'swap',null,'Teste comum','pending',null,now(),now(),
    null,null,null,null,null,null,null,null,null,null,null,
    '40000000-0000-4000-8000-000000000001','snapshot incorreto'
  );

  perform set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',true);

  if (select member_name_snapshot from public.assignments where id='50000000-0000-4000-8000-000000000096') <> 'Membro ativo pós-restauração'
     or (select role_name_snapshot from public.assignments where id='50000000-0000-4000-8000-000000000096') <> 'Guitarra'
     or (select role_snapshot_name from public.absence_swap_requests where id='70000000-0000-4000-8000-000000000096') <> 'Guitarra' then
    raise exception 'RST-RPC-09: modo de restauração permaneceu ativo ou gatilho normal não calculou snapshot.';
  end if;
end $test$;

-- RST-RPC-07: usuário autenticado sem perfil admin não pode restaurar.
set request.jwt.claim.sub = '10000000-0000-4000-8000-000000000002';
do $$
declare
  v_payload text := pg_temp.make_restore_payload();
  v_checksum text;
  v_rejected boolean := false;
begin
  v_checksum := encode(extensions.digest(convert_to(v_payload,'UTF8'),'sha256'),'hex');
  begin
    perform public.admin_restore_full_backup(v_payload,v_checksum);
  exception when others then
    if sqlerrm like 'Somente um administrador%' then v_rejected := true; else raise; end if;
  end;
  if not v_rejected then raise exception 'RST-RPC-07: usuário sem admin conseguiu restaurar.'; end if;
end $$;

select 'restore-rpc-integration: PASS (fixture fictícia; nenhum dado real foi alterado)' as result;
