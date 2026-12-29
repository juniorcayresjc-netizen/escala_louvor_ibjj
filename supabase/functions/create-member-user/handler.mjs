import { isDuplicateAuthError, isDuplicateMemberLinkError, validateCreateMemberPayload } from "./validation.mjs";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function jsonResponse(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

function getSecretKey(getEnv, logger) {
  let secretKey = getEnv("SUPABASE_SERVICE_ROLE_KEY") || "";
  const secretKeysJson = getEnv("SUPABASE_SECRET_KEYS");
  if (secretKeysJson) {
    try {
      const secretKeys = JSON.parse(secretKeysJson);
      if (!secretKeys || typeof secretKeys !== "object" || Array.isArray(secretKeys)) {
        throw new Error("Formato de SUPABASE_SECRET_KEYS inválido");
      }
      if (typeof secretKeys.default !== "string" || !secretKeys.default.trim()) {
        throw new Error("Chave secreta padrão do Supabase ausente");
      }
      secretKey = secretKeys.default;
    } catch (error) {
      logger.error("Configuração SUPABASE_SECRET_KEYS inválida:", error);
      throw new Error("Configuração administrativa inválida");
    }
  }
  return secretKey;
}

export function createCreateMemberUserHandler({ createAdminClient, getEnv, logger = console }) {
  return async function handleCreateMemberUser(req) {
    if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
    if (req.method !== "POST") return jsonResponse({ error: "Método não permitido." }, 405);

    try {
      const authorization = req.headers.get("Authorization") || "";
      const tokenMatch = authorization.match(/^Bearer\s+(.+)$/i);
      if (!tokenMatch) return jsonResponse({ error: "Sessão administrativa não encontrada." }, 401);

      const supabaseUrl = getEnv("SUPABASE_URL");
      if (!supabaseUrl) throw new Error("SUPABASE_URL ausente");
      const secretKey = getSecretKey(getEnv, logger);
      if (!secretKey) throw new Error("Chave administrativa do Supabase ausente");
      const admin = createAdminClient(supabaseUrl, secretKey);

      const { data: authData, error: authError } = await admin.getUser(tokenMatch[1]);
      if (authError || !authData?.user) {
        return jsonResponse({ error: "Sua sessão expirou. Entre novamente como administrador." }, 401);
      }

      const { data: callerProfile, error: callerError } = await admin.getCallerProfile(authData.user.id);
      if (callerError) {
        logger.error("Falha ao consultar perfil administrativo:", callerError);
        throw new Error("Falha ao validar administrador");
      }
      if (callerProfile?.access_role !== "admin") {
        return jsonResponse({ error: "Somente administradores podem criar contas de integrantes." }, 403);
      }

      let body;
      try {
        body = await req.json();
      } catch {
        return jsonResponse({ error: "Corpo da requisição inválido." }, 400);
      }
      const validation = validateCreateMemberPayload(body);
      if (!validation.data) return jsonResponse({ error: validation.error }, 400);
      const { memberId, email } = validation.data;

      const { data: member, error: memberError } = await admin.getMember(memberId);
      if (memberError) {
        logger.error("Falha ao consultar integrante:", memberError);
        throw new Error("Falha ao consultar integrante");
      }
      if (!member) return jsonResponse({ error: "Integrante não encontrado." }, 404);
      if (member.status !== "Ativo") {
        return jsonResponse({ error: "Só é possível criar acesso para integrantes ativos." }, 400);
      }

      const { data: existingLink, error: linkError } = await admin.getMemberProfile(memberId);
      if (linkError) {
        logger.error("Falha ao consultar vínculo do integrante:", linkError);
        throw new Error("Falha ao consultar vínculo");
      }
      if (existingLink) {
        return jsonResponse({ error: "Este integrante já possui uma conta de acesso vinculada. Deixe o campo de e-mail em branco." }, 409);
      }

      const { data: created, error: createError } = await admin.createAuthUser({
        email,
        email_confirm: false,
        user_metadata: { full_name: member.name },
      });
      if (createError) {
        logger.error("Falha ao enviar convite e criar usuário no Supabase Auth:", createError);
        const duplicate = isDuplicateAuthError(createError.message);
        return jsonResponse({
          error: duplicate
            ? "Este e-mail já está cadastrado no sistema ou possui um convite anterior. Verifique a conta antes de tentar novamente."
            : "Não foi possível enviar o convite. Nenhuma conta foi confirmada; verifique o Auth antes de repetir a operação.",
        }, duplicate ? 409 : 500);
      }
      if (!created?.user) throw new Error("O Supabase não retornou a conta convidada.");

      const { error: profileError } = await admin.createMemberProfile({
        id: created.user.id,
        full_name: member.name,
        access_role: "member",
        member_id: memberId,
      });
      if (profileError) {
        const duplicateMemberLink = isDuplicateMemberLinkError(profileError);
        logger.error("Falha ao vincular perfil do integrante após convite:", profileError);
        const { error: rollbackError } = await admin.deleteAuthUser(created.user.id);
        if (rollbackError) {
          logger.error("Falha ao desfazer usuário convidado sem perfil:", rollbackError);
          return jsonResponse({
            error: "O convite pode ter sido enviado, mas o vínculo falhou e a conta não pôde ser desfeita. Não tente novamente; contate o administrador.",
          }, 500);
        }
        return jsonResponse({
          error: duplicateMemberLink
            ? "O convite foi iniciado, mas o integrante já possui outra conta vinculada. A conta recém-criada foi desfeita; confira o cadastro antes de tentar novamente."
            : "O convite foi iniciado, mas o vínculo falhou. A conta recém-criada foi desfeita; confira o e-mail recebido antes de tentar novamente.",
        }, duplicateMemberLink ? 409 : 500);
      }

      return jsonResponse({
        success: true,
        userId: created.user.id,
        memberId,
        email,
        message: "Convite de primeiro acesso enviado. O integrante deve abrir o e-mail para confirmar o endereço e definir a senha.",
      }, 201);
    } catch (error) {
      logger.error("create-member-user: erro interno", error);
      return jsonResponse({
        error: "Não foi possível concluir o convite de acesso. Verifique o estado da conta antes de tentar novamente.",
      }, 500);
    }
  };
}
