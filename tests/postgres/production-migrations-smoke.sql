\set ON_ERROR_STOP on

-- Verifica as migrações versionadas reais, aplicadas em PostgreSQL descartável.
-- Este teste não se conecta ao projeto Supabase compartilhado.

do $$
declare
  v_oid oid;
  v_definition text;
begin
  if not exists (
    select 1
    from information_schema.columns
    where table_schema = 'public'
      and table_name = 'absence_period_requests'
      and column_name = 'cancelled_at'
  ) then
    raise exception 'Migração de cancelamento não criou cancelled_at.';
  end if;

  if not exists (
    select 1
    from information_schema.columns
    where table_schema = 'public'
      and table_name = 'absence_period_requests'
      and column_name = 'cancellation_reason'
  ) then
    raise exception 'Migração de cancelamento não criou cancellation_reason.';
  end if;

  v_oid := to_regprocedure('public.cancel_approved_absence_period(uuid,text)');
  if v_oid is null then
    raise exception 'RPC cancel_approved_absence_period não foi criada.';
  end if;
  if not has_function_privilege('authenticated', v_oid, 'EXECUTE')
     or has_function_privilege('anon', v_oid, 'EXECUTE')
     or has_function_privilege('public', v_oid, 'EXECUTE') then
    raise exception 'Privilégios inesperados na RPC de cancelamento.';
  end if;

  v_oid := to_regprocedure('public.admin_upsert_event(uuid,text,text,date,time without time zone,text,text,uuid[])');
  if v_oid is null then
    raise exception 'Sobrecarga de oito argumentos de admin_upsert_event não foi criada.';
  end if;
  if not has_function_privilege('authenticated', v_oid, 'EXECUTE')
     or has_function_privilege('anon', v_oid, 'EXECUTE')
     or has_function_privilege('public', v_oid, 'EXECUTE') then
    raise exception 'Privilégios inesperados na RPC de gravação atômica de evento.';
  end if;

  v_oid := to_regprocedure('public.admin_create_schedules_batch(uuid,jsonb)');
  if v_oid is null then
    raise exception 'RPC admin_create_schedules_batch não foi criada.';
  end if;
  if not has_function_privilege('authenticated', v_oid, 'EXECUTE')
     or has_function_privilege('anon', v_oid, 'EXECUTE')
     or has_function_privilege('public', v_oid, 'EXECUTE') then
    raise exception 'Privilégios inesperados na RPC de criação de escalas em lote.';
  end if;

  v_definition := pg_get_functiondef(v_oid);
  if position('v_pair_expected' in v_definition) = 0
     or position('date ''2027-01-03''' in v_definition) = 0 then
    raise exception 'A RPC em lote não contém a validação ancorada do ciclo de 21 dias.';
  end if;

  if not exists (
    select 1
    from pg_constraint
    where conrelid = 'public.absence_period_requests'::regclass
      and conname = 'absence_period_requests_status_check'
  ) then
    raise exception 'Constraint de status da ausência não foi preservada.';
  end if;
end;
$$;

select 'Migrações reais aplicadas e verificadas no PostgreSQL temporário.' as result;
