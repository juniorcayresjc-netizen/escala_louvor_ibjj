#!/usr/bin/env bash
set -euo pipefail

export PGHOST=127.0.0.1 PGPORT=5432 PGUSER=postgres PGPASSWORD=postgres PGDATABASE=postgres
ADMIN_ID="10000000-0000-4000-8000-000000000001"
MEMBER_INSERT_WINS="20000000-0000-4000-8000-000000000014"
MEMBER_DELETE_WINS="20000000-0000-4000-8000-000000000015"
EVENT_ID="40000000-0000-4000-8000-000000000003"
ROLE_ID="30000000-0000-4000-8000-000000000001"
OUTPUT_FILE="$(mktemp)"
trap 'rm -f "$OUTPUT_FILE"' EXIT

# Corrida A: uma atribuição já está adquirindo o bloqueio compartilhado.
# A exclusão espera e depois preserva a atribuição existente.
(
  psql -X -v ON_ERROR_STOP=1 <<SQL
begin;
select id from public.members where id='$MEMBER_INSERT_WINS' for share;
select set_config('request.jwt.claim.sub','$ADMIN_ID',false);
select public.admin_add_event_assignment('$EVENT_ID','$MEMBER_INSERT_WINS','$ROLE_ID',null);
select pg_sleep(1.0);
commit;
SQL
) &
WRITER_PID=$!
sleep 0.2
psql -X -v ON_ERROR_STOP=1 <<SQL
select set_config('request.jwt.claim.sub','$ADMIN_ID',false);
select public.admin_delete_member('$MEMBER_INSERT_WINS');
SQL
wait "$WRITER_PID"
psql -X -v ON_ERROR_STOP=1 <<SQL
do \$\$
begin
  if not exists(select 1 from public.members where id='$MEMBER_INSERT_WINS' and deleted_at is not null) then
    raise exception 'A exclusão lógica concorrente não foi confirmada.';
  end if;
  if not exists(select 1 from public.assignments where member_id='$MEMBER_INSERT_WINS' and event_id='$EVENT_ID') then
    raise exception 'A atribuição anterior à exclusão não foi preservada.';
  end if;
end
\$\$;
SQL

# Corrida B: a exclusão obtém o bloqueio primeiro. A nova atribuição aguarda
# e deve ser recusada pelo trigger depois que deleted_at for confirmado.
(
  psql -X -v ON_ERROR_STOP=1 <<SQL
begin;
select set_config('request.jwt.claim.sub','$ADMIN_ID',false);
select public.admin_delete_member('$MEMBER_DELETE_WINS');
select pg_sleep(1.0);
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
  echo "A montagem manual criou assignment após a exclusão lógica." >&2
  wait "$DELETER_PID"
  exit 1
fi
grep -F "Este integrante foi excluído" "$OUTPUT_FILE" >/dev/null || {
  cat "$OUTPUT_FILE" >&2
  echo "A nova atribuição não foi bloqueada pelo trigger." >&2
  wait "$DELETER_PID"
  exit 1
}
wait "$DELETER_PID"
psql -X -v ON_ERROR_STOP=1 <<SQL
do \$\$
begin
  if not exists(select 1 from public.members where id='$MEMBER_DELETE_WINS' and deleted_at is not null) then
    raise exception 'A exclusão lógica não foi preservada.';
  end if;
  if exists(select 1 from public.assignments where member_id='$MEMBER_DELETE_WINS' and event_id='$EVENT_ID') then
    raise exception 'Foi criada uma atribuição nova para integrante excluído.';
  end if;
end
\$\$;
SQL

echo "admin-soft-delete-member-concurrency: PASS"
