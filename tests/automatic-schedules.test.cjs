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
  "dateKeyFromParts",
  "generateAutomaticSchedules"
].map(extractFunction).join("\n");

function buildContext(overrides = {}) {
  const members = [
    { id: "jairo-id", name: "Jairo", status: "Ativo", roles: ["Backing vocal"] },
    { id: "tiane-id", name: "Tiane", status: "Ativo", roles: ["Backing vocal"] },
    { id: "ana-id", name: "Ana", status: "Ativo", roles: ["Backing vocal"] },
    { id: "bia-id", name: "Bia", status: "Ativo", roles: ["Backing vocal"] }
  ];
  const context = {
    db: {
      members: overrides.members || members,
      roles: overrides.roles || ["Backing vocal"],
      events: overrides.events || []
    }
  };
  vm.runInNewContext(functions, context);
  return context;
}

function generate(context, start, end, weekdays = [0, 4]) {
  return context.generateAutomaticSchedules({
    name: "Culto",
    type: "Culto",
    start,
    end,
    weekdays,
    times: { 0: "19:00", 4: "20:00" },
    location: "",
    notes: ""
  });
}

function memberIds(event) {
  return event.assignments.map(item => item.memberId).sort();
}

test("repete na quinta a equipe e as funções do domingo da mesma semana", () => {
  const context = buildContext();
  const events = generate(context, "2027-01-03", "2027-01-07");
  assert.equal(events.length, 2);
  const sunday = events.find(item => item.date === "2027-01-03");
  const thursday = events.find(item => item.date === "2027-01-07");
  assert.ok(sunday);
  assert.ok(thursday);
  assert.deepEqual(memberIds(thursday), memberIds(sunday));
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
  assert.deepEqual(memberIds(thursdayOne), memberIds(sundayOne));
  assert.deepEqual(memberIds(thursdayTwo), memberIds(sundayTwo));
  assert.equal(
    sundayOne.assignments.find(item => !["jairo-id", "tiane-id"].includes(item.memberId)).memberId,
    "ana-id"
  );
  assert.equal(
    sundayTwo.assignments.find(item => !["jairo-id", "tiane-id"].includes(item.memberId)).memberId,
    "bia-id"
  );
});

test("Jairo e Tiane são incluídos juntos nas datas geradas quando ambos estão ativos", () => {
  const context = buildContext();
  const events = generate(context, "2027-01-03", "2027-01-14");
  for (const event of events) {
    const ids = new Set(memberIds(event));
    assert.equal(ids.has("jairo-id"), ids.has("tiane-id"), event.date);
  }
});

test.todo("ausência aprovada de Jairo permite escalar Tiane sozinho no período");
test.todo("ausência aprovada de Tiane permite escalar Jairo sozinho no período");
test.todo("ausência pendente ou recusada não suspende a regra de escala conjunta");
test.todo("edição manual da prévia não permite separar Jairo e Tiane fora de uma ausência aprovada");
test.todo("edição manual da quinta preserva a igualdade com a equipe do domingo");
test.todo("salvamento bloqueia a prévia quando a regra de Jairo e Tiane foi violada");
test.todo("salvamento bloqueia a quinta quando a equipe diverge do domingo da mesma semana");
