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

echo "admin-delete-member-concurrency: PASS"
