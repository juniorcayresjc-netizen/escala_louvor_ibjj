const assert = require("node:assert/strict");
const crypto = require("node:crypto");
const fs = require("node:fs");
const vm = require("node:vm");
const { TextEncoder } = require("node:util");
const test = require("node:test");

const source = fs.readFileSync("script.js", "utf8");
const start = source.indexOf("const FULL_BACKUP_TABLES = [");
const end = source.indexOf("\nasync function exportBackup()", start);
assert.notEqual(start, -1, "a lista de tabelas do backup deve existir");
assert.notEqual(end, -1, "a função de exportação deve existir");
const helpersSource = source.slice(start, end);
const context = { TextEncoder, Uint8Array };
vm.runInNewContext(
  helpersSource + "\nglobalThis.backupHelpers={FULL_BACKUP_TABLES,validateFullBackupPayload,calculateFullBackupChecksum,verifyFullBackupChecksum,prepareFullBackupRestoreRequest};",
  context
);
const { FULL_BACKUP_TABLES, validateFullBackupPayload, calculateFullBackupChecksum, verifyFullBackupChecksum, prepareFullBackupRestoreRequest } = context.backupHelpers;
const subtle = crypto.webcrypto.subtle;

function validPayload(){
  const tables = Object.fromEntries(FULL_BACKUP_TABLES.map(name => [name, []]));
  const counts = Object.fromEntries(FULL_BACKUP_TABLES.map(name => [name, 0]));
  return {
    format: "escala-louvor-full-backup",
    schema_version: 1,
    generated_at: "2026-12-31T12:00:00.000Z",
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

test("rejeita formato desconhecido", () => {
  const payload = validPayload();
  payload.format = "formato-inventado";
  assert.throws(() => validateFullBackupPayload(payload), /Formato ou versão/);
});

test("rejeita versão desconhecida", () => {
  const payload = validPayload();
  payload.schema_version = 99;
  assert.throws(() => validateFullBackupPayload(payload), /versão/);
});

test("rejeita arquivo que declare incluir credenciais de autenticação", () => {
  const payload = validPayload();
  payload.authentication.included = true;
  assert.throws(() => validateFullBackupPayload(payload), /credenciais/);
});

test("gera checksum SHA-256 determinístico para o conteúdo do backup", async () => {
  const payload = validPayload();
  const first = await calculateFullBackupChecksum(payload, subtle);
  const second = await calculateFullBackupChecksum(payload, subtle);
  assert.match(first, /^[a-f0-9]{64}$/);
  assert.equal(first, second);
});

test("confirma checksum íntegro e rejeita alteração no conteúdo", async () => {
  const payload = validPayload();
  const backup = {
    ...payload,
    integrity: {
      algorithm: "SHA-256",
      checksum: await calculateFullBackupChecksum(payload, subtle)
    }
  };
  assert.equal(await verifyFullBackupChecksum(backup, subtle), true);
  backup.tables.members.push({ id: "alterado" });
  await assert.rejects(verifyFullBackupChecksum(backup, subtle), /integridade/);
});

test("rejeita checksum ausente", async () => {
  await assert.rejects(verifyFullBackupChecksum(validPayload(), subtle), /checksum SHA-256/);
});

test("rejeita algoritmo de checksum desconhecido", async () => {
  const backup = { ...validPayload(), integrity: { algorithm: "MD5", checksum: "abc" } };
  await assert.rejects(verifyFullBackupChecksum(backup, subtle), /checksum SHA-256/);
});


test("prepara payload compacto e checksum exatos para a RPC sem executar gravação", async () => {
  const payload = validPayload();
  const backup = {
    ...payload,
    integrity: {
      algorithm: "SHA-256",
      checksum: await calculateFullBackupChecksum(payload, subtle)
    }
  };
  const request = await prepareFullBackupRestoreRequest(backup, subtle);
  assert.equal(request.p_payload_text, JSON.stringify(payload));
  assert.equal(request.p_checksum, backup.integrity.checksum);
  assert.equal(
    request.p_checksum,
    crypto.createHash("sha256").update(request.p_payload_text, "utf8").digest("hex")
  );
  assert.equal("integrity" in JSON.parse(request.p_payload_text), false);
});

test("rejeita campos extras no envelope antes de preparar a RPC", async () => {
  const payload = { ...validPayload(), unexpected: true };
  const backup = {
    ...payload,
    integrity: {
      algorithm: "SHA-256",
      checksum: await calculateFullBackupChecksum(payload, subtle)
    }
  };
  await assert.rejects(
    prepareFullBackupRestoreRequest(backup, subtle),
    /campos ausentes ou inesperados/
  );
});

test("rejeita campos extras nas contagens", () => {
  const payload = validPayload();
  payload.counts.unexpected = 0;
  assert.throws(() => validateFullBackupPayload(payload), /11 tabelas e contagens/);
});
