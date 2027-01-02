-- DRAFT ONLY: cancelamento auditável de ausência pontual aprovada.
-- Não aplicar ao banco sem revisão e autorização específica.
-- Preserva as regras atuais de guard_absence_swap_request_update e acrescenta
-- apenas a transição aprovada -> cancelled para request_type='absence'.
--
-- cancelled_by é mantido como UUID sem FK intencionalmente: a trilha de auditoria
-- deve preservar o identificador do administrador mesmo se a conta Auth for removida.
-- Isso também evita que ON DELETE SET NULL tente atualizar a linha protegida pelo trigger.

alter table public.absence_swap_requests
  add column if not exists cancelled_at timestamptz,
  add column if not exists cancelled_by uuid,
  add column if not exists cancellation_reason text;

comment on column public.absence_swap_requests.cancelled_at is
  'Data e hora em que uma ausência pontual aprovada foi cancelada pelo administrador.';
comment on column public.absence_swap_requests.cancelled_by is
  'UUID do usuário administrador que cancelou a ausência pontual; preservado para auditoria.';
comment on column public.absence_swap_requests.cancellation_reason is
  'Motivo administrativo do cancelamento da ausência pontual.';

create or replace function public.guard_absence_swap_request_update()
returns trigger
language plpgsql
set search_path to 'public'
as $function$
declare
  v_role text;
  v_member_id uuid;
begin
  if current_setting('app.preserve_requests_before_event_delete', true) = 'on' then
    if new.event_id is not null
      or (to_jsonb(new) - array['event_id','event_snapshot_name','event_snapshot_type','event_snapshot_date','event_snapshot_time','event_snapshot_location','status','admin_response','updated_at'])
         is distinct from
         (to_jsonb(old) - array['event_id','event_snapshot_name','event_snapshot_type','event_snapshot_date','event_snapshot_time','event_snapshot_location','status','admin_response','updated_at'])
      or (old.status = 'pending' and new.status <> 'cancelled')
      or (old.status <> 'pending' and new.status <> old.status)
      or (old.status <> 'pending' and new.admin_response is distinct from old.admin_response)
    then
      raise exception 'Atualização interna de preservação do histórico inválida.';
    end if;
    return new;
  end if;

  select access_role, member_id
    into v_role, v_member_id
  from public.user_profiles
  where id = (select auth.uid());

  if v_role is null then
    raise exception 'Perfil de usuário não encontrado.';
  end if;

  if v_role = 'admin' then
    -- Única nova exceção: cancelar uma ausência pontual aprovada,
    -- exigindo auditoria e sem permitir alteração de outros campos.
    if old.status = 'approved'
       and old.request_type = 'absence'
       and new.status = 'cancelled' then
      if old.deleted_at is not null
        or old.cancelled_at is not null
        or old.cancelled_by is not null
        or old.cancellation_reason is not null
        or new.cancelled_at is null
        or new.cancelled_by is distinct from (select auth.uid())
        or nullif(btrim(new.cancellation_reason), '') is null
        or char_length(btrim(new.cancellation_reason)) > 2000
        or new.deleted_at is distinct from old.deleted_at
        or (to_jsonb(new) - array['status','cancelled_at','cancelled_by','cancellation_reason','updated_at'])
           is distinct from
           (to_jsonb(old) - array['status','cancelled_at','cancelled_by','cancellation_reason','updated_at'])
      then
        raise exception 'O cancelamento da ausência exige auditoria e não pode alterar os demais dados.';
      end if;
      return new;
    end if;

    if new.deleted_at is distinct from old.deleted_at then
      if old.deleted_at is not null
        or new.deleted_at is null
        or new.deleted_by is distinct from (select auth.uid())
        or new.deleted_by_role is distinct from 'admin'
        or (to_jsonb(new) - array['status','deleted_at','deleted_by','deleted_by_role','deletion_reason','updated_at'])
           is distinct from
           (to_jsonb(old) - array['status','deleted_at','deleted_by','deleted_by_role','deletion_reason','updated_at'])
      then
        raise exception 'Exclusão lógica administrativa inválida.';
      end if;

      if old.status in ('pending','awaiting_substitute','declined_by_substitute') then
        if new.status <> 'cancelled' or new.admin_response is distinct from old.admin_response then
          raise exception 'O cancelamento administrativo antes da tratativa não pode registrar aprovação ou recusa.';
        end if;
      elsif old.status in ('approved','rejected') then
        if new.status <> old.status or nullif(btrim(old.admin_response), '') is null then
          raise exception 'O administrador só pode excluir solicitações após registrar a tratativa.';
        end if;
      else
        raise exception 'Estado da solicitação não permite exclusão administrativa.';
      end if;
      return new;
    end if;

    if old.deleted_at is not null
      or old.status not in ('pending','awaiting_substitute','declined_by_substitute')
      or new.status not in ('approved','rejected')
      or (old.status in ('awaiting_substitute','declined_by_substitute') and new.status <> 'rejected')
      or nullif(btrim(new.admin_response), '') is null
      or (to_jsonb(new) - array['status','admin_response','updated_at'])
         is distinct from
         (to_jsonb(old) - array['status','admin_response','updated_at'])
    then
      raise exception 'A tratativa administrativa exige uma resposta e não pode alterar os demais dados.';
    end if;
    return new;
  end if;

  if old.user_id = (select auth.uid()) then
    if old.deleted_at is not null
      or new.deleted_at is null
      or new.deleted_by is distinct from (select auth.uid())
      or new.deleted_by_role is distinct from 'creator'
      or (to_jsonb(new) - array['status','deleted_at','deleted_by','deleted_by_role','deletion_reason','updated_at'])
         is distinct from
         (to_jsonb(old) - array['status','deleted_at','deleted_by','deleted_by_role','deletion_reason','updated_at'])
    then
      raise exception 'Exclusão lógica pelo solicitante inválida.';
    end if;

    if old.status in ('pending','awaiting_substitute','declined_by_substitute') then
      if new.status <> 'cancelled' then
        raise exception 'O solicitante só pode cancelar antes da tratativa administrativa.';
      end if;
    elsif old.request_type = 'swap' and old.status in ('approved','rejected') then
      if new.status <> old.status or nullif(btrim(old.admin_response), '') is null then
        raise exception 'O solicitante só pode excluir uma troca já tratada.';
      end if;
    else
      raise exception 'O solicitante não pode excluir esta solicitação neste estado.';
    end if;
    return new;
  end if;

  if v_member_id = old.replacement_member_id then
    if new.deleted_at is distinct from old.deleted_at then
      if old.deleted_at is not null
        or new.deleted_at is null
        or old.request_type <> 'swap'
        or old.status <> 'approved'
        or old.replacement_response is distinct from 'accepted'
        or new.status <> old.status
        or new.deleted_by is distinct from (select auth.uid())
        or new.deleted_by_role is distinct from 'replacement'
        or (to_jsonb(new) - array['deleted_at','deleted_by','deleted_by_role','deletion_reason','updated_at'])
           is distinct from
           (to_jsonb(old) - array['deleted_at','deleted_by','deleted_by_role','deletion_reason','updated_at'])
      then
        raise exception 'O substituto só pode excluir a solicitação depois da aprovação administrativa da troca.';
      end if;
      return new;
    end if;

    if old.deleted_at is not null
      or old.status <> 'awaiting_substitute'
      or old.replacement_response is not null
      or new.replacement_response not in ('accepted','declined')
      or new.replacement_responded_at is null
      or (new.replacement_response = 'accepted' and new.status <> 'pending')
      or (new.replacement_response = 'declined' and new.status <> 'declined_by_substitute')
      or (to_jsonb(new) - array['replacement_response','replacement_responded_at','status','updated_at'])
         is distinct from
         (to_jsonb(old) - array['replacement_response','replacement_responded_at','status','updated_at'])
    then
      raise exception 'Resposta de substituição inválida ou solicitação já tratada.';
    end if;
    return new;
  end if;

  raise exception 'Você não tem permissão para alterar esta solicitação.';
end;
$function$;

create or replace function public.cancel_approved_event_absence_request(
  p_request_id uuid,
  p_cancellation_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_initial record;
  v_request public.absence_swap_requests%rowtype;
begin
  if auth.uid() is null or not exists (
    select 1 from public.user_profiles up
    where up.id = auth.uid() and up.access_role = 'admin'
  ) then
    raise exception 'Somente um administrador pode cancelar uma ausência aprovada.';
  end if;

  if p_request_id is null then
    raise exception 'Identificador da solicitação inválido.';
  end if;

  if p_cancellation_reason is null
     or nullif(trim(p_cancellation_reason), '') is null
     or char_length(trim(p_cancellation_reason)) > 2000 then
    raise exception 'Informe o motivo do cancelamento, com no máximo 2.000 caracteres.';
  end if;

  select r.id,r.event_id,r.member_id
    into v_initial
  from public.absence_swap_requests r
  where r.id = p_request_id;
  if not found then
    raise exception 'A solicitação não foi encontrada.';
  end if;
  if v_initial.event_id is null then
    raise exception 'A ausência não está vinculada a uma escala válida.';
  end if;

  perform 1 from public.events e
  where e.id = v_initial.event_id
  for update;
  if not found then
    raise exception 'A escala vinculada não foi encontrada.';
  end if;

  select * into v_request
  from public.absence_swap_requests r
  where r.id = p_request_id
  for update;

  if v_request.event_id is distinct from v_initial.event_id
     or v_request.member_id is distinct from v_initial.member_id then
    raise exception 'A solicitação mudou durante a operação. Atualize a tela.';
  end if;

  if v_request.deleted_at is not null
     or v_request.request_type <> 'absence'
     or v_request.status <> 'approved' then
    raise exception 'Somente uma ausência pontual aprovada e não excluída pode ser cancelada.';
  end if;

  perform 1 from public.members m
  where m.id = v_request.member_id
  for update;
  if not found then
    raise exception 'O integrante vinculado à ausência não foi encontrado.';
  end if;

  update public.absence_swap_requests
  set status = 'cancelled',
      cancelled_at = now(),
      cancelled_by = auth.uid(),
      cancellation_reason = trim(p_cancellation_reason),
      updated_at = now()
  where id = v_request.id;

  return jsonb_build_object(
    'request_id',v_request.id,
    'member_id',v_request.member_id,
    'event_id',v_request.event_id,
    'status','cancelled'
  );
end;
$function$;

revoke all on function public.cancel_approved_event_absence_request(uuid,text) from public, anon;
grant execute on function public.cancel_approved_event_absence_request(uuid,text) to authenticated;
