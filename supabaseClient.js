// Configuração pública do Supabase para o Escala de Louvor.
// A publishable key pode ser usada no navegador; nunca coloque a Secret key aqui.
(function () {
  const SUPABASE_URL = "https://lsetgezcbpdlsrkceymy.supabase.co";
  const SUPABASE_PUBLISHABLE_KEY = "sb_publishable_RIUWsGSJWCW7iSvK1YUtGA_tsGTSNZI";

  if (!window.supabase || typeof window.supabase.createClient !== "function") {
    console.error("Biblioteca Supabase não carregada.");
    return;
  }

  window.supabaseClient = window.supabase.createClient(
    SUPABASE_URL,
    SUPABASE_PUBLISHABLE_KEY
  );
  console.info("Cliente Supabase inicializado.");
})();
