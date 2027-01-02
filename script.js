"use strict";

const DEFAULT_ROLES = [
  "Ministro de louvor","Vocal principal","Backing vocal",
  "Violão","Guitarra","Baixo","Teclado","Piano","Bateria",
  "Percussão","Saxofone","Violino","Técnico de som","Projeção"
];

const STORAGE_KEY = "escala_louvor_v2";

const $ = id => document.getElementById(id);

let db = {members:[],events:[],roles:[...DEFAULT_ROLES]};
let currentEventId = null;
let cloudDirectoryReady = false;
let cloudDirectoryError = "";
let currentUserRole = null;
let pendingFullBackupRestoreRequest = null;
let currentMemberId = null;
let memberScheduleReady = false;
let memberSwapOptions = [];
let memberScheduleRequests = [];
let approvedAbsencePeriods = null;
let memberSoftDeleteSchemaReady = false;

// AUTENTICACAO SUPABASE
function setAuthMessage(message, isError=false, targetId="auth-message"){
  const target = $(targetId);
  if (!target) return;
  target.textContent = message;
  target.classList.toggle("error", isError);
}

function showAuthenticatedApp(user){
  document.body.classList.remove("auth-locked");
  $("auth-screen").hidden = true;
  $("user-email").textContent = user.email || "Usuário conectado";
  const isAdmin = currentUserRole === "admin";
  document.querySelectorAll(".admin-only").forEach(element => {
    element.hidden = !isAdmin;
  });
  const memberNav = document.querySelector('[data-page="my-schedule"]');
  const memberRequestsNav = document.querySelector('[data-page="member-requests"]');
  if (memberNav) memberNav.hidden = isAdmin;
  if (memberRequestsNav) memberRequestsNav.hidden = isAdmin;
  const memberPage = $("my-schedule");
  const memberRequestsPage = $("member-requests");
  if (memberPage) memberPage.hidden = isAdmin;
  if (memberRequestsPage) memberRequestsPage.hidden = isAdmin;
}

function showLogin(){
  document.body.classList.add("auth-locked");
  $("auth-screen").hidden = false;
  $("login-form").hidden = false;
  $("password-setup-form").hidden = true;
}

function isPasswordSetupCallback(){
  const params = new URLSearchParams(window.location.search);
  const hash = new URLSearchParams(window.location.hash.replace(/^#/, ""));
  return ["invite","recovery","signup","magiclink","email"].includes(
    params.get("type") || hash.get("type") || ""
  );
}

// Mantém o fluxo de criação de senha ativo durante toda a recuperação/convite.
let passwordSetupPending = Boolean(window.authCallbackType) || isPasswordSetupCallback();

function showPasswordSetup(message="Defina uma senha para concluir seu acesso."){
  document.body.classList.add("auth-locked");
  $("auth-screen").hidden = false;
  $("login-form").hidden = true;
  $("password-setup-form").hidden = false;
  setAuthMessage(message,false,"password-setup-message");
}

let authCheckPromise=null;
let authCheckUserId=null;

function checkAdminSession(session){
  if(!session?.user) return performAdminSessionCheck(session);
  const userId=session.user.id;
  if(authCheckPromise && authCheckUserId===userId) return authCheckPromise;
  if(authCheckUserId===userId && (cloudDirectoryReady || memberScheduleReady)){
    showAuthenticatedApp(session.user);
    return Promise.resolve();
  }
  authCheckUserId=userId;
  authCheckPromise=performAdminSessionCheck(session).finally(()=>{
    authCheckPromise=null;
  });
  return authCheckPromise;
}

async function performAdminSessionCheck(session){
  if (!session?.user) {
    showLogin();
    const params = new URLSearchParams(window.location.search);
    const hash = new URLSearchParams(window.location.hash.replace(/^#/, ""));
    const authError = params.get("error_description") || hash.get("error_description");
    if (authError) {
      setAuthMessage("O link de acesso não foi aceito: " + authError, true);
    } else {
      setAuthMessage("Nenhuma sessão foi confirmada. Abra o link de convite no mesmo navegador em que o aplicativo está aberto.", true);
    }
    return;
  }

  const { data, error } = await window.supabaseClient
    .from("user_profiles")
    .select("access_role,member_id")
    .eq("id", session.user.id)
    .maybeSingle();

  if (error) {
    showLogin();
    setAuthMessage("A sessão foi criada, mas não foi possível consultar o perfil: " + error.message, true);
    return;
  }
  if (!data) {
    showLogin();
    setAuthMessage("O convite foi aceito, mas ainda não existe um perfil vinculado a esta conta. Peça ao administrador para concluir o cadastro.", true);
    return;
  }
  currentUserRole = data.access_role;
  currentMemberId = data.member_id || null;

  if (currentUserRole === "member") {
    if (!currentMemberId) {
      showLogin();
      setAuthMessage("Sua conta está cadastrada como integrante, mas ainda não está vinculada a um integrante do ministério. Peça ao administrador para concluir o vínculo.", true);
      return;
    }
    await loadMemberSchedule();
    if (!memberScheduleReady) {
      showLogin();
      setAuthMessage("Não foi possível carregar sua agenda: " + (cloudDirectoryError || "erro desconhecido"), true);
      return;
    }
    showAuthenticatedApp(session.user);
    navigate("my-schedule");
    return;
  }

  if (currentUserRole !== "admin") {
    showLogin();
    setAuthMessage("Este perfil não possui uma função de acesso reconhecida. Peça ao administrador para verificar seu cadastro.", true);
    return;
  }

  memberScheduleReady = false;
  await loadCloudDirectory();
  if (!cloudDirectoryReady) {
    showLogin();
    setAuthMessage("Não foi possível carregar os dados do aplicativo: " + (cloudDirectoryError || "erro desconhecido"), true);
    return;
  }
  showAuthenticatedApp(session.user);
}

if (window.supabaseClient?.auth) {
  window.supabaseClient.auth.onAuthStateChange((event, session) => {
    if (event === "SIGNED_OUT") {
      currentUserRole = null;
      pendingFullBackupRestoreRequest = null;
      currentMemberId = null;
      memberScheduleReady = false;
      cloudDirectoryReady = false;
      authCheckUserId = null;
      showLogin();
      setAuthMessage("Você saiu do aplicativo.");
      return;
    }
    if (event === "PASSWORD_RECOVERY") passwordSetupPending = true;
    if (passwordSetupPending || (session?.user && isPasswordSetupCallback())) {
      passwordSetupPending = true;
      showPasswordSetup("Convite ou recuperação confirmado. Agora crie sua senha.");
      return;
    }
    if (session?.user && ["SIGNED_IN", "TOKEN_REFRESHED", "INITIAL_SESSION", "USER_UPDATED"].includes(event)) {
      queueMicrotask(() => checkAdminSession(session));
    }
  });
} else {
  console.error("Cliente Supabase indisponível ao registrar eventos de autenticação.");
}

async function initializeAuthentication(){
  if (!window.supabaseClient) {
    showLogin();
    setAuthMessage("Não foi possível iniciar o serviço de acesso. Atualize a página ou tente novamente.", true);
    return;
  }

  const { data, error } = await window.supabaseClient.auth.getSession();
  if (error) {
    showLogin();
    setAuthMessage("Erro ao verificar o acesso: " + error.message, true);
    return;
  }
  if (passwordSetupPending || isPasswordSetupCallback()) {
    passwordSetupPending = true;
    showPasswordSetup("Convite ou recuperação confirmado. Agora crie sua senha.");
    return;
  }
  await checkAdminSession(data.session);
}

$("login-form").addEventListener("submit", async event => {
  event.preventDefault();
  const email = $("login-email").value.trim();
  const password = $("login-password").value;
  const button = $("send-login");
  button.disabled = true;
  setAuthMessage("Verificando seu acesso...");

  const { data, error } = await window.supabaseClient.auth.signInWithPassword({
    email,
    password
  });

  button.disabled = false;
  if (error) {
    setAuthMessage("Não foi possível entrar: " + error.message, true);
    return;
  }

  await checkAdminSession(data.session);
});

$("forgot-password").addEventListener("click", async () => {
  const email = $("login-email").value.trim();
  if (!email) {
    setAuthMessage("Digite seu e-mail acima e toque novamente em Esqueci minha senha.", true);
    $("login-email").focus();
    return;
  }
  const button = $("forgot-password");
  if (!window.supabaseClient?.auth) {
    setAuthMessage("O serviço de acesso não foi carregado. Atualize a página e tente novamente.", true);
    return;
  }
  button.disabled = true;
  setAuthMessage("Enviando o link para redefinir sua senha...");
  try {
    const { error } = await window.supabaseClient.auth.resetPasswordForEmail(email, {
      redirectTo: window.location.origin
    });
    if (error) {
      setAuthMessage("Não foi possível enviar o link: " + error.message, true);
      return;
    }
    setAuthMessage("Se esse e-mail estiver cadastrado, você receberá um link para criar uma nova senha. Abra-o neste mesmo endereço do aplicativo.");
  } catch (error) {
    console.error("Falha ao solicitar redefinição de senha:", error);
    setAuthMessage("Não foi possível solicitar a redefinição. Verifique sua conexão e tente novamente.", true);
  } finally {
    button.disabled = false;
  }
});

$("password-setup-form").addEventListener("submit", async event => {
  event.preventDefault();
  const password = $("new-password").value;
  const confirmation = $("confirm-password").value;
  const button = $("save-password");
  if (password.length < 6) {
    setAuthMessage("A senha precisa ter pelo menos seis caracteres.", true, "password-setup-message");
    return;
  }
  if (password !== confirmation) {
    setAuthMessage("As senhas não coincidem. Confira e tente novamente.", true, "password-setup-message");
    return;
  }
  button.disabled = true;
  setAuthMessage("Salvando sua senha...", false, "password-setup-message");
  const { error } = await window.supabaseClient.auth.updateUser({password});
  button.disabled = false;
  if (error) {
    setAuthMessage("Não foi possível salvar a senha: " + error.message, true, "password-setup-message");
    return;
  }
  $("new-password").value = "";
  $("confirm-password").value = "";
  passwordSetupPending = false;
  const { data, error: sessionError } = await window.supabaseClient.auth.getSession();
  if (sessionError || !data.session) {
    showLogin();
    setAuthMessage("Senha criada. Agora entre com seu e-mail e a nova senha.");
    return;
  }
  await checkAdminSession(data.session);
});

$("logout-button").addEventListener("click", async () => {
  const { error } = await window.supabaseClient.auth.signOut();
  if (error) {
    alert("Não foi possível sair: " + error.message);
    return;
  }
  authCheckUserId=null;
  cloudDirectoryReady=false;
  showLogin();
  $("login-password").value = "";
  setAuthMessage("Você saiu do aplicativo.");
});

function uid(){
  return window.Date.now().toString(36)+Math.random().toString(36).slice(2,8);
}

function esc(value){
  return String(value ?? "").replace(/[&<>"']/g,c=>({
    "&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"
  }[c]));
}

function loadDB(){
  try{
    const saved = localStorage.getItem(STORAGE_KEY);
    if(saved){
      const data = JSON.parse(saved);
      db.members = Array.isArray(data.members) ? data.members : [];
      db.events = Array.isArray(data.events) ? data.events.map(e=>({
        ...e,assignments:Array.isArray(e.assignments)?e.assignments:[]
      })) : [];
      db.roles = Array.isArray(data.roles) ? data.roles : [...DEFAULT_ROLES];
    }
  }catch(error){
    alert("Erro ao carregar os dados salvos.");
  }
}


async function loadMemberSchedule(){
  memberScheduleReady = false;
  cloudDirectoryError = "";
  try {
    const { data, error } = await window.supabaseClient.rpc("get_my_schedule_details_v2");
    if (error) throw error;

    const grouped = new Map();
    (data || []).forEach(row => {
      if (!grouped.has(row.event_id)) {
        grouped.set(row.event_id, {
          id: row.event_id,
          name: row.event_name,
          type: row.event_type || "",
          date: row.event_date,
          time: row.event_time || "",
          location: row.location || "",
          assignments: []
        });
      }
      grouped.get(row.event_id).assignments.push({
        memberId: row.assigned_member_id,
        memberName: row.member_name || "Integrante",
        role: row.role_name || "Função",
        assignmentId: row.assignment_id || null,
        roleId: row.role_id || null,
        isMine: row.is_my_assignment === true
      });
    });

    db.members = [];
    db.roles = [];
    db.events = Array.from(grouped.values());
    memberSwapOptions = [];
    await refreshMemberScheduleRequests();
    memberScheduleReady = true;
  } catch (error) {
    cloudDirectoryError = error.message || String(error);
    console.error("Falha ao carregar agenda do integrante:", error);
  }
}

function renderMemberSchedule(){
  const target = $("my-schedule-list");
  if (!target) return;
  const events = db.events
    .filter(event => event.date >= today())
    .sort((a,b) => (a.date + (a.time || "")).localeCompare(b.date + (b.time || "")));

  target.innerHTML = events.length ? events.map(event => {
    const ownRoles = event.assignments
      .filter(item => item.isMine)
      .map(item => item.role);
    const team = event.assignments.map(item =>
      '<div class="assignment' + (item.isMine ? ' my-assignment' : '') + '">' +
      '<span>' + esc(item.memberName) + (item.isMine ? ' <strong>(Você)</strong>' : '') + '</span>' +
      '<span class="tag">' + esc(item.role) + '</span></div>'
    ).join("");
    const dateLabel = new Date(event.date + "T00:00:00").toLocaleDateString("pt-BR", {
      weekday:"long", day:"2-digit", month:"long", year:"numeric"
    });
    return '<article class="event-card member-event-card">' +
      '<div class="event-date">' + esc(dateLabel) + '</div>' +
      '<h3>' + esc(event.name) + '</h3>' +
      '<p><strong>Horário:</strong> ' + esc(event.time || "Não informado") + '</p>' +
      '<p><strong>Local:</strong> ' + esc(event.location || "Não informado") + '</p>' +
      '<p><strong>Suas funções:</strong> ' + esc(ownRoles.join(", ") || "Não identificadas") + '</p>' +
      '<details><summary>Ver equipe e funções dos participantes</summary>' +
      '<div class="member-team-list">' + team + '</div></details>' +
      '</article>';
  }).join("") : '<div class="empty">Você não tem próximas escalas no momento.</div>';
}

function renderMemberRequestableEvents(){
  const target=$("member-requestable-events");
  if(!target||currentUserRole!=="member")return;
  const events=db.events
    .filter(event=>event.date>=today()&&event.assignments.some(item=>item.isMine))
    .sort((a,b)=>(a.date+(a.time||"")).localeCompare(b.date+(b.time||"")));
  target.innerHTML=events.length?events.map(event=>{
    const dateLabel=new Date(event.date+"T00:00:00").toLocaleDateString("pt-BR",{
      weekday:"long",day:"2-digit",month:"long",year:"numeric"
    });
    const ownAssignments=event.assignments.filter(item=>item.isMine);
    const ownRoles=ownAssignments.map(item=>item.role);
    return '<article class="event-card member-request-event">'+
      '<div class="event-date">'+esc(dateLabel)+'</div>'+
      '<h3>'+esc(event.name)+'</h3>'+
      '<p><strong>Horário:</strong> '+esc(event.time||"Não informado")+'</p>'+
      '<p><strong>Função(ões):</strong> '+esc(ownRoles.join(", "))+'</p>'+
      '<div class="member-request-actions">'+
      '<button class="btn small" type="button" data-action="new-absence" data-id="'+esc(event.id)+'">Solicitar ausência</button>'+
      '<button class="btn secondary small" type="button" data-action="new-swap" data-id="'+esc(event.id)+'">Solicitar troca</button>'+
      '</div></article>';
  }).join(""):'<div class="empty">Você não tem próximas escalas disponíveis para solicitar troca ou ausência.</div>';
}

async function loadApprovedAbsencePeriods(){
  const pageSize=1000;
  const allPeriods=[];
  for(let offset=0;;offset+=pageSize){
    const {data,error}=await window.supabaseClient
      .from("absence_period_requests")
      .select("member_id,start_date,end_date,status")
      .eq("status","approved")
      .order("start_date")
      .order("member_id")
      .range(offset,offset+pageSize-1);
    if(error)throw error;
    if(!Array.isArray(data))throw new Error("O banco não retornou uma lista válida de ausências aprovadas.");
    allPeriods.push(...data);
    if(data.length<pageSize)break;
  }
  const eventAbsences=[];
  for(let offset=0;;offset+=pageSize){
    const {data,error}=await window.supabaseClient
      .from("absence_swap_requests")
      .select("member_id,event_id,status")
      .eq("request_type","absence")
      .eq("status","approved")
      .is("deleted_at",null)
      .order("event_id")
      .range(offset,offset+pageSize-1);
    if(error)throw error;
    if(!Array.isArray(data))throw new Error("O banco não retornou uma lista válida de ausências por evento.");
    eventAbsences.push(...data);
    if(data.length<pageSize)break;
  }
  const eventIds=[...new Set(eventAbsences.map(row=>row.event_id).filter(Boolean))];
  const eventDates=new Map();
  for(let index=0;index<eventIds.length;index+=200){
    const ids=eventIds.slice(index,index+200);
    const {data,error}=await window.supabaseClient.from("events").select("id,event_date").in("id",ids);
    if(error)throw error;
    if(!Array.isArray(data))throw new Error("Não foi possível confirmar as datas das escalas com ausência aprovada.");
    data.forEach(event=>eventDates.set(event.id,event.event_date));
  }
  eventAbsences.forEach(row=>{
    const eventDate=eventDates.get(row.event_id);
    if(eventDate)allPeriods.push({
      member_id:row.member_id,event_id:row.event_id,
      start_date:eventDate,end_date:eventDate,status:row.status,absence_type:"event"
    });
  });
  approvedAbsencePeriods=allPeriods;
}

async function loadCloudDirectory({allowLegacySync=true}={}){
  cloudDirectoryReady=false;
  cloudDirectoryError="";
  approvedAbsencePeriods=null;
  try{
    const client=window.supabaseClient;
    let {data:roles,error:rolesError}=await client.from("roles").select("id,name").order("name");
    if(rolesError) throw rolesError;
    let {data:members,error:membersError}=await client
      .from("members").select("id,name,phone,status,notes,deleted_at,deleted_by").order("name");
    memberSoftDeleteSchemaReady=!membersError;
    if(membersError){
      const missingSoftDeleteColumns=membersError.code==="42703" ||
        /deleted_at|deleted_by/i.test(membersError.message||"");
      if(!missingSoftDeleteColumns)throw membersError;
      // Mantém o Preview funcional antes da aplicação autorizada da migration.
      // A exclusão fica bloqueada até a estrutura existir; nunca há fallback físico.
      ({data:members,error:membersError}=await client
        .from("members").select("id,name,phone,status,notes").order("name"));
      if(membersError)throw membersError;
    }
    const {data:links,error:linksError}=await client.from("member_roles").select("member_id,role_id");
    if(linksError) throw linksError;
    const roleNames=new Map((roles||[]).map(role=>[role.id,role.name]));
    roleIdByName=new Map((roles||[]).map(role=>[role.name,role.id]));
    db.roles=(roles||[]).map(role=>role.name);
    db.members=(members||[]).map(member=>({
      id:member.id,name:member.name,phone:member.phone||"",
      status:member.status||"Ativo",notes:member.notes||"",
      deleted_at:member.deleted_at||null,deleted_by:member.deleted_by||null,
      roles:(links||[]).filter(link=>link.member_id===member.id)
        .map(link=>roleNames.get(link.role_id)).filter(Boolean)
    }));
    await loadApprovedAbsencePeriods();
    // A sincronização dos dados locais é necessária apenas na migração inicial.
    // Depois que já existem escalas no Supabase, o login deve apenas carregar os dados,
    // evitando regravar cada evento e cada atribuição a cada entrada no aplicativo.
    const {data:existingEvents,error:existingEventsError}=await client
      .from("events").select("id").limit(1);
    if(existingEventsError) throw existingEventsError;
    if(allowLegacySync && !(existingEvents||[]).length && db.events.length && currentUserRole==="admin"){
      await syncLocalEventsToCloud();
    }
    await loadCloudEvents();
    cloudDirectoryReady=true;
    saveDB();
  }catch(error){
    approvedAbsencePeriods=null;
    cloudDirectoryReady=false;
    cloudDirectoryError=error.message || String(error);
    console.error("Falha ao carregar integrantes do Supabase:",error);
    setAuthMessage("Não foi possível carregar os integrantes do banco: "+cloudDirectoryError,true);
  }
}

const USE_ATOMIC_MEMBER_SAVE = true;

async function saveMemberToCloud(member,isNew){
  const client=window.supabaseClient;
  let savedMember;
  let stage="validar dados";

  const isUuid=value=>typeof value==="string" &&
    /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(value);

  try{
    if(!member.name) throw new Error("O nome do integrante está vazio.");
    if(!Array.isArray(member.roles) || !member.roles.length){
      throw new Error("Selecione pelo menos uma função válida para o integrante.");
    }
    if(!isNew && !isUuid(member.id)){
      stage="validar identificador do integrante";
      throw new Error("O identificador do integrante não é um UUID válido.");
    }

    // Validar funções e vínculos atuais antes de alterar os dados do integrante.
    stage="buscar funções selecionadas";
    const {data:roles,error:rolesError}=await client.from("roles")
      .select("id,name").in("name",member.roles);
    if(rolesError) throw rolesError;
    if((roles||[]).length!==member.roles.length) {
      throw new Error("Uma ou mais funções não foram encontradas no banco.");
    }
    if(roles.some(role=>!isUuid(role.id))){
      throw new Error("O banco retornou uma função com identificador UUID inválido.");
    }

    if(USE_ATOMIC_MEMBER_SAVE){
      stage="salvar integrante e funções em uma única transação";
      const {data,error}=await client.rpc("admin_save_member",{
        p_member_id:isNew?null:member.id,
        p_name:member.name,
        p_phone:member.phone||null,
        p_status:member.status,
        p_notes:member.notes||null,
        p_role_ids:roles.map(role=>role.id)
      });
      if(error) throw error;
      if(!data || !isUuid(data.id)){
        throw new Error("O banco não confirmou o cadastro transacional do integrante.");
      }
      return {...data,roles:member.roles};
    }

    let previousLinks=[];
    let previousMember=null;
    if(!isNew){
      stage="preservar dados anteriores do integrante";
      const {data,error}=await client.from("members")
        .select("id,name,phone,status,notes").eq("id",member.id).single();
      if(error) throw error;
      if(!data || data.id!==member.id) throw new Error("Não foi possível confirmar os dados atuais do integrante.");
      previousMember=data;

      stage="preservar funções anteriores";
      const {data:links,error:linksError}=await client.from("member_roles")
        .select("role_id").eq("member_id",member.id);
      if(linksError) throw linksError;
      if(!Array.isArray(links)) throw new Error("Não foi possível confirmar as funções atuais do integrante.");
      previousLinks=links;
    }

    if(isNew){
      stage="cadastrar integrante";
      const {data,error}=await client.from("members").insert({
        name:member.name,phone:member.phone,status:member.status,notes:member.notes
      }).select("id,name,phone,status,notes").single();
      if(error) throw error;
      savedMember=data;
    }else{
      stage="atualizar integrante";
      const {data,error}=await client.from("members").update({
        name:member.name,phone:member.phone,status:member.status,notes:member.notes
      }).eq("id",member.id).select("id,name,phone,status,notes").single();
      if(error) throw error;
      savedMember=data;
    }

    if(!savedMember || !isUuid(savedMember.id)){
      throw new Error("O banco não retornou um identificador UUID válido para o integrante.");
    }

    stage="limpar funções anteriores";
    const {error:clearError}=await client.from("member_roles").delete()
      .eq("member_id",savedMember.id);
    if(clearError) throw clearError;

    stage="vincular funções ao integrante";
    if(roles.length){
      const {error:linkError}=await client.from("member_roles").insert(
        roles.map(role=>({member_id:savedMember.id,role_id:role.id}))
      );
      if(linkError){
        const rollbackRows=previousLinks.map(link=>({member_id:savedMember.id,role_id:link.role_id}));
        const rollbackErrors=[];
        if(rollbackRows.length){
          const {error}=await client.from("member_roles").insert(rollbackRows);
          if(error) rollbackErrors.push("funções: "+error.message);
        }
        if(isNew){
          const {error}=await client.from("members").delete().eq("id",savedMember.id);
          if(error) rollbackErrors.push("remoção do novo integrante: "+error.message);
        }else if(previousMember){
          const {error}=await client.from("members").update({
            name:previousMember.name,phone:previousMember.phone,
            status:previousMember.status,notes:previousMember.notes
          }).eq("id",savedMember.id);
          if(error) rollbackErrors.push("restauração dos dados do integrante: "+error.message);
        }
        if(rollbackErrors.length){
          throw new Error("A atualização das funções falhou e a recuperação automática ficou incompleta. Não tente repetir imediatamente; confira o cadastro no painel administrativo. Detalhe: "+linkError.message+"; recuperação: "+rollbackErrors.join("; "));
        }
        throw new Error("A atualização das funções falhou. Os dados e as funções anteriores foram restaurados"+(isNew?"; o novo cadastro foi removido":"")+". Detalhe: "+linkError.message);
      }
    }

    return {...savedMember,roles:member.roles};
  }catch(error){
    console.error("Falha na etapa: "+stage,error);
    throw new Error("Etapa: "+stage+". "+(error.message || String(error)));
  }
}

async function deleteMemberFromCloud(id){
  if(!memberSoftDeleteSchemaReady){
    throw new Error("A exclusão lógica ainda não foi ativada no banco. Nenhum dado foi alterado; aguarde a aplicação da atualização do banco.");
  }
  const client=window.supabaseClient;
  const {data,error}=await client.rpc("admin_delete_member",{p_member_id:id});
  if(error)throw error;
  if(data!==true)throw new Error("O integrante não foi encontrado ou já foi excluído.");
}

function createWriteOperationId(){
  const cryptoApi=window.crypto;
  if(!cryptoApi||typeof cryptoApi.getRandomValues!=="function"){
    throw new Error("Este navegador não oferece geração segura de identificadores para salvar o lote.");
  }
  const bytes=new Uint8Array(16);
  cryptoApi.getRandomValues(bytes);
  bytes[6]=(bytes[6]&0x0f)|0x40;
  bytes[8]=(bytes[8]&0x3f)|0x80;
  const hex=Array.from(bytes,value=>value.toString(16).padStart(2,"0")).join("");
  return hex.slice(0,8)+"-"+hex.slice(8,12)+"-"+hex.slice(12,16)+"-"+hex.slice(16,20)+"-"+hex.slice(20);
}

const isCloudUuid=value=>typeof value==="string" &&
  /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(value);

async function syncLocalEventsToCloud(){
  const client=window.supabaseClient;
  const roleRows=await client.from("roles").select("id,name");
  if(roleRows.error) throw roleRows.error;
  const roleIds=new Map((roleRows.data||[]).map(role=>[role.name,role.id]));

  if(!db.events.length)return;

  const payload=db.events.map((event,index)=>({
    client_ref:String(event.id||("legacy-"+index)),
    name:event.name,
    event_type:event.type||"Culto",
    event_date:event.date,
    event_time:event.time||"19:00",
    location:event.location||null,
    notes:event.notes||null,
    assignments:(event.assignments||[]).map(assignment=>{
      if(!isCloudUuid(assignment.memberId)){
        throw new Error("A escala '"+event.name+"' contém um integrante sem identificador válido. Confira o cadastro antes de continuar.");
      }
      const roleId=roleIds.get(assignment.role);
      if(!roleId)throw new Error("A função '"+assignment.role+"' não foi encontrada no banco.");
      return {member_id:assignment.memberId,role_id:roleId};
    })
  }));

  const {data,error}=await client.rpc("admin_create_schedules_batch",{
    p_operation_id:createWriteOperationId(),
    p_events:payload
  });
  if(error)throw error;
  if(!Array.isArray(data)||data.length!==db.events.length){
    throw new Error("O banco não confirmou todas as escalas importadas.");
  }

  const savedByRef=new Map(data.map(item=>[item.client_ref,item]));
  db.events.forEach((event,index)=>{
    const saved=savedByRef.get(String(event.id||("legacy-"+index)));
    if(!saved||!isCloudUuid(saved.event_id)){
      throw new Error("O banco não retornou o identificador da escala '"+event.name+"'.");
    }
    event.id=saved.event_id;
    const savedAssignments=new Map((saved.assignments||[]).map(item=>[
      item.member_id+"|"+item.role_id,item.assignment_id
    ]));
    for(const assignment of (event.assignments||[])){
      const roleId=roleIds.get(assignment.role);
      const assignmentId=savedAssignments.get(assignment.memberId+"|"+roleId);
      if(!isCloudUuid(assignmentId)){
        throw new Error("O banco não confirmou a participação de "+(assignment.memberName||"um integrante")+" na escala '"+event.name+"'.");
      }
      assignment.id=assignmentId;
    }
  });
  saveDB();
}

async function loadCloudEvents(){
  const client=window.supabaseClient;
  const [eventsResult,assignmentsResult,rolesResult]=await Promise.all([
    client.from("events").select("id,name,event_type,event_date,event_time,location,notes,required_role_ids").order("event_date"),
    client.from("assignments").select("id,event_id,member_id,role_id,member_name_snapshot,role_name_snapshot"),
    client.from("roles").select("id,name")
  ]);
  if(eventsResult.error) throw eventsResult.error;
  if(assignmentsResult.error) throw assignmentsResult.error;
  if(rolesResult.error) throw rolesResult.error;

  const memberNames=new Map(db.members.map(member=>[member.id,member.name]));
  const roleNames=new Map((rolesResult.data||[]).map(role=>[role.id,role.name]));
  const defaultRequiredIds=(rolesResult.data||[]).filter(role=>DEFAULT_REQUIRED_ROLE_NAMES.includes(role.name)).map(role=>role.id);
  db.events=(eventsResult.data||[]).map(event=>({
    id:event.id,
    name:event.name,
    type:event.event_type||"",
    date:event.event_date,
    time:event.event_time||"",
    location:event.location||"",
    notes:event.notes||"",
    requiredRoleIds:Array.isArray(event.required_role_ids)?event.required_role_ids:defaultRequiredIds,
    assignments:(assignmentsResult.data||[])
      .filter(a=>a.event_id===event.id)
      .map(a=>({
        id:a.id,
        memberId:a.member_id,
        memberName:a.member_name_snapshot||memberNames.get(a.member_id)||"Integrante",
        role:a.role_name_snapshot||roleNames.get(a.role_id)||"Função"
      }))
  }));
}

async function saveEventToCloud(event){
  if(!isCloudUuid(event.id))event.id=createWriteOperationId();
  if($("event-id"))$("event-id").value=event.id;
  const requiredRoleIds=Array.isArray(event.requiredRoleIds)?event.requiredRoleIds:[];
  const {data,error}=await window.supabaseClient.rpc("admin_upsert_event",{
    p_event_id:event.id,
    p_name:event.name,
    p_event_type:event.type||"Culto",
    p_event_date:event.date,
    p_event_time:event.time||"19:00",
    p_location:event.location||null,
    p_notes:event.notes||null,
    p_required_role_ids:requiredRoleIds
  });
  if(error)throw error;
  if(!isCloudUuid(data))throw new Error("O banco não retornou um identificador válido para a escala.");
  return data;
}

async function deleteEventFromCloud(id){
  const {data,error}=await window.supabaseClient.rpc("admin_delete_event",{p_event_id:id});
  if(error)throw error;
  if(data!==true)throw new Error("A escala não foi encontrada ou não pôde ser excluída.");
}

async function saveAssignmentToCloud(event,member,role){
  const client=window.supabaseClient;
  const roleResult=await client.from("roles").select("id").eq("name",role).single();
  if(roleResult.error)throw roleResult.error;

  let partnerRoleId=null;
  const memberName=String(member.name||"").trim().toLocaleLowerCase("pt-BR");
  if(memberName==="jairo"||memberName==="tiane"){
    const partnerName=memberName==="jairo"?"tiane":"jairo";
    const partner=db.members.find(item=>String(item.name||"").trim().toLocaleLowerCase("pt-BR")===partnerName);
    const partnerRole=partner?.roles?.[0];
    if(partnerRole){
      const partnerRoleResult=await client.from("roles").select("id").eq("name",partnerRole).single();
      if(partnerRoleResult.error)throw partnerRoleResult.error;
      partnerRoleId=partnerRoleResult.data.id;
    }
  }

  const {data,error}=await client.rpc("admin_add_event_assignment",{
    p_event_id:event.id,
    p_member_id:member.id,
    p_role_id:roleResult.data.id,
    p_partner_role_id:partnerRoleId
  });
  if(error)throw error;
  if(!isCloudUuid(data))throw new Error("O banco não retornou o identificador da participação.");
  return data;
}

async function deleteAssignmentFromCloud(id){
  const {error}=await window.supabaseClient.rpc("admin_remove_event_assignment",{
    p_assignment_id:id
  });
  if(error)throw error;
}

function saveDB(){
  try{
    localStorage.setItem(STORAGE_KEY,JSON.stringify(db));
    renderAll();
  }catch(error){
    alert("Não foi possível salvar os dados. Verifique o espaço disponível.");
  }
}

function today(){
  const d = new window.Date();
  const local = new window.Date(d.getTime()-d.getTimezoneOffset()*60000);
  return local.toISOString().slice(0,10);
}

function composeFullLocation(address,number){
  const base=String(address||"").trim();
  const houseNumber=String(number||"").trim();
  if(!houseNumber)return base;
  return (base?base+", ":"")+"nº "+houseNumber;
}

function dateLabel(date){
  if(!date)return "";
  const parts=String(date).slice(0,10).split("-");
  if(parts.length!==3)return String(date);
  return parts[2]+"/"+parts[1]+"/"+parts[0];
}
function weekdayLabel(date){
  if(!date)return "";
  const parts=String(date).slice(0,10).split("-").map(Number);
  if(parts.length!==3||parts.some(part=>!Number.isFinite(part)))return "";
  return weekdayNames[new Date(parts[0],parts[1]-1,parts[2]).getDay()]||"";
}

function sortedEvents(){
  return [...db.events].sort((a,b)=>
    (a.date+a.time).localeCompare(b.date+b.time)
  );
}

function showDialog(id){
  $(id).showModal();
}

function closeDialogs(){
  document.querySelectorAll("dialog").forEach(d=>d.close());
}

document.querySelectorAll("[data-close]").forEach(button=>{
  button.addEventListener("click",()=>{
    if(button.closest("#assign-dialog")){
      completeAssignmentSetup();
      return;
    }
    closeDialogs();
  });
});

$("assign-dialog").addEventListener("cancel",event=>{
  event.preventDefault();
  completeAssignmentSetup();
});

window.addEventListener("focus", async () => {
  if(currentUserRole === "admin"){
    await refreshDashboardRequestCount();
    return;
  }
  if(currentUserRole !== "member" || !memberScheduleReady) return;
  try {
    await loadMemberSchedule();
    if(memberScheduleReady)renderMemberSchedule();
  } catch(error) {
    console.error("Não foi possível atualizar a agenda e as solicitações:", error);
  }
});

window.setInterval(async () => {
  if(document.hidden) return;
  if(currentUserRole === "admin"){
    await refreshDashboardRequestCount();
    return;
  }
  if(currentUserRole !== "member" || !memberScheduleReady) return;
  try {
    await loadMemberSchedule();
    if(memberScheduleReady)renderMemberSchedule();
    await refreshMemberPendingAlert();
  } catch(error) {
    console.error("Não foi possível atualizar a agenda e as solicitações:", error);
  }
}, 30000);

document.querySelectorAll("dialog").forEach(dialog=>{
  dialog.addEventListener("click",event=>{
    if(event.target===dialog)dialog.close();
  });
});


async function refreshMemberScheduleRequests(){
  if(!currentMemberId){
    memberScheduleRequests = [];
    return;
  }
  const eventIds = db.events.map(event => event.id).filter(Boolean);
  if(!eventIds.length){
    memberScheduleRequests = [];
    return;
  }
  const { data, error } = await window.supabaseClient
    .from("absence_swap_requests")
    .select("id,event_id,request_type,status,role_id,role_snapshot_name,replacement_response,admin_response,created_at,updated_at")
    .eq("member_id", currentMemberId)
    .in("event_id", eventIds)
    .is("deleted_at", null)
    .order("created_at", {ascending:false});
  if(error) throw error;
  memberScheduleRequests = data || [];
}

async function loadMemberRequests(){
  const baseColumns="id,user_id,member_id,event_id,event_snapshot_name,event_snapshot_type,event_snapshot_date,event_snapshot_time,event_snapshot_location,request_type,role_id,role_snapshot_name,replacement_member_id,reason,status,admin_response,replacement_response,replacement_responded_at,deleted_at,deleted_by,deleted_by_role,deletion_reason,created_at,updated_at,event:events(name,event_date,event_time)";
  const buildQuery=columns=>window.supabaseClient.from("absence_swap_requests")
    .select(columns).is("deleted_at",null).order("created_at",{ascending:false});
  const {data,error}=await buildQuery(baseColumns);
  if(error)throw error;
  const requests=data||[];
  const swapIds=requests.filter(request=>request.request_type==="swap").map(request=>request.id);
  if(currentUserRole==="member" && currentMemberId && swapIds.length){
    const {data:names,error:namesError}=await window.supabaseClient.rpc(
      "get_my_absence_swap_request_names",
      {p_request_ids:swapIds}
    );
    if(namesError){
      // A implantação que ainda não recebeu a migration continua exibindo os demais detalhes.
      console.warn("Não foi possível carregar os nomes dos participantes das trocas:",namesError);
    }else{
      const namesByRequest=new Map((names||[]).map(row=>[row.request_id,row]));
      requests.forEach(request=>{
        const names=namesByRequest.get(request.id);
        if(!names)return;
        request.member={name:names.requester_name};
        request.replacement={name:names.replacement_name};
      });
    }
  }
  return requests;
}

async function refreshMemberPendingAlert(){
  const target=$("member-pending-alert");
  if(!target)return;
  if(currentUserRole!=="member"||!currentMemberId){
    target.hidden=true;
    target.innerHTML="";
    return;
  }
  try{
    const requests=await loadMemberRequests();
    const pending=requests.filter(request=>{
      if(request.deleted_at||request.request_type!=="swap")return false;
      if(request.status==="awaiting_substitute"){
        return request.replacement_member_id===currentMemberId&&!request.replacement_response;
      }
      if(request.status==="declined_by_substitute"&&request.member_id===currentMemberId){
        const absenceFollowUp=requests.some(item=>
          !item.deleted_at&&item.request_type==="absence"&&
          item.member_id===currentMemberId&&item.event_id===request.event_id&&
          ["pending","approved"].includes(item.status)
        );
        return !absenceFollowUp;
      }
      return false;
    });
    if(!pending.length){
      target.hidden=true;
      target.innerHTML="";
      return;
    }
    const heading=pending.length===1
      ?"Você tem uma pendência que precisa da sua atenção."
      :"Você tem "+pending.length+" pendências que precisam da sua atenção.";
    const items=pending.map(request=>{
      const event=request.event||null;
      const localEvent=db.events.find(item=>item.id===request.event_id);
      const eventName=request.event_snapshot_name||event?.name||localEvent?.name||"Evento";
      const eventDate=request.event_snapshot_date||event?.event_date||localEvent?.date;
      const date=eventDate?dateLabel(eventDate):"Data não informada";
      const role=request.role_snapshot_name||"Função não informada";
      const isReplacement=request.status==="awaiting_substitute";
      const instruction=isReplacement
        ?"Você foi indicado como substituto. Responda aceitando ou recusando."
        :"O substituto recusou. Se não puder participar, solicite ausência na escala; se ainda puder, retire a solicitação.";
      return "<li><strong>"+esc(eventName)+"</strong> · "+esc(date)+" · "+esc(role)+"<br>"+esc(instruction)+"</li>";
    }).join("");
    target.innerHTML='<div class="member-pending-alert-content"><strong>'+esc(heading)+'</strong><span>Confira as solicitações que precisam da sua atenção.</span><ul>'+items+'</ul></div>'+
      '<button class="btn" type="button" data-action="open-member-requests">Ver pendências</button>';
    target.hidden=false;
  }catch(error){
    target.hidden=true;
    target.innerHTML="";
    console.error("Não foi possível verificar as pendências do integrante:",error);
  }
}

async function renderMemberAbsencePeriodRequests(){
  const target=$("member-absence-period-requests");
  if(!target||currentUserRole!=="member")return;
  const data=[];
  try{
    for(let offset=0;;offset+=1000){
      const {data:page,error}=await window.supabaseClient.from("absence_period_requests")
        .select("id,start_date,end_date,reason,status,admin_response,created_at")
        .order("created_at",{ascending:false}).range(offset,offset+999);
      if(error)throw error;
      if(!Array.isArray(page))throw new Error("O banco não retornou uma lista válida.");
      data.push(...page);
      if(page.length<1000)break;
    }
  }catch(error){
    target.innerHTML='<p class="muted">Não foi possível carregar seus pedidos de ausência: '+esc(error.message)+'</p>';
    return;
  }
  const labels={pending:"Aguardando administração",approved:"Aprovada",rejected:"Recusada",cancelled:"Cancelada"};
  target.innerHTML=data.length?data.map(request=>
    '<article class="request-item"><div class="request-heading"><strong>'+dateLabel(request.start_date)+' a '+dateLabel(request.end_date)+'</strong><span class="tag '+(request.status==="approved"?"green":request.status==="rejected"?"red":"")+'">'+esc(labels[request.status]||request.status)+'</span></div>'+
    (request.reason?'<p><strong>Motivo:</strong> '+esc(request.reason)+'</p>':'')+
    (request.admin_response?'<p><strong>Resposta da administração:</strong> '+esc(request.admin_response)+'</p>':'')+
    '<small>Enviado em '+new Date(request.created_at).toLocaleString("pt-BR")+'</small></article>'
  ).join(""):'<div class="empty">Você ainda não solicitou ausência prolongada.</div>';
}

function requestStatusLabel(status){
  return ({
    pending:"Pendente para administração",
    awaiting_substitute:"Aguardando resposta do substituto",
    declined_by_substitute:"Substituto recusou",
    approved:"Aprovada",
    rejected:"Recusada",
    cancelled:"Cancelada"
  })[status] || status;
}

async function softDeleteRequest(request, role){
  const messages = {
    creator:"Deseja retirar sua solicitação? Ela sairá da lista, mas ficará preservada no histórico.",
    replacement:"Deseja excluir esta troca aprovada? Ela sairá da lista, mas ficará preservada no histórico.",
    admin:"Deseja excluir esta solicitação já tratada? O registro será preservado no histórico.",
    "admin-cancel":"Deseja cancelar esta solicitação antes da decisão administrativa? Ela sairá das listas dos envolvidos, mas ficará preservada no histórico."
  };
  if(!confirm(messages[role])) return;
  const { error } = await window.supabaseClient.rpc("soft_delete_absence_swap_request", {
    p_request_id:request.id
  });
  if(error){
    alert("Não foi possível excluir a solicitação ("+(error.code || "sem código")+"): "+error.message+
      (error.details ? "\nDetalhes: "+error.details : "")+
      (error.hint ? "\nOrientação: "+error.hint : ""));
    return;
  }
  if(currentUserRole === "admin") renderAdminRequests();
  else {
    await refreshMemberScheduleRequests();
    renderMemberSchedule();
    renderMemberRequests();
    await refreshMemberPendingAlert();
  }
}

async function respondToSwapRequest(requestId, response){
  if(!["accepted","declined"].includes(response)){
    alert("Resposta de substituição inválida.");
    return;
  }
  const label = response === "accepted" ? "aceitar" : "recusar";
  if(!confirm("Confirma que deseja "+label+" esta solicitação de troca?")) return;
  const { error } = await window.supabaseClient.rpc("respond_to_absence_swap_request", {
    p_request_id:requestId,
    p_response:response
  });
  if(error){alert("Não foi possível registrar sua resposta: "+error.message);return;}
  alert(response === "accepted"
    ? "Resposta enviada. A solicitação seguirá para aprovação do administrador."
    : "Sua recusa foi registrada e o administrador poderá visualizar a resposta.");
  renderMemberRequests();
  await refreshMemberPendingAlert();
}

function renderMemberRequests(){
  const target = $("member-requests-list");
  if(!target || currentUserRole !== "member") return;
  loadMemberRequests().then(requests => {
    const visible = requests;
    target.innerHTML = (visible.length ? visible.map(request => {
      const event = db.events.find(item => item.id === request.event_id);
      const replacement = memberSwapOptions.find(item => item.id === request.replacement_member_id);
      const isCreator = request.member_id === currentMemberId;
      const isReplacement = request.replacement_member_id === currentMemberId;
      const controls = [];
      if(isReplacement && request.status === "awaiting_substitute"){
        controls.push('<div class="request-actions"><button class="btn small" data-action="accept-swap" data-id="'+esc(request.id)+'">Aceitar troca</button><button class="btn danger small" data-action="decline-swap" data-id="'+esc(request.id)+'">Recusar troca</button></div>');
      }
      const creatorCanWithdraw = isCreator &&
        ["pending","awaiting_substitute","declined_by_substitute"].includes(request.status) &&
        !request.deleted_at;
      if(creatorCanWithdraw){
        controls.push('<button class="btn danger small" data-action="delete-request" data-role="creator" data-id="'+esc(request.id)+'">Retirar solicitação</button>');
      }
      const treatedSwap = request.request_type === "swap" &&
        ["approved","rejected"].includes(request.status) && !request.deleted_at;
      if(treatedSwap && isCreator){
        controls.push('<button class="btn danger small" data-action="delete-request" data-role="creator" data-id="'+esc(request.id)+'">Excluir solicitação tratada</button>');
      }
      if(treatedSwap && isReplacement && request.status === "approved"){
        controls.push('<button class="btn danger small" data-action="delete-request" data-role="replacement" data-id="'+esc(request.id)+'">Excluir solicitação tratada</button>');
      }
      const requesterAssignment = event?.assignments?.find(item =>
        item.memberId === request.member_id && (!request.role_id || item.roleId === request.role_id)
      );
      const requesterName = request.member?.name || requesterAssignment?.memberName || "Nome do solicitante não disponível";
      const replacementName = request.replacement?.name || replacement?.name || "Nome do substituto não disponível";
      const requestRoleName = request.role_snapshot_name || "Função não registrada";
      const eventDetails = request.event || null;
      const eventDate = event?.date || eventDetails?.event_date || request.event_snapshot_date;
      const eventDateLabel = eventDate
        ? new Date(eventDate + "T00:00:00").toLocaleDateString("pt-BR", {weekday:"long",day:"2-digit",month:"long",year:"numeric"})
        : "Data não informada";
      const eventTime = (event?.time || eventDetails?.event_time || request.event_snapshot_time || "").slice(0,5);
      const eventName = event?.name || eventDetails?.name || request.event_snapshot_name || "Evento";
      const approvedSwapByCreator = isCreator && request.request_type === "swap" && request.status === "approved";
      const hasAbsenceFollowUp = requests.some(item=>
        !item.deleted_at&&item.request_type==="absence"&&
        item.member_id===currentMemberId&&item.event_id===request.event_id&&
        ["pending","approved"].includes(item.status)
      );
      const declinedSwapByCreator = isCreator && request.request_type === "swap" && request.status === "declined_by_substitute" && !request.deleted_at && !hasAbsenceFollowUp;
      const rejectedSwapIsTreated = request.request_type === "swap" && request.status === "rejected" && !request.deleted_at && (isCreator || isReplacement);
      const declineGuidance = declinedSwapByCreator
        ? '<p><strong>O substituto recusou esta troca.</strong> Se você não puder participar, volte à sua escala e use a opção <strong>Solicitar ausência</strong>. O pedido será encaminhado à administração para análise. Se ainda puder cumprir sua escala normalmente, use <strong>Retirar solicitação</strong> para encerrar este aviso.</p>' +
          '<button class="btn secondary small" type="button" data-action="open-member-schedule">Ir para minha escala</button>'
        : rejectedSwapIsTreated
          ? '<p><strong>Esta solicitação de troca foi recusada pela administração.</strong> Se você ainda não puder participar, solicite ausência na escala. Se estiver disponível para cumprir a escala normalmente, use o botão <strong>Excluir solicitação tratada</strong> para retirar o aviso da sua lista. A exclusão também remove a solicitação das listas dos outros envolvidos, preservando o registro no histórico.</p>'
          : "";
      const cancelledEventAbsence = isCreator && request.request_type === "absence" && request.status === "cancelled" && !request.deleted_at;
      const cancellationDetails = cancelledEventAbsence
        ? '<p><strong>A ausência aprovada foi cancelada pela administração.</strong> Você voltou a ficar disponível para novas escalas. A participação retirada não é restaurada automaticamente; se necessário, o administrador poderá escalá-lo novamente.</p>' +
          (request.cancellation_reason ? '<p><strong>Motivo do cancelamento:</strong> ' + esc(request.cancellation_reason) + '</p>' : '') +
          (request.cancelled_at ? '<small>Cancelada em ' + new Date(request.cancelled_at).toLocaleString("pt-BR") + '</small>' : '')
        : "";
      const isSwapParticipant = request.request_type === "swap" && (isCreator || isReplacement);
      const requestDetails = isSwapParticipant
        ? (isReplacement && !approvedSwapByCreator ? '<p><strong>Você foi escolhido como substituto.</strong></p>' : '') +
          '<p><strong>Solicitante:</strong> ' + esc(requesterName) + '</p>' +
          '<p><strong>Substituto:</strong> ' + esc(replacementName) + '</p>' +
          '<p><strong>Evento:</strong> ' + esc(eventName) + '</p>' +
          '<p><strong>Data:</strong> ' + esc(eventDateLabel) + '</p>' +
          '<p><strong>Horário:</strong> ' + esc(eventTime || "Não informado") + '</p>' +
          '<p><strong>Função:</strong> ' + esc(requestRoleName) + '</p>' +
          (approvedSwapByCreator || (isReplacement && request.status === "approved")
            ? '<p>A troca foi aprovada e concluída.</p>'
            : '')
        : '<p>' + (request.request_type === "absence" ? "Pedido de ausência" : "Pedido de troca") +
            (replacement ? ' · Substituto: ' + esc(replacementName) : isReplacement ? ' · Você foi escolhido como substituto' : "") + '</p>';
      const statusLabel = approvedSwapByCreator ? "Troca aprovada e concluída" : requestStatusLabel(request.status);
      return '<article class="request-item"><div class="request-heading"><strong>' + esc(eventName) + '</strong>' +
        '<span class="tag ' + (request.status === "approved" ? "green" : request.status === "rejected" || request.status === "declined_by_substitute" || request.status === "cancelled" ? "red" : "") + '">' + esc(statusLabel) + '</span></div>' +
        requestDetails +
        declineGuidance +
        cancellationDetails +
        (request.replacement_response ? '<p><strong>Resposta do substituto:</strong> ' + (request.replacement_response === "accepted" ? "Aceitou" : "Recusou") + '</p>' : "") +
        (request.reason ? '<p>Motivo: ' + esc(request.reason) + '</p>' : "") +
        (request.admin_response ? '<p><strong>Resposta da administração:</strong> ' + esc(request.admin_response) + '</p>' : "") +
        '<small>Enviado em ' + new Date(request.created_at).toLocaleString("pt-BR") + '</small>' + controls.join("") + '</article>';
    }).join("") : '<div class="empty">Você ainda não tem solicitações ativas.</div>');
  }).catch(error => {
    target.innerHTML = '<div class="empty">Não foi possível carregar suas solicitações: ' + esc(error.message) + '</div>';
  });
}

async function createMemberRequest(eventId, type){
  const event = db.events.find(item => item.id === eventId);
  const ownAssignments = event?.assignments?.filter(item => item.isMine) || [];
  if(!event || !ownAssignments.length){
    alert("Você só pode solicitar ausência ou troca em uma escala na qual esteja designado.");
    return;
  }

  let selectedAssignment = null;
  if(type === "swap"){
    if(ownAssignments.length === 1){
      selectedAssignment = ownAssignments[0];
    }else{
      const options = ownAssignments.map((item,index) =>
        (index+1) + " - " + item.role
      ).join("\n");
      const choice = prompt("Qual função deseja trocar? Digite o número:\n" + options);
      if(choice === null) return;
      selectedAssignment = ownAssignments[Number(choice)-1];
      if(!selectedAssignment){
        alert("Seleção inválida. Tente novamente.");
        return;
      }
    }
    if(!selectedAssignment.roleId){
      alert("Não foi possível identificar o código da função nesta escala. Atualize a página e tente novamente.");
      return;
    }
  }

  let replacementId = null;
  if(type === "swap"){
    const { data: swapMembers, error: swapError } = await window.supabaseClient
      .rpc("get_active_members_for_swap_role", {
        p_event_id: eventId,
        p_role_id: selectedAssignment.roleId
      });
    if(swapError){
      alert("Não foi possível carregar os substitutos desta função: " + swapError.message);
      return;
    }
    memberSwapOptions = swapMembers || [];
    if(!memberSwapOptions.length){
      alert("Não há outros integrantes ativos cadastrados para exercer esta função.");
      return;
    }
    let selected;
    if(memberSwapOptions.length===1){
      selected=memberSwapOptions[0];
      if(!confirm("Há apenas um substituto elegível para "+selectedAssignment.role+": "+selected.name+". Deseja enviar a solicitação para ele?"))return;
    }else{
      const options = memberSwapOptions.map((item,index) => (index+1) + " - " + item.name).join("\n");
      const choice = prompt("Digite o número do integrante que será seu substituto:\n" + options);
      if(choice === null) return;
      selected = memberSwapOptions[Number(choice)-1];
      if(!selected){alert("Seleção inválida. Tente novamente.");return;}
    }
    replacementId = selected.id;
  }

  const reason = prompt("Motivo ou observação (opcional):");
  if(reason === null) return;
  const { data: userData, error: userError } = await window.supabaseClient.auth.getUser();
  if(userError || !userData?.user){
    alert("Não foi possível confirmar sua sessão. Entre novamente e tente.");
    return;
  }
  const requestPayload = {
    user_id:userData.user.id,
    member_id:currentMemberId,
    event_id:eventId,
    request_type:type,
    role_id:type === "swap" ? selectedAssignment.roleId : null,
    replacement_member_id:replacementId,
    reason:reason.trim() || null,
    status:type === "swap" ? "awaiting_substitute" : "pending",
    admin_response:null
  };
  const { error } = await window.supabaseClient.from("absence_swap_requests").insert(requestPayload);
  if(error){
    alert("Não foi possível enviar a solicitação: " + error.message);
    return;
  }
  alert(type === "swap"
    ? "Solicitação enviada ao substituto escolhido para a função "+selectedAssignment.role+". A escala só seguirá para aprovação administrativa se ele aceitar."
    : "Solicitação enviada. Ela ficará pendente até a análise de um administrador.");
  await refreshMemberScheduleRequests();
  renderMemberSchedule();
  renderMemberRequests();
  await refreshMemberPendingAlert();
}
async function renderAdminAbsencePeriodRequests(){
  const target=$("admin-absence-period-list");
  if(!target||currentUserRole!=="admin")return;
  target.innerHTML='<div class="empty">Carregando ausências prolongadas...</div>';
  const data=[];
  try{
    for(let offset=0;;offset+=1000){
      const {data:page,error}=await window.supabaseClient.from("absence_period_requests")
        .select("id,member_id,start_date,end_date,reason,status,admin_response,created_at,cancelled_at,cancelled_by,cancellation_reason")
        .order("created_at",{ascending:false}).range(offset,offset+999);
      if(error)throw error;
      if(!Array.isArray(page))throw new Error("O banco não retornou uma lista válida.");
      data.push(...page);
      if(page.length<1000)break;
    }
  }catch(error){
    target.innerHTML='<div class="empty">Erro ao carregar ausências: '+esc(error.message)+'</div>';
    return;
  }
  const labels={pending:"Pendente",approved:"Aprovada",rejected:"Recusada",cancelled:"Cancelada"};
  const cancelledByIds=[...new Set(data.map(request=>request.cancelled_by).filter(Boolean))];
  let cancelledByProfiles=[];
  if(cancelledByIds.length){
    const {data:profiles,error:profilesError}=await window.supabaseClient.from("user_profiles")
      .select("id,full_name").in("id",cancelledByIds);
    if(!profilesError&&Array.isArray(profiles))cancelledByProfiles=profiles;
  }
  target.innerHTML=data.length?data.map(request=>{
    const member=db.members.find(item=>item.id===request.member_id);
    const actor=cancelledByProfiles.find(profile=>profile.id===request.cancelled_by);
    const controls=request.status==="pending"
      ?'<div class="request-actions"><button class="btn small" data-action="approve-absence-period" data-id="'+esc(request.id)+'">Aprovar</button><button class="btn danger small" data-action="reject-absence-period" data-id="'+esc(request.id)+'">Recusar</button></div>'
      :request.status==="approved"
        ?'<div class="request-actions"><button class="btn danger small" data-action="cancel-absence-period" data-id="'+esc(request.id)+'">Cancelar ausência aprovada</button></div>'
        :'';
    return '<article class="request-item"><div class="request-heading"><strong>'+esc(member?.name||"Integrante")+'</strong><span class="tag '+(request.status==="approved"?"green":request.status==="rejected"||request.status==="cancelled"?"red":"")+'">'+esc(labels[request.status]||request.status)+'</span></div>'+
      '<p><strong>Período:</strong> '+dateLabel(request.start_date)+' a '+dateLabel(request.end_date)+'</p>'+
      (request.reason?'<p><strong>Motivo da solicitação:</strong> '+esc(request.reason)+'</p>':'')+
      (request.admin_response?'<p><strong>Resposta administrativa:</strong> '+esc(request.admin_response)+'</p>':'')+
      (request.status==="cancelled"?'<p><strong>Cancelada em:</strong> '+(request.cancelled_at?new Date(request.cancelled_at).toLocaleString("pt-BR"):"Data não registrada")+'</p>'+
        '<p><strong>Cancelada por:</strong> '+esc(actor?.full_name||"Administrador")+'</p>'+
        (request.cancellation_reason?'<p><strong>Motivo do cancelamento:</strong> '+esc(request.cancellation_reason)+'</p>':''):'')+
      '<small>Solicitada em '+new Date(request.created_at).toLocaleString("pt-BR")+'</small>'+controls+'</article>';
  }).join(""):'<div class="empty">Não há pedidos de ausência prolongada.</div>';
}

async function renderAdminRequests(){
  const target = $("admin-requests-list");
  if(!target || currentUserRole !== "admin") return;
  target.innerHTML = '<div class="empty">Carregando solicitações...</div>';
  const baseColumns="id,user_id,member_id,event_id,event_snapshot_name,event_snapshot_type,event_snapshot_date,event_snapshot_time,event_snapshot_location,request_type,role_id,role_snapshot_name,replacement_member_id,reason,status,admin_response,replacement_response,replacement_responded_at,deleted_at,deleted_by,deleted_by_role,deletion_reason,created_at,member:members!absence_swap_requests_member_id_fkey(name),replacement:members!absence_swap_requests_replacement_member_id_fkey(name)";
  const cancellationColumns=baseColumns+",cancelled_at,cancelled_by,cancellation_reason";
  const buildQuery=columns=>window.supabaseClient.from("absence_swap_requests")
    .select(columns).is("deleted_at",null).order("created_at",{ascending:false});
  let cancellationSchemaReady=true;
  let {data,error}=await buildQuery(cancellationColumns);
  if(error && /column .* does not exist|could not find .* column/i.test(error.message||"")){
    cancellationSchemaReady=false;
    ({data,error}=await buildQuery(baseColumns));
  }
  if(error){
    target.innerHTML='<div class="empty">Erro ao carregar: '+esc(error.message)+'</div>';
    await renderAdminAbsencePeriodRequests();
    if($("requests")?.classList.contains("active"))await renderAdminRequestHistory();
    return;
  }
  target.innerHTML = data?.length ? data.map(request => {
    const member = request.member || db.members.find(item => item.id === request.member_id);
    const event = db.events.find(item => item.id === request.event_id);
    const roleName = request.request_type === "swap"
      ? (request.role_snapshot_name || "Função não registrada")
      : "";
    const replacement = request.replacement || db.members.find(item => item.id === request.replacement_member_id);
    const controls = [];
    if(request.status === "pending"){
      controls.push('<div class="request-actions"><button class="btn small" data-action="approve-request" data-id="'+esc(request.id)+'">Aprovar</button><button class="btn danger small" data-action="reject-request" data-id="'+esc(request.id)+'">Recusar</button></div>');
    } else if(request.status === "awaiting_substitute"){
      controls.push('<div class="request-actions"><button class="btn danger small" data-action="reject-request" data-id="'+esc(request.id)+'">Registrar tratativa e encerrar</button></div>');
    } else if(request.status === "declined_by_substitute"){
      controls.push('<div class="request-actions"><button class="btn danger small" data-action="reject-request" data-id="'+esc(request.id)+'">Registrar tratativa e encerrar</button></div>');
    }
    if(["approved","rejected"].includes(request.status) && !request.deleted_at &&
       !(request.request_type==="absence" && request.status==="approved")){
      controls.push('<button class="btn danger small" data-action="delete-request" data-role="admin" data-id="'+esc(request.id)+'">Excluir solicitação tratada</button>');
    }
    if(["pending","awaiting_substitute","declined_by_substitute"].includes(request.status) && !request.deleted_at){
      controls.push('<button class="btn danger small" data-action="admin-cancel-request" data-id="'+esc(request.id)+'">Cancelar solicitação</button>');
    }
    if(cancellationSchemaReady && request.request_type==="absence" && request.status==="approved" && !request.deleted_at){
      controls.push('<div class="request-actions"><button class="btn danger small" data-action="cancel-approved-event-absence" data-id="'+esc(request.id)+'">Cancelar ausência aprovada</button></div>');
    }
    const cancellationInfo=request.status==="cancelled" && request.request_type==="absence"
      ? '<p><strong>Ausência cancelada em:</strong> '+(request.cancelled_at?new Date(request.cancelled_at).toLocaleString("pt-BR"):"Data não registrada")+'</p>'+
        (request.cancellation_reason?'<p><strong>Motivo do cancelamento:</strong> '+esc(request.cancellation_reason)+'</p>':'')
      : "";
    const deletedInfo = request.deleted_at
      ? '<p><strong>Excluída por:</strong> '+esc(request.deleted_by_role || "participante")+' · '+new Date(request.deleted_at).toLocaleString("pt-BR")+(request.deletion_reason?' · '+esc(request.deletion_reason):"")+'</p>'
      : "";
    return '<article class="request-item"><div class="request-heading"><strong>'+esc(member?.name || "Integrante")+'</strong><span class="tag '+(request.deleted_at?"red":request.status==="approved"?"green":request.status==="rejected"||request.status==="declined_by_substitute"?"red":"")+'">'+esc(request.deleted_at?"Excluída":requestStatusLabel(request.status))+'</span></div>'+
      '<p><strong>Evento:</strong> '+esc(event?.name || request.event_snapshot_name || "Evento não localizado")+' · '+esc(event?.date ? dateLabel(event.date) : request.event_snapshot_date ? dateLabel(request.event_snapshot_date) : "")+'</p>'+
      (roleName ? '<p><strong>Função:</strong> '+esc(roleName)+'</p>' : '')+
      '<p><strong>Tipo:</strong> '+(request.request_type==="absence"?"Ausência":"Troca")+
      (replacement?' · <strong>Substituto:</strong> '+esc(replacement.name):"")+'</p>'+
      (request.replacement_response?'<p><strong>Resposta do substituto:</strong> '+(request.replacement_response==="accepted"?"Aceitou":"Recusou")+'</p>':"")+
      (request.reason?'<p><strong>Motivo:</strong> '+esc(request.reason)+'</p>':"")+
      (request.admin_response?'<p><strong>Resposta registrada:</strong> '+esc(request.admin_response)+'</p>':"")+
      cancellationInfo+deletedInfo+'<small>'+new Date(request.created_at).toLocaleString("pt-BR")+'</small>'+controls.join("")+'</article>';
  }).join("") : '<div class="empty">Não há solicitações registradas.</div>';
  await renderAdminAbsencePeriodRequests();
  if($("requests")?.classList.contains("active"))await renderAdminRequestHistory();
}

async function renderAdminRequestHistory(){
  const target=$("admin-request-history-list");
  if(!target||currentUserRole!=="admin")return;
  target.innerHTML='<div class="empty">Carregando histórico...</div>';
  const records=[];
  try{
    for(let offset=0;;offset+=1000){
      const pageResult=await window.supabaseClient.from("absence_swap_requests")
        .select("id,member_id,event_id,event_snapshot_name,event_snapshot_date,request_type,role_id,role_snapshot_name,replacement_member_id,reason,status,admin_response,replacement_response,deleted_at,deleted_by_role,deletion_reason,created_at")
        .order("created_at",{ascending:false}).range(offset,offset+999);
      const {data,error}=pageResult;
      if(error)throw error;
      if(!Array.isArray(data))throw new Error("O banco não retornou uma lista válida.");
      records.push(...data);
      if(data.length<1000)break;
    }
  }catch(error){
    target.innerHTML='<div class="empty">Não foi possível carregar o histórico: '+esc(error.message)+'</div>';
    return;
  }
  const history=records.filter(request=>
    Boolean(request.deleted_at)||["approved","rejected","cancelled"].includes(request.status)
  );
  target.innerHTML=history.length?history.map(request=>{
    const member=db.members.find(item=>item.id===request.member_id);
    const event=db.events.find(item=>item.id===request.event_id);
    const replacement=db.members.find(item=>item.id===request.replacement_member_id);
    const roleName=request.request_type==="swap"
      ?(request.role_snapshot_name||"Função não registrada")
      :"";
    const status=request.deleted_at?"Excluída · "+requestStatusLabel(request.status):requestStatusLabel(request.status);
    return '<article class="request-item"><div class="request-heading"><strong>'+esc(member?.name||"Integrante")+'</strong><span class="tag '+(request.deleted_at||request.status==="rejected"||request.status==="declined_by_substitute"?"red":request.status==="approved"?"green":"")+'">'+esc(status)+'</span></div>'+
      '<p><strong>Evento:</strong> '+esc(event?.name||request.event_snapshot_name||"Evento não localizado")+' · '+esc(event?.date?dateLabel(event.date):request.event_snapshot_date?dateLabel(request.event_snapshot_date):"")+'</p>'+
      (roleName?'<p><strong>Função:</strong> '+esc(roleName)+'</p>':"")+
      '<p><strong>Tipo:</strong> '+(request.request_type==="absence"?"Ausência":"Troca")+(replacement?' · <strong>Substituto:</strong> '+esc(replacement.name):"")+'</p>'+
      (request.replacement_response?'<p><strong>Resposta do substituto:</strong> '+(request.replacement_response==="accepted"?"Aceitou":"Recusou")+'</p>':"")+
      (request.reason?'<p><strong>Motivo:</strong> '+esc(request.reason)+'</p>':"")+
      (request.admin_response?'<p><strong>Resposta administrativa:</strong> '+esc(request.admin_response)+'</p>':"")+
      (request.status==="cancelled" && request.request_type==="absence"
        ? '<p><strong>Ausência aprovada cancelada em:</strong> '+(request.cancelled_at?new Date(request.cancelled_at).toLocaleString("pt-BR"):"Data não registrada")+'</p>'+
          (request.cancellation_reason?'<p><strong>Motivo do cancelamento:</strong> '+esc(request.cancellation_reason)+'</p>':'')
        : "")+
      (request.deleted_at?'<p><strong>Excluída por:</strong> '+esc(request.deleted_by_role||"participante")+' · '+new Date(request.deleted_at).toLocaleString("pt-BR")+(request.deletion_reason?" · "+esc(request.deletion_reason):"")+'</p>':"")+
      '<small>Solicitada em '+new Date(request.created_at).toLocaleString("pt-BR")+'</small></article>';
  }).join(""):'<div class="empty">Ainda não há solicitações tratadas ou excluídas.</div>';
}

async function cancelApprovedAbsencePeriodRequest(requestId){
  const reason=prompt("Informe o motivo do cancelamento da ausência aprovada:");
  if(reason===null)return;
  if(!reason.trim()){
    alert("É necessário registrar o motivo do cancelamento.");
    return;
  }
  if(reason.trim().length>2000){
    alert("O motivo do cancelamento deve ter no máximo 2.000 caracteres.");
    return;
  }
  if(!confirm("Confirma cancelar esta ausência aprovada e restaurar todas as participações arquivadas? A operação só será concluída se todos os eventos, integrantes e funções ainda existirem e não houver conflitos. Se qualquer validação falhar, o cancelamento e a restauração serão revertidos integralmente."))return;
  const button=document.querySelector('[data-action="cancel-absence-period"][data-id="'+CSS.escape(requestId)+'"]');
  if(button)button.disabled=true;
  try{
    const {data,error}=await window.supabaseClient.rpc("cancel_approved_absence_period_and_restore",{
      p_request_id:requestId,
      p_cancellation_reason:reason.trim()
    });
    if(error)throw error;
    const result=Array.isArray(data)?data[0]:data;
    if(!result||result.success!==true||
       !Number.isInteger(result.restored_assignments)||
       !Number.isInteger(result.archived_assignments)){
      throw new Error("O banco não confirmou a restauração integral. Verifique o estado da solicitação antes de tentar novamente.");
    }
    let refreshFailed=false;
    try{
      await loadApprovedAbsencePeriods();
      await loadCloudEvents();
      saveDB();
    }catch(refreshError){
      refreshFailed=true;
      console.error("O cancelamento foi concluído, mas a agenda não pôde ser atualizada:",refreshError);
    }
    await renderAdminAbsencePeriodRequests();
    renderHistory();
    refreshDashboardRequestCount();
    if(refreshFailed){
      alert("Cancelamento e restauração concluídos no banco ("+result.restored_assignments+" participação(ões)). A agenda não pôde ser atualizada; recarregue a página.");
    }else if(!result.restored_assignments){
      alert("Ausência cancelada. Não havia participações arquivadas para restaurar.");
    }else{
      alert("Ausência cancelada e "+result.restored_assignments+" participação(ões) restaurada(s) com sucesso. O histórico original foi preservado.");
    }
  }catch(error){
    console.error("Falha ao cancelar/restaurar ausência por período:",error);
    alert("Não foi possível cancelar a ausência e restaurar as participações: "+(error.message||String(error))+". Nenhuma parte da operação deve ser repetida até conferirmos o estado da solicitação.");
    await renderAdminAbsencePeriodRequests();
  }finally{
    if(button)button.disabled=false;
  }
}

async function reviewAbsencePeriodRequest(requestId,decision){
  const response=prompt(decision==="approved"?"Informe a resposta ao aprovar a ausência:":"Informe o motivo da recusa:");
  if(response===null||!response.trim()){
    alert("É necessário registrar uma resposta administrativa.");
    return;
  }
  if(response.trim().length>2000){
    alert("A resposta administrativa deve ter no máximo 2.000 caracteres.");
    return;
  }
  if(decision==="approved"&&!confirm("Aprovar esta ausência removerá das escalas ativas as participações do integrante dentro do período. Os registros originais serão preservados no histórico. Deseja continuar?"))return;
  const {error}=await window.supabaseClient.rpc("review_absence_period_request",{
    p_request_id:requestId,p_decision:decision,p_admin_response:response.trim()
  });
  if(error){
    alert("Não foi possível concluir a análise: "+error.message);
    await renderAdminAbsencePeriodRequests();
    return;
  }
  try{
    await loadApprovedAbsencePeriods();
    await loadCloudEvents();
    saveDB();
  }catch(refreshError){
    console.error("A decisão foi registrada, mas a atualização da agenda falhou:",refreshError);
    alert("A decisão foi registrada. Atualize a página para recarregar a agenda.");
  }
  await renderAdminAbsencePeriodRequests();
  renderHistory();
  refreshDashboardRequestCount();
  if(decision==="approved")alert("Ausência aprovada. As participações dentro do período foram liberadas e preservadas no histórico.");
  else alert("Solicitação de ausência recusada.");
}

async function reviewMemberRequest(requestId,status){
  const response=prompt(status==="approved"?"Informe a resposta ao aprovar:":"Informe o motivo da recusa:");
  if(response===null||!response.trim()){
    alert("É necessário registrar uma resposta para concluir a tratativa.");
    return;
  }

  const {data,error}=await window.supabaseClient.rpc("admin_review_member_request",{
    p_request_id:requestId,
    p_decision:status,
    p_admin_response:response.trim()
  });
  if(error){
    alert("Não foi possível concluir a tratativa: "+error.message);
    await renderAdminRequests();
    return;
  }

  let scheduleRefreshFailed=false;
  if(status==="approved"&&data?.transferred_assignment_id){
    try{
      await loadCloudEvents();
      saveDB();
    }catch(refreshError){
      scheduleRefreshFailed=true;
      console.error("A troca foi concluída, mas a agenda não pôde ser atualizada:",refreshError);
    }
  }
  await renderAdminRequests();
  if(status==="approved"&&data?.transferred_assignment_id){
    alert(scheduleRefreshFailed
      ?"Solicitação aprovada e transferência concluída no banco. Atualize a página para carregar a agenda."
      :"Solicitação aprovada. A função foi transferida para o substituto.");
  }
}

async function cancelApprovedEventAbsenceRequest(requestId){
  const reason=prompt("Informe o motivo do cancelamento da ausência aprovada:");
  if(reason===null)return;
  if(!reason.trim()){
    alert("É necessário registrar o motivo do cancelamento.");
    return;
  }
  if(reason.trim().length>2000){
    alert("O motivo do cancelamento deve ter no máximo 2.000 caracteres.");
    return;
  }
  if(!confirm("Confirma cancelar esta ausência aprovada? O integrante voltará a ficar disponível para novas escalas. A participação removida não será restaurada automaticamente e o histórico será preservado."))return;
  const {error}=await window.supabaseClient.rpc("cancel_approved_event_absence_request",{
    p_request_id:requestId,
    p_cancellation_reason:reason.trim()
  });
  if(error){
    alert("Não foi possível cancelar a ausência: "+error.message);
    await renderAdminRequests();
    return;
  }
  let refreshFailed=false;
  try{
    await loadApprovedAbsencePeriods();
    await loadCloudEvents();
    saveDB();
  }catch(refreshError){
    refreshFailed=true;
    console.error("O cancelamento foi registrado, mas a agenda não pôde ser atualizada:",refreshError);
  }
  await renderAdminRequests();
  renderHistory();
  refreshDashboardRequestCount();
  alert(refreshFailed
    ?"Ausência cancelada no banco. Atualize a página para recarregar a agenda."
    :"Ausência cancelada. O integrante está disponível novamente para novas escalas; a participação anterior não foi restaurada automaticamente.");
}

$("absence-period-form").addEventListener("submit",async event=>{
  event.preventDefault();
  if(currentUserRole!=="member"||!currentMemberId){alert("Somente integrantes vinculados podem solicitar ausência prolongada.");return;}
  const start=$("absence-period-start").value;
  const end=$("absence-period-end").value;
  const reason=$("absence-period-reason").value.trim();
  if(!isValidAbsenceDate(start)||!isValidAbsenceDate(end)||start>end){
    alert("Informe um período válido, com início até o término.");
    return;
  }
  if(reason.length>1000){alert("O motivo deve ter no máximo 1.000 caracteres.");return;}
  const button=$("absence-period-submit");
  button.disabled=true;
  try{
    const {error}=await window.supabaseClient.rpc("create_absence_period_request",{
      p_start_date:start,p_end_date:end,p_reason:reason||null
    });
    if(error)throw error;
    $("absence-period-form").reset();
    await renderMemberAbsencePeriodRequests();
    alert("Solicitação de ausência prolongada enviada. Ela ficará pendente até a análise de um administrador.");
  }catch(error){
    alert("Não foi possível enviar a solicitação: "+error.message);
  }finally{
    button.disabled=false;
  }
});

// NAVEGAÇÃO

function navigate(page){
  if (currentUserRole === "member" && !["my-schedule","member-requests"].includes(page)) {
    page = "my-schedule";
  }
  if (currentUserRole === "admin" && ["my-schedule","member-requests"].includes(page)) {
    page = "dashboard";
  }
  document.querySelectorAll(".page").forEach(p=>p.classList.remove("active"));
  document.querySelectorAll(".nav-btn").forEach(b=>
    b.classList.toggle("active",b.dataset.page===page)
  );

  $(page).classList.add("active");

  const titles={
    dashboard:"Painel geral",
    members:"Integrantes",
    schedules:"Escalas",
    history:"Histórico de escalas",
    "auto-schedules":"Escalas automáticas",
    roles:"Funções",
    backup:"Backup e segurança",
    "my-schedule":"Minha agenda",
    "member-requests":"Solicitações",
    "requests":"Solicitações"
  };

  $("page-title").textContent=titles[page];
  renderAll();
}

document.querySelectorAll(".nav-btn").forEach(button=>{
  button.addEventListener("click",()=>{
    navigate(button.dataset.page);
    const sidebar=$("app-sidebar");
    const toggle=$("sidebar-toggle");
    sidebar?.classList.remove("is-open");
    toggle?.setAttribute("aria-expanded","false");
    toggle?.setAttribute("aria-label","Abrir menu");
  });
});

$("sidebar-toggle")?.addEventListener("click",()=>{
  const sidebar=$("app-sidebar");
  const toggle=$("sidebar-toggle");
  const isOpen=sidebar.classList.toggle("is-open");
  toggle.setAttribute("aria-expanded",String(isOpen));
  toggle.setAttribute("aria-label",isOpen?"Fechar menu":"Abrir menu");
});

// PAINEL

function getIncompleteRequiredRoles(event){
  const requiredIds=Array.isArray(event.requiredRoleIds)?event.requiredRoleIds:defaultRequiredRoleIds();
  const assignedIds=new Set((event.assignments||[]).map(item=>roleIdByName.get(item.role)).filter(Boolean));
  return requiredIds.map(id=>[...roleIdByName.entries()].find(entry=>entry[1]===id)?.[0]).filter(name=>name&&!assignedIds.has(roleIdByName.get(name)));
}
function renderIncompleteSchedules(){
  const target=$("incomplete-schedules-alert");
  if(!target)return;
  const pending=sortedEvents().filter(event=>event.date>=today()).map(event=>({event,roles:getIncompleteRequiredRoles(event)})).filter(item=>item.roles.length);
  target.hidden=!pending.length;
  if(!pending.length){target.innerHTML="";return;}
  target.innerHTML='<h2>Escalas incompletas</h2><p>Complete as funções obrigatórias. Toque em uma pendência para abrir a montagem da equipe.</p><div class="incomplete-alert-list">' + pending.map(({event,roles})=>'<button type="button" class="incomplete-alert-item" data-action="assign" data-id="'+esc(event.id)+'"><span><strong>'+dateLabel(event.date)+' · '+esc(event.name)+'</strong>'+roles.map(esc).join(" · ") +'</span><span>Montar equipe →</span></button>').join("")+'</div>';
}

function renderDashboard(){
  $("stat-members").textContent=db.members.filter(member=>!member.deleted_at).length;
  $("stat-events").textContent=db.events.length;
  refreshDashboardRequestCount();
  renderIncompleteSchedules();

  const events=sortedEvents().filter(e=>e.date>=today()).slice(0,5);

  $("dashboard-events").innerHTML=events.length
    ?events.map(event=>eventCard(event,true)).join("")
    :'<div class="empty">Nenhum evento futuro cadastrado.</div>';
}

async function refreshDashboardRequestCount(){
  const count=$("stat-requests");
  const hint=$("stat-requests-hint");
  if(!count||!hint||currentUserRole!=="admin")return;
  const [swapResult,absenceResult]=await Promise.all([
    window.supabaseClient.from("absence_swap_requests").select("id",{count:"exact",head:true})
      .in("status",["awaiting_substitute","pending","declined_by_substitute"]).is("deleted_at",null),
    window.supabaseClient.from("absence_period_requests").select("id",{count:"exact",head:true}).eq("status","pending")
  ]);
  if(swapResult.error||absenceResult.error){
    count.textContent="—";
    hint.textContent="Não foi possível consultar";
    console.error("Falha ao contar solicitações pendentes:",swapResult.error||absenceResult.error);
    return;
  }
  const total=(swapResult.count||0)+(absenceResult.count||0);
  count.textContent=total;
  hint.textContent=total?(total===1?"1 solicitação aguardando resposta ou tratativa":total+" solicitações aguardando resposta ou tratativa"):"Nenhuma solicitação pendente";
}

// INTEGRANTES

function updateFilters(){
  const select=$("member-filter");
  const old=select.value;

  select.innerHTML='<option value="">Todas as funções</option>'+
    db.roles.map(r=>`<option value="${esc(r)}">${esc(r)}</option>`).join("");

  select.value=old;
}

function renderMembers(){
  const search=$("member-search").value.toLowerCase();
  const role=$("member-filter").value;

  const list=db.members.filter(m=>!m.deleted_at &&
    (m.name.toLowerCase().includes(search)||
    (m.phone||"").includes(search)) &&
    (!role||m.roles.includes(role))
  );

  $("members-table").innerHTML=list.length
    ?list.map(m=>`
      <tr>
        <td><strong>${esc(m.name)}</strong></td>
        <td>${esc(m.phone||"—")}</td>
        <td>${m.roles.map(r=>`<span class="tag">${esc(r)}</span>`).join("")}</td>
        <td><span class="tag ${m.status==="Ativo"?"green":"red"}">${esc(m.status)}</span></td>
        <td>
          <div class="actions">
            <button class="btn secondary small" data-action="edit-member" data-id="${esc(m.id)}">Editar</button>
            <button class="btn danger small" data-action="delete-member" data-id="${esc(m.id)}">Excluir</button>
          </div>
        </td>
      </tr>
    `).join("")
    :'<tr><td colspan="5" class="empty">Nenhum integrante encontrado.</td></tr>';
}

function openMember(id=null){
  $("member-form").reset();
  $("member-id").value=id||"";
  $("member-dialog-title").textContent=id?"Editar integrante":"Novo integrante";

  $("role-checkboxes").innerHTML=db.roles.map(r=>`
    <label><input type="checkbox" name="member-role" value="${esc(r)}"> ${esc(r)}</label>
  `).join("");

  if(id){
    const m=db.members.find(x=>x.id===id);
    if(!m)return;
    if(m.deleted_at){alert("Este integrante foi excluído e não pode mais ser editado.");return;}

    $("member-name").value=m.name;
    $("member-phone").value=m.phone||"";
    $("member-status").value=m.status;
    $("member-notes").value=m.notes||"";

    document.querySelectorAll('[name="member-role"]').forEach(c=>{
      c.checked=m.roles.includes(c.value);
    });
  }

  showDialog("member-dialog");
}

$("member-form").addEventListener("submit",async event=>{
  event.preventDefault();
  const rawId=$("member-id").value.trim();
  const isExistingCloudMember=/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(rawId);
  const id=isExistingCloudMember?rawId:"";
  const email=$("member-access-email").value.trim().toLowerCase();
  const roles=[...document.querySelectorAll('[name="member-role"]:checked')].map(c=>c.value);
  if(!roles.length){alert("Selecione pelo menos uma função.");return;}
  const member={
    id,name:$("member-name").value.trim(),phone:$("member-phone").value.trim(),
    status:$("member-status").value,roles,notes:$("member-notes").value.trim()
  };
  if(!member.name)return;
  if(email && !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)){
    alert("Informe um endereço de e-mail válido para criar o acesso.");
    $("member-access-email").focus();
    return;
  }
  const submitButton=$("member-form").querySelector('button[type="submit"],button:not([type])');
  if(submitButton) submitButton.disabled=true;
  try{
    if(!cloudDirectoryReady) throw new Error(cloudDirectoryError || "A conexão com o banco ainda não está pronta. Atualize a página e entre novamente.");
    const saved=await saveMemberToCloud(member,!isExistingCloudMember);
    if(isExistingCloudMember) db.members=db.members.map(item=>item.id===id?saved:item);
    else db.members.push(saved);
    saveDB();
    closeDialogs();

    if(email){
      try{
        const {data,error}=await window.supabaseClient.functions.invoke("create-member-user",{
          body:{memberId:saved.id,email,fullName:saved.name}
        });
        if(error) throw error;
        if(data?.error) throw new Error(data.error);
        alert("Integrante salvo e acesso criado para "+email+". Para definir a senha inicial, o integrante deverá abrir o login, informar esse e-mail e clicar em “Esqueci minha senha”.");
      }catch(accountError){
        console.error("Integrante salvo, mas a criação do acesso falhou:",accountError);
        alert("O integrante foi salvo, mas a criação do acesso não foi confirmada. Antes de tentar novamente, confira se já existe uma conta para esse e-mail. Se houver dúvida ou a conta não aparecer vinculada, contate o administrador.");
      }
    }
  }catch(error){
    console.error("Erro ao salvar integrante:",error);
    alert("Não foi possível salvar no banco: "+error.message);
  }finally{
    if(submitButton) submitButton.disabled=false;
  }
});

async function deleteMember(id){
  const member=db.members.find(m=>m.id===id);
  if(!member)return;
  if(member.deleted_at){alert("Este integrante já foi excluído.");return;}
  if(!confirm("Excluir "+member.name+"? O cadastro e o histórico serão preservados, mas ele deixará de aparecer nas operações atuais."))return;
  if(!cloudDirectoryReady){alert("A conexão com o banco não está pronta. Atualize a página e tente novamente.");return;}
  try{
    await deleteMemberFromCloud(id);
    const deletedAt=new Date().toISOString();
    db.members=db.members.map(m=>m.id===id?{...m,deleted_at:deletedAt}:m);
    saveDB();
    renderAll();
  }catch(error){
    console.error("Erro ao excluir integrante:",error);
    alert("Não foi possível excluir do banco: "+error.message);
  }
}

// ESCALAS RECORRENTES E MONTAGEM AUTOMATICA
let automaticPreview=[];
let automaticPreviewOperationId=null;
const weekdayNames=["domingo","segunda-feira","terça-feira","quarta-feira","quinta-feira","sexta-feira","sábado"];
function dateKeyFromParts(year,month,day){
  return String(year).padStart(4,"0")+"-"+String(month).padStart(2,"0")+"-"+String(day).padStart(2,"0");
}

// Retorna o domingo âncora quando a data é o domingo do rodízio
// ou a quinta-feira imediatamente anterior; caso contrário, retorna null.
function getPairRotationSundayDate(date){
  if(!isValidAbsenceDate(date))return null;
  const value=new Date(date+"T00:00:00Z");
  const weekday=value.getUTCDay();
  if(weekday===4)value.setUTCDate(value.getUTCDate()-4);
  else if(weekday!==0)return null;
  const sundayDate=value.toISOString().slice(0,10);
  const anchor=new Date("2027-01-03T00:00:00Z");
  return Math.round((value-anchor)/86400000)%21===0?sundayDate:null;
}
function generateAutomaticSchedules(event,absencePeriods){
  if(!Array.isArray(absencePeriods))throw new Error("As ausências aprovadas não foram carregadas. Atualize o aplicativo antes de gerar escalas.");
  const isPairRotationSunday=date=>getPairRotationSundayDate(date)===date;
  const parseDateParts=value=>{
    const match=/^(\d{4})-(\d{2})-(\d{2})$/.exec(String(value||""));
    if(!match)throw new Error("Data inválida. Confira as datas inicial e final.");
    const year=Number(match[1]),month=Number(match[2]),day=Number(match[3]);
    const daysInMonth=[31,((year%4===0&&year%100!==0)||year%400===0)?29:28,31,30,31,30,31,31,30,31,30,31];
    if(month<1||month>12||day<1||day>daysInMonth[month-1])throw new Error("Data inválida. Confira as datas inicial e final.");
    return {year,month,day};
  };
  const start=parseDateParts(event.start),end=parseDateParts(event.end);
  const toDayNumber=({year,month,day})=>{
    const y=year-(month<=2?1:0);
    const era=Math.floor(y/400),yoe=y-era*400;
    const mp=month+(month>2?-3:9);
    const doy=Math.floor((153*mp+2)/5)+day-1;
    return era*146097+yoe*365+Math.floor(yoe/4)-Math.floor(yoe/100)+doy;
  };
  const fromDayNumber=z=>{
    const era=Math.floor(z/146097),doe=z-era*146097;
    const yoe=Math.floor((doe-Math.floor(doe/1460)+Math.floor(doe/36524)-Math.floor(doe/146096))/365);
    let year=yoe+era*400;
    const doy=doe-(365*yoe+Math.floor(yoe/4)-Math.floor(yoe/100));
    const mp=Math.floor((5*doy+2)/153);
    const day=doy-Math.floor((153*mp+2)/5)+1;
    const month=mp+(mp<10?3:-9);
    year+=month<=2?1:0;
    return {year,month,day};
  };
  const startDay=toDayNumber(start),endDay=toDayNumber(end);
  if(endDay<startDay)throw new Error("A data final deve ser igual ou posterior à data inicial.");
  const selectedDays=new Set(event.weekdays),dates=[];
  for(let dayNumber=startDay;dayNumber<=endDay;dayNumber++){
    const weekday=((dayNumber+3)%7+7)%7;
    if(selectedDays.has(weekday)){
      const p=fromDayNumber(dayNumber);
      dates.push(dateKeyFromParts(p.year,p.month,p.day));
    }
  }
  if(!dates.length)throw new Error("Não há datas no período para os dias selecionados.");
  if(dates.length>100)throw new Error("O período gerou mais de 100 escalas. Divida em períodos menores.");
  const result=dates.map(date=>{
    const parts=parseDateParts(date);
    const weekday=((toDayNumber(parts)+3)%7+7)%7;
    const time=event.times&&event.times[weekday]||event.time||"19:00";
    return {
      id:"",name:event.name,type:event.type,date,time,
      location:event.location,notes:event.notes,assignments:[]
    };
  });
  const normalizeName=value=>String(value||"").normalize("NFD").replace(/[\u0300-\u036f]/g,"").trim().toLowerCase();
  const pairMembers=["jairo","tiane"].map(name=>db.members.find(m=>!m.deleted_at&&normalizeName(m.name)===name));
  const pairExists=pairMembers.every(Boolean);
  if(!pairExists)throw new Error("Não foi possível localizar Jairo e Tiane no cadastro. Confira os nomes dos dois integrantes.");
  const [jairo,tiane]=pairMembers;
  const jairoRole=jairo.roles[0];
  const tianeRole=tiane.roles[0];
  if(!jairoRole||!tianeRole)throw new Error("Confira se Jairo e Tiane possuem suas funções cadastradas.");
  if(!db.roles.includes(jairoRole)||!db.roles.includes(tianeRole)){
    throw new Error("Uma das funções de Jairo ou Tiane não está cadastrada na lista de funções.");
  }
  // Quando domingo e quinta estão selecionados, a quinta-feira usa a equipe
  // do domingo e não deve consumir uma rodada adicional do rodízio.
  const pairedThursdayDates=new Set();
  if(selectedDays.has(0)&&selectedDays.has(4)){
    const datesSet=new Set(result.map(item=>item.date));
    for(const sundaySchedule of result){
      const sundayDay=toDayNumber(parseDateParts(sundaySchedule.date));
      if(((sundayDay+3)%7+7)%7!==0)continue;
      const thursdayParts=fromDayNumber(sundayDay+4);
      const thursdayDate=dateKeyFromParts(thursdayParts.year,thursdayParts.month,thursdayParts.day);
      if(datesSet.has(thursdayDate))pairedThursdayDates.add(thursdayDate);
    }
  }
  // Usa o histórico anterior ao período solicitado como memória do rodízio.
  const historicalEvents=db.events.filter(item=>item.date<event.start);
  const ignoredHistoricalThursdays=new Set();
  const historicalByDate=new Map(historicalEvents.map(item=>[item.date,item]));
  for(const historicalItem of historicalEvents){
    const parts=parseDateParts(historicalItem.date);
    const weekday=((toDayNumber(parts)+3)%7+7)%7;
    if(weekday!==4)continue;
    const sundayParts=fromDayNumber(toDayNumber(parts)-4);
    const sundayDate=dateKeyFromParts(sundayParts.year,sundayParts.month,sundayParts.day);
    const sundayItem=historicalByDate.get(sundayDate);
    if(!sundayItem)continue;
    const sundayMembers=new Set((sundayItem.assignments||[]).map(a=>a.memberId));
    const thursdayMembers=new Set((historicalItem.assignments||[]).map(a=>a.memberId));
    if(sundayMembers.size===thursdayMembers.size&&[...sundayMembers].every(id=>thursdayMembers.has(id)))ignoredHistoricalThursdays.add(historicalItem.date);
  }
  const historicalParticipation=new Map();
  for(const historicalItem of historicalEvents){
    if(ignoredHistoricalThursdays.has(historicalItem.date))continue;
    for(const assignment of historicalItem.assignments||[]){
      const stats=historicalParticipation.get(assignment.memberId)||{lastDate:"",count:0};
      if(!stats.lastDate||historicalItem.date>stats.lastDate)stats.lastDate=historicalItem.date;
      stats.count++;
      historicalParticipation.set(assignment.memberId,stats);
    }
  }
  const historyLastDate=id=>historicalParticipation.get(id)?.lastDate||"";
  const historyCount=id=>historicalParticipation.get(id)?.count||0;
  // Rodízio explícito de backing vocals: Jairo e Tiane ficam fixos,
  // enquanto os outros cinco integrantes alternam em pares a cada domingo.
  const backingRotationMembers=db.members
    .filter(m=>!m.deleted_at&&m.status==="Ativo"&&m.roles.includes("Backing vocal")&&m.id!==jairo.id&&m.id!==tiane.id)
    .sort((a,b)=>historyLastDate(a.id).localeCompare(historyLastDate(b.id))||historyCount(a.id)-historyCount(b.id)||a.name.localeCompare(b.name));
  let backingRotationIndex=0;
  const roleOrder=[...db.roles].sort((a,b)=>{
    if(a===jairoRole)return -1;
    if(b===jairoRole)return 1;
    const priority=r=>r==="Vocal principal"?0:r==="Backing vocal"?1:2;
    return priority(a)-priority(b);
  });
  for(const role of roleOrder){
    const eligibleMembers=db.members.filter(m=>!m.deleted_at&&m.roles.includes(role)&&m.id!==tiane.id);
    const wanted=role==="Backing vocal"?3:1;
    const roleCounts=new Map(eligibleMembers.map(m=>[m.id,0]));
    const roleLastEvent=new Map();
    let previousSundayMemberIds=new Set();
    for(let eventIndex=0;eventIndex<result.length;eventIndex++){
      const item=result[eventIndex];
      if(pairedThursdayDates.has(item.date))continue;
      // Um integrante inativo só pode entrar no cálculo como placeholder quando
      // existe ausência aprovada na data; ele será removido antes da prévia final.
      const eligible=eligibleMembers.filter(m=>m.status==="Ativo"||isMemberUnavailableOnDate(m.id,item.date,absencePeriods));
      const itemWeekday=((toDayNumber(parseDateParts(item.date))+3)%7+7)%7;
      const isSunday=itemWeekday===0;
      const alreadyAssigned=new Set(item.assignments.map(a=>a.memberId));
      const excludedFromPreviousSunday=isSunday?previousSundayMemberIds:new Set();
      const alreadyForRole=item.assignments.filter(a=>a.role===role).length;
      if(alreadyForRole>=wanted){
        if(isSunday)previousSundayMemberIds=new Set(item.assignments.map(a=>a.memberId));
        continue;
      }
      if(role==="Backing vocal"&&jairoRole===role&&isSunday){
        // Jairo e Tiane formam a dupla fixa: o rodízio semanal exclui
        // os demais backing vocals repetidos, mas nunca pode excluir esta dupla.
        const pairRotationActive=isPairRotationSunday(item.date);
        const jairoAbsent=isMemberUnavailableOnDate(jairo.id,item.date,absencePeriods);
        const tianeAbsent=isMemberUnavailableOnDate(tiane.id,item.date,absencePeriods);
        const pairCanJoin=pairRotationActive&&
          [jairo,tiane].every(m=>m.status==="Ativo"||isMemberUnavailableOnDate(m.id,item.date,absencePeriods))&&
          !alreadyAssigned.has(jairo.id)&&!alreadyAssigned.has(tiane.id);
        if(pairCanJoin){
          item.assignments.push(
            {id:"",memberId:jairo.id,memberName:jairo.name,role:jairoRole},
            {id:"",memberId:tiane.id,memberName:tiane.name,role:tianeRole}
          );
        }else if(!pairRotationActive&&jairoAbsent!==tianeAbsent){
          // A exceção por ausência aprovada prevalece sobre o descanso do ciclo.
          const availablePartner=jairoAbsent?tiane:jairo;
          if(availablePartner.status==="Ativo"&&!alreadyAssigned.has(availablePartner.id)){
            item.assignments.push({
              id:"",memberId:availablePartner.id,memberName:availablePartner.name,
              role:availablePartner.id===jairo.id?jairoRole:tianeRole
            });
          }
        }
        let backingNeeded=wanted-item.assignments.filter(a=>a.role==="Backing vocal").length;
        const selectedBacking=[];
        for(let offset=0;offset<backingRotationMembers.length&&selectedBacking.length<backingNeeded;offset++){
          const index=(backingRotationIndex+offset)%backingRotationMembers.length;
          const candidate=backingRotationMembers[index];
          if(!excludedFromPreviousSunday.has(candidate.id)&&
             !item.assignments.some(a=>a.memberId===candidate.id))selectedBacking.push(candidate);
        }
        // Prioriza o rodízio, mas repete alguém da semana anterior se for
        // necessário para não deixar a banda incompleta.
        if(selectedBacking.length<backingNeeded&&isPairRotationSunday(item.date)&&
           [jairo,tiane].every(m=>m.status==="Ativo"||isMemberUnavailableOnDate(m.id,item.date,absencePeriods))&&
           !item.assignments.some(a=>a.memberId===jairo.id||a.memberId===tiane.id)){
          item.assignments.push(
            {id:"",memberId:jairo.id,memberName:jairo.name,role:jairoRole},
            {id:"",memberId:tiane.id,memberName:tiane.name,role:tianeRole}
          );
          backingNeeded=wanted-item.assignments.filter(a=>a.role==="Backing vocal").length;
        }
        for(let offset=0;offset<backingRotationMembers.length&&selectedBacking.length<backingNeeded;offset++){
          const index=(backingRotationIndex+offset)%backingRotationMembers.length;
          const candidate=backingRotationMembers[index];
          if(!item.assignments.some(a=>a.memberId===candidate.id)&&!selectedBacking.some(m=>m.id===candidate.id))selectedBacking.push(candidate);
        }
        for(const member of selectedBacking){
          item.assignments.push({id:"",memberId:member.id,memberName:member.name,role:"Backing vocal"});
        }
        if(backingRotationMembers.length){
          backingRotationIndex=(backingRotationIndex+Math.max(1,selectedBacking.length))%backingRotationMembers.length;
        }
        if(isSunday)previousSundayMemberIds=new Set(item.assignments.map(a=>a.memberId));
        continue;
      }
      const allAvailable=eligible.filter(m=>!alreadyAssigned.has(m.id));
      const preferredAvailable=allAvailable.filter(m=>!excludedFromPreviousSunday.has(m.id));
      const units=preferredAvailable.filter(m=>m.id!==jairo.id).map(m=>[m]);
      const tianeEligible=tiane.status==="Ativo"||isMemberUnavailableOnDate(tiane.id,item.date,absencePeriods);
      const pairAvailable=role===jairoRole&&isPairRotationSunday(item.date)&&preferredAvailable.some(m=>m.id===jairo.id)&&tianeEligible&&
        !alreadyAssigned.has(tiane.id)&&!excludedFromPreviousSunday.has(tiane.id);
      if(pairAvailable)units.push([jairo,tiane]);
      // Se o rodízio não oferecer pessoas suficientes para esta função,
      // permite reutilizar alguém da semana anterior para completar a banda.
      const fallbackUnits=allAvailable.filter(m=>m.id!==jairo.id&&!preferredAvailable.some(p=>p.id===m.id)).map(m=>[m]);
      if(role===jairoRole&&isPairRotationSunday(item.date)&&allAvailable.some(m=>m.id===jairo.id)&&tianeEligible&&!alreadyAssigned.has(tiane.id)&&!pairAvailable){
        fallbackUnits.push([jairo,tiane]);
      }
      units.push(...fallbackUnits);
      units.sort((a,b)=>{
        const usesPreviousSunday=unit=>unit.some(m=>excludedFromPreviousSunday.has(m.id));
        const score=unit=>unit.filter(m=>m.roles.includes(role)).reduce((sum,m)=>sum+(roleCounts.get(m.id)||0),0);
        const recent=unit=>unit.filter(m=>m.roles.includes(role)).reduce((sum,m)=>sum+(roleLastEvent.get(m.id)===eventIndex-1?1:0),0);
        const historicalLast=unit=>unit.reduce((oldest,m)=>{
          const last=historyLastDate(m.id);
          if(!oldest||!last)return oldest||last;
          return last<oldest?last:oldest;
        },"");
        const historicalCount=unit=>unit.reduce((sum,m)=>sum+historyCount(m.id),0);
        return Number(usesPreviousSunday(a))-Number(usesPreviousSunday(b))||
          historicalLast(a).localeCompare(historicalLast(b))||historicalCount(a)-historicalCount(b)||
          recent(a)-recent(b)||score(a)-score(b)||
          a.map(m=>m.name).join(" + ").localeCompare(b.map(m=>m.name).join(" + "));
      });
      let assignedCount=alreadyForRole;
      while(assignedCount<wanted&&units.length){
        const unit=units.shift();
        if(unit.some(m=>item.assignments.some(a=>a.memberId===m.id)))continue;
        const countForRole=unit.filter(m=>m.roles.includes(role)).length;
        if(unit.length===2&&assignedCount>0)continue;
        for(const member of unit){
          const memberRole=member.id===jairo.id?jairoRole:member.id===tiane.id?tianeRole:role;
          roleCounts.set(member.id,(roleCounts.get(member.id)||0)+1);
          roleLastEvent.set(member.id,eventIndex);
          item.assignments.push({id:"",memberId:member.id,memberName:member.name,role:memberRole});
        }
        assignedCount+=countForRole;
      }
      if(isSunday)previousSundayMemberIds=new Set(item.assignments.map(a=>a.memberId));
    }
  }
  // Repete na quinta-feira a equipe montada no domingo da mesma semana.
  if(selectedDays.has(0)&&selectedDays.has(4)){
    const schedulesByDate=new Map(result.map(item=>[item.date,item]));
    for(const sundaySchedule of result){
      const sundayDay=toDayNumber(parseDateParts(sundaySchedule.date));
      if(((sundayDay+3)%7+7)%7!==0)continue;
      const thursdayParts=fromDayNumber(sundayDay+4);
      const thursdayDate=dateKeyFromParts(thursdayParts.year,thursdayParts.month,thursdayParts.day);
      const thursdaySchedule=schedulesByDate.get(thursdayDate);
      if(thursdaySchedule){
        thursdaySchedule.assignments=sundaySchedule.assignments.map(assignment=>({...assignment,id:""}));
      }
    }
  }
  // Retira participantes indisponíveis na data específica; a função fica aberta.
  for(const item of result){
    const removed=(item.assignments||[]).filter(assignment=>isMemberUnavailableOnDate(assignment.memberId,item.date,absencePeriods));
    item.openRoles=[...(item.openRoles||[]),...removed.map(assignment=>assignment.role)];
    item.assignments=(item.assignments||[]).filter(assignment=>!isMemberUnavailableOnDate(assignment.memberId,item.date,absencePeriods));
  }
  return result;
}

function validateAutomaticScheduleRules(events,absencePeriods,members){
  if(!Array.isArray(events)||!Array.isArray(absencePeriods)||!Array.isArray(members)){
    return {valid:false,reason:"Não foi possível validar as regras da escala: dados ausentes."};
  }
  const isPairRotationSunday=date=>getPairRotationSundayDate(date)===date;
  const normalizeName=value=>String(value||"").normalize("NFD").replace(/[\u0300-\u036f]/g,"").trim().toLowerCase();
  const jairo=members.find(member=>normalizeName(member.name)==="jairo");
  const tiane=members.find(member=>normalizeName(member.name)==="tiane");
  if(!jairo||!tiane||jairo.deleted_at||tiane.deleted_at)return {valid:false,reason:"Jairo ou Tiane não está disponível no cadastro ativo para validar a regra de escala conjunta."};
  const absenceCheck=validateEventsAgainstAbsence(events,absencePeriods);
  if(!absenceCheck.valid)return absenceCheck;
  const byDate=new Map();
  for(const event of events){
    if(!event||!isValidAbsenceDate(event.date)||!Array.isArray(event.assignments)){
      return {valid:false,reason:"Há uma escala com data ou participações inválidas."};
    }
    if(byDate.has(event.date))return {valid:false,reason:"Há mais de uma escala para a data "+event.date+"."};
    byDate.set(event.date,event);
    const assignedIds=new Set(event.assignments.map(item=>item.memberId));
    const jairoAbsent=isMemberUnavailableOnDate(jairo.id,event.date,absencePeriods);
    const tianeAbsent=isMemberUnavailableOnDate(tiane.id,event.date,absencePeriods);
    if(!jairoAbsent&&jairo.status!=="Ativo"&&assignedIds.has(jairo.id))return {valid:false,reason:"Jairo está inativo e não possui ausência aprovada em "+event.date+"."};
    if(!tianeAbsent&&tiane.status!=="Ativo"&&assignedIds.has(tiane.id))return {valid:false,reason:"Tiane está inativa e não possui ausência aprovada em "+event.date+"."};
    if(jairoAbsent&&assignedIds.has(jairo.id))return {valid:false,reason:"Jairo está em ausência aprovada em "+event.date+" e não pode ser escalado."};
    if(tianeAbsent&&assignedIds.has(tiane.id))return {valid:false,reason:"Tiane está em ausência aprovada em "+event.date+" e não pode ser escalada."};
    if(!jairoAbsent&&!tianeAbsent&&assignedIds.has(jairo.id)!==assignedIds.has(tiane.id)){
      return {valid:false,reason:"Jairo e Tiane devem permanecer juntos na escala de "+event.date+"."};
    }
    const pairAssigned=assignedIds.has(jairo.id)&&assignedIds.has(tiane.id);
    const eventWeekday=new Date(event.date+"T00:00:00Z").getUTCDay();
    const pairedSundayDate=eventWeekday===4
      ?(()=>{const d=new Date(event.date+"T00:00:00Z");d.setUTCDate(d.getUTCDate()-4);return d.toISOString().slice(0,10);})()
      :event.date;
    if(pairAssigned&&!isPairRotationSunday(pairedSundayDate)){
      return {valid:false,reason:"Jairo e Tiane só podem ser escalados juntos no domingo previsto pelo ciclo de três semanas e na quinta-feira correspondente."};
    }
    if(eventWeekday===0&&isPairRotationSunday(event.date)&&jairo.status==="Ativo"&&tiane.status==="Ativo"&&!jairoAbsent&&!tianeAbsent&&!pairAssigned){
      return {valid:false,reason:"Jairo e Tiane devem estar juntos no domingo previsto pelo ciclo de três semanas ("+event.date+")."};
    }
    if(jairoAbsent&&!tianeAbsent&&!assignedIds.has(tiane.id)){
      return {valid:false,reason:"Tiane deve permanecer escalada durante a ausência aprovada de Jairo em "+event.date+"."};
    }
    if(tianeAbsent&&!jairoAbsent&&!assignedIds.has(jairo.id)){
      return {valid:false,reason:"Jairo deve permanecer escalado durante a ausência aprovada de Tiane em "+event.date+"."};
    }
    if(jairoAbsent&&tianeAbsent&&(assignedIds.has(jairo.id)||assignedIds.has(tiane.id))){
      return {valid:false,reason:"Jairo e Tiane estão indisponíveis em "+event.date+"."};
    }
  }
  for(const event of events){
    const date=new Date(event.date+"T00:00:00Z");
    if(date.getUTCDay()!==4)continue;
    date.setUTCDate(date.getUTCDate()-4);
    const sundayDate=date.toISOString().slice(0,10);
    const sunday=byDate.get(sundayDate);
    if(!sunday)continue;
    const pairHasAbsence=[jairo.id,tiane.id].some(memberId=>
      isMemberUnavailableOnDate(memberId,event.date,absencePeriods)||isMemberUnavailableOnDate(memberId,sunday.date,absencePeriods)
    );
    const signature=item=>(item.assignments||[])
      .filter(a=>!isMemberUnavailableOnDate(a.memberId,item.date,absencePeriods))
      .filter(a=>!pairHasAbsence||![jairo.id,tiane.id].includes(a.memberId))
      .map(a=>String(a.memberId)+"|"+String(a.role)).sort();
    if(JSON.stringify(signature(event))!==JSON.stringify(signature(sunday))){
      return {valid:false,reason:"A equipe de quinta-feira deve ser idêntica à equipe de domingo da mesma semana ("+sundayDate+")."};
    }
  }
  return {valid:true,reason:""};
}

function syncPairedThursdayAssignments(events,changedEventIndex){
  if(!Array.isArray(events)||!Number.isInteger(changedEventIndex))return false;
  const changed=events[changedEventIndex];
  if(!changed||!isValidAbsenceDate(changed.date))return false;
  const date=new Date(changed.date+"T00:00:00Z");
  const weekday=date.getUTCDay();
  let sundayDate;
  let thursdayDate;
  if(weekday===0){
    sundayDate=changed.date;
    date.setUTCDate(date.getUTCDate()+4);
    thursdayDate=date.toISOString().slice(0,10);
  }else if(weekday===4){
    thursdayDate=changed.date;
    date.setUTCDate(date.getUTCDate()-4);
    sundayDate=date.toISOString().slice(0,10);
  }else{
    return false;
  }
  const sunday=events.find(item=>item.date===sundayDate);
  const thursday=events.find(item=>item.date===thursdayDate);
  if(!sunday||!thursday)return false;
  thursday.assignments=(sunday.assignments||[]).map(assignment=>({...assignment,id:""}));
  return true;
}

function renderAutomaticPreview(){
  const openVacancies=automaticPreview.reduce((total,item)=>total+(item.openRoles||[]).length,0);
  $("auto-preview-summary").textContent=automaticPreview.length+" escala(s) gerada(s). Confira e, se necessário, altere os integrantes antes de salvar."+(openVacancies?" "+openVacancies+" vaga(s) ficaram abertas por ausência aprovada; escolha substitutos na montagem da equipe após salvar.":"");
  $("auto-preview-list").innerHTML=automaticPreview.map((item,eventIndex)=>`
    <div class="auto-preview-event">
      <strong>${weekdayLabel(item.date)} · ${dateLabel(item.date)} · ${esc(item.time)}</strong>
      <div class="muted">${esc(item.name)}</div>
      ${item.assignments.length?item.assignments.map((a,assignmentIndex)=>{
        const options=getAvailableMembersForDate(db.members,a.role,item.date,approvedAbsencePeriods);
        const isFixedPair=["jairo","tiane"].includes(String(a.memberName||"").normalize("NFD").replace(/[\u0300-\u036f]/g,"").trim().toLowerCase());
        return `<div class="auto-preview-assignment"><span>${esc(a.role)}</span>
          <select data-auto-event="${eventIndex}" data-auto-assignment="${assignmentIndex}" ${options.length===1||isFixedPair?"disabled":""}>
            ${options.map(m=>`<option value="${esc(m.id)}" ${m.id===a.memberId?"selected":""}>${esc(m.name)}</option>`).join("")}
          </select></div>`;
      }).join(""):'<p class="muted">Nenhum integrante ativo disponível para as funções cadastradas.</p>'}
      ${(item.openRoles||[]).map(role=>'<p class="muted"><strong>Vaga aberta:</strong> '+esc(role)+' — integrante em ausência aprovada.</p>').join("")}
    </div>`).join("");
}
$("auto-schedule-form").addEventListener("submit",async event=>{
  event.preventDefault();
  let stage="início do processamento";
  try{
    if(!cloudDirectoryReady){
      stage="reconexão com o banco";
      const button=$("auto-generate");
      if(button){button.disabled=true;button.textContent="Verificando banco...";}
      cloudDirectoryError="";
      try{await loadCloudDirectory();}catch(error){cloudDirectoryError=error.message||String(error);}
      if(button){button.disabled=false;button.textContent="Gerar prévia";}
      if(!cloudDirectoryReady)throw new Error(cloudDirectoryError||"O carregamento do banco não foi concluído.");
    }
    stage="leitura e validação dos dias e datas";
    const weekdays=[...document.querySelectorAll('[name="auto-weekday"]:checked')].map(c=>Number(c.value));
    if(!weekdays.length)throw new Error("Selecione pelo menos um dia da semana.");
    const start=$("auto-start").value,end=$("auto-end").value;
    if(!start||!end||end<start)throw new Error("Confira as datas inicial e final.");
    stage="atualização das ausências aprovadas";
    await loadApprovedAbsencePeriods();
    stage="geração das datas e montagem das equipes";
    if(!Array.isArray(approvedAbsencePeriods))throw new Error("As ausências aprovadas não foram carregadas. Não é seguro gerar a prévia.");
    automaticPreview=generateAutomaticSchedules({
      name:$("auto-name").value.trim(),type:$("auto-type").value,
      time:$("auto-weekday-time").value,
      times:{0:$("auto-sunday-time").value},
      start,end,weekdays,
      location:composeFullLocation($("auto-location").value,$("auto-location-number").value),notes:$("auto-notes").value.trim()
    },approvedAbsencePeriods);
    automaticPreviewOperationId=automaticPreview.length?createWriteOperationId():null;
    stage="renderização da prévia na tela";
    renderAutomaticPreview();
    $("auto-preview-card").hidden=false;
    $("auto-preview-card").scrollIntoView({behavior:"smooth",block:"start"});
  }catch(error){
    console.error("Falha na escala automática. Etapa:",stage,error);
    const detail=error&&error.stack?error.stack:(error&&error.message?error.message:String(error));
    alert("Falha na etapa: "+stage+"\n\n"+detail);
  }finally{
    const button=$("auto-generate");
    if(button){button.disabled=false;button.textContent="Gerar prévia";}
  }
});
$("auto-preview-list").addEventListener("change",event=>{
  const select=event.target.closest("[data-auto-event]");
  if(!select)return;
  const eventIndex=Number(select.dataset.autoEvent);
  const item=automaticPreview[eventIndex];
  const assignment=item?.assignments[Number(select.dataset.autoAssignment)];
  const member=db.members.find(m=>m.id===select.value);
  if(!assignment||!member)return;
  const previous=automaticPreview.map(schedule=>({
    ...schedule,assignments:(schedule.assignments||[]).map(row=>({...row}))
  }));
  assignment.memberId=member.id;
  assignment.memberName=member.name;
  syncPairedThursdayAssignments(automaticPreview,eventIndex);
  const validation=validateAutomaticScheduleRules(automaticPreview,approvedAbsencePeriods,db.members);
  if(!validation.valid){
    automaticPreview=previous;
    renderAutomaticPreview();
    alert(validation.reason);
    return;
  }
  automaticPreviewOperationId=createWriteOperationId();
  renderAutomaticPreview();
});
$("auto-clear-preview").addEventListener("click",()=>{
  automaticPreview=[];
  automaticPreviewOperationId=null;
  $("auto-preview-list").innerHTML="";
  $("auto-preview-summary").textContent="";
  $("auto-save").disabled=false;
  $("auto-save").textContent="Aprovar e salvar";
  $("auto-preview-card").hidden=true;
});

$("auto-save").addEventListener("click",async()=>{
  if(!automaticPreview.length)return;
  const button=$("auto-save");
  if(!cloudDirectoryReady){alert("A conexão com o banco ainda não está pronta.");return;}
  if(!confirm("Aprovar e salvar "+automaticPreview.length+" escala(s) no banco?"))return;
  button.disabled=true;
  const totalAssignments=automaticPreview.reduce((total,item)=>total+item.assignments.length,0);
  button.textContent="Preparando "+automaticPreview.length+" escalas...";
  const client=window.supabaseClient;
  try{
    await loadApprovedAbsencePeriods();
    if(!Array.isArray(approvedAbsencePeriods))throw new Error("As ausências aprovadas não estão disponíveis. O salvamento foi bloqueado.");
    const scheduleValidation=validateAutomaticScheduleRules(automaticPreview,approvedAbsencePeriods,db.members);
    if(!scheduleValidation.valid)throw new Error(scheduleValidation.reason);

    const roleResult=await client.from("roles").select("id,name");
    if(roleResult.error)throw roleResult.error;
    const roleIds=new Map((roleResult.data||[]).map(role=>[role.name,role.id]));
    const membersById=new Map(db.members.map(member=>[member.id,member]));

    const eventPayloads=automaticPreview.map((item,index)=>({
      client_ref:"preview-"+index,
      name:item.name,
      event_type:item.type||"Culto",
      event_date:item.date,
      event_time:item.time||"19:00",
      location:item.location||null,
      notes:item.notes||null,
      assignments:(item.assignments||[]).map(assignment=>{
        const member=membersById.get(assignment.memberId);
        if(!member)throw new Error("Um integrante da prévia não foi encontrado.");
        const roleId=roleIds.get(assignment.role);
        if(!roleId)throw new Error("A função '"+assignment.role+"' não foi encontrada no banco.");
        if(!member.roles.includes(assignment.role)){
          throw new Error(member.name+" não está vinculado à função "+assignment.role+".");
        }
        return {member_id:member.id,role_id:roleId};
      })
    }));

    const dateKeys=new Set(eventPayloads.map(item=>item.event_date));
    if(dateKeys.size!==eventPayloads.length){
      throw new Error("Há mais de uma escala automática para a mesma data. Revise a prévia antes de salvar.");
    }

    if(!automaticPreviewOperationId)automaticPreviewOperationId=createWriteOperationId();
    button.textContent="Salvando "+automaticPreview.length+" escalas e "+totalAssignments+" participações...";
    const {data,error}=await client.rpc("admin_create_schedules_batch",{
      p_operation_id:automaticPreviewOperationId,
      p_events:eventPayloads
    });
    if(error)throw error;
    if(!Array.isArray(data)||data.length!==automaticPreview.length){
      throw new Error("O banco não confirmou todas as escalas do lote.");
    }

    const savedByRef=new Map(data.map(item=>[item.client_ref,item]));
    automaticPreview.forEach((item,index)=>{
      const saved=savedByRef.get("preview-"+index);
      if(!saved||!isCloudUuid(saved.event_id)){
        throw new Error("O banco não retornou o identificador da escala "+item.name+".");
      }
      item.id=saved.event_id;
      const assignmentIds=new Map((saved.assignments||[]).map(assignment=>[
        assignment.member_id+"|"+assignment.role_id,assignment.assignment_id
      ]));
      for(const assignment of (item.assignments||[])){
        const roleId=roleIds.get(assignment.role);
        const assignmentId=assignmentIds.get(assignment.memberId+"|"+roleId);
        if(!isCloudUuid(assignmentId)){
          throw new Error("O banco não confirmou a participação de "+assignment.memberName+" em "+item.name+".");
        }
        assignment.id=assignmentId;
      }
    });

    await loadCloudEvents();
    saveDB();
    automaticPreview=[];
    automaticPreviewOperationId=null;
    $("auto-preview-card").hidden=true;
    $("auto-preview-list").innerHTML="";
    alert("Escalas criadas e equipes salvas com sucesso!");
    navigate("schedules");
  }catch(error){
    console.error("Erro ao salvar escalas automáticas:",error);
    try{
      await loadCloudEvents();
      saveDB();
    }catch(refreshError){
      console.error("Não foi possível atualizar as escalas após a falha:",refreshError);
    }
    alert("Ocorreu um erro ao salvar: "+error.message+". A operação em lote é transacional; confira a lista de escalas antes de tentar novamente.");
  }finally{
    button.disabled=false;
    button.textContent="Aprovar e salvar";
  }
});

// EVENTOS E ESCALAS

function eventCard(e,showMembersToggle=false){
  const assignments=(e.assignments||[]).slice().sort((a,b)=>
    String(a.role||"").localeCompare(String(b.role||"")) ||
    String(a.memberName||"").localeCompare(String(b.memberName||""))
  );
  return `
    <article class="event-card">
      <div class="event-date">${weekdayLabel(e.date).replace(/^./,letter=>letter.toUpperCase())} · ${dateLabel(e.date)} · ${esc(e.time)}</div>
      <h3>${esc(e.name)}</h3>
      <p>${esc(e.type)} ${e.location?" · "+esc(e.location):""}</p>
      <p>${assignments.length} integrante(s) escalado(s)</p>
      ${showMembersToggle?`
        <div class="actions no-print">
          <button class="btn secondary small" type="button" data-action="toggle-event-members" data-id="${esc(e.id)}" aria-expanded="false">Mostrar integrantes</button>
        </div>
        <div class="event-members" data-event-members="${esc(e.id)}" hidden>
          ${assignments.length?assignments.map(a=>`
            <div class="assignment">
              <strong>${esc(a.memberName||"Integrante")}</strong>
              <span class="tag">${esc(a.role||"Função")}</span>
            </div>
          `).join(""):'<p class="muted">Nenhum integrante foi escalado para este evento.</p>'}
        </div>
      `:""}
      <div class="actions no-print">
        <button class="btn small" data-action="assign" data-id="${esc(e.id)}">Montar equipe</button>
        <button class="btn secondary small" data-action="edit-event" data-id="${esc(e.id)}">Editar</button>
        <button class="btn danger small" data-action="delete-event" data-id="${esc(e.id)}">Excluir</button>
      </div>
    </article>
  `;
}

const DEFAULT_REQUIRED_ROLE_NAMES=["Ministro de louvor","Bateria","Guitarra","Teclado","Violão","Baixo"];
let roleIdByName=new Map();
function defaultRequiredRoleIds(){return db.roles.filter(role=>DEFAULT_REQUIRED_ROLE_NAMES.includes(role)).map(name=>roleIdByName.get(name)).filter(Boolean);}
function renderRequiredRoleOptions(selectedIds){
  const target=$("event-required-roles");
  if(!target)return;
  target.innerHTML=db.roles.map(role=>{
    const id=roleIdByName.get(role);
    return '<label><input type="checkbox" name="event-required-role" value="'+esc(id||"")+'"'+(id&&selectedIds.includes(id)?" checked":"")+(id?"":" disabled")+"> "+esc(role)+"</label>";
  }).join("");
}

function openEvent(id=null){
  $("event-form").reset();
  $("event-id").value=id||"";
  $("event-dialog-title").textContent=id?"Editar evento":"Nova escala";
  const existing=id?db.events.find(item=>item.id===id):null;
  renderRequiredRoleOptions(existing&&Array.isArray(existing.requiredRoleIds)?existing.requiredRoleIds:defaultRequiredRoleIds());

  if(id){
    const e=db.events.find(x=>x.id===id);
    if(!e)return;

    $("event-name").value=e.name;
    $("event-type").value=e.type;
    $("event-date").value=e.date;
    $("event-time").value=e.time;
    $("event-location").value=e.location||"";
    $("event-location-number").value="";
    $("event-notes").value=e.notes||"";
  }else{
    $("event-date").value=today();
    $("event-time").value="19:00";
    $("event-location-number").value="";
  }

  showDialog("event-dialog");
}

$("event-form").addEventListener("submit",async event=>{
  event.preventDefault();
  const id=$("event-id").value;
  const existingIndex=db.events.findIndex(e=>e.id===id);
  const old=existingIndex>=0?db.events[existingIndex]:null;
  const item={
    id:id||"",
    name:$("event-name").value.trim(),
    type:$("event-type").value,
    date:$("event-date").value,
    time:$("event-time").value,
    location:composeFullLocation($("event-location").value,$("event-location-number").value),
    notes:$("event-notes").value.trim(),
    requiredRoleIds:[...document.querySelectorAll('[name="event-required-role"]:checked')].map(input=>input.value).filter(Boolean),
    assignments:old?old.assignments:[]
  };
  if(!item.name)return;
  const button=$("event-form").querySelector('button[type="submit"],button:not([type])');
  if(button)button.disabled=true;
  try{
    if(!cloudDirectoryReady) throw new Error(cloudDirectoryError||"A conexão com o banco ainda não está pronta.");
    item.id=await saveEventToCloud(item);
    if(existingIndex>=0)db.events[existingIndex]=item;
    else db.events.push(item);
    closeDialogs();
    saveDB();
    if(existingIndex<0)openAssignments(item.id);
  }catch(error){
    console.error("Erro ao salvar escala:",error);
    alert("Não foi possível salvar a escala no banco: "+error.message);
  }finally{
    if(button)button.disabled=false;
  }
});

function renderSchedules(){
  const month=$("schedule-month").value;
  const type=$("schedule-type").value;
  const events=sortedEvents().filter(e=>e.date>=today()&&(!month||e.date.startsWith(month))&&(!type||e.type===type));
  $("schedules-list").innerHTML=events.length?events.map(event=>eventCard(event,true)).join(""):'<article class="card empty">Nenhuma escala encontrada.</article>';
}

function renderHistory(){
  const month=$("history-month").value;
  const events=sortedEvents().filter(e=>e.date<today()&&(!month||e.date.startsWith(month))).reverse();
  $("history-summary").textContent=events.length+" escala(s) encontrada(s). As escalas permanecem salvas no banco de dados.";
  $("history-list").innerHTML=events.length?events.map(e=>{
    const assignments=(e.assignments||[]).slice().sort((a,b)=>String(a.role||"").localeCompare(String(b.role||""))||String(a.memberName||"").localeCompare(String(b.memberName||"")));
    let rows=assignments.map(a=>'<div class="assignment"><strong>'+esc(a.memberName||"Integrante")+'</strong><span class="tag">'+esc(a.role||"Função")+'</span></div>').join("");
    if(!rows)rows='<p class="muted">Nenhum integrante registrado nesta escala.</p>';
    return '<article class="event-card history-event"><div class="event-date">'+weekdayLabel(e.date).replace(/^./,letter=>letter.toUpperCase())+' · '+dateLabel(e.date)+' · '+esc(e.time)+'</div><h3>'+esc(e.name)+'</h3><p>'+esc(e.type||"")+(e.location?' · '+esc(e.location):'')+'</p>'+(e.notes?'<p>'+esc(e.notes)+'</p>':'')+'<p>'+assignments.length+' integrante(s) escalado(s)</p><div class="history-assignments">'+rows+'</div></article>';
  }).join(""):'<article class="card empty">Nenhuma escala anterior encontrada para este filtro.</article>';
  loadAbsenceArchiveHistory(month);
}

async function loadAbsenceArchiveHistory(month){
  const target=$("history-list");
  if(!target||currentUserRole!=="admin")return;
  const pageSize=1000,periodRows=[],eventRows=[];
  try{
    for(let offset=0;;offset+=pageSize){
      let query=window.supabaseClient.from("absence_period_assignment_archive")
        .select("id,event_id,event_name,event_type,event_date,event_time,event_location,member_name,role_name,archived_at");
      if(month){
        const [year,monthNumber]=month.split("-").map(Number);
        const start=month+"-01";
        const next=new Date(Date.UTC(year,monthNumber,1)).toISOString().slice(0,10);
        query=query.gte("event_date",start).lt("event_date",next);
      }
      const {data,error}=await query.order("event_date",{ascending:false}).order("event_name").range(offset,offset+pageSize-1);
      if(error)throw error;
      if(!Array.isArray(data))throw new Error("O banco não retornou o arquivo de ausências prolongadas em formato válido.");
      periodRows.push(...data);
      if(data.length<pageSize)break;
    }
    for(let offset=0;;offset+=pageSize){
      let query=window.supabaseClient.from("absence_event_assignment_archive")
        .select("id,event_id,event_name,event_type,event_date,event_time,event_location,member_name,role_name,archived_at");
      if(month){
        const [year,monthNumber]=month.split("-").map(Number);
        const start=month+"-01";
        const next=new Date(Date.UTC(year,monthNumber,1)).toISOString().slice(0,10);
        query=query.gte("event_date",start).lt("event_date",next);
      }
      const {data,error}=await query.order("event_date",{ascending:false}).order("event_name").range(offset,offset+pageSize-1);
      if(error)throw error;
      if(!Array.isArray(data))throw new Error("O banco não retornou o arquivo de ausências pontuais em formato válido.");
      eventRows.push(...data);
      if(data.length<pageSize)break;
    }
    if($("history-month").value!==month)return;
    const renderArchiveRow=(row,label)=>
      '<article class="event-card history-event"><div class="event-date">'+weekdayLabel(row.event_date)+' · '+dateLabel(row.event_date)+' · '+esc(row.event_time||"")+'</div>'+
      '<h3>'+esc(row.event_name)+'</h3><p>'+esc(row.event_type||"")+(row.event_location?' · '+esc(row.event_location):'')+'</p>'+
      '<div class="history-assignments"><div class="assignment"><strong>'+esc(row.member_name)+'</strong><span class="tag">'+esc(row.role_name)+'</span></div></div>'+
      '<p><span class="tag red">'+label+'</span></p></article>';
    const markup=[
      ...periodRows.map(row=>renderArchiveRow(row,"Vaga liberada por ausência prolongada")),
      ...eventRows.map(row=>renderArchiveRow(row,"Vaga liberada por ausência pontual"))
    ];
    if(markup.length)target.insertAdjacentHTML("beforeend",markup.join(""));
    const activeEvents=sortedEvents().filter(e=>e.date<today()&&(!month||e.date.startsWith(month))).length;
    $("history-summary").textContent=activeEvents+" escala(s) cadastrada(s) e "+(periodRows.length+eventRows.length)+" participação(ões) preservada(s) por ausência aprovada.";
  }catch(error){
    console.error("Falha ao carregar arquivos de ausência no histórico:",error);
    if($("history-month").value===month)target.insertAdjacentHTML("beforeend",'<p class="muted">Não foi possível carregar as participações arquivadas: '+esc(error.message)+'</p>');
  }
}
async function deleteEvent(id){
  if(!confirm("Excluir esta escala e todas as designações?"))return;
  try{
    if(!isCloudUuid(id)) throw new Error("A escala ainda não possui identificador válido no banco.");
    await deleteEventFromCloud(id);
    db.events=db.events.filter(e=>e.id!==id);
    saveDB();
  }catch(error){
    console.error("Erro ao excluir escala:",error);
    alert("Não foi possível excluir a escala do banco: "+error.message);
  }
}

async function deleteEventsInBulk(events,label){
  if(!events.length){alert("Não há escalas para excluir nesta opção.");return;}
  const description=events.length===1?"1 escala":" "+events.length+" escalas";
  if(!confirm("Confirma excluir "+description+" ("+label+") e todas as participações vinculadas? Esta ação não pode ser desfeita."))return;
  const buttonIds=["delete-dashboard-all"];
  buttonIds.forEach(id=>{if($(id))$(id).disabled=true;});
  const deleted=[];
  const blocked=[];
  const failed=[];
  try{
    for(const item of events){
      try{
        if(!isCloudUuid(item.id)) throw new Error("Identificador inválido no banco.");
        await deleteEventFromCloud(item.id);
        deleted.push(item.id);
      }catch(error){
        const message=error.message||String(error);
        if(message.includes("solicitação(ões) de ausência/troca vinculada(s)")){
          blocked.push({name:item.name,date:dateLabel(item.date),message});
        }else{
          failed.push({name:item.name,date:dateLabel(item.date),message});
        }
      }
    }

    if(deleted.length){
      db.events=db.events.filter(item=>!deleted.includes(item.id));
      saveDB();
    }

    let report="Exclusão concluída: "+deleted.length+" de "+events.length+" escala(s) excluída(s).";
    if(blocked.length){
      report+="\n\nPreservadas por terem solicitações vinculadas ("+blocked.length+"):\n"+
        blocked.map(item=>"• "+item.name+" — "+item.date).join("\n");
    }
    if(failed.length){
      report+="\n\nFalhas que precisam de verificação ("+failed.length+"):\n"+
        failed.map(item=>"• "+item.name+" — "+item.date+": "+item.message).join("\n");
    }
    alert(report);
  }finally{
    buttonIds.forEach(id=>{if($(id))$(id).disabled=false;});
  }
}


// MONTAGEM DA EQUIPE

async function openAssignments(id){
  currentEventId=id;

  const event=db.events.find(e=>e.id===id);
  if(!event)return;
  try{
    await loadApprovedAbsencePeriods();
  }catch(error){
    approvedAbsencePeriods=null;
    alert("Não foi possível atualizar as ausências aprovadas. A montagem da equipe foi bloqueada: "+error.message);
    return;
  }

  $("assign-event-info").innerHTML=
    `<strong>${esc(event.name)}</strong><br>${dateLabel(event.date)} às ${esc(event.time)}`;

  $("assign-role").innerHTML=db.roles.map(r=>
    `<option value="${esc(r)}">${esc(r)}</option>`
  ).join("");

  $("assign-role").onchange=populateAssignmentMembers;

  populateAssignmentMembers();
  renderAssignments();

  showDialog("assign-dialog");
}

// AUSÊNCIA PROLONGADA — helpers puros preparados para integração futura.
// Não consultam o banco, não alteram dados e ainda não estão conectados à interface.
function isValidAbsenceDate(value){
  if(typeof value!=="string"||!/^\d{4}-\d{2}-\d{2}$/.test(value))return false;
  const [year,month,day]=value.split("-").map(Number);
  const date=new Date(Date.UTC(year,month-1,day));
  return date.getUTCFullYear()===year&&date.getUTCMonth()===month-1&&date.getUTCDate()===day;
}

function isMemberUnavailableOnDate(memberId,eventDate,absencePeriods,eventId=null){
  if(!Array.isArray(absencePeriods)){
    throw new Error("A lista de ausências aprovadas não foi carregada.");
  }
  if(!memberId||!isValidAbsenceDate(eventDate))return false;
  return absencePeriods.some(period=>
    period&&period.status==="approved"&&period.member_id===memberId&&
    isValidAbsenceDate(period.start_date)&&isValidAbsenceDate(period.end_date)&&
    period.start_date<=period.end_date&&eventDate>=period.start_date&&eventDate<=period.end_date&&
    (!period.event_id||period.event_id===eventId)
  );
}

function getAvailableMembersForDate(members,role,eventDate,absencePeriods,eventId=null){
  if(!Array.isArray(absencePeriods)){
    throw new Error("A lista de ausências aprovadas não foi carregada.");
  }
  if(!Array.isArray(members))return [];
  return members.filter(member=>
    member&&!member.deleted_at&&member.status==="Ativo"&&Array.isArray(member.roles)&&member.roles.includes(role)&&
    !isMemberUnavailableOnDate(member.id,eventDate,absencePeriods,eventId)
  );
}

function validateAssignmentsAgainstAbsence(assignments,absencePeriods){
  if(!Array.isArray(assignments)||!Array.isArray(absencePeriods)){
    return {valid:false,reason:"Não foi possível validar a disponibilidade: dados de ausências ou atribuições ausentes."};
  }
  for(const assignment of assignments){
    if(!assignment||!assignment.memberId||!isValidAbsenceDate(assignment.date)){
      return {valid:false,reason:"Há uma atribuição com integrante ou data inválida."};
    }
    if(isMemberUnavailableOnDate(assignment.memberId,assignment.date,absencePeriods,assignment.eventId||null)){
      return {valid:false,reason:"Integrante indisponível por ausência aprovada em "+assignment.date+".",assignment};
    }
  }
  return {valid:true,reason:""};
}

function validateEventsAgainstAbsence(events,absencePeriods){
  if(!Array.isArray(events)||!Array.isArray(absencePeriods)){
    return {valid:false,reason:"Não foi possível validar: eventos ou ausências não foram carregados."};
  }
  const assignments=[];
  for(const event of events){
    if(!event||!isValidAbsenceDate(event.date)||!Array.isArray(event.assignments)){
      return {valid:false,reason:"Há uma escala com data ou lista de participações inválida."};
    }
    for(const assignment of event.assignments){
      if(!assignment||!assignment.memberId){
        return {valid:false,reason:"Há uma participação sem integrante identificado."};
      }
      assignments.push({memberId:assignment.memberId,date:event.date,eventId:event.id||null});
    }
  }
  return validateAssignmentsAgainstAbsence(assignments,absencePeriods);
}

function populateAssignmentMembers(){
  const role=$("assign-role").value;
  const item=db.events.find(event=>event.id===currentEventId);
  if(!item||!Array.isArray(approvedAbsencePeriods)){
    $("assign-member").innerHTML='<option value="">Disponibilidade não carregada</option>';
    return;
  }
  const members=getAvailableMembersForDate(db.members,role,item.date,approvedAbsencePeriods,item.id);

  $("assign-member").innerHTML=members.length
    ?members.map(m=>`<option value="${esc(m.id)}">${esc(m.name)}</option>`).join("")
    :'<option value="">Nenhum integrante disponível</option>';
}

$("assign-form").addEventListener("submit",async event=>{
  event.preventDefault();
  const item=db.events.find(e=>e.id===currentEventId);
  const member=db.members.find(m=>m.id===$("assign-member").value);
  const role=$("assign-role").value;
  if(!item||!member){alert("Cadastre um integrante ativo com esta função.");return;}
  try{
    await loadApprovedAbsencePeriods();
  }catch(error){
    approvedAbsencePeriods=null;
    alert("Não foi possível confirmar as ausências aprovadas. A designação foi bloqueada.");
    populateAssignmentMembers();
    return;
  }
  if(!Array.isArray(approvedAbsencePeriods)||isMemberUnavailableOnDate(member.id,item.date,approvedAbsencePeriods,item.id)){
    alert("Não é possível escalar este integrante: a disponibilidade por ausência aprovada não foi confirmada para a data.");
    populateAssignmentMembers();
    return;
  }
  if(item.assignments.some(a=>a.memberId===member.id&&a.role===role)){
    alert("Este integrante já está escalado nesta função.");return;
  }
  const conflict=db.events.find(e=>e.id!==item.id&&e.date===item.date&&e.time===item.time&&e.assignments.some(a=>a.memberId===member.id));
  if(conflict&&!confirm(member.name+" já está escalado em "+conflict.name+" no mesmo horário. Deseja continuar?"))return;
  try{
    if(!cloudDirectoryReady||!isCloudUuid(item.id)) throw new Error("A conexão com o banco ainda não está pronta.");
    await saveAssignmentToCloud(item,member,role);
    await loadCloudEvents();
    saveDB();
    renderAssignments();
    populateAssignmentMembers();
  }catch(error){
    console.error("Erro ao salvar designação:",error);
    alert("Não foi possível salvar a designação no banco: "+error.message);
  }
});

async function completeAssignmentSetup(){
  const button=$("assign-finish");
  if(!currentEventId||!cloudDirectoryReady){
    alert("Não foi possível confirmar a equipe. Atualize a página e tente novamente.");
    return;
  }
  if(button)button.disabled=true;
  try{
    const {data,error}=await window.supabaseClient.rpc("admin_validate_event_pair_rotation",{
      p_event_id:currentEventId
    });
    if(error)throw error;
    if(data!==true)throw new Error("O banco não confirmou a conclusão da equipe.");
    $("assign-dialog").close();
    currentEventId=null;
    alert("Montagem da equipe concluída e regra do rodízio conferida.");
  }catch(error){
    console.error("Não foi possível concluir a montagem da equipe:",error);
    alert("A equipe ainda não pode ser concluída: "+error.message);
  }finally{
    if(button)button.disabled=false;
  }
}

$("assign-finish").addEventListener("click",completeAssignmentSetup);

function renderAssignments(){
  const item=db.events.find(e=>e.id===currentEventId);
  if(!item)return;

  $("assign-list").innerHTML=item.assignments.length
    ?item.assignments.map(a=>`
      <div class="assignment">
        <div><strong>${esc(a.role)}</strong><br>${esc(a.memberName)}</div>
        <button class="btn danger small" data-action="remove-assignment" data-id="${esc(a.id)}">Remover</button>
      </div>
    `).join("")
    :'<div class="empty">Nenhum integrante escalado.</div>';
}

async function removeAssignment(id){
  const item=db.events.find(e=>e.id===currentEventId);
  if(!item)return;
  const target=item.assignments.find(assignment=>assignment.id===id);
  const targetName=String(target?.memberName||"").trim().toLocaleLowerCase("pt-BR");
  if(targetName==="jairo"||targetName==="tiane"){
    const partnerName=targetName==="jairo"?"tiane":"jairo";
    const partnerIsAssigned=item.assignments.some(assignment=>
      String(assignment.memberName||"").trim().toLocaleLowerCase("pt-BR")===partnerName
    );
    if(partnerIsAssigned&&!confirm("Jairo e Tiane devem permanecer juntos. Remover um deles também removerá o outro desta escala. Deseja continuar?"))return;
  }
  try{
    await deleteAssignmentFromCloud(id);
    await loadCloudEvents();
    saveDB();
    renderAssignments();
    populateAssignmentMembers();
  }catch(error){
    console.error("Erro ao remover designação:",error);
    alert("Não foi possível remover a designação do banco: "+error.message);
  }
}

// FUNÇÕES E INSTRUMENTOS

function renderRoles(){
  $("roles-list").innerHTML=db.roles.map((r,i)=>`
    <div class="assignment">
      <span>${esc(r)}</span>
      <button class="btn danger small" data-action="delete-role" data-id="${i}">Excluir</button>
    </div>
  `).join("");
}

async function addRole(){
  const role=prompt("Nome da nova função ou instrumento:");
  if(!role||!role.trim())return;

  const name=role.trim();

  if(db.roles.some(r=>r.toLowerCase()===name.toLowerCase())){
    alert("Esta função já existe.");
    return;
  }

  if(!cloudDirectoryReady){
    alert("A conexão com o banco ainda não está pronta. Atualize a página e tente novamente.");
    return;
  }

  const {error}=await window.supabaseClient.from("roles").insert({name});
  if(error){
    console.error("Erro ao cadastrar função:",error);
    alert("Não foi possível cadastrar a função no banco: "+error.message);
    return;
  }

  await loadCloudDirectory();
  renderAll();
  alert("Função cadastrada com sucesso!");
}

async function removeRole(index){
  const role=db.roles[index];
  if(!role)return;
  if(!confirm("Remover a função "+role+"?"))return;

  if(!cloudDirectoryReady){
    alert("A conexão com o banco ainda não está pronta. Atualize a página e tente novamente.");
    return;
  }

  const client=window.supabaseClient;
  const {data:roleRow,error:findError}=await client
    .from("roles").select("id").eq("name",role).maybeSingle();
  if(findError||!roleRow){
    alert("Não foi possível localizar esta função no banco.");
    return;
  }

  const [memberLinks,assignments]=await Promise.all([
    client.from("member_roles").select("member_id",{count:"exact",head:true}).eq("role_id",roleRow.id),
    client.from("assignments").select("id",{count:"exact",head:true}).eq("role_id",roleRow.id)
  ]);

  if(memberLinks.error||assignments.error){
    const error=memberLinks.error||assignments.error;
    alert("Não foi possível verificar o uso desta função: "+error.message);
    return;
  }

  if((memberLinks.count||0)>0||(assignments.count||0)>0){
    alert("Esta função está vinculada a integrantes ou escalas. Remova esses vínculos antes de excluir a função.");
    return;
  }

  const {error:deleteError}=await client.from("roles").delete().eq("id",roleRow.id);
  if(deleteError){
    alert("Não foi possível excluir a função no banco: "+deleteError.message);
    return;
  }

  await loadCloudDirectory();
  renderAll();
  alert("Função excluída com sucesso!");
}

// BACKUP INTEGRAL
// A pré-validação local não envia o arquivo nem chama a RPC de restauração.
// O processamento termina após conferir estrutura e checksum.

const FULL_BACKUP_TABLES = [
  "absence_event_assignment_archive",
  "absence_period_assignment_archive",
  "absence_period_requests",
  "absence_swap_requests",
  "assignment_write_operations",
  "assignments",
  "events",
  "member_roles",
  "members",
  "roles",
  "user_profiles"
];

function validateFullBackupPayload(payload){
  if(!payload || typeof payload!=="object" || Array.isArray(payload)){
    throw new Error("O arquivo de backup é inválido.");
  }
  const expectedFields=["authentication","counts","format","generated_at","schema_version","tables"];
  if(JSON.stringify(Object.keys(payload).sort())!==JSON.stringify(expectedFields)){
    throw new Error("O envelope do backup contém campos ausentes ou inesperados.");
  }
  if(payload.format!=="escala-louvor-full-backup" || payload.schema_version!==1){
    throw new Error("Formato ou versão do backup não reconhecidos.");
  }
  if(typeof payload.generated_at!=="string" || Number.isNaN(Date.parse(payload.generated_at))){
    throw new Error("A data de geração do backup é inválida.");
  }
  if(!payload.tables || typeof payload.tables!=="object" || Array.isArray(payload.tables)){
    throw new Error("O backup não contém a estrutura de tabelas.");
  }
  if(!payload.counts || typeof payload.counts!=="object" || Array.isArray(payload.counts)){
    throw new Error("O backup não contém as contagens das tabelas.");
  }
  const expectedTables=[...FULL_BACKUP_TABLES].sort();
  const actualTables=Object.keys(payload.tables).sort();
  const actualCounts=Object.keys(payload.counts).sort();
  if(JSON.stringify(actualTables)!==JSON.stringify(expectedTables) ||
     JSON.stringify(actualCounts)!==JSON.stringify(expectedTables)){
    throw new Error("O backup não contém exatamente as 11 tabelas e contagens esperadas.");
  }
  for(const table of FULL_BACKUP_TABLES){
    const rows=payload.tables[table];
    if(!Array.isArray(rows) || rows.some(row=>!row || typeof row!=="object" || Array.isArray(row))){
      throw new Error("A tabela "+table+" não foi exportada corretamente.");
    }
    if(!Number.isSafeInteger(payload.counts[table]) ||
       payload.counts[table]<0 || payload.counts[table]!==rows.length){
      throw new Error("A contagem de registros da tabela "+table+" não confere.");
    }
  }
  if(!payload.authentication || typeof payload.authentication!=="object" ||
     Array.isArray(payload.authentication) || payload.authentication.included!==false){
    throw new Error("O backup não pode incluir credenciais de autenticação.");
  }
  return true;
}

async function calculateFullBackupChecksum(payload, subtle=window.crypto?.subtle){
  if(!subtle||typeof TextEncoder==="undefined"){
    throw new Error("Este navegador não oferece o recurso necessário para conferir a integridade do arquivo.");
  }
  const digest=await subtle.digest(
    "SHA-256",
    new TextEncoder().encode(JSON.stringify(payload))
  );
  return Array.from(new Uint8Array(digest))
    .map(byte=>byte.toString(16).padStart(2,"0")).join("");
}

async function verifyFullBackupChecksum(backup, subtle=window.crypto?.subtle){
  if(!backup||typeof backup!=="object"||backup.integrity?.algorithm!=="SHA-256"||
     typeof backup.integrity.checksum!=="string"){
    throw new Error("O arquivo não contém um checksum SHA-256 válido.");
  }
  const {integrity,...payload}=backup;
  const actual=await calculateFullBackupChecksum(payload,subtle);
  if(actual!==integrity.checksum){
    throw new Error("A verificação de integridade do backup falhou.");
  }
  return true;
}

// Prepara os argumentos da RPC de restauração, mas não executa a gravação.
// A interface permanece bloqueada até autorização específica para ativar a restauração.
async function prepareFullBackupRestoreRequest(backup, subtle=window.crypto?.subtle){
  if(!backup || typeof backup!=="object" || Array.isArray(backup)){
    throw new Error("O arquivo de backup é inválido.");
  }
  const {integrity,...payload}=backup;
  if(!integrity || typeof integrity!=="object" || Array.isArray(integrity) ||
     JSON.stringify(Object.keys(integrity).sort())!==JSON.stringify(["algorithm","checksum"]) ||
     integrity.algorithm!=="SHA-256" || typeof integrity.checksum!=="string" ||
     !/^[a-f0-9]{64}$/.test(integrity.checksum)){
    throw new Error("O arquivo não contém um checksum SHA-256 válido.");
  }
  validateFullBackupPayload(payload);
  await verifyFullBackupChecksum(backup,subtle);
  return {
    p_payload_text:JSON.stringify(payload),
    p_checksum:integrity.checksum
  };
}

async function exportBackup(){
  if(!window.supabaseClient||currentUserRole!=="admin"){
    alert("Entre como administrador para gerar o backup completo.");
    return;
  }
  const button=$("export-backup");
  const originalLabel=button?.textContent||"Exportar backup completo";
  if(button){button.disabled=true;button.textContent="Preparando backup...";}
  try{
    const {data,error}=await window.supabaseClient.rpc("admin_export_full_backup");
    if(error)throw error;
    const payload=Array.isArray(data)?data[0]:data;
    validateFullBackupPayload(payload);

    const checksum=await calculateFullBackupChecksum(payload);
    const backup={
      ...payload,
      integrity:{algorithm:"SHA-256",checksum}
    };
    const blob=new Blob(
      [JSON.stringify(backup,null,2)],
      {type:"application/json"}
    );
    const url=URL.createObjectURL(blob);
    const link=document.createElement("a");
    link.href=url;
    const date=new Date().toISOString().slice(0,10);
    link.download="backup-escala-louvor-completo-"+date+".json";
    link.click();
    setTimeout(()=>URL.revokeObjectURL(url),1000);
    alert("Backup completo exportado com sucesso. Foram incluídas as 11 tabelas, com contagens conferidas e checksum SHA-256. Guarde o arquivo em local seguro.");
  }catch(error){
    console.error("Falha ao gerar backup completo:",error);
    alert("Não foi possível gerar o backup completo: "+(error.message||String(error)));
  }finally{
    if(button){button.disabled=false;button.textContent=originalLabel;}
  }
}


async function exportOperationalBackup(){
  if(!window.supabaseClient||currentUserRole!=="admin"){
    alert("Entre como administrador para gerar a exportação operacional.");
    return;
  }
  try{
    await loadCloudDirectory({allowLegacySync:false});
    if(!cloudDirectoryReady)throw new Error(cloudDirectoryError||"Não foi possível atualizar os dados do banco.");
    const blob=new Blob([JSON.stringify({
      format:"escala-louvor-operational-backup",
      schema_version:1,
      generated_at:new Date().toISOString(),
      warning:"Exportação parcial: não inclui solicitações, arquivos históricos, perfis nem registros técnicos.",
      data:db
    },null,2)],{type:"application/json"});
    const url=URL.createObjectURL(blob);
    const link=document.createElement("a");
    link.href=url;
    link.download="backup-escala-louvor-operacional-parcial.json";
    link.click();
    setTimeout(()=>URL.revokeObjectURL(url),1000);
    alert("Exportação operacional parcial concluída. Atenção: este arquivo não substitui o backup completo.");
  }catch(error){
    console.error("Falha ao gerar exportação operacional:",error);
    alert("Não foi possível gerar a exportação operacional: "+(error.message||String(error)));
  }
}

async function importBackup(file){
  if(!file)return;
  const status=$("restore-preflight-status");
  const validateButton=$("select-restore-backup");
  const restoreButton=$("import-button");
  pendingFullBackupRestoreRequest=null;
  if(restoreButton){
    restoreButton.disabled=true;
    restoreButton.textContent="Restaurar backup (aguardando validação)";
  }
  if(status){
    status.hidden=false;
    status.className="notice";
    status.textContent="Conferindo o arquivo localmente... Nenhum dado está sendo enviado ao banco.";
  }
  if(validateButton)validateButton.disabled=true;
  try{
    if(currentUserRole!=="admin")throw new Error("Entre como administrador para validar um backup.");
    if(file.size<=0)throw new Error("O arquivo está vazio.");
    const raw=await file.text();
    let backup;
    try{backup=JSON.parse(raw);}catch{
      throw new Error("O arquivo não contém um JSON válido.");
    }
    const request=await prepareFullBackupRestoreRequest(backup);
    const payload=JSON.parse(request.p_payload_text);
    const total=FULL_BACKUP_TABLES.reduce((sum,name)=>sum+payload.counts[name],0);
    const date=new Date(payload.generated_at).toLocaleString("pt-BR");
    const lines=FULL_BACKUP_TABLES.map(name=>
      name+": "+payload.counts[name].toLocaleString("pt-BR")
    ).join(" · ");
    pendingFullBackupRestoreRequest=request;
    if(restoreButton){
      restoreButton.disabled=false;
      restoreButton.textContent="Executar restauração real";
      restoreButton.title="Executa a mesclagem no Supabase real após confirmação.";
    }
    if(status){
      status.className="notice";
      status.textContent="Arquivo íntegro e estrutura conferida localmente. Gerado em "+date+". Total: "+total.toLocaleString("pt-BR")+" registros. "+lines+". A restauração está pronta, mas ainda não foi executada. O botão seguinte fará uma gravação real no Supabase e pedirá confirmação.";
    }
  }catch(error){
    console.error("Falha na validação local do backup:",error);
    if(status){
      status.className="notice";
      status.textContent="Não foi possível validar o arquivo: "+(error.message||String(error))+". Nenhum dado foi alterado; nenhum envio foi feito.";
    }
  }finally{
    $("import-file").value="";
    if(validateButton)validateButton.disabled=false;
  }
}

async function executeFullBackupRestore(){
  const button=$("import-button");
  const status=$("restore-preflight-status");
  if(currentUserRole!=="admin" || !window.supabaseClient?.auth || !pendingFullBackupRestoreRequest){
    if(status){
      status.hidden=false;
      status.className="notice";
      status.textContent="A restauração não está disponível. Entre como administrador e valide novamente o arquivo.";
    }
    return;
  }
  const request=pendingFullBackupRestoreRequest;
  const payload=JSON.parse(request.p_payload_text);
  const total=FULL_BACKUP_TABLES.reduce((sum,name)=>sum+payload.counts[name],0);
  const confirmed=window.confirm(
    "ATENÇÃO: esta ação executará uma RESTAURAÇÃO REAL no Supabase compartilhado.\n\n"+
    "Backup de "+new Date(payload.generated_at).toLocaleString("pt-BR")+
    ", com "+total.toLocaleString("pt-BR")+" registros em 11 tabelas.\n\n"+
    "A operação somente insere registros ausentes. Registros existentes serão preservados. "+
    "Qualquer conflito interrompe toda a transação.\n\n"+
    "Confirma executar agora?"
  );
  if(!confirmed)return;
  button.disabled=true;
  button.textContent="Executando restauração...";
  if(status){
    status.hidden=false;
    status.className="notice";
    status.textContent="Enviando o backup à RPC autenticada. A operação é real e está em andamento; não feche esta página.";
  }
  try{
    const {data:sessionData,error:sessionError}=await window.supabaseClient.auth.getSession();
    if(sessionError)throw sessionError;
    if(!sessionData?.session?.user)throw new Error("A sessão de administrador expirou. Entre novamente e valide o arquivo.");
    const {data,error}=await window.supabaseClient.rpc("admin_restore_full_backup",{
      p_payload_text:request.p_payload_text,
      p_checksum:request.p_checksum
    });
    if(error)throw error;
    const result=Array.isArray(data)?data[0]:data;
    if(!result || result.success!==true || !Number.isInteger(result.inserted_records)){
      throw new Error("O servidor não retornou uma confirmação válida da restauração.");
    }
    pendingFullBackupRestoreRequest=null;
    button.disabled=true;
    button.textContent="Restauração concluída";
    if(status){
      status.className="notice";
      status.textContent="Restauração concluída pelo Supabase. Registros inseridos: "+result.inserted_records.toLocaleString("pt-BR")+". Registros existentes preservados. Nenhuma substituição ou exclusão foi solicitada. Confira as contagens e os dados antes de encerrar.";
    }
  }catch(error){
    console.error("Falha ou resultado não confirmado na restauração integral:",error);
    pendingFullBackupRestoreRequest=null;
    button.disabled=true;
    button.textContent="Restauração não confirmada";
    if(status){
      status.className="notice";
      status.textContent="Não foi possível confirmar a conclusão da restauração: "+(error.message||String(error))+". Por segurança, o botão foi bloqueado e não deve ser usado novamente até verificarmos o estado do banco. Se a conexão caiu durante a chamada, o resultado pode precisar ser conferido.";
    }
  }
}

function clearData(){
  alert("A limpeza geral de dados está desabilitada no banco compartilhado para proteger as escalas e os integrantes. Nenhum dado foi alterado. Exclusões administrativas devem ser feitas pelas funções específicas do sistema.");
}

// AÇÕES DA INTERFACE

document.addEventListener("click",event=>{
  const button=event.target.closest("[data-action]");
  if(!button)return;

  const id=button.dataset.id;
  const action=button.dataset.action;

  switch(action){
    case "open-admin-requests":navigate("requests");break;
    case "new-absence":createMemberRequest(id,"absence");break;
    case "new-swap":createMemberRequest(id,"swap");break;
    case "approve-request":reviewMemberRequest(id,"approved");break;
    case "reject-request":reviewMemberRequest(id,"rejected");break;
    case "approve-absence-period":reviewAbsencePeriodRequest(id,"approved");break;
    case "reject-absence-period":reviewAbsencePeriodRequest(id,"rejected");break;
    case "cancel-absence-period":cancelApprovedAbsencePeriodRequest(id);break;
    case "cancel-approved-event-absence":cancelApprovedEventAbsenceRequest(id);break;
    case "open-member-requests":navigate("member-requests");break;
    case "open-member-schedule":navigate("my-schedule");break;
    case "accept-swap":respondToSwapRequest(id,"accepted");break;
    case "decline-swap":respondToSwapRequest(id,"declined");break;
    case "delete-request":loadMemberRequests().then(requests=>{const request=requests.find(item=>item.id===id);if(request)softDeleteRequest(request,button.dataset.role);});break;
    case "admin-cancel-request":softDeleteRequest({id},"admin-cancel");break;
    case "toggle-event-members":{
      const card=button.closest(".event-card");
      const panel=card?.querySelector("[data-event-members]");
      if(!panel)break;
      const isExpanded=!panel.hidden;
      panel.hidden=isExpanded;
      button.textContent=isExpanded?"Mostrar integrantes":"Ocultar integrantes";
      button.setAttribute("aria-expanded",String(!isExpanded));
      break;
    }
    case "edit-member":openMember(id);break;
    case "delete-member":deleteMember(id);break;
    case "assign":openAssignments(id);break;
    case "edit-event":openEvent(id);break;
    case "delete-event":deleteEvent(id);break;
    case "remove-assignment":removeAssignment(id);break;
    case "delete-role":removeRole(Number(id));break;
  }
});

$("delete-dashboard-all").addEventListener("click",()=>{
  deleteEventsInBulk(sortedEvents(),"todas as escalas cadastradas");
});
$("new-member").addEventListener("click",()=>openMember());
$("new-event").addEventListener("click",()=>openEvent());
$("new-event-dashboard").addEventListener("click",()=>openEvent());
$("new-role").addEventListener("click",addRole);

$("member-search").addEventListener("input",renderMembers);
$("member-filter").addEventListener("change",renderMembers);
$("schedule-month").addEventListener("change",renderSchedules);
$("schedule-type").addEventListener("change",renderSchedules);
$("history-month").addEventListener("change",renderHistory);

$("print-schedules").addEventListener("click",()=>window.print());

$("export-backup").addEventListener("click",exportBackup);
$("export-operational-backup").addEventListener("click",exportOperationalBackup);
$("select-restore-backup").addEventListener("click",()=> $("import-file").click());
$("import-button").addEventListener("click",executeFullBackupRestore);
$("import-file").addEventListener("change",event=>importBackup(event.target.files?.[0]));

// RENDERIZAÇÃO

function renderAll(){
  if (currentUserRole === "member") {
    renderMemberSchedule();
    renderMemberRequestableEvents();
    renderMemberRequests();
    renderMemberAbsencePeriodRequests();
    refreshMemberPendingAlert();
    return;
  }
  updateFilters();
  renderDashboard();
  renderMembers();
  renderSchedules();
  renderHistory();
  renderRoles();
  renderAdminRequests();
}


 // PESQUISA DE LOCAIS (Nominatim / OpenStreetMap)
function setupLocationAutocomplete(inputId,suggestionsId,numberInputId){
  const input=$(inputId);
  const suggestions=$(suggestionsId);
  const numberInput=$(numberInputId);
  if(!input||!suggestions)return;
  let searchTimer=null;
  let searchController=null;

  function hideSuggestions(){
    suggestions.hidden=true;
    suggestions.innerHTML="";
  }
  function showMessage(message){
    suggestions.innerHTML='<div class="location-suggestion">'+esc(message)+'</div>';
    suggestions.hidden=false;
  }
  function showSuggestions(items){
    if(!items.length){
      showMessage("Nenhum local encontrado. Tente informar outro nome ou endereço.");
      return;
    }
    suggestions.innerHTML=items.map((item,index)=>
      `<button type="button" class="location-suggestion" role="option" data-location-index="${index}">
        <span class="location-suggestion-title">${esc(item.text)}</span>
        <small>${item.houseNumber?"Número encontrado: "+esc(item.houseNumber):"Selecione o endereço; se necessário, informe o número abaixo."}</small>
      </button>`
    ).join("");
    suggestions.hidden=false;
    suggestions._items=items;
  }

  input.addEventListener("input",()=>{
    const query=input.value.trim();
    clearTimeout(searchTimer);
    if(searchController)searchController.abort();
    if(query.length<3){hideSuggestions();return;}
    showMessage("Pesquisando locais...");
    searchTimer=setTimeout(async()=>{
      searchController=new AbortController();
      try{
        const response=await fetch("/api/places?query="+encodeURIComponent(query),{
          method:"GET",signal:searchController.signal,cache:"no-store"
        });
        const result=await response.json();
        if(!response.ok)throw new Error(result.error||"Erro HTTP "+response.status);
        showSuggestions(result.suggestions||[]);
      }catch(error){
        if(error.name!=="AbortError"){
          console.error("Pesquisa de locais:",error);
          showMessage("Não foi possível pesquisar: "+(error.message||"verifique sua conexão e tente novamente."));
        }
      }
    },700);
  });
  suggestions.addEventListener("click",event=>{
    const option=event.target.closest("[data-location-index]");
    if(!option)return;
    const item=suggestions._items?.[Number(option.dataset.locationIndex)];
    if(!item)return;
    input.value=item.text;
    if(numberInput&&item.houseNumber)numberInput.value=item.houseNumber;
    hideSuggestions();
  });
  document.addEventListener("click",event=>{
    if(!event.target.closest(".location-autocomplete"))hideSuggestions();
  });
  input.addEventListener("keydown",event=>{
    if(event.key==="Escape")hideSuggestions();
  });
}

setupLocationAutocomplete("event-location","location-suggestions","event-location-number");
setupLocationAutocomplete("auto-location","auto-location-suggestions","auto-location-number");


document.addEventListener("click", event => {
  const toggle = event.target.closest(".password-toggle");
  if (!toggle) return;
  const input = document.getElementById(toggle.dataset.passwordTarget);
  if (!input) return;
  const showing = input.type === "password";
  input.type = showing ? "text" : "password";
  toggle.setAttribute("aria-pressed", String(showing));
  toggle.setAttribute("aria-label", showing ? "Ocultar senha" : "Mostrar senha");
  toggle.textContent = showing ? "🙈" : "👁";
  input.focus();
});

loadDB();
renderAll();
initializeAuthentication();
