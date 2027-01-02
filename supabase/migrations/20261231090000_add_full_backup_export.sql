-- Backup integral, somente leitura e restrito a administradores.
-- Retorna um snapshot consistente em uma única chamada PostgreSQL.
-- Não exporta auth.users, senhas, tokens ou credenciais.

begin;

create or replace function public.admin_export_full_backup()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_tables jsonb;
  v_counts jsonb;
begin
  if auth.uid() is null or not exists (
    select 1
    from public.user_profiles up
    where up.id = auth.uid()
      and up.access_role = 'admin'
  ) then
    raise exception 'Somente um administrador pode exportar o backup completo.';
  end if;

  -- Todas as tabelas são lidas dentro da mesma transação/chamada.
  v_tables := jsonb_build_object(
    'absence_event_assignment_archive',
      coalesce((select jsonb_agg(to_jsonb(t)) from public.absence_event_assignment_archive t), '[]'::jsonb),
    'absence_period_assignment_archive',
      coalesce((select jsonb_agg(to_jsonb(t)) from public.absence_period_assignment_archive t), '[]'::jsonb),
    'absence_period_requests',
      coalesce((select jsonb_agg(to_jsonb(t)) from public.absence_period_requests t), '[]'::jsonb),
    'absence_swap_requests',
      coalesce((select jsonb_agg(to_jsonb(t)) from public.absence_swap_requests t), '[]'::jsonb),
    'assignment_write_operations',
      coalesce((select jsonb_agg(to_jsonb(t)) from public.assignment_write_operations t), '[]'::jsonb),
    'assignments',
      coalesce((select jsonb_agg(to_jsonb(t)) from public.assignments t), '[]'::jsonb),
    'events',
      coalesce((select jsonb_agg(to_jsonb(t)) from public.events t), '[]'::jsonb),
    'member_roles',
      coalesce((select jsonb_agg(to_jsonb(t)) from public.member_roles t), '[]'::jsonb),
    'members',
      coalesce((select jsonb_agg(to_jsonb(t)) from public.members t), '[]'::jsonb),
    'roles',
      coalesce((select jsonb_agg(to_jsonb(t)) from public.roles t), '[]'::jsonb),
    'user_profiles',
      coalesce((select jsonb_agg(to_jsonb(t)) from public.user_profiles t), '[]'::jsonb)
  );

  select jsonb_object_agg(key, jsonb_array_length(value))
  into v_counts
  from jsonb_each(v_tables);

  return jsonb_build_object(
    'format', 'escala-louvor-full-backup',
    'schema_version', 1,
    'generated_at', now(),
    'tables', v_tables,
    'counts', v_counts,
    'authentication',
      jsonb_build_object(
        'included', false,
        'note', 'Perfis de acesso estão em user_profiles; credenciais e registros auth.users não são exportados.'
      )
  );
end;
$function$;

alter function public.admin_export_full_backup() owner to postgres;
revoke all on function public.admin_export_full_backup() from public, anon, authenticated, service_role;
grant execute on function public.admin_export_full_backup() to authenticated;

comment on function public.admin_export_full_backup() is
  'Exporta as 11 tabelas públicas do Escala de Louvor em um snapshot JSONB, somente para administradores. Não exporta credenciais de autenticação.';

commit;
