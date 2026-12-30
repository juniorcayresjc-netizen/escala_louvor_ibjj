const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");
const test = require("node:test");

const source = fs.readFileSync("script.js", "utf8");
const start = source.indexOf("async function createMemberRequest(");
const end = source.indexOf("\nasync function renderAdminAbsencePeriodRequests", start);
assert.notEqual(start, -1, "createMemberRequest deve existir");
assert.notEqual(end, -1, "limite de createMemberRequest deve existir");
const functionSource = source.slice(start, end);

function makeContext(reasonResponse) {
  const calls = { getUser: 0, insert: 0, refresh: 0 };
  const context = {
    db: {
      events: [{
        id: "event-1",
        assignments: [{ isMine: true, role: "Guitarra", roleId: "role-guitar" }]
      }]
    },
    currentMemberId: "member-requester",
    memberSwapOptions: [],
    prompt: () => reasonResponse,
    confirm: () => true,
    alert: () => {},
    refreshMemberScheduleRequests: async () => { calls.refresh += 1; },
    renderMemberSchedule: () => {},
    renderMemberRequests: () => {},
    window: {
      supabaseClient: {
        rpc: async () => ({
          data: [{ id: "member-replacement", name: "testes" }],
          error: null
        }),
        auth: {
          getUser: async () => {
            calls.getUser += 1;
            return { data: { user: { id: "auth-user" } }, error: null };
          }
        },
        from: () => ({
          insert: async () => {
            calls.insert += 1;
            return { error: null };
          }
        })
      }
    }
  };
  vm.runInNewContext(functionSource, context);
  return { run: context.createMemberRequest, calls };
}

test("cancelar o prompt do motivo interrompe a solicitação sem consultar sessão nem gravar", async () => {
  const { run, calls } = makeContext(null);
  await run("event-1", "swap");
  assert.equal(calls.getUser, 0);
  assert.equal(calls.insert, 0);
  assert.equal(calls.refresh, 0);
});

test("motivo opcional vazio continua permitindo envio quando o usuário confirma", async () => {
  const { run, calls } = makeContext("");
  await run("event-1", "swap");
  assert.equal(calls.getUser, 1);
  assert.equal(calls.insert, 1);
  assert.equal(calls.refresh, 1);
});
