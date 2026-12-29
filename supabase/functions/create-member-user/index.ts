import { createClient } from "npm:@supabase/supabase-js@2.89.0";
import { isDuplicateAuthError, isDuplicateMemberLinkError, validateCreateMemberPayload } from "./validation.mjs";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function jsonResponse(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }
  if (req.method !== "POST") {
    return jsonResponse({ error: "Método não permitido." }, 405);
  }

  try {
    const authorization = req.headers.get("Authorization") || "";
    const tokenMatch = authorization.match(/^Bearer\s+(.+)$/i);
    if (!tokenMatch) return jsonResponse({ error: "Sessão administrativa não encontrada." }, 401);

    const supabaseUrl = Deno.env.get("SUPABASE_URL");
    if (!supabaseUrl) throw new Error("SUPABASE_URL ausente");

    let secretKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
    const secretKeysJson = Deno.env.get("SUPABASE_SECRET_KEYS");
    if (secretKeysJson) {
      try {
        const secretKeys = JSON.parse(secretKeysJson) as Record<string, string>;
        secretKey = secretKeys.default || Object.values(secretKeys)[0] || secretKey;
      } catch (configurationError) {
        console.error("Configuração SUPABASE_SECRET_KEYS inválida:", configurationError);
        throw new Error("Configuração administrativa inválida");
      }
    }
    if (!secretKey) throw new Error("Chave administrativa do Supabase ausente");

    const admin = createClient(supabaseUrl, secretKey, {
      auth: { autoRefreshToken: false, persistSession: false, detectSessionInUrl: false },
    });

    const { data: authData, error: authError } = await admin.auth.getUser(tokenMatch[1]);
    if (authError || !authData.user) {
      return jsonResponse({ error: "Sua sessão expirou. Entre novamente como administrador." }, 401);
    }

    const { data: callerProfile, error: callerError } = await admin
      .from("user_profiles")
      .select("access_role")
      .eq("id", authData.user.id)
      .maybeSingle();
    if (callerError) {
      console.error("Falha ao consultar perfil administrativo:", callerError);
      throw new Error("Falha ao validar administrador");
    }
    if (callerProfile?.access_role !== "admin") {
      return jsonResponse({ error: "Somente administradores podem criar contas de integrantes." }, 403);
    }

    let body: unknown;
    try {
      body = await req.json();
    } catch {
      return jsonResponse({ error: "Corpo da requisição inválido." }, 400);
    }
    const validation = validateCreateMemberPayload(body);
    if (!validation.data) {
      return jsonResponse({ error: validation.error }, 400);
    }
    const { memberId, email } = validation.data;

    const { data: member, error: memberError } = await admin
      .from("members")
      .select("id,name,status")
      .eq("id", memberId)
      .maybeSingle();
    if (memberError) {
      console.error("Falha ao consultar integrante:", memberError);
      throw new Error("Falha ao consultar integrante");
    }
    if (!member) return jsonResponse({ error: "Integrante não encontrado." }, 404);
    if (member.status !== "Ativo") {
      return jsonResponse({ error: "Só é possível criar acesso para integrantes ativos." }, 400);
    }

    const { data: existingLink, error: linkError } = await admin
      .from("user_profiles")
      .select("id")
      .eq("member_id", memberId)
      .maybeSingle();
    if (linkError) {
      console.error("Falha ao consultar vínculo do integrante:", linkError);
      throw new Error("Falha ao consultar vínculo");
    }
    if (existingLink) {
      return jsonResponse({ error: "Este integrante já possui uma conta de acesso vinculada. Deixe o campo de e-mail em branco." }, 409);
    }

    const { data: created, error: createError } = await admin.auth.admin.createUser({
      email,
      email_confirm: true,
      user_metadata: { full_name: member.name },
    });
    if (createError) {
      console.error("Falha ao criar usuário no Supabase Auth:", createError);
      const duplicate = isDuplicateAuthError(createError.message);
      return jsonResponse({
        error: duplicate
          ? "Este e-mail já está cadastrado no sistema. Confira o endereço ou verifique a conta existente."
          : "Não foi possível criar a conta. Tente novamente; se o problema persistir, contate o administrador.",
      }, duplicate ? 409 : 500);
    }
    if (!created.user) throw new Error("O Supabase não retornou a conta criada.");

    const { error: profileError } = await admin.from("user_profiles").insert({
      id: created.user.id,
      full_name: member.name,
      access_role: "member",
      member_id: memberId,
    });
    if (profileError) {
      const duplicateMemberLink = isDuplicateMemberLinkError(profileError);
      console.error("Falha ao vincular perfil do integrante:", profileError);
      const { error: rollbackError } = await admin.auth.admin.deleteUser(created.user.id);
      if (rollbackError) {
        console.error("Falha ao desfazer conta sem perfil:", rollbackError);
        return jsonResponse({
          error: "A conta de acesso foi criada, mas não foi possível concluir o vínculo nem desfazer a criação. Não tente novamente; contate o administrador.",
        }, 500);
      }
      return jsonResponse({
        error: duplicateMemberLink
          ? "Este integrante já possui uma conta de acesso vinculada. Confira o cadastro antes de tentar novamente."
          : "Não foi possível concluir o vínculo da conta. A criação foi desfeita; tente novamente mais tarde.",
      }, duplicateMemberLink ? 409 : 500);
    }

    return jsonResponse({
      success: true,
      userId: created.user.id,
      memberId,
      email,
      message: "Conta criada e vinculada. O integrante poderá definir a senha pelo fluxo de recuperação.",
    }, 201);
  } catch (error) {
    console.error("create-member-user: erro interno", error);
    return jsonResponse({
      error: "Não foi possível concluir a criação da conta. Tente novamente; se o problema persistir, contate o administrador.",
    }, 500);
  }
});
