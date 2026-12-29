import { createClient } from "npm:@supabase/supabase-js@2.89.0";
import { createCreateMemberUserHandler } from "./handler.mjs";

function createAdminClient(url: string, secretKey: string) {
  const client = createClient(url, secretKey, {
    auth: { autoRefreshToken: false, persistSession: false, detectSessionInUrl: false },
  });
  return {
    getUser: (token: string) => client.auth.getUser(token),
    getCallerProfile: (userId: string) => client.from("user_profiles").select("access_role").eq("id", userId).maybeSingle(),
    getMember: (memberId: string) => client.from("members").select("id,name,status").eq("id", memberId).maybeSingle(),
    getMemberProfile: (memberId: string) => client.from("user_profiles").select("id").eq("member_id", memberId).maybeSingle(),
    createAuthUser: (input: { email: string; email_confirm: boolean; user_metadata: { full_name: string } }) =>
      client.auth.admin.inviteUserByEmail(input.email, { data: input.user_metadata }),
    createMemberProfile: (input: { id: string; full_name: string; access_role: string; member_id: string }) => client.from("user_profiles").insert(input),
    deleteAuthUser: (userId: string) => client.auth.admin.deleteUser(userId),
  };
}

Deno.serve(createCreateMemberUserHandler({
  createAdminClient,
  getEnv: (name: string) => Deno.env.get(name),
}));
