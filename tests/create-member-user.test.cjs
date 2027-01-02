const test = require("node:test");
const assert = require("node:assert/strict");
const { readFileSync, existsSync } = require("node:fs");
const { resolve } = require("node:path");

const MEMBER_ID = "6d5ea886-5a15-4166-b49a-7b2a29ae5315";
const USER_ID = "new-user-id";
let validation;
let createCreateMemberUserHandler;

async function loadModules() {
  validation ||= await import("../supabase/functions/create-member-user/validation.mjs");
  if (!createCreateMemberUserHandler) {
    const module = await import("../supabase/functions/create-member-user/handler.mjs");
    createCreateMemberUserHandler = module.createCreateMemberUserHandler;
  }
}

function makeAdmin(overrides = {}) {
  const calls = [];
  const admin = {
    getUser: async token => { calls.push(["getUser", token]); return { data: { user: { id: "admin-id" } }, error: null }; },
    getCallerProfile: async id => { calls.push(["getCallerProfile", id]); return { data: { access_role: "admin" }, error: null }; },
    getMember: async id => { calls.push(["getMember", id]); return { data: { id: MEMBER_ID, name: "Nome oficial do banco", status: "Ativo" }, error: null }; },
    getMemberProfile: async id => { calls.push(["getMemberProfile", id]); return { data: null, error: null }; },
    createAuthUser: async input => { calls.push(["createAuthUser", input]); return { data: { user: { id: USER_ID } }, error: null }; },
    createMemberProfile: async input => { calls.push(["createMemberProfile", input]); return { error: null }; },
    deleteAuthUser: async id => { calls.push(["deleteAuthUser", id]); return { error: null }; },
  };
  return { admin: Object.assign(admin, overrides), calls };
}

async function harness({ admin: overrides = {}, env: envOverrides = {}, createAdminClientError } = {}) {
  await loadModules();
  const { admin, calls } = makeAdmin(overrides);
  const env = { SUPABASE_URL: "https://example.supabase.co", SUPABASE_SERVICE_ROLE_KEY: "test-only-secret", ...envOverrides };
  const handler = createCreateMemberUserHandler({
    createAdminClient: () => {
      calls.push(["createAdminClient"]);
      if (createAdminClientError) throw createAdminClientError;
      return admin;
    },
    getEnv: name => env[name],
    logger: { error() {} },
  });
  return { handler, calls };
}

function request({ method = "POST", authorization = "Bearer test-token", body = { memberId: MEMBER_ID, email: " TESTE@EXAMPLE.COM " } } = {}) {
  return new Request("https://local.test/functions/v1/create-member-user", {
    method,
    headers: authorization ? { Authorization: authorization } : {},
    body: method === "POST" ? (typeof body === "string" ? body : JSON.stringify(body)) : undefined,
  });
}

async function result(handler, req = request()) {
  const response = await handler(req);
  return { status: response.status, body: await response.json(), headers: response.headers };
}

test("valida e normaliza payload e ignora fullName enviado pelo cliente", async () => {
  await loadModules();
  assert.deepEqual(validation.validateCreateMemberPayload({ memberId: MEMBER_ID, email: " JUNIOR@EXAMPLE.COM ", fullName: "falso" }), { data: { memberId: MEMBER_ID, email: "junior@example.com" } });
});
test("rejeita corpo, tipos, UUID e e-mails inválidos", async () => {
  await loadModules();
  for (const value of [null, undefined, [], "texto", { memberId: 123, email: "a@b.com" }]) assert.equal(validation.validateCreateMemberPayload(value).data, undefined);
  assert.equal(validation.validateCreateMemberPayload({ memberId: "x", email: "a@b.com" }).error, "Integrante inválido.");
  for (const email of ["sem-email", "bad email@example.com", "a".repeat(250) + "@b.com"]) assert.equal(validation.validateCreateMemberPayload({ memberId: MEMBER_ID, email }).error, "Informe um e-mail válido.");
});
test("classifica duplicidade Auth e vínculo", async () => {
  await loadModules();
  assert.equal(validation.isDuplicateAuthError("User already registered"), true);
  assert.equal(validation.isDuplicateAuthError("temporary database unavailable"), false);
  assert.equal(validation.isDuplicateMemberLinkError({ code: "23505", message: 'duplicate key violates "user_profiles_member_id_unique"' }), true);
  assert.equal(validation.isDuplicateMemberLinkError({ code: "23505", message: 'duplicate key violates "user_profiles_pkey"' }), false);
});
test("usa somente a chave secreta nomeada default, sem escolher outra chave", async () => {
  await loadModules();
  let usedKey;
  const { admin } = makeAdmin();
  const env = {
    SUPABASE_URL: "https://example.supabase.co",
    SUPABASE_SERVICE_ROLE_KEY: "legacy-fallback-secret",
    SUPABASE_SECRET_KEYS: JSON.stringify({ default: "sb_secret_default", billing: "sb_secret_billing" }),
  };
  const handler = createCreateMemberUserHandler({
    createAdminClient: (_url, key) => { usedKey = key; return admin; },
    getEnv: name => env[name],
    logger: { error() {} },
  });
  assert.equal((await result(handler)).status, 201);
  assert.equal(usedKey, "sb_secret_default");
});
test("falha fechada se SUPABASE_SECRET_KEYS não tiver a chave default", async () => {
  await loadModules();
  let clientCreated = false;
  const env = {
    SUPABASE_URL: "https://example.supabase.co",
    SUPABASE_SERVICE_ROLE_KEY: "legacy-fallback-secret",
    SUPABASE_SECRET_KEYS: JSON.stringify({ billing: "sb_secret_billing" }),
  };
  const handler = createCreateMemberUserHandler({
    createAdminClient: () => { clientCreated = true; return makeAdmin().admin; },
    getEnv: name => env[name],
    logger: { error() {} },
  });
  const response = await result(handler);
  assert.equal(response.status, 500);
  assert.equal(clientCreated, false);
});
test("responde OPTIONS sem inicializar cliente administrativo", async () => {
  const { handler, calls } = await harness();
  const response = await handler(request({ method: "OPTIONS" }));
  assert.equal(response.status, 200);
  assert.equal(response.headers.get("access-control-allow-origin"), "*");
  assert.equal(calls.length, 0);
});
test("recusa métodos diferentes de POST", async () => {
  const { handler } = await harness();
  assert.equal((await result(handler, request({ method: "GET" }))).status, 405);
});
test("exige token Bearer e rejeita sessão inválida", async () => {
  let h = await harness();
  assert.equal((await result(h.handler, request({ authorization: "" }))).status, 401);
  h = await harness({ admin: { getUser: async () => ({ data: { user: null }, error: { message: "invalid token" } }) } });
  assert.equal((await result(h.handler)).status, 401);
});
test("bloqueia usuário que não é administrador", async () => {
  const { handler, calls } = await harness({ admin: { getCallerProfile: async () => ({ data: { access_role: "member" }, error: null }) } });
  assert.equal((await result(handler)).status, 403);
  assert.equal(calls.some(call => call[0] === "createAuthUser"), false);
});
test("trata JSON malformado e payload inválido como 400", async () => {
  const { handler } = await harness();
  assert.equal((await result(handler, request({ body: "{" }))).status, 400);
  assert.equal((await result(handler, request({ body: { memberId: "invalido", email: "a@b.com" } }))).status, 400);
});
test("retorna 404 quando o integrante não existe", async () => {
  const { handler, calls } = await harness({ admin: { getMember: async () => ({ data: null, error: null }) } });
  assert.equal((await result(handler)).status, 404);
  assert.equal(calls.some(call => call[0] === "createAuthUser"), false);
});
test("não cria acesso para integrante inativo", async () => {
  const { handler, calls } = await harness({ admin: { getMember: async () => ({ data: { id: MEMBER_ID, name: "Teste", status: "Inativo" }, error: null }) } });
  assert.equal((await result(handler)).status, 400);
  assert.equal(calls.some(call => call[0] === "createAuthUser"), false);
});
test("impede segundo vínculo antes de criar usuário Auth", async () => {
  const { handler, calls } = await harness({ admin: { getMemberProfile: async () => ({ data: { id: "existing-profile" }, error: null }) } });
  assert.equal((await result(handler)).status, 409);
  assert.equal(calls.some(call => call[0] === "createAuthUser"), false);
});
test("trata e-mail Auth duplicado sem expor mensagem interna", async () => {
  const { handler } = await harness({ admin: { createAuthUser: async () => ({ data: null, error: { message: "User already registered: private detail" } }) } });
  const response = await result(handler);
  assert.equal(response.status, 409);
  assert.doesNotMatch(response.body.error, /private detail/);
});
test("envia convite sem confirmar automaticamente e vincula perfil com nome do banco", async () => {
  const { handler, calls } = await harness();
  const response = await result(handler);
  assert.equal(response.status, 201);
  assert.equal(response.body.success, true);
  assert.equal(response.body.email, "teste@example.com");
  assert.match(response.body.message, /Convite de primeiro acesso enviado/);
  const authInput = calls.find(call => call[0] === "createAuthUser")[1];
  assert.equal(authInput.email, "teste@example.com");
  assert.equal(authInput.email_confirm, false);
  assert.deepEqual(authInput.user_metadata, { full_name: "Nome oficial do banco" });
  assert.equal(calls.find(call => call[0] === "createMemberProfile")[1].full_name, "Nome oficial do banco");
});

test("não cria perfil nem tenta rollback quando o envio do convite falha", async () => {
  const { handler, calls } = await harness({
    admin: { createAuthUser: async () => ({ data: null, error: { message: "mail provider unavailable" } }) }
  });
  const response = await result(handler);
  assert.equal(response.status, 500);
  assert.match(response.body.error, /Não foi possível enviar o convite/);
  assert.equal(calls.some(call => call[0] === "createMemberProfile"), false);
  assert.equal(calls.some(call => call[0] === "deleteAuthUser"), false);
});

test("o adaptador da Edge Function usa inviteUserByEmail e não createUser", () => {
  const indexPath = resolve(__dirname, "../supabase/functions/create-member-user/index.ts");
  const indexSource = readFileSync(indexPath, "utf8");
  assert.match(indexSource, /client\.auth\.admin\.inviteUserByEmail\(input\.email,\s*\{\s*data:\s*input\.user_metadata\s*\}\)/);
  assert.doesNotMatch(indexSource, /client\.auth\.admin\.createUser\(/);
});
test("desfaz usuário Auth quando a criação do perfil falha", async () => {
  const { handler, calls } = await harness({ admin: { createMemberProfile: async () => ({ error: { code: "XX000", message: "db detail" } }) } });
  const response = await result(handler);
  assert.equal(response.status, 500);
  assert.match(response.body.error, /conta recém-criada foi desfeita/);
  assert.ok(calls.some(call => call[0] === "deleteAuthUser" && call[1] === USER_ID));
});
test("avisa para não repetir quando rollback também falha", async () => {
  const { handler } = await harness({ admin: {
    createMemberProfile: async () => ({ error: { code: "XX000", message: "insert failed" } }),
    deleteAuthUser: async () => ({ error: { message: "delete failed" } }),
  } });
  const response = await result(handler);
  assert.equal(response.status, 500);
  assert.match(response.body.error, /Não tente novamente/);
});
test("não expõe erro interno quando consulta de perfil falha", async () => {
  const { handler } = await harness({ admin: { getCallerProfile: async () => ({ data: null, error: { message: "secret database detail" } }) } });
  const response = await result(handler);
  assert.equal(response.status, 500);
  assert.doesNotMatch(response.body.error, /secret database detail/);
});
test("a interface não revela erros internos nem recomenda repetir sem verificar", t => {
  const scriptPath = resolve(__dirname, "../script.js");
  if (!existsSync(scriptPath)) return t.skip("script.js será verificado no workflow do repositório");
  const script = readFileSync(scriptPath, "utf8");
  assert.match(script, /a criação do acesso não foi confirmada/);
  assert.match(script, /Antes de tentar novamente, confira se já existe uma conta/);
  assert.doesNotMatch(script, /accountError\.message\|\|String\(accountError\)/);
  assert.doesNotMatch(script, /Você pode editar o integrante e tentar novamente/);
});
