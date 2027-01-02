const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");
const test = require("node:test");

const source = fs.readFileSync("script.js", "utf8");
const html = fs.readFileSync("index.html", "utf8");
const start = source.indexOf("async function refreshMemberPendingAlert()");
const end = source.indexOf("\nasync function renderMemberAbsencePeriodRequests", start);
assert.notEqual(start, -1, "refreshMemberPendingAlert deve existir");
assert.notEqual(end, -1, "limite da função de aviso deve existir");
const functionSource = source.slice(start, end);

async function renderAlert(requests, memberId = "member-current", role = "member", events = []) {
  const target = { innerHTML: "", hidden: true };
  const context = {
    $: id => id === "member-pending-alert" ? target : null,
    currentUserRole: role,
    currentMemberId: memberId,
    db: { events },
    loadMemberRequests: async () => requests,
    dateLabel: value => {
      const [year, month, day] = String(value).slice(0, 10).split("-");
      return year && month && day ? day + "/" + month + "/" + year : String(value);
    },
    esc: value => String(value ?? "").replace(/[&<>"]/g, char => ({
      "&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;"
    }[char])),
    console: { error() {} }
  };
  vm.runInNewContext(functionSource, context);
  await context.refreshMemberPendingAlert();
  return target;
}

test("mostra aviso ao substituto que precisa responder", async () => {
  const target = await renderAlert([{
    id: "request-1",
    request_type: "swap",
    replacement_member_id: "member-current",
    status: "awaiting_substitute",
    replacement_response: null,
    event_snapshot_name: "Culto",
    event_snapshot_date: "2027-01-17",
    role_snapshot_name: "Guitarra"
  }]);
  assert.equal(target.hidden, false);
  assert.match(target.innerHTML, /precisa da sua atenção/);
  assert.match(target.innerHTML, /Culto/);
  assert.match(target.innerHTML, /Guitarra/);
  assert.match(target.innerHTML, /data-action="open-member-requests"/);
});


test("usa nome e data do evento relacionado quando os snapshots estão vazios", async () => {
  const target = await renderAlert([{
    id: "request-related-event",
    request_type: "swap",
    replacement_member_id: "member-current",
    status: "awaiting_substitute",
    replacement_response: null,
    event_id: "event-related",
    event_snapshot_name: null,
    event_snapshot_date: null,
    event: { name: "Culto de domingo", event_date: "2027-01-17" },
    role_snapshot_name: "Guitarra"
  }]);
  assert.equal(target.hidden, false);
  assert.match(target.innerHTML, /Culto de domingo/);
  assert.match(target.innerHTML, /17\/01\/2027/);
  assert.doesNotMatch(target.innerHTML, /Data não informada/);
});

test("usa nome e data do evento carregado localmente como último fallback", async () => {
  const target = await renderAlert([{
    id: "request-local-event",
    request_type: "swap",
    replacement_member_id: "member-current",
    status: "awaiting_substitute",
    replacement_response: null,
    event_id: "event-local",
    event_snapshot_name: null,
    event_snapshot_date: null,
    role_snapshot_name: "Guitarra"
  }], "member-current", "member", [{
    id: "event-local",
    name: "Ensaio geral",
    date: "2027-01-21"
  }]);
  assert.equal(target.hidden, false);
  assert.match(target.innerHTML, /Ensaio geral/);
  assert.match(target.innerHTML, /21\/01\/2027/);
});

test("não mostra pendências de outras pessoas nem solicitações já respondidas", async () => {
  const target = await renderAlert([
    { request_type: "swap", replacement_member_id: "other", status: "awaiting_substitute" },
    { request_type: "swap", replacement_member_id: "member-current", status: "pending", replacement_response: "accepted" },
    { request_type: "swap", replacement_member_id: "member-current", status: "awaiting_substitute", replacement_response: "accepted" },
    { request_type: "swap", replacement_member_id: "member-current", status: "awaiting_substitute", deleted_at: "2026-12-30T00:00:00Z" }
  ]);
  assert.equal(target.hidden, true);
  assert.equal(target.innerHTML, "");
});

test("avisa o solicitante quando o substituto recusa e orienta a solicitar ausência", async () => {
  const target = await renderAlert([{
    id: "request-declined",
    request_type: "swap",
    member_id: "member-current",
    replacement_member_id: "member-other",
    status: "declined_by_substitute",
    event_snapshot_name: "Culto",
    event_snapshot_date: "2027-01-10",
    role_snapshot_name: "Guitarra"
  }]);
  assert.equal(target.hidden, false);
  assert.match(target.innerHTML, /substituto recusou/i);
  assert.match(target.innerHTML, /solicite ausência/i);
});

test("encerra o aviso da troca recusada quando o integrante já solicitou ausência para o mesmo evento", async () => {
  const target = await renderAlert([
    { id: "request-declined", request_type: "swap", member_id: "member-current", event_id: "event-1", status: "declined_by_substitute" },
    { id: "absence-followup", request_type: "absence", member_id: "member-current", event_id: "event-1", status: "pending" }
  ]);
  assert.equal(target.hidden, true);
});

test("esconde o aviso quando não há integrante autenticado ou quando a pendência foi resolvida", async () => {
  const noMember = await renderAlert([], null, "member");
  assert.equal(noMember.hidden, true);
  const admin = await renderAlert([{ request_type: "swap", replacement_member_id: "member-current", status: "awaiting_substitute" }], "member-current", "admin");
  assert.equal(admin.hidden, true);
});

test("a solicitação recusada orienta a abrir a escala e solicitar ausência", () => {
  assert.match(source, /O substituto recusou esta troca/);
  assert.match(source, /Solicitar ausência/);
  assert.match(source, /data-action="open-member-schedule"/);
});

test("o aviso fica na tela inicial e atualiza automaticamente", () => {
  assert.match(html, /id="member-pending-alert"/);
  assert.match(source, /refreshMemberPendingAlert\(\)/);
  assert.match(source, /data-action="open-member-requests"/);
});

test("a recusa administrativa orienta o uso do botão de excluir solicitação tratada", () => {
  assert.match(source, /Esta solicitação de troca foi recusada pela administração/);
  assert.match(source, /use o botão <strong>Excluir solicitação tratada<\/strong>/);
  assert.match(source, /remove a solicitação das listas dos outros envolvidos/);
  assert.match(source, /preservando o registro no histórico/);
});

test("a exclusão lógica compartilhada retira a solicitação das listas dos envolvidos", () => {
  const loadStart = source.indexOf("async function loadMemberRequests()");
  const loadEnd = source.indexOf("\\nasync function refreshMemberPendingAlert", loadStart);
  const adminStart = source.indexOf("async function renderAdminRequests()");
  const adminEnd = source.indexOf("\\nfunction", adminStart + 20);
  const deleteStart = source.indexOf("async function softDeleteRequest(");
  const deleteEnd = source.indexOf("\\nasync function respondToSwapRequest", deleteStart);
  const memberLoader = source.slice(loadStart, loadEnd);
  const adminLoader = source.slice(adminStart, adminEnd);
  const deleteHandler = source.slice(deleteStart, deleteEnd);
  assert.ok(memberLoader.includes('.is("deleted_at",null)'), "a lista do integrante deve filtrar solicitações excluídas");
  assert.ok(adminLoader.includes('.is("deleted_at",null)'), "a lista administrativa deve filtrar solicitações excluídas");
  assert.match(deleteHandler, /rpc\("soft_delete_absence_swap_request"/,
    "a exclusão lógica deve passar pela RPC protegida");
  assert.match(deleteHandler, /p_request_id:request\.id/,
    "a RPC deve receber somente o ID da solicitação");
  assert.doesNotMatch(deleteHandler, /\.update\(/,
    "o frontend não deve executar UPDATE direto na tabela");
  assert.ok(deleteHandler.includes("refreshMemberScheduleRequests()"));
  assert.ok(deleteHandler.includes("renderMemberRequests()"));
  assert.ok(deleteHandler.includes("renderAdminRequests()"));
});
