\set ON_ERROR_STOP on

-- Testes da RPC real contra fixture PostgreSQL descartável.
-- Todas as identidades e registros abaixo são fictícios.
create or replace function pg_temp.make_restore_payload(
  p_roles jsonb default '[]'::jsonb,
  p_members jsonb default '[]'::jsonb,
  p_profiles jsonb default '[]'::jsonb
) returns text
language sql
as $$
with t as (
  select jsonb_build_object(
    'absence_event_assignment_archive','[]'::jsonb,
    'absence_period_assignment_archive','[]'::jsonb,
    'absence_period_requests','[]'::jsonb,
    'absence_swap_requests','[]'::jsonb,
    'assignment_write_operations','[]'::jsonb,
    'assignments','[]'::jsonb,
    'events','[]'::jsonb,
    'member_roles','[]'::jsonb,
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
