\set ON_ERROR_STOP on

-- Cópia do gatilho ativo no Supabase hospedado, usada somente na fixture isolada.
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

drop trigger if exists trg_guard_absence_swap_request_update on public.absence_swap_requests;
create trigger trg_guard_absence_swap_request_update
before update on public.absence_swap_requests
for each row execute function public.guard_absence_swap_request_update();
