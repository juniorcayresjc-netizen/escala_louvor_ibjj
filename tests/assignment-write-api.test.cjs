const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

const source = fs.readFileSync(path.join(__dirname, "..", "script.js"), "utf8");
const html = fs.readFileSync(path.join(__dirname, "..", "index.html"), "utf8");
const memberDeleteDraft = fs.readFileSync(path.join(__dirname, "..", "supabase", "drafts", "admin_delete_member_atomic_draft.sql"), "utf8");
const absenceDraft = fs.readFileSync(path.join(__dirname, "..", "supabase", "drafts", "202612280001_absence_periods_draft.sql"), "utf8");
const memberSaveDraft = fs.readFileSync(path.join(__dirname, "..", "supabase", "drafts", "admin_save_member_atomic_draft.sql"), "utf8");

test("toda escrita de eventos usa a API transacional", () => {
  assert.doesNotMatch(
    source,
    /\.from\(["']events["']\)\s*\.(?:insert|upsert|update|delete)\b/,
    "script.js não pode gravar diretamente na tabela events"
  );
  assert.match(source, /rpc\(["']admin_upsert_event["']/);
  assert.match(source, /p_required_role_ids:requiredRoleIds/);
  assert.doesNotMatch(source, /from\(["']events["']\)\.update\(\{required_role_ids/);
  assert.match(source, /rpc\(["']admin_delete_event["']/);
  assert.match(source, /rpc\(["']admin_create_schedules_batch["']/);
});

test("toda escrita de participações usa a API transacional", () => {
  assert.doesNotMatch(
    source,
    /\.from\(["']assignments["']\)\s*\.(?:insert|upsert|update|delete)\b/,
    "script.js não pode gravar diretamente na tabela assignments"
  );
  assert.match(source, /rpc\(["']admin_add_event_assignment["']/);
  assert.match(source, /rpc\(["']admin_remove_event_assignment["']/);
  assert.match(source, /rpc\(["']admin_review_member_request["']/);
});

test("UI mantém exportação habilitada, restauração condicionada à validação e limpeza bloqueada", () => {
  const section=html.slice(html.indexOf('<section id="backup"'),html.indexOf("</section>",html.indexOf('<section id="backup"')));
  assert.match(section,/id="export-backup"[^>]*>Exportar backup completo \(11 tabelas\)/);
  assert.match(section,/id="export-operational-backup"/);
  assert.match(section,/id="import-button"[^>]*disabled[^>]*>Restaurar backup \(aguardando validação\)/);
  assert.match(section,/id="select-restore-backup"/);
  assert.match(section,/id="clear-data"[^>]*disabled/);
  assert.match(section,/não inclui senhas, tokens nem credenciais de autenticação/i);
  assert.match(section,/validação confere localmente/i);
  assert.match(section,/após a validação[\s\S]*confirmação explícita/i);
});

test("frontend conecta restauração somente ao fluxo de validação e confirmação, mantendo limpeza sem ação", () => {
  assert.match(source,/\$\("export-backup"\)\.addEventListener\("click",exportBackup\)/);
  assert.match(source,/\$\("export-operational-backup"\)\.addEventListener\("click",exportOperationalBackup\)/);
  assert.match(source,/\$\("select-restore-backup"\)\.addEventListener\("click"/);
  assert.match(source,/\$\("import-file"\)\.addEventListener\("change",event=>importBackup/);
  assert.match(source,/\$\("import-button"\)\.addEventListener\("click",executeFullBackupRestore\)/);
  assert.doesNotMatch(source,/\$\("clear-data"\)\.addEventListener/);
  const validation=source.slice(source.indexOf("function importBackup(file)"),source.indexOf("async function executeFullBackupRestore"));
  assert.match(validation,/currentUserRole!==["']admin["']/);
  assert.match(validation,/prepareFullBackupRestoreRequest\(backup\)/);
  assert.match(validation,/pendingFullBackupRestoreRequest=request/);
  assert.match(validation,/restoreButton.disabled=false/);
  const execution=source.slice(source.indexOf("async function executeFullBackupRestore"),source.indexOf("function clearData"));
  assert.match(execution,/currentUserRole!==["']admin["']/);
  assert.match(execution,/!pendingFullBackupRestoreRequest/);
  assert.match(execution,/window.confirm\(/);
  assert.match(execution,/rpc\(["']admin_restore_full_backup["']/);
  assert.match(execution,/button.disabled=true/);
});

test("exportação completa usa RPC administrativa e confere integridade", () => {
  const block=source.slice(source.indexOf("async function exportBackup"),source.indexOf("async function exportOperationalBackup"));
  assert.match(block,/rpc\("admin_export_full_backup"\)/);
  assert.match(block,/validateFullBackupPayload\(payload\)/);
  assert.match(block,/SHA-256/);
  assert.match(source,/const FULL_BACKUP_TABLES = \[/);
});

test("exportação operacional parcial mantém a sincronização somente para leitura", () => {
  assert.match(source,/async function loadCloudDirectory\(\{allowLegacySync=true\}=\{\}\)/);
  assert.match(source,/if\(allowLegacySync && !\(existingEvents\|\|\[\]\)\.length && db\.events\.length/);
  const block=source.slice(source.indexOf("async function exportOperationalBackup"),source.indexOf("function importBackup"));
  assert.match(block,/loadCloudDirectory\(\{allowLegacySync:false\}\)/);
  assert.match(block,/escala-louvor-operational-backup/);
  assert.match(block,/Exportação operacional parcial concluída/);
});

test("restauração e limpeza geral não alteram somente o cache local fingindo sucesso", () => {
  const block=source.slice(source.indexOf("// BACKUP"),source.indexOf("// AÇÕES DA INTERFACE"));
  const importFn=block.slice(block.indexOf("function importBackup"),block.indexOf("function clearData"));
  const clearFn=block.slice(block.indexOf("function clearData"));
  assert.match(importFn,/Nenhum dado foi alterado/);
  assert.doesNotMatch(importFn,/\bdb\s*=|saveDB\(\)/);
  assert.match(clearFn,/Nenhum dado foi alterado/);
  assert.doesNotMatch(clearFn,/\bdb\s*=|saveDB\(\)/);
});

test("geração automática mantém a mesma chave de idempotência ao repetir a prévia", () => {
  assert.match(source, /let automaticPreviewOperationId=null/);
  assert.match(source, /p_operation_id:automaticPreviewOperationId/);
  assert.match(source, /automaticPreviewOperationId=createWriteOperationId\(\)/);
  assert.match(source, /automaticPreviewOperationId=null/);
});

test("criação de evento usa UUID do cliente para permitir repetição segura", () => {
  assert.match(source, /if\(!isCloudUuid\(event\.id\)\)event\.id=createWriteOperationId\(\)/);
  assert.match(source, /p_event_id:event\.id/);
});

test("seleciona automaticamente o único substituto elegível com confirmação", () => {
  assert.match(source, /if\(memberSwapOptions\.length===1\)\{[\s\S]*?selected=memberSwapOptions\[0\][\s\S]*?confirm\([\s\S]*?selected\.name/);
  assert.match(source, /replacementId = selected\.id/);
  assert.match(source, /const choice = prompt\([\s\S]*?selected = memberSwapOptions\[Number\(choice\)-1\]/);
});

test("cadastro valida funções e vínculos atuais antes de alterar o integrante", () => {
  const save=source.slice(source.indexOf("async function saveMemberToCloud"),source.indexOf("async function deleteMemberFromCloud"));
  const roleLookup=save.indexOf('stage="buscar funções selecionadas"');
  const memberMutation=Math.min(
    ...["stage=\"cadastrar integrante\"","stage=\"atualizar integrante\""].map(marker=>save.indexOf(marker))
  );
  const previousLinks=save.indexOf('stage="preservar funções anteriores"');
  assert.ok(roleLookup>=0 && roleLookup<memberMutation);
  assert.ok(previousLinks>=0 && previousLinks<memberMutation);
  assert.match(save,/!Array\.isArray\(member\.roles\) \|\| !member\.roles\.length/);
});

test("cadastro preserva funções anteriores se a atualização dos vínculos falhar", () => {
  const save=source.slice(source.indexOf("async function saveMemberToCloud"),source.indexOf("async function deleteMemberFromCloud"));
  assert.match(save,/stage="preservar funções anteriores"[\s\S]*?\.from\(["']member_roles["']\)[\s\S]*?\.select\(["']role_id["']\)/);
  assert.match(save,/const rollbackRows=previousLinks\.map\(link=>\(\{member_id:savedMember\.id,role_id:link\.role_id\}\)\)/);
  assert.match(save,/if\(rollbackRows\.length\)[\s\S]*?\.insert\(rollbackRows\)/);
  assert.match(save,/if\(isNew\)[\s\S]*?\.from\(["']members["']\)\.delete\(\)/);
  assert.match(save,/recuperação automática ficou incompleta/);
  assert.match(save,/let previousMember=null/);
  assert.match(save,/select\(["']id,name,phone,status,notes["']\)[\s\S]*?previousMember=data/);
  assert.match(save,/\.update\(\{[\s\S]*?name:previousMember\.name,phone:previousMember\.phone/);
  assert.match(save,/restauração dos dados do integrante/);
});

test("exclusão de integrante usa RPC de exclusão lógica e preserva o cadastro", () => {
  const block=source.slice(source.indexOf("async function deleteMemberFromCloud"),source.indexOf("function createWriteOperationId"));
  assert.match(block,/rpc\("admin_delete_member",\{p_member_id:id\}\)/);
  assert.match(block,/if\(data!==true\)/);
  assert.doesNotMatch(block,/\.from\(["']members["']\)\.delete\(\)/);
  assert.doesNotMatch(block,/\.from\(["']assignments["']\)/);
});

test("histórico administrativo preserva solicitações concluídas e excluídas", () => {
  assert.match(source, /async function renderAdminRequestHistory\(\)/);
  assert.match(source, /\.from\(["']absence_swap_requests["']\)[\s\S]*?\.range\(offset,offset\+999\)/);
  assert.match(source, /Boolean\(request\.deleted_at\)\|\|\["approved","rejected","cancelled"\]/);
assert.doesNotMatch(source, /Boolean\(request\.deleted_at\)\|\|\["approved","rejected","declined_by_substitute"\]/);
  assert.match(source, /if\(\$\("requests"\)\?\.classList\.contains\("active"\)\)await renderAdminRequestHistory\(\)/);
  assert.match(source, /admin-request-history-list/);
  assert.match(source, /const roleName=request\.request_type===["']swap["'][\s\S]*?request\.role_snapshot_name\|\|["']Função não registrada["']/);
  assert.doesNotMatch(source, /event\?\.assignments\?\.find\(item=>item\.memberId===request\.member_id\)/);
  assert.match(source, /request\.replacement_member_id/);
  assert.match(source, /roleName\?'<p><strong>Função:<\/strong> '\+esc\(roleName\)/);
});

test("montagem manual sincroniza o par Jairo/Tiane pelo backend", () => {
  assert.match(source, /p_partner_role_id:partnerRoleId/);
  assert.match(source, /await loadCloudEvents\(\);\s*saveDB\(\);\s*renderAssignments\(\);/);
});

test("montagem manual só é concluída após validação administrativa do rodízio", () => {
  assert.match(html, /id="assign-finish">Concluir montagem/);
  assert.match(source, /rpc\(["']admin_validate_event_pair_rotation["']/);
  assert.match(source, /\$\("assign-finish"\)\.addEventListener\("click",completeAssignmentSetup\)/);
  assert.match(source, /\$\("assign-dialog"\)\.addEventListener\("cancel"/);
  assert.match(source, /if\(button\.closest\("#assign-dialog"\)\)\{\s*completeAssignmentSetup\(\)/);
});


test("rascunho de exclusão transacional bloqueia referências antes do DELETE", () => {
  assert.ok(memberDeleteDraft.includes("create or replace function public.admin_delete_member(p_member_id uuid)"));
  assert.ok(memberDeleteDraft.includes("security definer"));
  assert.ok(memberDeleteDraft.includes("set search_path = ''"));
  assert.ok(memberDeleteDraft.includes("auth.uid() is null"));
  assert.ok(memberDeleteDraft.includes("access_role = 'admin'"));
  assert.ok(memberDeleteDraft.includes("where m.id = p_member_id"));
  assert.ok(memberDeleteDraft.includes("for update"));
  for (const table of [
    "assignments",
    "user_profiles",
    "absence_period_requests",
    "absence_period_assignment_archive",
    "absence_swap_requests"
  ]) {
    assert.ok(memberDeleteDraft.includes("from public." + table));
  }
  assert.ok(memberDeleteDraft.includes("if v_assignments > 0"));
  assert.ok(memberDeleteDraft.includes("or v_swap_requests > 0 then"));
  assert.ok(memberDeleteDraft.indexOf("if v_assignments > 0") < memberDeleteDraft.indexOf("delete from public.members"));
  assert.ok(memberDeleteDraft.includes("revoke all on function public.admin_delete_member(uuid)"));
  assert.ok(memberDeleteDraft.includes("from public, anon, authenticated"));
  assert.ok(memberDeleteDraft.includes("grant execute on function public.admin_delete_member(uuid)"));
  assert.ok(memberDeleteDraft.includes("to authenticated"));
  assert.ok(memberDeleteDraft.includes("NÃO EXECUTAR no Supabase compartilhado"));
});


test("integração de exclusão lógica usa a RPC e não possui fallback físico", () => {
  assert.doesNotMatch(source, /USE_ATOMIC_MEMBER_DELETE/);
  const block=source.slice(source.indexOf("async function deleteMemberFromCloud"),source.indexOf("function createWriteOperationId"));
  assert.ok(block.includes('rpc("admin_delete_member",{p_member_id:id})'));
  assert.doesNotMatch(block, /from\("members"\)\.delete\(\)/);
});

 
test("RPC de exclusão mantém autorização admin bloqueada durante a transação", () => {
  assert.match(memberDeleteDraft, /from public\.user_profiles up[\s\S]*?up\.access_role = 'admin'[\s\S]*?for share/i);
  assert.match(memberDeleteDraft, /if not found then[\s\S]*?Somente um administrador pode excluir integrantes/i);
});

 
test("RPC de exclusão fixa owner postgres e restringe EXECUTE ao authenticated", () => {
  assert.match(memberDeleteDraft, /alter function public\.admin_delete_member\(uuid\) owner to postgres/i);
  assert.match(memberDeleteDraft, /revoke all on function public\.admin_delete_member\(uuid\)[\s\S]*?public, anon, authenticated, service_role/i);
  assert.match(memberDeleteDraft, /grant execute on function public\.admin_delete_member\(uuid\)[\s\S]*?to authenticated/i);
});


test("revisão de integridade identifica as FKs e o bloqueio do trigger de assignments", () => {
  assert.ok(absenceDraft.includes("perform 1 from public.members m where m.id = new.member_id for update"));
  assert.match(memberDeleteDraft, /absence_period_assignment_archive/i);
});


test("salvamento atômico de integrante permanece ativado", () => {
  assert.match(source,/const USE_ATOMIC_MEMBER_SAVE = true/);
  const save=source.slice(source.indexOf("async function saveMemberToCloud"),source.indexOf("async function deleteMemberFromCloud"));
  assert.match(save,/if\(USE_ATOMIC_MEMBER_SAVE\)[\s\S]*?rpc\(["']admin_save_member["']/);
  assert.match(save,/p_role_ids:roles\.map\(role=>role\.id\)/);
  assert.match(save,/p_member_id:isNew\?null:member\.id/);
  assert.match(memberSaveDraft,/security definer/i);
  assert.match(memberSaveDraft,/set search_path = ''/i);
  assert.match(memberSaveDraft,/for share/i);
  assert.match(memberSaveDraft,/for update/i);
  assert.match(memberSaveDraft,/delete from public\.member_roles[\s\S]*?insert into public\.member_roles/i);
  assert.match(memberSaveDraft,/owner to postgres/i);
  assert.match(memberSaveDraft,/revoke all on function public\.admin_save_member/i);
  assert.match(memberSaveDraft,/to authenticated/i);
});


test("ausências prolongadas aparecem antes do histórico recolhível na aba de solicitações", () => {
  const absenceIndex = html.indexOf('id="admin-absence-period-list"');
  const historyIndex = html.indexOf('id="admin-request-history-list"');
  assert.notEqual(absenceIndex, -1);
  assert.notEqual(historyIndex, -1);
  assert.ok(absenceIndex < historyIndex, "ausências prolongadas devem aparecer antes do histórico");
  const historyCard = html.slice(html.lastIndexOf("<details", historyIndex), html.indexOf("</details>", historyIndex) + "</details>".length);
  assert.match(historyCard, /<details[^>]*>/);
  assert.match(historyCard, /<summary>Histórico de solicitações tratadas<\/summary>/);
  assert.doesNotMatch(historyCard.match(/<details[^>]*>/)[0], /open(?:=|\s|>)/);
});


test("perfil de integrante separa agenda e solicitações em abas distintas", () => {
  assert.match(html, /data-page="my-schedule"[^>]*>♫ Minha agenda/);
  assert.match(html, /data-page="member-requests"[^>]*>✉ Solicitações/);
  const schedulePage=html.slice(html.indexOf('<section id="my-schedule"'),html.indexOf('</section>',html.indexOf('<section id="my-schedule"')));
  assert.match(schedulePage,/id="my-schedule-list"/);
  assert.doesNotMatch(schedulePage,/member-requests-list|absence-period-form|data-action="new-(?:absence|swap)"/);
  const requestsPage=html.slice(html.indexOf('<section id="member-requests"'),html.indexOf('</section>',html.indexOf('<section id="member-requests"')));
  assert.match(requestsPage,/id="member-requestable-events"/);
  assert.match(requestsPage,/id="member-requests-list"/);
  assert.match(requestsPage,/id="absence-period-form"/);
});

test("solicitações por evento continuam disponíveis na aba própria", () => {
  assert.match(source,/function renderMemberRequestableEvents\(\)/);
  assert.match(source,/data-action="new-absence"/);
  assert.match(source,/data-action="new-swap"/);
  assert.match(source,/renderMemberRequestableEvents\(\)/);
  assert.match(source,/\["my-schedule","member-requests"\]\.includes\(page\)/);
});
