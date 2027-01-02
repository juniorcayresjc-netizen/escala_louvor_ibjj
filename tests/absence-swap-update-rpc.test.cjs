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

test("solicitante não recebe botão para excluir solicitação já tratada", () => {
  assert.doesNotMatch(
    source,
    /if\(requestIsTreated && isCreator\)/,
    "solicitações tratadas são excluídas pelo administrador ou substituto, não pelo solicitante"
  );
  assert.match(source, /if\(requestIsTreated && isReplacement\)/);
});
