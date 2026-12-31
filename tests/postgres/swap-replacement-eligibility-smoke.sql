\set ON_ERROR_STOP on

-- Move the event to a distant isolated date before inserting assignments,
-- so absence records from earlier smoke tests cannot block the fixture.
update public.events set event_date='2099-03-15'
where id='40000000-0000-4000-8000-000000000001';

-- A is the requesting member assigned to Guitarra in event 1.
-- B is qualified for Guitarra but already assigned to Teclado.
-- C is qualified for Guitarra but has an approved absence covering the event.
-- D is not qualified for Guitarra.
insert into public.assignments(event_id,member_id,role_id) values
('40000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000001'),
('40000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000002','30000000-0000-4000-8000-000000000002');


insert into public.absence_period_requests(user_id,member_id,start_date,end_date,reason,status)
values ('10000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000003',
        '2099-03-10','2099-03-20','Teste de elegibilidade','approved');

-- Keep the member identity for subsequent autocommit statements.
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000002',false);

do $$
begin
  if exists (
    select 1 from public.get_active_members_for_swap_role(
      '40000000-0000-4000-8000-000000000001',
      '30000000-0000-4000-8000-000000000001'
    ) eligible where eligible.id in (
      '20000000-0000-4000-8000-000000000002',
      '20000000-0000-4000-8000-000000000003'
    )
  ) then
    raise exception 'Integrante ocupado ou com ausência aprovada foi oferecido como substituto.';
  end if;
end;
$$;

-- Once B is no longer assigned and C's approved absence is removed,
-- both qualified members must become eligible.
delete from public.assignments
where event_id='40000000-0000-4000-8000-000000000001'
  and member_id='20000000-0000-4000-8000-000000000002';
delete from public.absence_period_requests
where member_id='20000000-0000-4000-8000-000000000003'
  and reason='Teste de elegibilidade';

select m.id,m.name,m.status,
  (select count(*) from public.member_roles mr where mr.member_id=m.id and mr.role_id='30000000-0000-4000-8000-000000000001') as guitar_role,
  (select count(*) from public.assignments a where a.event_id='40000000-0000-4000-8000-000000000001' and a.member_id=m.id) as event_assignments,
  (select count(*) from public.absence_period_requests ap where ap.member_id=m.id and ap.status='approved' and (select event_date from public.events where id='40000000-0000-4000-8000-000000000001') between ap.start_date and ap.end_date) as approved_periods,
  (select count(*) from public.absence_swap_requests ar where ar.member_id=m.id and ar.event_id='40000000-0000-4000-8000-000000000001' and ar.request_type='absence' and ar.status='approved' and ar.deleted_at is null) as approved_event_absences
from public.members m
where m.id in ('20000000-0000-4000-8000-000000000002','20000000-0000-4000-8000-000000000003')
order by m.id;

select id,name from public.get_active_members_for_swap_role(
  '40000000-0000-4000-8000-000000000001',
  '30000000-0000-4000-8000-000000000001'
);

do $
begin
  if (
    select count(*) from public.get_active_members_for_swap_role(
      '40000000-0000-4000-8000-000000000001',
      '30000000-0000-4000-8000-000000000001'
    ) eligible where eligible.id in (
      '20000000-0000-4000-8000-000000000002',
      '20000000-0000-4000-8000-000000000003'
    )
  ) <> 2 then
    raise exception 'Os integrantes liberados não voltaram à lista de substitutos.';
  end if;
end;
$$;

select 'Filtro de substitutos ocupados e ausentes validado.' as result;
