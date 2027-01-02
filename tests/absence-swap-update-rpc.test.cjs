const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");
const test = require("node:test");

const source = fs.readFileSync("script.js", "utf8");
const start = source.indexOf("async function softDeleteRequest(");
const end = source.indexOf("\nfunction renderMemberRequests()", start);
assert.notEqual(start, -1, "softDeleteRequest deve existir");
assert.notEqual(end, -1, "limite das funções de solicitação deve existir");
const functionsSource = source.slice(start, end);

function makeContext({currentUserRole = "member", rpcError = null} = {}) {
  const calls = [];
  const context = {
    confirm: () => true,
    alert: () => {},
    currentUserRole,
    refreshMemberScheduleRequests: async () => {},
    renderMemberSchedule: () => {},
    renderMemberRequests: () => {},
    refreshMemberPendingAlert: async () => {},
    renderAdminRequests: () => {},
    window: {
      supabaseClient: {
        rpc: async (name, args) => {
          calls.push({name, args});
          return {error: rpcError};
        }
      }
    }
  };
  vm.runInNewContext(functionsSource, context);
  return {context, calls};
}

test("soft delete usa RPC e não envia identidade ou papel confiados ao navegador", async () => {
  const {context, calls} = makeContext();
  await context.softDeleteRequest({id: "request-1", user_id: "user-1"}, "creator");
  assert.equal(calls.length, 1);
  assert.equal(calls[0].name, "soft_delete_absence_swap_request");
  assert.deepEqual(JSON.parse(JSON.stringify(calls[0].args)), {
    p_request_id: "request-1"
  });
});

test("resposta do substituto usa RPC com somente ID e decisão permitida", async () => {
  const {context, calls} = makeContext();
  await context.respondToSwapRequest("request-2", "accepted");
  assert.equal(calls.length, 1);
  assert.equal(calls[0].name, "respond_to_absence_swap_request");
  assert.deepEqual(JSON.parse(JSON.stringify(calls[0].args)), {
    p_request_id: "request-2",
    p_response: "accepted"
  });
});

test("resposta inválida não chama o backend", async () => {
  const {context, calls} = makeContext();
  await context.respondToSwapRequest("request-3", "approved");
  assert.equal(calls.length, 0);
});

test("frontend não executa UPDATE direto em absence_swap_requests", () => {
  assert.doesNotMatch(
    source,
    /\.from\(["']absence_swap_requests["']\)\s*\.update\s*\(/,
    "alterações de solicitações devem passar pelas RPCs protegidas"
  );
});

test("solicitante e substituto recebem exclusão conforme a etapa da troca", () => {
  assert.match(source, /if\(treatedSwap && isCreator\)/,
    "o solicitante pode excluir logicamente uma troca já tratada");
  assert.match(source, /if\(treatedSwap && isReplacement && request\.status === "approved"\)/,
    "o substituto só recebe exclusão após aprovação administrativa");
  assert.match(source, /data-action="admin-cancel-request"/,
    "a administração recebe a ação de cancelamento antes da tratativa");
  assert.match(source, /\["pending","awaiting_substitute","declined_by_substitute"\]\.includes\(request\.status\)/,
    "o cancelamento administrativo só aparece antes da decisão");
});

test("detalhes da troca permanecem visíveis após aprovação para os dois envolvidos", () => {
  assert.match(source, /member:members!absence_swap_requests_member_id_fkey\(name\)/,
    "o nome do solicitante deve vir do relacionamento persistente");
  assert.match(source, /replacement:members!absence_swap_requests_replacement_member_id_fkey\(name\)/,
    "o nome do substituto deve vir do relacionamento persistente");
  assert.match(source, /const isSwapParticipant = request\.request_type === "swap" && \(isCreator \|\| isReplacement\)/,
    "solicitante e substituto devem receber os detalhes da troca");
  for (const field of ["Solicitante:", "Substituto:", "Evento:", "Data:", "Horário:", "Função:"]) {
    assert.ok(source.includes(field), "detalhe ausente na tela: " + field);
  }
});

test("RPC de aprovação mantém bloqueios para serializar decisões e transferências concorrentes", () => {
  const draft = fs.readFileSync(
    "supabase/drafts/202701020001_secure_absence_swap_request_updates_draft.sql",
    "utf8"
  );
  assert.match(draft, /where r\.id\s*=\s*p_request_id[\s\S]{0,120}for update/i,
    "a solicitação precisa ser bloqueada durante a decisão");
  assert.match(draft, /where m\.id in \([\s\S]{0,350}order by m\.id\s+for update/i,
    "os integrantes envolvidos precisam ser bloqueados em ordem estável");
  assert.match(draft, /where a\.id\s*=\s*v_assignment_id[\s\S]{0,100}for update/i,
    "a participação original precisa ser bloqueada antes da transferência");
  assert.match(draft, /update public\.assignments\s+set member_id\s*=\s*v_request\.replacement_member_id/i,
    "a aprovação deve transferir a participação existente, sem criar outra vaga");
});
