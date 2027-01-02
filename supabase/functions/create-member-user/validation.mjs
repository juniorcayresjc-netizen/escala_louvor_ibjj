export function validateCreateMemberPayload(body) {
  if (!body || typeof body !== "object" || Array.isArray(body)) return { error: "Corpo da requisição inválido." };
  const memberId = typeof body.memberId === "string" ? body.memberId.trim() : "";
  const email = typeof body.email === "string" ? body.email.trim().toLowerCase() : "";
  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(memberId)) return { error: "Integrante inválido." };
  if (email.length > 254 || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) return { error: "Informe um e-mail válido." };
  return { data: { memberId, email } };
}
export function isDuplicateAuthError(message) {
  return typeof message === "string" && /already|registered|exists|duplicate/i.test(message);
}
export function isDuplicateMemberLinkError(error) {
  return Boolean(error && error.code === "23505" && typeof error.message === "string" && error.message.includes("user_profiles_member_id_unique"));
}
