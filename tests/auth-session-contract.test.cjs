const test = require("node:test");
const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
const { resolve } = require("node:path");

const script = readFileSync(resolve(__dirname, "../script.js"), "utf8");

function section(start, end) {
  const from = script.indexOf(start);
  assert.notEqual(from, -1, "seção inicial encontrada: " + start);
  const to = script.indexOf(end, from + start.length);
  assert.notEqual(to, -1, "seção final encontrada: " + end);
  return script.slice(from, to);
}

const sessionCheck = section("async function performAdminSessionCheck(session){", "\nif (window.supabaseClient?.auth)");
const authListener = section("if (window.supabaseClient?.auth) {", "\nasync function initializeAuthentication()");
const initializeAuth = section("async function initializeAuthentication(){", '\n$("login-form").addEventListener');

test("sessão ausente mantém o aplicativo bloqueado antes de consultar perfil", () => {
  const noSession = sessionCheck.slice(0, sessionCheck.indexOf('const { data, error }'));
  assert.match(noSession, /if\s*\(!session\?\.user\)\s*\{\s*showLogin\(\)/);
  assert.match(noSession, /return;/);
});

test("consulta de perfil é vinculada ao ID do usuário autenticado", () => {
  assert.match(sessionCheck, /\.from\("user_profiles"\)/);
  assert.match(sessionCheck, /\.select\("access_role,member_id"\)/);
  assert.match(sessionCheck, /\.eq\("id",\s*session\.user\.id\)/);
  assert.match(sessionCheck, /\.maybeSingle\(\)/);
});

test("falha ao consultar perfil bloqueia a entrada", () => {
  const errorBranch = sessionCheck.slice(sessionCheck.indexOf("if (error)"), sessionCheck.indexOf("if (!data)"));
  assert.match(errorBranch, /showLogin\(\)/);
  assert.match(errorBranch, /return;/);
});

test("perfil ausente bloqueia a entrada", () => {
  const missingProfile = sessionCheck.slice(sessionCheck.indexOf("if (!data)"), sessionCheck.indexOf("currentUserRole = data.access_role"));
  assert.match(missingProfile, /showLogin\(\)/);
  assert.match(missingProfile, /return;/);
});

test("integrante sem vínculo não carrega agenda nem entra no aplicativo", () => {
  const memberBranch = sessionCheck.slice(sessionCheck.indexOf('if (currentUserRole === "member")'), sessionCheck.indexOf('if (currentUserRole !== "admin")'));
  const missingMember = memberBranch.slice(0, memberBranch.indexOf("await loadMemberSchedule()"));
  assert.match(missingMember, /if \(!currentMemberId\)/);
  assert.match(missingMember, /showLogin\(\)/);
  assert.match(missingMember, /return;/);
});

test("integrante só entra após agenda carregar e é direcionado à própria agenda", () => {
  const memberBranch = sessionCheck.slice(sessionCheck.indexOf('if (currentUserRole === "member")'), sessionCheck.indexOf('if (currentUserRole !== "admin")'));
  assert.match(memberBranch, /await loadMemberSchedule\(\)/);
  assert.match(memberBranch, /if \(!memberScheduleReady\)/);
  assert.match(memberBranch, /showAuthenticatedApp\(session\.user\)/);
  assert.match(memberBranch, /navigate\("my-schedule"\)/);
});

test("perfil com função desconhecida é bloqueado", () => {
  const unknownRole = sessionCheck.slice(sessionCheck.indexOf('if (currentUserRole !== "admin")'), sessionCheck.indexOf("memberScheduleReady = false;"));
  assert.match(unknownRole, /showLogin\(\)/);
  assert.match(unknownRole, /return;/);
});

test("administrador só entra após diretório administrativo carregar", () => {
  const adminBranch = sessionCheck.slice(sessionCheck.indexOf("memberScheduleReady = false;"));
  assert.match(adminBranch, /await loadCloudDirectory\(\)/);
  assert.match(adminBranch, /if \(!cloudDirectoryReady\)/);
  assert.match(adminBranch, /showLogin\(\)/);
  assert.match(adminBranch, /showAuthenticatedApp\(session\.user\)/);
});

test("interface oculta controles administrativos e páginas de integrante conforme o perfil", () => {
  const ui = section("function showAuthenticatedApp(user){", "\nfunction showLogin()");
  assert.match(ui, /const isAdmin = currentUserRole === "admin"/);
  assert.match(ui, /element\.hidden = !isAdmin/);
  assert.match(ui, /memberNav\.hidden = isAdmin/);
  assert.match(ui, /memberRequestsNav\.hidden = isAdmin/);
});

test("evento SIGNED_OUT limpa estado de autorização e volta à tela de login", () => {
  const signedOut = authListener.slice(authListener.indexOf('if (event === "SIGNED_OUT")'), authListener.indexOf('if (event === "PASSWORD_RECOVERY")'));
  for (const expected of ["currentUserRole = null", "currentMemberId = null", "memberScheduleReady = false", "cloudDirectoryReady = false", "authCheckUserId = null", "showLogin()"]) {
    assert.ok(signedOut.includes(expected), "estado de saída inclui: " + expected);
  }
});

test("inicialização falha fechada quando getSession retorna erro", () => {
  const errorBranch = initializeAuth.slice(initializeAuth.indexOf("if (error)"), initializeAuth.indexOf("if (passwordSetupPending"));
  assert.match(initializeAuth, /auth\.getSession\(\)/);
  assert.match(errorBranch, /showLogin\(\)/);
  assert.match(errorBranch, /return;/);
});

test("eventos de autenticação relevantes revalidam a sessão", () => {
  assert.match(authListener, /"SIGNED_IN",\s*"TOKEN_REFRESHED",\s*"INITIAL_SESSION",\s*"USER_UPDATED"/);
  assert.match(authListener, /queueMicrotask\(\(\) => checkAdminSession\(session\)\)/);
});
