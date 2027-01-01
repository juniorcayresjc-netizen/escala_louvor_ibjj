const test = require("node:test");
const assert = require("node:assert/strict");
const vm = require("node:vm");
const { readFileSync } = require("node:fs");
const { resolve } = require("node:path");

const source = readFileSync(resolve(__dirname, "../script.js"), "utf8");
const authEnd = source.indexOf("\nfunction uid(){");
assert.notEqual(authEnd, -1, "bloco de autenticação encontrado");
const authSource = source.slice(0, authEnd);

function makeElement() {
  return {
    hidden: false, disabled: false, value: "", textContent: "",
    classList: { add() {}, remove() {}, toggle() {} },
    listeners: {},
    addEventListener(name, callback) { this.listeners[name] = callback; },
    focus() {}
  };
}

function harness({ signInResult, profileResult, signOutResult = { error: null }, member = false } = {}) {
  const ids = ["auth-screen","user-email","login-form","password-setup-form","login-email","login-password","send-login","forgot-password","new-password","confirm-password","save-password","logout-button","auth-message","password-setup-message","my-schedule","member-requests"];
  const elements = Object.fromEntries(ids.map(id => [id, makeElement()]));
  elements["login-email"].value = "teste@example.invalid";
  elements["login-password"].value = "senha-ficticia";
  let authListener;
  const calls = { signIn: [], signOut: 0, profile: 0, schedule: 0, directory: 0, navigation: [] };
  const auth = {
    onAuthStateChange(callback) { authListener = callback; },
    async signInWithPassword(credentials) {
      calls.signIn.push(credentials);
      return signInResult || { data: { session: { user: { id: "user-1", email: credentials.email } } }, error: null };
    },
    async signOut() {
      calls.signOut++;
      if (!signOutResult.error && authListener) authListener("SIGNED_OUT", null);
      return signOutResult;
    },
    async getSession() { return { data: { session: null }, error: null }; }
  };
  const client = {
    auth,
    from(table) {
      assert.equal(table, "user_profiles");
      calls.profile++;
      return { select(columns) {
        assert.equal(columns, "access_role,member_id");
        return { eq(column, value) {
          assert.equal(column, "id");
          assert.equal(value, "user-1");
          return { async maybeSingle() {
            return profileResult || { data: { access_role: member ? "member" : "admin", member_id: member ? "member-1" : null }, error: null };
          }};
        }};
      }};
    }
  };
  const context = {
    window: { supabaseClient: client, location: { search: "", hash: "", origin: "https://example.invalid" } },
    document: {
      body: { classList: { add() {}, remove() {} } },
      getElementById(id) { return elements[id] || null; },
      querySelectorAll() { return []; },
      querySelector() { return null; }
    },
    URLSearchParams, console: { error() {}, log() {} }, alert() {},
    queueMicrotask(callback) { callback(); },
    loadCloudDirectory: async () => { calls.directory++; context.__setDirectoryReady(true); },
    loadMemberSchedule: async () => { calls.schedule++; context.__setScheduleReady(true); },
    navigate(page) { calls.navigation.push(page); }
  };
  vm.createContext(context);
  const expose = [
    "let __directoryReady = false;",
    "let __scheduleReady = false;",
    "function __setDirectoryReady(value) { cloudDirectoryReady = value; }",
    "function __setScheduleReady(value) { memberScheduleReady = value; }",
    "globalThis.__authTest = {",
    "performAdminSessionCheck, checkAdminSession,",
    "getRole: () => currentUserRole, getMemberId: () => currentMemberId",
    "};"
  ].join("\n");
  vm.runInContext(authSource + "\n" + expose, context);
  context.__setDirectoryReady = value => vm.runInContext("__setDirectoryReady(" + Boolean(value) + ")", context);
  context.__setScheduleReady = value => vm.runInContext("__setScheduleReady(" + Boolean(value) + ")", context);
  return { context, elements, calls };
}

test("login aceito valida o perfil e libera o painel administrativo", async () => {
  const h = harness();
  await h.elements["login-form"].listeners.submit({ preventDefault() {} });
  assert.equal(h.calls.signIn.length, 1);
  assert.equal(h.calls.signIn[0].email, "teste@example.invalid");
  assert.equal(h.calls.signIn[0].password, "senha-ficticia");
  assert.equal(h.calls.profile, 1);
  assert.equal(h.calls.directory, 1);
  assert.equal(h.context.__authTest.getRole(), "admin");
  assert.equal(h.elements["auth-screen"].hidden, true);
  assert.equal(h.elements["send-login"].disabled, false);
});

test("login rejeitado não consulta perfil nem libera o aplicativo", async () => {
  const h = harness({ signInResult: { data: { session: null }, error: { message: "Credenciais inválidas" } } });
  await h.elements["login-form"].listeners.submit({ preventDefault() {} });
  assert.equal(h.calls.profile, 0);
  assert.equal(h.calls.directory, 0);
  assert.equal(h.elements["auth-screen"].hidden, false);
  assert.match(h.elements["auth-message"].textContent, /Credenciais inválidas/);
  assert.equal(h.elements["send-login"].disabled, false);
});

test("falha na consulta do perfil mantém o usuário fora do aplicativo", async () => {
  const h = harness({ profileResult: { data: null, error: { message: "falha simulada" } } });
  await h.elements["login-form"].listeners.submit({ preventDefault() {} });
  assert.equal(h.calls.directory, 0);
  assert.equal(h.elements["auth-screen"].hidden, false);
  assert.equal(h.context.__authTest.getRole(), null);
});

test("integrante carrega agenda e é direcionado à própria página", async () => {
  const h = harness({ member: true });
  await h.elements["login-form"].listeners.submit({ preventDefault() {} });
  assert.equal(h.calls.schedule, 1);
  assert.equal(h.calls.navigation.length, 1);
  assert.equal(h.calls.navigation[0], "my-schedule");
  assert.equal(h.context.__authTest.getRole(), "member");
  assert.equal(h.context.__authTest.getMemberId(), "member-1");
  assert.equal(h.elements["auth-screen"].hidden, true);
});

test("logout bem-sucedido limpa estado e retorna à tela de login", async () => {
  const h = harness();
  await h.elements["login-form"].listeners.submit({ preventDefault() {} });
  await h.elements["logout-button"].listeners.click();
  assert.equal(h.calls.signOut, 1);
  assert.equal(h.context.__authTest.getRole(), null);
  assert.equal(h.context.__authTest.getMemberId(), null);
  assert.equal(h.elements["auth-screen"].hidden, false);
  assert.equal(h.elements["login-password"].value, "");
});

test("falha no logout não simula saída nem limpa o estado de acesso", async () => {
  const h = harness({ signOutResult: { error: { message: "falha simulada" } } });
  await h.elements["login-form"].listeners.submit({ preventDefault() {} });
  await h.elements["logout-button"].listeners.click();
  assert.equal(h.calls.signOut, 1);
  assert.equal(h.context.__authTest.getRole(), "admin");
  assert.equal(h.elements["auth-screen"].hidden, true);
});

test("sessão ausente é bloqueada antes da consulta do perfil", async () => {
  const h = harness();
  await h.context.__authTest.performAdminSessionCheck(null);
  assert.equal(h.calls.profile, 0);
  assert.equal(h.elements["auth-screen"].hidden, false);
});
