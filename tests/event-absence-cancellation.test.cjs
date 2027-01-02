const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");
const test = require("node:test");

const source = fs.readFileSync("script.js", "utf8");
const migration = fs.readFileSync("supabase/migrations/20270102163401_add_approved_event_absence_cancellation.sql", "utf8");
const start = source.indexOf("async function cancelApprovedEventAbsenceRequest(");
const end = source.indexOf("\n$(\"absence-period-form\")", start);
assert.notEqual(start, -1, "handler de cancelamento deve existir");
assert.notEqual(end, -1, "limite do handler deve existir");
const handlerSource = source.slice(start, end);

function makeContext({reason = "Retorno à disponibilidade", confirmation = true} = {}) {
  const calls = { rpc: [], reloadAbsences: 0, reloadEvents: 0, save: 0, adminRender: 0, history: 0, dashboard: 0, alerts: [] };
  const context = {
    prompt: () => reason,
    confirm: () => confirmation,
    alert: message => calls.alerts.push(message),
    console: { error() {} },
    window: {
      supabaseClient: {
        rpc: async (name, args) => {
          calls.rpc.push({ name, args });
          return { error: null };
        }
      }
    },
    loadApprovedAbsencePeriods: async () => { calls.reloadAbsences += 1; },
    loadCloudEvents: async () => { calls.reloadEvents += 1; },
    saveDB: () => { calls.save += 1; },
    renderAdminRequests: async () => { calls.adminRender += 1; },
    renderHistory: () => { calls.history += 1; },
    refreshDashboardRequestCount: () => { calls.dashboard += 1; }
  };
  vm.runInNewContext(handlerSource, context);
  return { run: context.cancelApprovedEventAbsenceRequest, calls };
}

test("cancelamento pontual usa RPC, exige motivo e atualiza agenda e histórico", async () => {
  const { run, calls } = makeContext();
  await run("request-1");
  assert.equal(calls.rpc.length, 1);
  assert.equal(calls.rpc[0].name, "cancel_approved_event_absence_request");
  assert.equal(calls.rpc[0].args.p_request_id, "request-1");
  assert.equal(calls.rpc[0].args.p_cancellation_reason, "Retorno à disponibilidade");
  assert.equal(calls.reloadAbsences, 1);
  assert.equal(calls.reloadEvents, 1);
  assert.equal(calls.save, 1);
  assert.equal(calls.adminRender, 1);
  assert.equal(calls.history, 1);
});

test("cancelar o prompt ou não confirmar não altera o banco", async () => {
  const cancelledPrompt = makeContext({ reason: null });
  await cancelledPrompt.run("request-1");
  assert.equal(cancelledPrompt.calls.rpc.length, 0);
  const declined = makeContext({ confirmation: false });
  await declined.run("request-1");
  assert.equal(declined.calls.rpc.length, 0);
});

test("migração protege o cancelamento com autorização administrativa e auditoria", () => {
  assert.match(migration, /cancel_approved_event_absence_request/);
  assert.match(migration, /auth\.uid\(\).*access_role = 'admin'/s);
  assert.match(migration, /old\.status = 'approved'/);
  assert.match(migration, /new\.status = 'cancelled'/);
  assert.match(migration, /cancelled_at/);
  assert.match(migration, /cancelled_by/);
  assert.match(migration, /cancellation_reason/);
  assert.match(migration, /for update/);
});
