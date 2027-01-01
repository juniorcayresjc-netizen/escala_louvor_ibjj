\set ON_ERROR_STOP on

-- Contrato da regra centralizada de rodízio Jairo/Tiane.
-- Executar somente depois da fixture, dos drafts e das migrations do workflow,
-- em PostgreSQL descartável. Este arquivo não acessa o projeto Supabase hospedado.

-- Este helper já existe no Supabase hospedado. A fixture mínima não o cria,
-- então o contrato define uma réplica fiel para exercitar os dois tipos de ausência.
create or replace function public.member_has_approved_absence(
  p_member_id uuid,
  p_event_id uuid,
  p_event_date date
)
returns boolean
language sql
stable
set search_path = ''
as $function$
  select
    exists (
      select 1
      from public.absence_period_requests apr
      where apr.member_id=p_member_id
        and apr.status='approved'
        and p_event_date between apr.start_date and apr.end_date
    )
    or exists (
      select 1
      from public.absence_swap_requests asr
      where asr.member_id=p_member_id
        and asr.event_id=p_event_id
        and asr.request_type='absence'
        and asr.status='approved'
        and asr.deleted_at is null
    );
$function$;

-- Bloco de verificações do contrato de rodízio.
do $$
declare
  fn text;
begin
  if to_regprocedure('public.is_pair_rotation_date(date)') is null then
    raise exception 'Falta a função central public.is_pair_rotation_date(date).';
  end if;

  if not public.is_pair_rotation_date(date '2027-01-03')
     or public.is_pair_rotation_date(date '2027-02-07')
     or public.is_pair_rotation_date(date '2027-01-17')
     or not public.is_pair_rotation_date(date '2027-02-14')
     or not public.is_pair_rotation_date(date '2027-02-18')
     or public.is_pair_rotation_date(date '2027-02-21')
     or not public.is_pair_rotation_date(date '2027-02-18')
     or public.is_pair_rotation_date(date '2027-02-21') then
    raise exception 'A função central não respeita domingos de três em três semanas e a quinta correspondente.';
  end if;

  if not exists(select 1 from pg_trigger
    where tgrelid='public.assignments'::regclass
      and tgname='guard_pair_rotation_assignment' and not tgisinternal) then
    raise exception 'A inclusão manual e o lote não possuem proteção central de participações.';
  end if;

  if not exists(select 1 from pg_trigger
    where tgrelid='public.events'::regclass
      and tgname='guard_pair_rotation_event_date' and not tgisinternal) then
    raise exception 'A edição de data do evento não possui proteção central do rodízio.';
  end if;

  fn := pg_get_functiondef('public.admin_create_schedules_batch(uuid,jsonb)'::regprocedure);
  if position('is_pair_rotation_date' in fn)=0 then
    raise exception 'A geração em lote não consulta a regra central do rodízio.';
  end if;

  if to_regprocedure('public.admin_validate_event_pair_rotation(uuid)') is null then
    raise exception 'Falta a validação final da montagem manual.';
  end if;
end $$;

select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',false);

insert into public.events(id,name,event_type,event_date,event_time)
values
 ('60000000-0000-4000-8000-000000000001','Teste domingo de descanso','Culto','2027-02-07','19:00'),
 ('60000000-0000-4000-8000-000000000002','Teste domingo do rodízio','Culto','2027-02-14','19:00'),
 ('60000000-0000-4000-8000-000000000003','Teste quinta correspondente','Culto','2027-02-18','20:00'),
 ('60000000-0000-4000-8000-000000000004','Teste domingo fora do ciclo','Culto','2027-02-21','19:00'),
 ('60000000-0000-4000-8000-000000000005','Teste montagem incompleta','Culto','2027-03-07','19:00'),
 ('60000000-0000-4000-8000-000000000006','Teste ausência pontual do par','Culto','2027-02-14','19:00');

-- Inclusão manual: a dupla não pode ser escalada em domingo de descanso.
do $$
declare blocked boolean:=false;
begin
  begin
    perform public.admin_add_event_assignment(
      '60000000-0000-4000-8000-000000000001',
      '20000000-0000-4000-8000-000000000005',
      '30000000-0000-4000-8000-000000000001',
      '30000000-0000-4000-8000-000000000002');
  exception when raise_exception then
    blocked:=true;
  end;
  if not blocked then
    raise exception 'A inclusão manual aceitou Jairo e Tiane em domingo de descanso.';
  end if;
  if exists(select 1 from public.assignments
    where event_id='60000000-0000-4000-8000-000000000001') then
    raise exception 'A tentativa manual inválida deixou participações gravadas.';
  end if;
end $$;

-- A exceção de ausência aprovada continua permitindo somente o integrante disponível.
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000005',false);
select public.create_absence_period_request(
  '2027-02-07','2027-02-07','Ausência isolada para teste do rodízio') as pair_absence_id \gset
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',false);
select public.review_absence_period_request(:'pair_absence_id'::uuid,'approved','Aprovada no teste isolado');
select public.admin_add_event_assignment(
  '60000000-0000-4000-8000-000000000001',
  '20000000-0000-4000-8000-000000000006',
  '30000000-0000-4000-8000-000000000002',
  null);

do $pair$
begin
  if (select count(*) from public.assignments
      where event_id='60000000-0000-4000-8000-000000000001')<>1
     or not exists(select 1 from public.assignments
       where event_id='60000000-0000-4000-8000-000000000001'
         and member_id='20000000-0000-4000-8000-000000000006') then
    raise exception 'A ausência aprovada não permitiu escalar somente o integrante disponível.';
  end if;
end $pair$;

-- Ausência pontual aprovada também deve liberar somente o integrante disponível.
insert into public.absence_swap_requests(
  id,user_id,member_id,event_id,request_type,status
) values (
  '70000000-0000-4000-8000-000000000006',
  '10000000-0000-4000-8000-000000000006',
  '20000000-0000-4000-8000-000000000006',
  '60000000-0000-4000-8000-000000000006',
  'absence','approved'
);

select public.admin_add_event_assignment(
  '60000000-0000-4000-8000-000000000006',
  '20000000-0000-4000-8000-000000000005',
  '30000000-0000-4000-8000-000000000001',
  null);

do $event_absence$
declare blocked boolean:=false;
begin
  begin
    perform public.admin_add_event_assignment(
      '60000000-0000-4000-8000-000000000006',
      '20000000-0000-4000-8000-000000000006',
      '30000000-0000-4000-8000-000000000002',
      null);
  exception when raise_exception then
    blocked:=true;
  end;
  if not blocked then
    raise exception 'A inclusão manual escalou integrante com ausência pontual aprovada.';
  end if;
  if public.admin_validate_event_pair_rotation('60000000-0000-4000-8000-000000000006') is distinct from true then
    raise exception 'A validação final não reconheceu a ausência pontual aprovada.';
  end if;
end $event_absence$;

-- A inclusão manual é permitida no domingo previsto e na quinta correspondente.
select public.admin_add_event_assignment(
  '60000000-0000-4000-8000-000000000002',
  '20000000-0000-4000-8000-000000000005',
  '30000000-0000-4000-8000-000000000001',
  '30000000-0000-4000-8000-000000000002');

select public.admin_add_event_assignment(
  '60000000-0000-4000-8000-000000000003',
  '20000000-0000-4000-8000-000000000005',
  '30000000-0000-4000-8000-000000000001',
  '30000000-0000-4000-8000-000000000002');

do $$
begin
  if (select count(*) from public.assignments
      where event_id in ('60000000-0000-4000-8000-000000000002',
                         '60000000-0000-4000-8000-000000000003'))<>4 then
    raise exception 'A inclusão manual não preservou o par nas datas permitidas.';
  end if;
end $$;

-- Duplicatas antigas excluídas logicamente não podem participar da resolução do par.
insert into public.members(id,name,status,deleted_at)
values
 ('20000000-0000-4000-8000-000000000009','Jairo','Inativo',now()),
 ('20000000-0000-4000-8000-000000000010','Tiane','Inativo',now());

do $soft_deleted_pair$
declare
  fn text;
  pair_count integer;
begin
  select count(*) into pair_count
  from public.members m
  where m.deleted_at is null
    and lower(trim(m.name)) in ('jairo','tiane');
  if pair_count<>2 then
    raise exception 'O cadastro ativo do par não foi resolvido corretamente.';
  end if;

  fn := pg_get_functiondef('public.guard_pair_rotation_assignment()'::regprocedure);
  if position('deleted_at is null' in fn)=0 then
    raise exception 'O trigger de participações não ignora integrantes excluídos logicamente.';
  end if;

  fn := pg_get_functiondef('public.guard_pair_rotation_event_date()'::regprocedure);
  if position('deleted_at is null' in fn)=0 then
    raise exception 'O trigger de data do evento não ignora integrantes excluídos logicamente.';
  end if;

  fn := pg_get_functiondef('public.admin_create_schedules_batch(uuid,jsonb)'::regprocedure);
  if position('deleted_at is null' in fn)=0 then
    raise exception 'A geração em lote não ignora integrantes excluídos logicamente.';
  end if;

  if public.admin_validate_event_pair_rotation('60000000-0000-4000-8000-000000000002') is distinct from true then
    raise exception 'Integrantes excluídos logicamente interferiram na validação do rodízio.';
  end if;
end $soft_deleted_pair$;

-- Nomes duplicados entre integrantes ativos não podem ser resolvidos arbitrariamente.
do $duplicate_pair_names$
declare
  fn text;
  blocked boolean:=false;
begin
  fn := pg_get_functiondef('public.guard_pair_rotation_assignment()'::regprocedure);
  if position('v_member_name_count' in fn)=0
     or position('v_partner_name_count' in fn)=0 then
    raise exception 'O trigger de participações não verifica a unicidade dos dois nomes ativos.';
  end if;

  fn := pg_get_functiondef('public.guard_pair_rotation_event_date()'::regprocedure);
  if position('v_jairo_count' in fn)=0
     or position('v_tiane_count' in fn)=0 then
    raise exception 'O trigger de data não verifica separadamente a unicidade de Jairo e Tiane.';
  end if;

  fn := pg_get_functiondef('public.admin_validate_event_pair_rotation(uuid)'::regprocedure);
  if position('v_jairo_count' in fn)=0
     or position('v_tiane_count' in fn)=0 then
    raise exception 'A validação final não verifica separadamente a unicidade de Jairo e Tiane.';
  end if;

  fn := pg_get_functiondef('public.admin_create_schedules_batch(uuid,jsonb)'::regprocedure);
  if position('v_jairo_count' in fn)=0
     or position('v_tiane_count' in fn)=0 then
    raise exception 'A geração em lote não verifica separadamente a unicidade de Jairo e Tiane.';
  end if;

  -- Com duas pessoas chamadas Jairo e nenhuma Tiane, o total continua sendo
  -- dois. A validação deve rejeitar a composição incorreta, não apenas contar.
  update public.members
  set deleted_at=now()
  where id='20000000-0000-4000-8000-000000000006';
  insert into public.members(id,name,status,deleted_at)
  values ('20000000-0000-4000-8000-000000000011','Jairo','Ativo',null);

  begin
    perform public.admin_validate_event_pair_rotation('60000000-0000-4000-8000-000000000001');
  exception when raise_exception then
    blocked:=true;
  end;
  if not blocked then
    raise exception 'A validação final aceitou dois Jairos ativos e nenhuma Tiane.';
  end if;

  delete from public.members where id='20000000-0000-4000-8000-000000000011';
  update public.members
  set deleted_at=null
  where id='20000000-0000-4000-8000-000000000006';

  -- O trigger de atribuições também deve recusar um parceiro ambíguo.
  insert into public.members(id,name,status,deleted_at)
  values ('20000000-0000-4000-8000-000000000012','Tiane','Ativo',null);
  blocked:=false;
  begin
    perform public.admin_add_event_assignment(
      '60000000-0000-4000-8000-000000000005',
      '20000000-0000-4000-8000-000000000005',
      '30000000-0000-4000-8000-000000000001',
      null);
  exception when raise_exception then
    blocked:=true;
  end;
  if not blocked then
    raise exception 'O trigger aceitou um par com duas Tiane ativas.';
  end if;
  if exists(select 1 from public.assignments
    where event_id='60000000-0000-4000-8000-000000000005') then
    raise exception 'A tentativa com nome duplicado deixou participação gravada.';
  end if;
  delete from public.members where id='20000000-0000-4000-8000-000000000012';
end $duplicate_pair_names$;

-- Conclusão manual exige equipe completa no domingo do rodízio,
-- permite o membro disponível na exceção de ausência e aceita a quinta correspondente.
do $$
declare blocked boolean:=false;
begin
  if public.admin_validate_event_pair_rotation('60000000-0000-4000-8000-000000000001') is distinct from true
     or public.admin_validate_event_pair_rotation('60000000-0000-4000-8000-000000000002') is distinct from true
     or public.admin_validate_event_pair_rotation('60000000-0000-4000-8000-000000000003') is distinct from true then
    raise exception 'A validação final rejeitou uma equipe válida ou a exceção de ausência aprovada.';
  end if;
  begin
    perform public.admin_validate_event_pair_rotation('60000000-0000-4000-8000-000000000005');
  exception when raise_exception then
    blocked:=true;
  end;
  if not blocked then
    raise exception 'A conclusão manual aceitou uma escala prevista do rodízio sem Jairo e Tiane.';
  end if;
end $$;

-- Alterar a data de evento com o par para domingo fora do ciclo deve falhar
-- e reverter integralmente a alteração.
do $$
declare blocked boolean:=false;
begin
  begin
    perform public.admin_upsert_event(
      '60000000-0000-4000-8000-000000000002',
      'Tentativa de mover evento','Culto','2027-02-21','19:00',null,null);
  exception when raise_exception then
    blocked:=true;
  end;
  if not blocked then
    raise exception 'A edição de evento permitiu manter o par em domingo fora do ciclo.';
  end if;
  if (select event_date from public.events
      where id='60000000-0000-4000-8000-000000000002')<>date '2027-02-14' then
    raise exception 'A edição inválida alterou a data do evento.';
  end if;
end $$;

-- O lote também deve rejeitar a dupla em domingo fora do ciclo e fazer rollback.
do $$
declare payload jsonb; blocked boolean:=false;
begin
  payload:=jsonb_build_array(jsonb_build_object(
    'client_ref','rotation-off-cycle',
    'name','Lote fora do ciclo',
    'event_type','Culto',
    'event_date','2027-02-21',
    'event_time','19:00',
    'assignments',jsonb_build_array(
      jsonb_build_object('member_id','20000000-0000-4000-8000-000000000005',
                         'role_id','30000000-0000-4000-8000-000000000001'),
      jsonb_build_object('member_id','20000000-0000-4000-8000-000000000006',
                         'role_id','30000000-0000-4000-8000-000000000002')
    )
  ));
  begin
    perform public.admin_create_schedules_batch(
      '60000000-0000-4000-8000-000000000005',payload);
  exception when raise_exception then
    blocked:=true;
  end;
  if not blocked then
    raise exception 'O lote aceitou Jairo e Tiane em domingo fora do ciclo.';
  end if;
  if exists(select 1 from public.events where name='Lote fora do ciclo')
     or exists(select 1 from public.assignment_write_operations
       where operation_id='60000000-0000-4000-8000-000000000005') then
    raise exception 'O lote inválido não foi revertido integralmente.';
  end if;
end $$;

select 'pair-rotation-contract: PASS' as result;
