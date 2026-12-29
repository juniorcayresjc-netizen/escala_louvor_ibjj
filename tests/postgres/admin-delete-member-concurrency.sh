#!/usr/bin/env bash
set -euo pipefail

export PGHOST=127.0.0.1
export PGPORT=5432
export PGUSER=postgres
export PGPASSWORD=postgres
export PGDATABASE=postgres

ADMIN_ID="10000000-0000-4000-8000-000000000001"
MEMBER_INSERT_WINS="20000000-0000-4000-8000-000000000014"
MEMBER_DELETE_WINS="20000000-0000-4000-8000-000000000015"
EVENT_ID="40000000-0000-4000-8000-000000000003"
ROLE_ID="30000000-0000-4000-8000-000000000001"
OUTPUT_FILE="$(mktemp)"
trap 'rm -f "$OUTPUT_FILE"' EXIT

# Corrida A: a gravação obtém o mutex primeiro. A exclusão espera e deve
# observar a assignment recém-confirmada, preservando o integrante.
(
  psql -X -v ON_ERROR_STOP=1 <<SQL
begin;
select set_config('request.jwt.claim.sub','$ADMIN_ID',false);
select id from public.members where id='$MEMBER_INSERT_WINS' for update;
select public.admin_add_event_assignment('$EVENT_ID','$MEMBER_INSERT_WINS','$ROLE_ID',null);
select pg_sleep(1.2);
commit;
SQL
) &
WRITER_PID=$!
sleep 0.2

if psql -X -v ON_ERROR_STOP=1 <<SQL >"$OUTPUT_FILE" 2>&1
select set_config('request.jwt.claim.sub','$ADMIN_ID',false);
select public.admin_delete_member('$MEMBER_INSERT_WINS');
SQL
then
  echo "A exclusão venceu indevidamente a corrida após a gravação confirmar." >&2
  wait "$WRITER_PID"
  exit 1
fi
grep -F "Exclusão bloqueada:" "$OUTPUT_FILE" >/dev/null || {
  cat "$OUTPUT_FILE" >&2
  echo "A exclusão não foi bloqueada pela assignment concorrente." >&2
  wait "$WRITER_PID"
  exit 1
}
wait "$WRITER_PID"

psql -X -v ON_ERROR_STOP=1 <<SQL
do \$\$
begin
  if not exists(select 1 from public.members where id='$MEMBER_INSERT_WINS') then
    raise exception 'O integrante foi apagado apesar da assignment concorrente.';
  end if;
  if (select count(*) from public.assignments
      where member_id='$MEMBER_INSERT_WINS' and event_id='$EVENT_ID')<>1 then
    raise exception 'A assignment concorrente não foi preservada.';
  end if;
end \$\$;
SQL

# Corrida B: a exclusão obtém o mutex primeiro. A montagem manual espera e,
# após o commit da exclusão, não pode recriar uma assignment órfã.
(
  psql -X -v ON_ERROR_STOP=1 <<SQL
begin;
select set_config('request.jwt.claim.sub','$ADMIN_ID',false);
select public.admin_delete_member('$MEMBER_DELETE_WINS');
select pg_sleep(1.2);
commit;
SQL
) &
DELETER_PID=$!
sleep 0.2

if psql -X -v ON_ERROR_STOP=1 <<SQL >"$OUTPUT_FILE" 2>&1
select set_config('request.jwt.claim.sub','$ADMIN_ID',false);
select public.admin_add_event_assignment('$EVENT_ID','$MEMBER_DELETE_WINS','$ROLE_ID',null);
SQL
then
  echo "A montagem manual criou assignment após a exclusão confirmar." >&2
  wait "$DELETER_PID"
  exit 1
fi
wait "$DELETER_PID"

psql -X -v ON_ERROR_STOP=1 <<SQL
do \$\$
begin
  if exists(select 1 from public.members where id='$MEMBER_DELETE_WINS') then
    raise exception 'A exclusão concorrente não foi confirmada.';
  end if;
  if exists(select 1 from public.assignments
      where member_id='$MEMBER_DELETE_WINS' and event_id='$EVENT_ID') then
    raise exception 'Foi criada assignment para integrante excluído.';
  end if;
end \$\$;
SQL


# Corrida C: a exclusão adquire FOR SHARE no perfil admin primeiro. A
# revogação de access_role deve aguardar o commit da exclusão autorizada.
(
  psql -X -v ON_ERROR_STOP=1 <<SQL
begin;
select set_config('request.jwt.claim.sub','$ADMIN_ID',false);
select public.admin_delete_member('20000000-0000-4000-8000-000000000017');
select pg_sleep(1.2);
commit;
SQL
) &
DELETE_AUTH_PID=$!
sleep 0.2

(
  psql -X -v ON_ERROR_STOP=1 <<SQL
update public.user_profiles set access_role='member' where id='$ADMIN_ID';
SQL
) &
REVOKE_PID=$!
wait "$DELETE_AUTH_PID"
wait "$REVOKE_PID"

psql -X -v ON_ERROR_STOP=1 <<SQL
do \$\$
begin
  if exists(select 1 from public.members where id='20000000-0000-4000-8000-000000000017') then
    raise exception 'A exclusão autorizada não foi concluída antes da revogação.';
  end if;
  if (select access_role from public.user_profiles where id='$ADMIN_ID') <> 'member' then
    raise exception 'A revogação de permissão não foi concluída após a exclusão.';
  end if;
end \$\$;
update public.user_profiles set access_role='admin' where id='$ADMIN_ID';
SQL

# Corrida D: a revogação vence primeiro. A função deve observar o perfil
# atualizado e negar a exclusão, sem remover o integrante.
(
  psql -X -v ON_ERROR_STOP=1 <<SQL
begin;
update public.user_profiles set access_role='member' where id='$ADMIN_ID';
select pg_sleep(1.2);
commit;
SQL
) &
REVOKE_FIRST_PID=$!
sleep 0.2

if psql -X -v ON_ERROR_STOP=1 <<SQL >"$OUTPUT_FILE" 2>&1
select set_config('request.jwt.claim.sub','$ADMIN_ID',false);
select public.admin_delete_member('20000000-0000-4000-8000-000000000016');
SQL
then
  echo "A exclusão foi permitida após revogação do perfil admin." >&2
  wait "$REVOKE_FIRST_PID"
  exit 1
fi
grep -F "Somente um administrador" "$OUTPUT_FILE" >/dev/null || {
  cat "$OUTPUT_FILE" >&2
  echo "A função falhou por motivo diferente da autorização revogada." >&2
  wait "$REVOKE_FIRST_PID"
  exit 1
}
wait "$REVOKE_FIRST_PID"

psql -X -v ON_ERROR_STOP=1 <<SQL
do \$\$
begin
  if not exists(select 1 from public.members where id='20000000-0000-4000-8000-000000000016') then
    raise exception 'O integrante foi apagado após revogação de permissão.';
  end if;
end \$\$;
update public.user_profiles set access_role='admin' where id='$ADMIN_ID';
SQL



# Corridas E-I: INSERTs com FK aguardam o FOR UPDATE da exclusão. Se a
# exclusão confirmar primeiro, a gravação falha por FK e não deixa órfãos.
run_fk_insert_race() {
  local member_id="$1"
  local label="$2"
  local insert_sql="$3"
  (
    psql -X -v ON_ERROR_STOP=1 <<SQL
begin;
select id from public.members where id='$member_id' for update;
select pg_sleep(1.0);
select set_config('request.jwt.claim.sub','$ADMIN_ID',false);
select public.admin_delete_member('$member_id');
commit;
SQL
  ) &
  local delete_pid=$!
  sleep 0.2
  if psql -X -v ON_ERROR_STOP=1 -c "$insert_sql" >"$OUTPUT_FILE" 2>&1; then
    echo "$label criou vínculo após a exclusão confirmar." >&2
    wait "$delete_pid"
    exit 1
  fi
  grep -Ei "foreign key constraint|violates foreign key" "$OUTPUT_FILE" >/dev/null || {
    cat "$OUTPUT_FILE" >&2
    echo "$label falhou por motivo diferente de FK." >&2
    wait "$delete_pid"
    exit 1
  }
  wait "$delete_pid"
  psql -X -v ON_ERROR_STOP=1 -c "select 1 / case when not exists(select 1 from public.members where id='$member_id') then 1 else 0 end"
}

run_fk_insert_race \
  "20000000-0000-4000-8000-000000000018" \
  "member_roles" \
  "insert into public.member_roles(member_id,role_id) values ('20000000-0000-4000-8000-000000000018','$ROLE_ID')"

run_fk_insert_race \
  "20000000-0000-4000-8000-000000000019" \
  "user_profiles" \
  "insert into public.user_profiles(id,member_id,access_role) values ('10000000-0000-4000-8000-000000000007','20000000-0000-4000-8000-000000000019','member')"

run_fk_insert_race \
  "20000000-0000-4000-8000-000000000020" \
  "absence_period_requests" \
  "insert into public.absence_period_requests(user_id,member_id,start_date,end_date,reason) values ('10000000-0000-4000-8000-000000000008','20000000-0000-4000-8000-000000000020','2027-02-01','2027-02-02','corrida FK')"

run_fk_insert_race \
  "20000000-0000-4000-8000-000000000021" \
  "absence_swap_requests.member_id" \
  "insert into public.absence_swap_requests(user_id,member_id,event_id,request_type,status) values ('10000000-0000-4000-8000-000000000009','20000000-0000-4000-8000-000000000021','$EVENT_ID','absence','pending')"

run_fk_insert_race \
  "20000000-0000-4000-8000-000000000022" \
  "absence_swap_requests.replacement_member_id" \
  "insert into public.absence_swap_requests(user_id,member_id,event_id,request_type,status,replacement_member_id) values ('10000000-0000-4000-8000-000000000010','20000000-0000-4000-8000-000000000001','$EVENT_ID','swap','pending','20000000-0000-4000-8000-000000000022')"


echo "admin-delete-member-concurrency: PASS"
