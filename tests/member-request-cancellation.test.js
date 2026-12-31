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
    refreshMemberPendingAlert: async () => {},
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
 
function renderRequestsFor({status, creator=true}) {
  const target = { innerHTML: "" };
  const request = {
    id: "request-1",
    member_id: creator ? "member-current" : "member-other",
    replacement_member_id: creator ? "member-other" : "member-current",
    request_type: "swap",
    status,
    deleted_at: null,
    created_at: "2026-12-30T00:00:00Z",
    event_id: "event-1",
    role_snapshot_name: "Guitarra"
  };
  const context = {
    $: () => target,
    currentUserRole: "member",
    currentMemberId: "member-current",
    db: { events: [] },
    memberSwapOptions: [],
    loadMemberRequests: async () => [request],
    requestStatusLabel: value => value,
    esc: value => String(value),
    Date
  };
  const start = source.indexOf("function renderMemberRequests()");
  const end = source.indexOf("\nasync function createMemberRequest", start);
  assert.notEqual(start, -1);
  assert.notEqual(end, -1);
  vm.runInNewContext(source.slice(start, end), context);
  context.renderMemberRequests();
  return new Promise(resolve => setImmediate(() => resolve(target.innerHTML)));
}

test("autor pode retirar solicitação ainda não tratada", async () => {
  for (const status of ["pending", "awaiting_substitute", "declined_by_substitute"]) {
    const html = await renderRequestsFor({status});
    assert.match(html, /Retirar solicitação/);
    assert.match(html, /data-role="creator"/);
  }
});

test("substituto não recebe botão para retirar solicitação alheia", async () => {
  const html = await renderRequestsFor({status: "awaiting_substitute", creator: false});
  assert.doesNotMatch(html, /Retirar solicitação/);
});
