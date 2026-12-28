#!/usr/bin/env bash
set -euo pipefail

export PGHOST=127.0.0.1
export PGPORT=5432
export PGUSER=postgres
export PGPASSWORD=postgres
export PGDATABASE=postgres

ADMIN_ID="10000000-0000-4000-8000-000000000001"
MEMBER_C_ID="20000000-0000-4000-8000-000000000003"
MEMBER_C_USER="10000000-0000-4000-8000-000000000004"
ROLE_ID="30000000-0000-4000-8000-000000000001"
EVENT_A="40000000-0000-4000-8000-000000000003"
EVENT_B="40000000-0000-4000-8000-000000000004"

new_request() {
  local start_date="$1"
  local end_date="$2"
  psql -X -Atq -v ON_ERROR_STOP=1 -c "select set_config('request.jwt.claim.sub','$MEMBER_C_USER',false); select public.create_absence_period_request('$start_date','$end_date','Teste concorrente');" | tail -n 1
}

assert_counts() {
  local event_id="$1"
  local archive_expected="$2"
  local active_expected="$3"
  local counts
  counts="$(psql -X -Atq -v ON_ERROR_STOP=1 -c "select (select count(*) from public.absence_period_assignment_archive where event_id='$event_id')||':'||(select count(*) from public.assignments where event_id='$event_id' and member_id='$MEMBER_C_ID');")"
  [[ "$counts" == "$archive_expected:$active_expected" ]] || {
    echo "Resultado inesperado para $event_id: $counts (esperado $archive_expected:$active_expected)" >&2
    exit 1
  }
}

# Corrida 1: a RPC de inclusão obtém evento e integrante primeiro. A aprovação
# deve esperar e, depois do commit, arquivar e remover a participação.
REQUEST_A="$(new_request 2027-01-10 2027-01-16)"
(
  psql -X -v ON_ERROR_STOP=1 <<SQL
begin;
select set_config('request.jwt.claim.sub','$ADMIN_ID',false);
select public.admin_add_event_assignment('$EVENT_A','$MEMBER_C_ID','$ROLE_ID',null);
select pg_sleep(1.5);
commit;
SQL
) &
INSERT_PID=$!
sleep 0.25
psql -X -v ON_ERROR_STOP=1 <<SQL
select set_config('request.jwt.claim.sub','$ADMIN_ID',false);
select public.review_absence_period_request('$REQUEST_A','approved','Aprovado em corrida com INSERT');
SQL
wait "$INSERT_PID"
assert_counts "$EVENT_A" 1 0

# Corrida 2: aprovação segura o lock do integrante primeiro. A RPC de inclusão
# deve esperar e falhar ao continuar, porque a ausência já estará aprovada.
REQUEST_B="$(new_request 2027-01-20 2027-01-22)"
(
  psql -X -v ON_ERROR_STOP=1 <<SQL
begin;
select id from public.members where id='$MEMBER_C_ID' for update;
select set_config('request.jwt.claim.sub','$ADMIN_ID',false);
select public.review_absence_period_request('$REQUEST_B','approved','Aprovado antes do INSERT');
select pg_sleep(1.5);
commit;
SQL
) &
APPROVAL_PID=$!
sleep 0.25
if psql -X -v ON_ERROR_STOP=1 <<SQL
select set_config('request.jwt.claim.sub','$ADMIN_ID',false);
select public.admin_add_event_assignment('$EVENT_B','$MEMBER_C_ID','$ROLE_ID',null);
SQL
then
  echo "RPC de inclusão concorrente foi aceita após a aprovação; esperado bloqueio." >&2
  wait "$APPROVAL_PID"
  exit 1
else
  echo "RPC de inclusão concorrente bloqueada como esperado."
fi
wait "$APPROVAL_PID"
assert_counts "$EVENT_B" 0 0

echo "absence-period-concurrency: PASS"
