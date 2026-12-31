const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");
const test = require("node:test");

const source = fs.readFileSync("script.js", "utf8");
const start = source.indexOf("const FULL_BACKUP_TABLES = [");
const end = source.indexOf("\nasync function exportBackup()", start);
assert.notEqual(start, -1, "a lista de tabelas do backup deve existir");
assert.notEqual(end, -1, "a função de exportação deve existir");
const helpersSource = source.slice(start, end);
const context = {};
vm.runInNewContext(helpersSource + "\nglobalThis.backupHelpers={FULL_BACKUP_TABLES,validateFullBackupPayload};", context);
const { FULL_BACKUP_TABLES, validateFullBackupPayload } = context.backupHelpers;

function validPayload(){
  const tables = Object.fromEntries(FULL_BACKUP_TABLES.map(name => [name, []]));
  const counts = Object.fromEntries(FULL_BACKUP_TABLES.map(name => [name, 0]));
  return {
    format: "escala-louvor-full-backup",
    schema_version: 1,
    tables,
    counts,
    authentication: { included: false }
  };
}

test("aceita backup completo com as 11 tabelas e contagens correspondentes", () => {
  assert.equal(FULL_BACKUP_TABLES.length, 11);
  assert.equal(validateFullBackupPayload(validPayload()), true);
});

test("rejeita backup que não contém todas as tabelas", () => {
  const payload = validPayload();
  delete payload.tables.members;
  assert.throws(() => validateFullBackupPayload(payload), /11 tabelas/);
});

test("rejeita contagem diferente da quantidade de registros", () => {
  const payload = validPayload();
  payload.tables.members.push({ id: "member-1" });
  assert.throws(() => validateFullBackupPayload(payload), /contagem de registros/);
});

test("rejeita formato ou versão desconhecidos", () => {
  const payload = validPayload();
  payload.schema_version = 99;
  assert.throws(() => validateFullBackupPayload(payload), /versão/);
});

test("rejeita arquivo que declare incluir credenciais de autenticação", () => {
  const payload = validPayload();
  payload.authentication.included = true;
  assert.throws(() => validateFullBackupPayload(payload), /credenciais/);
});
