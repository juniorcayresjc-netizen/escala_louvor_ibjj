\set ON_ERROR_STOP on

-- Testa a lista de substitutos com o esquema descartável do workflow.
-- Membro A solicita Guitarra; B já ocupa Teclado; C está ausente; D não tem Guitarra.
insert into public.assignments(event_id,member_id,role_id) values
('40000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000001'),
('40000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000002','30000000-0000-4000-8000-000000000002');

insert into public.absence_period_requests(user_id,member_id,start_date,end_date,status)
values ('10000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000003',
        '2027-01-10','2027-01-20','approved');

select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000002',true);

do $$
declare
  v_count integer;
begin
  select count(*) into v_count
  from public.get_active_members_for_swap_role(
    '40000000-0000-4000-8000-000000000001',
    '30000000-0000-4000-8000-000000000001'
  );
  if v_count <> 0 then
    raise exception 'A lista incluiu integrante já escalado, ausente ou sem função compatível.';
  end if;
end;
$$;

-- Ao liberar B do evento e encerrar a ausência de C, ambos voltam a ser elegíveis.
delete from public.assignments
where event_id='40000000-0000-4000-8000-000000000001'
  and member_id='20000000-0000-4000-8000-000000000002';
delete from public.absence_period_requests
where member_id='20000000-0000-4000-8000-000000000003';

do $$
declare
  v_count integer;
begin
  select count(*) into v_count
  from public.get_active_members_for_swap_role(
    '40000000-0000-4000-8000-000000000001',
    '30000000-0000-4000-8000-000000000001'
  );
  if v_count <> 2 then
    raise exception 'A consulta não retornou os dois integrantes habilitados e livres; encontrados: %.', v_count;
  end if;
end;
$$;

select 'Filtro de substitutos ocupados e ausentes validado.' as result;
