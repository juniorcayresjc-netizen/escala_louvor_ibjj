alter table public.absence_period_requests
  drop constraint if exists absence_period_requests_status_check;

alter table public.absence_period_requests
  add constraint absence_period_requests_status_check
  check (status = any (array['pending'::text, 'approved'::text, 'rejected'::text, 'cancelled'::text]));

alter table public.absence_period_requests
  add column if not exists cancelled_at timestamptz,
  add column if not exists cancelled_by uuid references auth.users(id) on delete set null,
  add column if not exists cancellation_reason text;

comment on column public.absence_period_requests.cancelled_at is 'Data e hora em que uma ausência aprovada foi cancelada pelo administrador.';
comment on column public.absence_period_requests.cancelled_by is 'Usuário administrador que cancelou a ausência.';
comment on column public.absence_period_requests.cancellation_reason is 'Motivo administrativo do cancelamento da ausência aprovada.';

create or replace function public.cancel_approved_absence_period(
  p_request_id uuid,
  p_cancellation_reason text
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_request public.absence_period_requests%rowtype;
begin
  if auth.uid() is null or not exists (
    select 1 from public.user_profiles up
    where up.id = auth.uid() and up.access_role = 'admin'
  ) then
    raise exception 'Somente um administrador pode cancelar uma ausência aprovada.';
  end if;

  if p_request_id is null then
    raise exception 'Identificador da ausência inválido.';
  end if;

  if p_cancellation_reason is null
     or nullif(trim(p_cancellation_reason), '') is null
     or char_length(trim(p_cancellation_reason)) > 2000 then
    raise exception 'Informe o motivo do cancelamento, com no máximo 2.000 caracteres.';
  end if;

  select * into v_request
  from public.absence_period_requests
  where id = p_request_id
  for update;

  if not found or v_request.status <> 'approved' then
    raise exception 'Esta ausência não existe ou não está aprovada.';
  end if;

  update public.absence_period_requests
  set status = 'cancelled',
      cancelled_at = now(),
      cancelled_by = auth.uid(),
      cancellation_reason = trim(p_cancellation_reason),
      updated_at = now()
  where id = v_request.id;
end;
$function$;

revoke all on function public.cancel_approved_absence_period(uuid, text) from public, anon;
grant execute on function public.cancel_approved_absence_period(uuid, text) to authenticated;
