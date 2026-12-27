import { createClient } from "npm:@supabase/supabase-js@2.89.0";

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
    if (!supabaseUrl) throw new Error("Configuração SUPABASE_URL ausente.");

    let secretKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
    const secretKeysJson = Deno.env.get("SUPABASE_SECRET_KEYS");
    if (secretKeysJson) {
      const secretKeys = JSON.parse(secretKeysJson) as Record<string, string>;
      secretKey = secretKeys.default || Object.values(secretKeys)[0] || secretKey;
    }
    if (!secretKey) throw new Error("Chave administrativa do Supabase não configurada.");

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
    if (callerError) throw callerError;
    if (callerProfile?.access_role !== "admin") {
      return jsonResponse({ error: "Somente administradores podem criar contas de integrantes." }, 403);
    }

    const body = await req.json();
    const memberId = String(body.memberId || "").trim();
    const email = String(body.email || "").trim().toLowerCase();
    const fullName = String(body.fullName || "").trim();

    if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(memberId)) {
      return jsonResponse({ error: "Integrante inválido." }, 400);
    }
    if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email) || email.length > 254) {
      return jsonResponse({ error: "Informe um e-mail válido." }, 400);
    }
    if (!fullName || fullName.length > 120) {
      return jsonResponse({ error: "Nome do integrante inválido." }, 400);
    }

    const { data: member, error: memberError } = await admin
      .from("members")
      .select("id,name,status")
      .eq("id", memberId)
      .maybeSingle();
    if (memberError) throw memberError;
    if (!member) return jsonResponse({ error: "Integrante não encontrado." }, 404);
    if (member.status !== "Ativo") {
      return jsonResponse({ error: "Só é possível criar acesso para integrantes ativos." }, 400);
    }

    const { data: existingLink, error: linkError } = await admin
      .from("user_profiles")
      .select("id")
      .eq("member_id", memberId)
      .maybeSingle();
    if (linkError) throw linkError;
    if (existingLink) {
      return jsonResponse({ error: "Este integrante já possui uma conta de acesso vinculada. Deixe o campo de e-mail em branco." }, 409);
    }

    const { data: created, error: createError } = await admin.auth.admin.createUser({
      email,
      email_confirm: true,
      user_metadata: { full_name: fullName },
    });
    if (createError) {
      const duplicate = /already|registered|exists/i.test(createError.message);
      return jsonResponse({
        error: duplicate
          ? "Este e-mail já está cadastrado no sistema. Confira o endereço ou verifique a conta existente."
          : "Não foi possível criar a conta: " + createError.message,
      }, duplicate ? 409 : 400);
    }
    if (!created.user) throw new Error("O Supabase não retornou a conta criada.");

    const { error: profileError } = await admin.from("user_profiles").insert({
      id: created.user.id,
      full_name: fullName,
      access_role: "member",
      member_id: memberId,
    });
    if (profileError) {
      const { error: rollbackError } = await admin.auth.admin.deleteUser(created.user.id);
      if (rollbackError) {
        console.error("Falha ao desfazer conta sem perfil:", rollbackError.message);
      }
      throw new Error("A conta foi criada, mas não foi possível concluir o vínculo. " + profileError.message);
    }

    return jsonResponse({
      success: true,
      userId: created.user.id,
      memberId,
      email,
      message: "Conta criada e vinculada. O integrante poderá definir a senha pelo fluxo de recuperação.",
    }, 201);
  } catch (error) {
    console.error("create-member-user:", error);
    return jsonResponse({ error: error instanceof Error ? error.message : "Erro interno ao criar conta." }, 500);
  }
});
