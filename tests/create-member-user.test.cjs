const test = require("node:test");
const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
const { resolve } = require("node:path");
let validation;
test("valida e normaliza o payload sem coerções implícitas", async () => {
  validation = await import("../supabase/functions/create-member-user/validation.mjs");
  assert.deepEqual(validation.validateCreateMemberPayload({memberId:"6d5ea886-5a15-4166-b49a-7b2a29ae5315",email:"  JUNIOR@EXAMPLE.COM  ",fullName:"ignorado"}), {data:{memberId:"6d5ea886-5a15-4166-b49a-7b2a29ae5315",email:"junior@example.com"}});
});
test("rejeita corpo ausente, array e tipos incorretos", async () => {
  validation ||= await import("../supabase/functions/create-member-user/validation.mjs");
  for (const value of [null,undefined,[],"texto",{memberId:123,email:"a@b.com"}]) assert.equal(validation.validateCreateMemberPayload(value).data,undefined);
});
test("rejeita UUID e e-mail inválidos, espaços internos e e-mail excessivo", async () => {
  validation ||= await import("../supabase/functions/create-member-user/validation.mjs");
  const id="6d5ea886-5a15-4166-b49a-7b2a29ae5315";
  assert.equal(validation.validateCreateMemberPayload({memberId:"x",email:"a@b.com"}).error,"Integrante inválido.");
  for (const email of ["sem-email","bad email@example.com","a".repeat(250)+"@b.com"]) assert.equal(validation.validateCreateMemberPayload({memberId:id,email}).error,"Informe um e-mail válido.");
});
test("classifica conta Auth duplicada sem expor a mensagem original", async () => {
  validation ||= await import("../supabase/functions/create-member-user/validation.mjs");
  assert.equal(validation.isDuplicateAuthError("User already registered"),true);
  assert.equal(validation.isDuplicateAuthError("email already exists"),true);
  assert.equal(validation.isDuplicateAuthError("temporary database unavailable"),false);
  assert.equal(validation.isDuplicateAuthError(null),false);
});
test("reconhece a restrição única do vínculo do integrante", async () => {
  validation ||= await import("../supabase/functions/create-member-user/validation.mjs");
  assert.equal(validation.isDuplicateMemberLinkError({code:"23505",message:'duplicate key violates "user_profiles_member_id_unique"'}),true);
  assert.equal(validation.isDuplicateMemberLinkError({code:"23505",message:'duplicate key violates "user_profiles_pkey"'}),false);
  assert.equal(validation.isDuplicateMemberLinkError({code:"42501",message:"permission denied"}),false);
  assert.equal(validation.isDuplicateMemberLinkError(null),false);
});

test("a interface não revela erros internos nem recomenda repetir sem verificar", () => {
  const script = readFileSync(resolve(__dirname, "../script.js"), "utf8");
  assert.match(script, /a criação do acesso não foi confirmada/);
  assert.match(script, /Antes de tentar novamente, confira se já existe uma conta/);
  assert.doesNotMatch(script, /accountError\.message\|\|String\(accountError\)/);
  assert.doesNotMatch(script, /Você pode editar o integrante e tentar novamente/);
});
