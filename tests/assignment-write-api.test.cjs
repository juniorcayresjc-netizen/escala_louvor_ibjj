const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

const source = fs.readFileSync(path.join(__dirname, "..", "script.js"), "utf8");

test("toda escrita de eventos usa a API transacional", () => {
  assert.doesNotMatch(
    source,
    /\.from\(["']events["']\)\s*\.(?:insert|upsert|update|delete)\b/,
    "script.js não pode gravar diretamente na tabela events"
  );
  assert.match(source, /rpc\(["']admin_upsert_event["']/);
  assert.match(source, /rpc\(["']admin_delete_event["']/);
  assert.match(source, /rpc\(["']admin_create_schedules_batch["']/);
});

test("toda escrita de participações usa a API transacional", () => {
  assert.doesNotMatch(
    source,
    /\.from\(["']assignments["']\)\s*\.(?:insert|upsert|update|delete)\b/,
    "script.js não pode gravar diretamente na tabela assignments"
  );
  assert.match(source, /rpc\(["']admin_add_event_assignment["']/);
  assert.match(source, /rpc\(["']admin_remove_event_assignment["']/);
  assert.match(source, /rpc\(["']admin_review_member_request["']/);
});

test("geração automática mantém a mesma chave de idempotência ao repetir a prévia", () => {
  assert.match(source, /let automaticPreviewOperationId=null/);
  assert.match(source, /p_operation_id:automaticPreviewOperationId/);
  assert.match(source, /automaticPreviewOperationId=createWriteOperationId\(\)/);
  assert.match(source, /automaticPreviewOperationId=null/);
});

test("criação de evento usa UUID do cliente para permitir repetição segura", () => {
  assert.match(source, /if\(!isCloudUuid\(event\.id\)\)event\.id=createWriteOperationId\(\)/);
  assert.match(source, /p_event_id:event\.id/);
});

test("seleciona automaticamente o único substituto elegível com confirmação", () => {
  assert.match(source, /if\(memberSwapOptions\.length===1\)\{[\s\S]*?selected=memberSwapOptions\[0\][\s\S]*?confirm\([\s\S]*?selected\.name/);
  assert.match(source, /replacementId = selected\.id/);
  assert.match(source, /const choice = prompt\([\s\S]*?selected = memberSwapOptions\[Number\(choice\)-1\]/);
});

test("montagem manual sincroniza o par Jairo/Tiane pelo backend", () => {
  assert.match(source, /p_partner_role_id:partnerRoleId/);
  assert.match(source, /await loadCloudEvents\(\);\s*saveDB\(\);\s*renderAssignments\(\);/);
});
