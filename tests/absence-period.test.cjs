const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");
const path = require("node:path");

const source = fs.readFileSync(path.join(__dirname, "..", "script.js"), "utf8");

function extractFunction(name) {
  const marker = `function ${name}(`;
  const start = source.indexOf(marker);
  assert.notEqual(start, -1, `Função ${name} não encontrada em script.js`);
  const open = source.indexOf("{", start);
  let depth = 0;
  for (let i = open; i < source.length; i++) {
    if (source[i] === "{") depth++;
    if (source[i] === "}") {
      depth--;
      if (depth === 0) return source.slice(start, i + 1);
    }
  }
  throw new Error(`Não foi possível extrair a função ${name}`);
}

const functions = [
  "isValidAbsenceDate",
  "isMemberUnavailableOnDate",
  "getAvailableMembersForDate",
  "validateAssignmentsAgainstAbsence",
  "validateEventsAgainstAbsence"
].map(extractFunction).join("\n");

const context = {};
vm.runInNewContext(functions, context);

const memberId = "member-1";
const approved = [{
  member_id: memberId,
  start_date: "2027-01-10",
  end_date: "2027-01-20",
  status: "approved"
}];

test("ausência pontual aprovada bloqueia somente a escala vinculada", () => {
  const eventAbsence = [{
    member_id: memberId, event_id: "event-1",
    start_date: "2027-02-04", end_date: "2027-02-04", status: "approved"
  }];
  assert.equal(context.isMemberUnavailableOnDate(memberId, "2027-02-04", eventAbsence, "event-1"), true);
  assert.equal(context.isMemberUnavailableOnDate(memberId, "2027-02-04", eventAbsence, "event-2"), false);
  assert.equal(context.isMemberUnavailableOnDate(memberId, "2027-02-05", eventAbsence, "event-1"), false);
});

test("lista de montagem exclui ausência pontual apenas do evento solicitado", () => {
  const members = [
    { id: memberId, status: "Ativo", roles: ["Guitarra"] },
    { id: "member-2", status: "Ativo", roles: ["Guitarra"] }
  ];
  const eventAbsence = [{
    member_id: memberId, event_id: "event-1",
    start_date: "2027-02-04", end_date: "2027-02-04", status: "approved"
  }];
  assert.deepEqual(
    Array.from(context.getAvailableMembersForDate(members, "Guitarra", "2027-02-04", eventAbsence, "event-1"), member => member.id),
    ["member-2"]
  );
  assert.deepEqual(
    Array.from(context.getAvailableMembersForDate(members, "Guitarra", "2027-02-04", eventAbsence, "event-2"), member => member.id),
    [memberId, "member-2"]
  );
});

test("validação de equipes considera o identificador do evento para ausência pontual", () => {
  const eventAbsence = [{
    member_id: memberId, event_id: "event-1",
    start_date: "2027-02-04", end_date: "2027-02-04", status: "approved"
  }];
  const events = [
    { id: "event-1", date: "2027-02-04", assignments: [{ memberId }] },
    { id: "event-2", date: "2027-02-04", assignments: [{ memberId }] }
  ];
  const result = context.validateEventsAgainstAbsence(events, eventAbsence);
  assert.equal(result.valid, false);
  assert.equal(result.assignment.eventId, "event-1");
});

test("valida datas reais no formato AAAA-MM-DD", () => {
  assert.equal(context.isValidAbsenceDate("2027-02-28"), true);
  assert.equal(context.isValidAbsenceDate("2027-02-29"), false);
  assert.equal(context.isValidAbsenceDate("2027-13-01"), false);
  assert.equal(context.isValidAbsenceDate("10/01/2027"), false);
});

test("considera inclusivos o primeiro e o último dia da ausência", () => {
  assert.equal(context.isMemberUnavailableOnDate(memberId, "2027-01-10", approved), true);
  assert.equal(context.isMemberUnavailableOnDate(memberId, "2027-01-20", approved), true);
  assert.equal(context.isMemberUnavailableOnDate(memberId, "2027-01-09", approved), false);
  assert.equal(context.isMemberUnavailableOnDate(memberId, "2027-01-21", approved), false);
});

test("somente pedidos aprovados bloqueiam a disponibilidade", () => {
  const pending = [{ ...approved[0], status: "pending" }];
  const rejected = [{ ...approved[0], status: "rejected" }];
  assert.equal(context.isMemberUnavailableOnDate(memberId, "2027-01-15", pending), false);
  assert.equal(context.isMemberUnavailableOnDate(memberId, "2027-01-15", rejected), false);
});

test("não bloqueia outro integrante nem períodos inválidos", () => {
  assert.equal(context.isMemberUnavailableOnDate("member-2", "2027-01-15", approved), false);
  assert.equal(context.isMemberUnavailableOnDate(memberId, "data-invalida", approved), false);
  assert.equal(context.isMemberUnavailableOnDate(memberId, "2027-01-15", [{
    ...approved[0], start_date: "2027-01-21", end_date: "2027-01-10"
  }]), false);
});

test("filtra integrantes por situação, função e ausência na data", () => {
  const members = [
    { id: "member-1", status: "Ativo", roles: ["Guitarra"] },
    { id: "member-2", status: "Ativo", roles: ["Guitarra"] },
    { id: "member-3", status: "Inativo", roles: ["Guitarra"] },
    { id: "member-4", status: "Ativo", roles: ["Vocal"] }
  ];
  const result = context.getAvailableMembersForDate(members, "Guitarra", "2027-01-15", approved);
  assert.deepEqual(Array.from(result, member => member.id), ["member-2"]);
});

test("aceita ano bissexto e rejeita datas inexistentes", () => {
  assert.equal(context.isValidAbsenceDate("2028-02-29"), true);
  assert.equal(context.isValidAbsenceDate("2027-02-29"), false);
  assert.equal(context.isValidAbsenceDate("2027-04-31"), false);
  assert.equal(context.isValidAbsenceDate(""), false);
  assert.equal(context.isValidAbsenceDate(null), false);
});

test("dados ausentes ou malformados não bloqueiam indevidamente", () => {
  assert.equal(context.isMemberUnavailableOnDate("", "2027-01-15", approved), false);
  assert.throws(() => context.isMemberUnavailableOnDate(memberId, "2027-01-15", null), /não foi carregada/);
  assert.equal(context.isMemberUnavailableOnDate(memberId, "2027-01-15", [null, {}]), false);
  assert.equal(context.isMemberUnavailableOnDate(memberId, "2027-01-15", [{
    ...approved[0], start_date: "2027-02-30"
  }]), false);
});

test("não disponibiliza integrantes quando a lista de membros é inválida", () => {
  assert.deepEqual(Array.from(context.getAvailableMembersForDate(null, "Guitarra", "2027-01-15", approved)), []);
  assert.deepEqual(Array.from(context.getAvailableMembersForDate({}, "Guitarra", "2027-01-15", approved)), []);
});

test("não inclui membro sem lista válida de funções", () => {
  const members = [
    { id: "member-1", status: "Ativo", roles: null },
    { id: "member-2", status: "Ativo", roles: "Guitarra" },
    { id: "member-3", status: "Ativo", roles: ["Guitarra"] }
  ];
  const result = context.getAvailableMembersForDate(members, "Guitarra", "2027-01-15", []);
  assert.deepEqual(Array.from(result, member => member.id), ["member-3"]);
});

test("reconhece períodos sobrepostos e mantém os limites inclusivos", () => {
  const periods = [{
    member_id: memberId,
    start_date: "2027-01-12",
    end_date: "2027-01-18",
    status: "approved"
  }];
  assert.equal(context.isMemberUnavailableOnDate(memberId, "2027-01-11", periods), false);
  assert.equal(context.isMemberUnavailableOnDate(memberId, "2027-01-12", periods), true);
  assert.equal(context.isMemberUnavailableOnDate(memberId, "2027-01-15", periods), true);
  assert.equal(context.isMemberUnavailableOnDate(memberId, "2027-01-18", periods), true);
  assert.equal(context.isMemberUnavailableOnDate(memberId, "2027-01-19", periods), false);
});

test("não altera os dados recebidos ao calcular disponibilidade", () => {
  const members = [
    { id: "member-1", status: "Ativo", roles: ["Guitarra"] },
    { id: "member-2", status: "Ativo", roles: ["Guitarra"] }
  ];
  const original = JSON.stringify(members);
  context.getAvailableMembersForDate(members, "Guitarra", "2027-01-15", approved);
  assert.equal(JSON.stringify(members), original);
});

test("períodos pendentes ou recusados não bloqueiam integrantes", () => {
  const members = [
    { id: memberId, status: "Ativo", roles: ["Guitarra"] }
  ];
  for (const status of ["pending", "rejected", "cancelled"]) {
    const result = context.getAvailableMembersForDate(
      members,
      "Guitarra",
      "2027-01-15",
      [{ ...approved[0], status }]
    );
    assert.deepEqual(Array.from(result, member => member.id), [memberId]);
  }
});

test("falha de forma segura quando a lista de ausências não foi carregada", () => {
  assert.throws(
    () => context.getAvailableMembersForDate(
      [{ id: memberId, status: "Ativo", roles: ["Guitarra"] }],
      "Guitarra",
      "2027-01-15",
      null
    ),
    /não foi carregada/
  );
  assert.deepEqual(
    Array.from(context.getAvailableMembersForDate(
      [{ id: memberId, status: "Ativo", roles: ["Guitarra"] }],
      "Guitarra",
      "2027-01-15",
      []
    ), member => member.id),
    [memberId]
  );
});

test("valida cada atribuição pela data específica do evento", () => {
  const assignments = [
    { memberId, date: "2027-01-09" },
    { memberId, date: "2027-01-11" }
  ];
  assert.equal(context.validateAssignmentsAgainstAbsence(assignments, approved).valid, false);

  const sundayAndThursday = [
    { memberId, date: "2027-01-10" },
    { memberId, date: "2027-01-14" }
  ];
  const result = context.validateAssignmentsAgainstAbsence(sundayAndThursday, approved);
  assert.equal(result.valid, false);
  assert.equal(result.assignment.date, "2027-01-10");

  const outsidePeriod = [
    { memberId, date: "2027-01-09" },
    { memberId, date: "2027-01-21" }
  ];
  assert.equal(context.validateAssignmentsAgainstAbsence(outsidePeriod, approved).valid, true);
});

test("não aprova validação quando faltam atribuições ou períodos", () => {
  assert.equal(context.validateAssignmentsAgainstAbsence(null, []).valid, false);
  assert.equal(context.validateAssignmentsAgainstAbsence([], null).valid, false);
  assert.equal(context.validateAssignmentsAgainstAbsence([{}], []).valid, false);
});


test("adapta escalas completas para validar cada participação na data do evento", () => {
  const events = [
    { date: "2027-01-09", assignments: [{ memberId, role: "Guitarra" }] },
    { date: "2027-01-15", assignments: [{ memberId, role: "Guitarra" }] }
  ];
  const result = context.validateEventsAgainstAbsence(events, approved);
  assert.equal(result.valid, false);
  assert.equal(result.assignment.date, "2027-01-15");
});

test("a validação de escalas falha de forma fechada para estrutura incompleta", () => {
  assert.equal(context.validateEventsAgainstAbsence(null, []).valid, false);
  assert.equal(context.validateEventsAgainstAbsence([], null).valid, false);
  assert.equal(context.validateEventsAgainstAbsence([{ date: "2027-01-15" }], []).valid, false);
  assert.equal(context.validateEventsAgainstAbsence([{ date: "data-invalida", assignments: [] }], []).valid, false);
  assert.equal(context.validateEventsAgainstAbsence([{
    date: "2027-01-15", assignments: [{}]
  }], []).valid, false);
});

test("aceita escala sem participações quando os dados estão completos", () => {
  const result = context.validateEventsAgainstAbsence([
    { date: "2027-01-15", assignments: [] }
  ], []);
  assert.equal(result.valid, true);
});


const html = fs.readFileSync(path.join(__dirname, "..", "index.html"), "utf8");

test("integrante envia ausência prolongada pela RPC autenticada, sem gravar member_id no cliente", () => {
  assert.match(html, /id="absence-period-form"/);
  assert.match(html, /id="absence-period-start"/);
  assert.match(html, /id="absence-period-end"/);
  assert.match(source, /rpc\(["']create_absence_period_request["']/);
  assert.doesNotMatch(source, /from\(["']absence_period_requests["']\)\s*\.(?:insert|upsert|update|delete)\b/);
});

test("admin analisa ausência somente pela RPC transacional", () => {
  assert.match(html, /id="admin-absence-period-list"/);
  assert.match(source, /rpc\(["']review_absence_period_request["']/);
  assert.match(source, /data-action="approve-absence-period"/);
  assert.match(source, /data-action="reject-absence-period"/);
  assert.doesNotMatch(source, /from\(["']absence_period_requests["']\)\s*\.(?:insert|upsert|update|delete)\b/);
});

test("aprovação exige confirmação e respeita o limite da resposta administrativa", () => {
  assert.match(source, /decision==="approved"&&!confirm\(/);
  assert.match(source, /response\.trim\(\)\.length>2000/);
});

test("listagens de pedidos e ausências são paginadas", () => {
  assert.match(source, /renderMemberAbsencePeriodRequests\(\)[\s\S]*?\.range\(offset,offset\+999\)/);
  assert.match(source, /renderAdminAbsencePeriodRequests\(\)[\s\S]*?\.range\(offset,offset\+999\)/);
});

test("agenda do integrante é recarregada após mudanças de ausência", () => {
  assert.match(source, /window\.addEventListener\("focus"[\s\S]*?await loadMemberSchedule\(\)/);
  assert.match(source, /window\.setInterval\(async \(\) => \{[\s\S]*?await loadMemberSchedule\(\)/);
});

test("histórico mostra snapshots arquivados com identificação de vaga liberada", () => {
  assert.match(source, /from\(["']absence_period_assignment_archive["']\)/);
  assert.match(source, /from\(["']absence_event_assignment_archive["']\)/);
  assert.match(source, /event_name,event_type,event_date,event_time,event_location,member_name,role_name/);
  assert.match(source, /Vaga liberada por ausência prolongada/);
  assert.match(source, /Vaga liberada por ausência pontual/);
});


test("cancelamento de ausência prolongada usa RPC atômica e preserva auditoria", () => {
  assert.match(source, /rpc\(["']cancel_approved_absence_period_and_restore["']/);
  assert.match(source, /p_cancellation_reason:reason\.trim\(\)/);
  assert.match(source, /data-action="cancel-absence-period"/);
  assert.match(source, /cancelled_at,cancelled_by,cancellation_reason/);
  assert.match(source, /request\.status==="cancelled"/);
  assert.match(source, /result\.restored_assignments/);
  assert.match(source, /Ausência cancelada e /);
  assert.doesNotMatch(source, /from\(["']absence_period_requests["']\)\s*\.(?:insert|upsert|update|delete)\b/);
});

test("cancelamento exige motivo, confirmação e não repete operação incerta", () => {
  assert.match(source, /reason\.trim\(\)\.length>2000/);
  assert.match(source, /Confirma cancelar esta ausência aprovada e restaurar todas as participações arquivadas/);
  assert.match(source, /Nenhuma parte da operação deve ser repetida até conferirmos o estado da solicitação/);
});
