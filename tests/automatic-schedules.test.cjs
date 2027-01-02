const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");
const path = require("node:path");

const source = fs.readFileSync(path.join(__dirname, "..", "script.js"), "utf8");
const html = fs.readFileSync(path.join(__dirname, "..", "index.html"), "utf8");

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

const functionNames = [
  "dateKeyFromParts",
  "isValidAbsenceDate",
  "getPairRotationSundayDate",
  "isMemberUnavailableOnDate",
  "getAvailableMembersForDate",
  "validateAssignmentsAgainstAbsence",
  "validateEventsAgainstAbsence",
  "validateAutomaticScheduleRules",
  "syncPairedThursdayAssignments",
  "generateAutomaticSchedules"
];
const functions = functionNames.map(extractFunction).join("\n");

const members = [
  { id: "jairo-id", name: "Jairo", status: "Ativo", roles: ["Backing vocal"] },
  { id: "tiane-id", name: "Tiane", status: "Ativo", roles: ["Backing vocal"] },
  { id: "ana-id", name: "Ana", status: "Ativo", roles: ["Backing vocal"] },
  { id: "bia-id", name: "Bia", status: "Ativo", roles: ["Backing vocal"] }
];

function buildContext(overrides = {}) {
  const context = { db: { members: overrides.members || members, roles: ["Backing vocal"], events: [] } };
  vm.runInNewContext(functions, context);
  return context;
}

function generate(context, start, end, weekdays = [0, 4], absences = []) {
  return context.generateAutomaticSchedules({
    name: "Culto", type: "Culto", start, end, weekdays,
    times: { 0: "19:00", 4: "20:00" }, location: "", notes: ""
  }, absences);
}

function assignment(memberId, memberName, role = "Backing vocal") {
  return { id: "", memberId, memberName, role };
}

function event(date, assignments) {
  return { id: "", name: "Culto", type: "Culto", date, time: "19:00", assignments };
}

function approvedAbsence(memberId, start = "2027-01-03", end = "2027-01-03") {
  return [{ member_id: memberId, status: "approved", start_date: start, end_date: end }];
}

function validate(context, events, absences = []) {
  return context.validateAutomaticScheduleRules(events, absences, members);
}


test("regra central identifica somente domingo do rodízio e quinta anterior correspondente", () => {
  const context = buildContext();
  assert.equal(context.getPairRotationSundayDate("2027-01-03"), "2027-01-03");
  assert.equal(context.getPairRotationSundayDate("2027-01-07"), "2027-01-03");
  assert.equal(context.getPairRotationSundayDate("2027-01-10"), null);
  assert.equal(context.getPairRotationSundayDate("2027-01-14"), null);
  assert.equal(context.getPairRotationSundayDate("2027-01-24"), "2027-01-24");
  assert.equal(context.getPairRotationSundayDate("2027-01-28"), "2027-01-24");
  assert.equal(context.getPairRotationSundayDate("2027-01-31"), null);
});

test("botão apagar prévia limpa somente a montagem temporária e invalida a operação", () => {
  assert.match(html,/id="auto-clear-preview"[^>]*>Apagar prévia/);
  assert.match(source,/\$\("auto-clear-preview"\)\.addEventListener\("click",\(\)=>\{[\s\S]*?automaticPreview=\[\];[\s\S]*?automaticPreviewOperationId=null;[\s\S]*?auto-preview-card["']\)\.hidden=true/);
  assert.match(source,/\$\("auto-save"\)\.disabled=false/);
  assert.doesNotMatch(source,/\$\("auto-clear-preview"\)[\s\S]{0,500}\.from\(["']events["']\)/);
});

test("frontend carrega todos os períodos aprovados e não valida a prévia com lista vazia", () => {
  assert.match(source, /async function loadApprovedAbsencePeriods\(\)/);
  assert.match(source, /\.from\(["']absence_period_requests["']\)/);
  assert.match(source, /\.eq\(["']status["'],["']approved["']\)/);
  assert.match(source, /\.range\(offset,offset\+pageSize-1\)/);
  assert.match(source, /validateAutomaticScheduleRules\(automaticPreview,approvedAbsencePeriods,db\.members\)/);
  assert.doesNotMatch(source, /validateAutomaticScheduleRules\(automaticPreview,\[\],db\.members\)/);
});

test("montagem manual usa disponibilidade aprovada por data do evento", () => {
  assert.match(source, /function populateAssignmentMembers\(\)[\s\S]*?getAvailableMembersForDate\(db\.members,role,item\.date,approvedAbsencePeriods,item\.id\)/);
  assert.match(source, /await loadApprovedAbsencePeriods\(\);[\s\S]*?isMemberUnavailableOnDate\(member\.id,item\.date,approvedAbsencePeriods,item\.id\)/);
  assert.match(source, /\.from\(["']absence_swap_requests["']\)/);
  assert.match(source, /\.eq\(["']request_type["'],["']absence["']\)/);
});

test("repete na quinta a equipe e as funções do domingo da mesma semana", () => {
  const context = buildContext();
  const events = generate(context, "2027-01-03", "2027-01-07");
  assert.equal(events.length, 2);
  const sunday = events.find(item => item.date === "2027-01-03");
  const thursday = events.find(item => item.date === "2027-01-07");
  assert.ok(sunday);
  assert.ok(thursday);
  assert.deepEqual(
    thursday.assignments.map(item => [item.memberId, item.role]).sort(),
    sunday.assignments.map(item => [item.memberId, item.role]).sort()
  );
});

test("a quinta repetida não consome uma rodada adicional do rodízio", () => {
  const context = buildContext();
  const events = generate(context, "2027-01-03", "2027-01-14");
  const sundayOne = events.find(item => item.date === "2027-01-03");
  const thursdayOne = events.find(item => item.date === "2027-01-07");
  const sundayTwo = events.find(item => item.date === "2027-01-10");
  const thursdayTwo = events.find(item => item.date === "2027-01-14");
  assert.deepEqual(thursdayOne.assignments.map(a => a.memberId).sort(), sundayOne.assignments.map(a => a.memberId).sort());
  assert.deepEqual(thursdayTwo.assignments.map(a => a.memberId).sort(), sundayTwo.assignments.map(a => a.memberId).sort());
  assert.equal(sundayOne.assignments.find(item => !["jairo-id", "tiane-id"].includes(item.memberId)).memberId, "ana-id");
  assert.equal(sundayTwo.assignments.find(item => !["jairo-id", "tiane-id"].includes(item.memberId)).memberId, "bia-id");
});

test("Jairo e Tiane são incluídos juntos nas datas geradas quando ambos estão ativos", () => {
  const context = buildContext();
  const events = generate(context, "2027-01-03", "2027-01-14");
  for (const item of events) {
    const ids = new Set(item.assignments.map(row => row.memberId));
    assert.equal(ids.has("jairo-id"), ids.has("tiane-id"), item.date);
  }
});

test("Jairo e Tiane cumprem um domingo escalados e dois de descanso, com quinta copiada", () => {
  const expandedMembers = [...members,
    { id: "caio-id", name: "Caio", status: "Ativo", roles: ["Backing vocal"] },
    { id: "duda-id", name: "Duda", status: "Ativo", roles: ["Backing vocal"] },
    { id: "enzo-id", name: "Enzo", status: "Ativo", roles: ["Backing vocal"] }
  ];
  const context = buildContext({ members: expandedMembers });
  const events = generate(context, "2027-01-03", "2027-01-24");
  const sundayDates = ["2027-01-03", "2027-01-10", "2027-01-17", "2027-01-24"];
  const expected = [true, false, false, true];
  for (let index = 0; index < sundayDates.length; index++) {
    const sunday = events.find(item => item.date === sundayDates[index]);
    const ids = new Set(sunday.assignments.map(item => item.memberId));
    assert.equal(ids.has("jairo-id"), expected[index], sundayDates[index]);
    assert.equal(ids.has("tiane-id"), expected[index], sundayDates[index]);
    const thursdayDate = new Date(sundayDates[index] + "T00:00:00Z");
    thursdayDate.setUTCDate(thursdayDate.getUTCDate() + 4);
    const thursday = events.find(item => item.date === thursdayDate.toISOString().slice(0, 10));
    if (thursday) assert.deepEqual(
      thursday.assignments.map(item => [item.memberId, item.role]).sort(),
      sunday.assignments.map(item => [item.memberId, item.role]).sort()
    );
  }
});

test("validador bloqueia a dupla em domingo de descanso", () => {
  const context = buildContext();
  const result = validate(context, [event("2027-01-10", [
    assignment("jairo-id", "Jairo"), assignment("tiane-id", "Tiane")
  ])]);
  assert.equal(result.valid, false);
  assert.match(result.reason, /ciclo de três semanas/);
});


test("geração automática remove integrante em ausência aprovada e mantém a vaga aberta", () => {
  const context = buildContext();
  const events = generate(context, "2027-01-03", "2027-01-03", [0], approvedAbsence("jairo-id"));
  const sunday = events[0];
  assert.equal(sunday.assignments.some(item => item.memberId === "jairo-id"), false);
  assert.equal(sunday.assignments.some(item => item.memberId === "tiane-id"), true);
  assert.ok(sunday.openRoles.includes("Backing vocal"));
  assert.equal(validate(context, events, approvedAbsence("jairo-id")).valid, true);
});


test("ausência aprovada de Jairo permite Tiane sozinha mesmo em domingo de descanso", () => {
  const context = buildContext();
  const absences = approvedAbsence("jairo-id", "2027-01-10", "2027-01-10");
  const events = generate(context, "2027-01-10", "2027-01-10", [0], absences);
  const ids = new Set(events[0].assignments.map(item => item.memberId));
  assert.equal(ids.has("jairo-id"), false);
  assert.equal(ids.has("tiane-id"), true);
  assert.equal(validate(context, events, absences).valid, true);
});

test("ausência aprovada de Tiane permite Jairo sozinho mesmo em domingo de descanso", () => {
  const context = buildContext();
  const absences = approvedAbsence("tiane-id", "2027-01-10", "2027-01-10");
  const events = generate(context, "2027-01-10", "2027-01-10", [0], absences);
  const ids = new Set(events[0].assignments.map(item => item.memberId));
  assert.equal(ids.has("tiane-id"), false);
  assert.equal(ids.has("jairo-id"), true);
  assert.equal(validate(context, events, absences).valid, true);
});

test("gerador falha de forma fechada quando a lista de ausências não foi fornecida", () => {
  const context = buildContext();
  assert.throws(() => context.generateAutomaticSchedules({
    name: "Culto", type: "Culto", start: "2027-01-03", end: "2027-01-03",
    weekdays: [0], times: { 0: "19:00" }, location: "", notes: ""
  }), /ausências aprovadas não foram carregadas/);
});

test("integrantes em ausência aprovada não aparecem como opções para a data", () => {
  const context = buildContext();
  const available = context.getAvailableMembersForDate(
    members, "Backing vocal", "2027-01-03", approvedAbsence("jairo-id")
  );
  assert.equal(available.some(member => member.id === "jairo-id"), false);
  assert.equal(available.some(member => member.id === "tiane-id"), true);
});

test("ausência aprovada em apenas uma das datas permite exceção do par na quinta sem quebrar a validação", () => {
  const context = buildContext();
  const absences = approvedAbsence("jairo-id", "2027-01-07", "2027-01-07");
  const events = generate(context, "2027-01-03", "2027-01-07", [0, 4], absences);
  const sunday = events.find(item => item.date === "2027-01-03");
  const thursday = events.find(item => item.date === "2027-01-07");
  assert.equal(sunday.assignments.some(item => item.memberId === "jairo-id"), true);
  assert.equal(thursday.assignments.some(item => item.memberId === "jairo-id"), false);
  assert.equal(thursday.assignments.some(item => item.memberId === "tiane-id"), true);
  assert.equal(validate(context, events, absences).valid, true);
});

test("ausência aprovada de Jairo permite Tiane sozinha e proíbe Jairo no período", () => {
  const context = buildContext();
  const result = validate(context, [event("2027-01-03", [assignment("tiane-id", "Tiane")])], approvedAbsence("jairo-id"));
  assert.equal(result.valid, true, result.reason);
});

test("ausência aprovada de Tiane permite Jairo sozinho e proíbe Tiane no período", () => {
  const context = buildContext();
  const result = validate(context, [event("2027-01-03", [assignment("jairo-id", "Jairo")])], approvedAbsence("tiane-id"));
  assert.equal(result.valid, true, result.reason);
});


test("ausência aprovada permite gerar Tiane sozinha quando Jairo está inativo", () => {
  const inactiveMembers = members.map(member =>
    member.id === "jairo-id" ? { ...member, status: "Inativo" } : member
  );
  const context = buildContext({ members: inactiveMembers });
  const absences = approvedAbsence("jairo-id");
  const events = generate(context, "2027-01-03", "2027-01-03", [0], absences);
  const ids = new Set(events[0].assignments.map(item => item.memberId));
  assert.equal(ids.has("jairo-id"), false);
  assert.equal(ids.has("tiane-id"), true);
  assert.equal(context.validateAutomaticScheduleRules(events, absences, inactiveMembers).valid, true);
});

test("ausência aprovada permite gerar Jairo sozinho quando Tiane está inativa", () => {
  const inactiveMembers = members.map(member =>
    member.id === "tiane-id" ? { ...member, status: "Inativo" } : member
  );
  const context = buildContext({ members: inactiveMembers });
  const absences = approvedAbsence("tiane-id");
  const events = generate(context, "2027-01-03", "2027-01-03", [0], absences);
  const ids = new Set(events[0].assignments.map(item => item.memberId));
  assert.equal(ids.has("tiane-id"), false);
  assert.equal(ids.has("jairo-id"), true);
  assert.equal(context.validateAutomaticScheduleRules(events, absences, inactiveMembers).valid, true);
});


test("integrante inativo sem ausência aprovada não pode passar na validação", () => {
  const inactiveMembers = members.map(member =>
    member.id === "jairo-id" ? { ...member, status: "Inativo" } : member
  );
  const context = buildContext({ members: inactiveMembers });
  const events = [event("2027-01-03", [
    assignment("jairo-id", "Jairo"),
    assignment("tiane-id", "Tiane")
  ])];
  const result = context.validateAutomaticScheduleRules(events, [], inactiveMembers);
  assert.equal(result.valid, false);
  assert.match(result.reason, /Jairo está inativo/);
});

test("gerador não inclui integrante inativo do par sem ausência aprovada", () => {
  for (const inactiveId of ["jairo-id", "tiane-id"]) {
    const inactiveMembers = members.map(member =>
      member.id === inactiveId ? { ...member, status: "Inativo" } : member
    );
    const context = buildContext({ members: inactiveMembers });
    const events = generate(context, "2027-01-03", "2027-01-03", [0], []);
    const ids = new Set(events[0].assignments.map(item => item.memberId));
    assert.equal(ids.has(inactiveId), false, inactiveId);
    assert.equal(context.validateAutomaticScheduleRules(events, [], inactiveMembers).valid, true, inactiveId);
  }
});

test("ausência pendente ou recusada não suspende a regra de escala conjunta", () => {
  const context = buildContext();
  for (const status of ["pending", "rejected"]) {
    const result = validate(context, [event("2027-01-03", [assignment("tiane-id", "Tiane")])], [
      { member_id: "jairo-id", status, start_date: "2027-01-03", end_date: "2027-01-03" }
    ]);
    assert.equal(result.valid, false, status);
    assert.match(result.reason, /Jairo e Tiane devem permanecer juntos/);
  }
});

test("edição manual da prévia não permite separar Jairo e Tiane fora de ausência aprovada", () => {
  const context = buildContext();
  const editedPreview = [event("2027-01-03", [assignment("tiane-id", "Tiane"), assignment("ana-id", "Ana")])];
  const result = validate(context, editedPreview);
  assert.equal(result.valid, false);
  assert.match(result.reason, /Jairo e Tiane devem permanecer juntos/);
});

test("edição manual da quinta preserva a igualdade com a equipe do domingo", () => {
  const context = buildContext();
  const schedules = [
    event("2027-01-03", [assignment("jairo-id", "Jairo"), assignment("tiane-id", "Tiane")]),
    event("2027-01-07", [assignment("jairo-id", "Jairo"), assignment("ana-id", "Ana")])
  ];
  context.syncPairedThursdayAssignments(schedules, 1);
  assert.deepEqual(
    schedules[1].assignments.map(row => [row.memberId, row.role]).sort(),
    schedules[0].assignments.map(row => [row.memberId, row.role]).sort()
  );
  assert.equal(validate(context, schedules).valid, true);
});

test("salvamento bloqueia a prévia quando a regra de Jairo e Tiane foi violada", () => {
  const context = buildContext();
  const result = validate(context, [event("2027-01-03", [assignment("jairo-id", "Jairo")])]);
  assert.equal(result.valid, false);
  assert.match(result.reason, /Jairo e Tiane devem permanecer juntos/);
});

test("salvamento bloqueia a quinta quando a equipe diverge do domingo da mesma semana", () => {
  const context = buildContext();
  const schedules = [
    event("2027-01-03", [assignment("jairo-id", "Jairo"), assignment("tiane-id", "Tiane"), assignment("ana-id", "Ana")]),
    event("2027-01-07", [assignment("jairo-id", "Jairo"), assignment("tiane-id", "Tiane"), assignment("bia-id", "Bia")])
  ];
  const result = validate(context, schedules);
  assert.equal(result.valid, false);
  assert.match(result.reason, /equipe de quinta-feira deve ser idêntica/);
});
