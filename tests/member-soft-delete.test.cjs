const assert = require("node:assert/strict");
const fs = require("node:fs");
const test = require("node:test");

const script = fs.readFileSync("script.js", "utf8");
const migration = fs.readFileSync(
  "supabase/migrations/20261230235000_member_soft_delete.sql",
  "utf8"
);

test("o diretório carrega os metadados de exclusão sem apagar nomes históricos", () => {
  assert.match(script, /select\("id,name,phone,status,notes,deleted_at,deleted_by"\)/);
  assert.match(script, /deleted_at:member\.deleted_at\|\|null/);
  assert.match(script, /db\.members=db\.members\.map\(m=>m\.id===id\?\{\.\.\.m,deleted_at:deletedAt\}:m\)/);
  assert.doesNotMatch(script, /db\.members=db\.members\.filter\(m=>m\.id!==id\)/);
});

test("integrante excluído não aparece na lista, painel, seleção manual ou geração automática", () => {
  assert.match(script, /stat-members"\)\.textContent=db\.members\.filter\(member=>!member\.deleted_at\)\.length/);
  assert.match(script, /db\.members\.filter\(m=>!m\.deleted_at/);
  assert.match(script, /member&&!member\.deleted_at&&member\.status==="Ativo"/);
  assert.match(script, /db\.members\.filter\(m=>!m\.deleted_at&&m\.roles\.includes\(role\)/);
  assert.match(script, /!m\.deleted_at&&m\.status==="Ativo"&&m\.roles\.includes\("Backing vocal"\)/);
});

test("o frontend usa somente a RPC para exclusão e não executa DELETE físico", () => {
  const start = script.indexOf("async function deleteMemberFromCloud(id)");
  const end = script.indexOf("\nfunction createWriteOperationId", start);
  assert.notEqual(start, -1);
  assert.notEqual(end, -1);
  const fn = script.slice(start, end);
  assert.match(fn, /rpc\("admin_delete_member"/);
  assert.doesNotMatch(fn, /\.from\("members"\)\.delete\(/);
});

test("migration preserva cadastro e bloqueia reativação e novas referências", () => {
  assert.match(migration, /add column if not exists deleted_at timestamptz/i);
  assert.match(migration, /add column if not exists deleted_by uuid/i);
  assert.match(migration, /set deleted_at=clock_timestamp\(\),deleted_by=auth\.uid\(\)/i);
  assert.match(migration, /where m\.id=p_member_id and m\.deleted_at is null/i);
  assert.match(migration, /reject_deleted_member_assignments/i);
  assert.match(migration, /reject_deleted_member_roles/i);
  assert.match(migration, /reject_deleted_member_absence_periods/i);
  assert.match(migration, /reject_deleted_member_swap_requests/i);
  assert.match(migration, /m\.deleted_at is null/i);
  assert.match(migration, /revoke delete on table public\.members/i);
  assert.doesNotMatch(migration, /delete from public\.members/i);
});
