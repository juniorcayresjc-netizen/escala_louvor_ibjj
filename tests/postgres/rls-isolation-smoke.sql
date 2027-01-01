\set ON_ERROR_STOP on
-- Perfil: cada integrante lê apenas o próprio perfil; admin lê todos.
set role authenticated;
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000002',false);
do $$ begin
 if (select count(*) from public.user_profiles)<>1 then raise exception 'Integrante leu perfil alheio.'; end if;
 if (select count(*) from public.absence_period_requests)<>1 then raise exception 'Integrante leu ausência prolongada alheia.'; end if;
 if (select count(*) from public.absence_swap_requests)<>2 then raise exception 'Visibilidade de solicitações do autor/substituto divergiu.'; end if;
 if (select count(*) from public.members)<>0 then raise exception 'Integrante leu tabela members diretamente.'; end if;
 if (select count(*) from public.member_roles)<>0 then raise exception 'Integrante leu member_roles diretamente.'; end if;
 if (select count(*) from public.assignments)<>0 then raise exception 'Integrante leu assignments diretamente.'; end if;
 if (select count(*) from public.events)<>1 then raise exception 'Integrante não leu eventos públicos.'; end if;
 if (select count(*) from public.roles)<>1 then raise exception 'Integrante não leu funções públicas.'; end if;
end $$;
reset role;

-- Outro integrante não vê solicitações próprias do membro A, salvo quando é substituto.
set role authenticated;
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000003',false);
do $$ begin
 if (select count(*) from public.user_profiles)<>1 then raise exception 'Membro B leu perfil alheio.'; end if;
 if (select count(*) from public.absence_period_requests)<>1 then raise exception 'Membro B leu ausência alheia.'; end if;
 if (select count(*) from public.absence_swap_requests)<>1 then raise exception 'Membro B viu solicitação fora de seu escopo.'; end if;
end $$;
reset role;

-- Admin vê todos os perfis e solicitações e pode gerenciar tabelas administrativas.
set role authenticated;
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',false);
do $$ begin
 if (select count(*) from public.user_profiles)<>3 then raise exception 'Admin não leu todos os perfis.'; end if;
 if (select count(*) from public.absence_period_requests)<>2 then raise exception 'Admin não leu todas as ausências.'; end if;
 if (select count(*) from public.absence_swap_requests)<>2 then raise exception 'Admin não leu todas as trocas.'; end if;
 if (select count(*) from public.members)<>2 then raise exception 'Admin não gerenciou integrantes.'; end if;
 if (select count(*) from public.assignments)<>1 then raise exception 'Admin não leu escalas.'; end if;
end $$;
reset role;

-- Usuário sem sessão não recebe linhas autenticadas.
set role authenticated;
select set_config('request.jwt.claim.sub','',false);
do $$ begin
 if (select count(*) from public.user_profiles)<>0 then raise exception 'Sessão vazia leu perfis.'; end if;
 if (select count(*) from public.absence_period_requests)<>0 then raise exception 'Sessão vazia leu ausências.'; end if;
 if (select count(*) from public.absence_swap_requests)<>0 then raise exception 'Sessão vazia leu trocas.'; end if;
end $$;
reset role;

select 'rls-member-isolation-smoke: PASS' as result;
