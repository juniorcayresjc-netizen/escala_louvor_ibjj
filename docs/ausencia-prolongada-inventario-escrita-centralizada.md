# Ausência prolongada — inventário de escrita centralizada

Status: especificação de implementação; ainda não é código de produção nem migration executável.

## Escopo desta etapa

Toda escrita que cria, transfere, altera ou remove uma participação em `public.assignments` deve obedecer a uma única autoridade transacional no banco. A validação no navegador é apenas antecipada; nunca substitui a validação no PostgreSQL.

## Inventário confirmado em `script.js`

| Caminho | Operação atual | Tratamento necessário |
|---|---|---|
| Montagem manual | `saveAssignmentToCloud()` faz INSERT direto | Migrar para RPC de atribuição individual ou lote |
| Geração automática | INSERT direto em lote após criar eventos | RPC em lote atômica; eventos e assignments não podem ficar parcialmente gravados |
| Aprovação de troca | UPDATE direto de `member_id` e possível rollback no frontend | RPC transacional de transferência que valide pedido, evento, função, substituto e ausência |
| Sincronização inicial | UPSERT direto em `assignments` | Remover caminho de escrita direta; migração inicial controlada por RPC/admin e idempotência |
| Exclusão de participação | DELETE direto | RPC administrativa, com autorização e auditoria quando aplicável |
| Exclusão de evento | DELETE em `events`, com CASCADE em assignments | Rotina transacional que preserve histórico e solicitações e coordene bloqueios |
| Alteração da data do evento | UPDATE direto em `events` | RPC que bloqueie evento e integrantes em ordem global e valide ausências |

Consultas SELECT em assignments podem continuar conforme RLS. Escritas diretas devem ser retiradas somente depois de todos os fluxos terem sido migrados e testados.

## Contrato funcional proposto

### 1. RPC de gravação de participações

Uma operação administrativa em lote deve receber:
- identificador do evento e data esperada;
- lista completa de participações (member_id e role_id);
- modo explícito (substituir conjunto ou adicionar participações);
- chave de idempotência ou identificador da operação.

A RPC deve:
1. validar usuário autenticado e perfil admin no banco;
2. validar estrutura, tamanho do lote e IDs;
3. bloquear evento(s) e integrantes em uma ordem global documentada;
4. reler a data atual do evento após os bloqueios;
5. validar integrantes ativos, vínculos member_roles e funções;
6. validar ausência aprovada por data do evento;
7. impedir duplicidade e duas funções para o mesmo integrante no mesmo evento;
8. aplicar todas as alterações numa transação;
9. retornar IDs e resultado final.

O modo substituir deve definir claramente como tratar participações que não estão no novo conjunto e preservar o histórico aplicável. Não se deve apagar e recriar cegamente assignments, pois isso altera IDs e pode quebrar referências históricas.

### 2. Transferência após aprovação de troca

A transferência não deve ser implementada como UPDATE seguido de outra RPC de aprovação, nem compensada por rollback no navegador. Uma única RPC deve bloquear pedido, evento e ambos os integrantes, validar status pendente/aceito, confirmar a participação original e a função exata, validar elegibilidade e ausência do substituto, transferir a participação e concluir o pedido atomicamente.

### 3. Alteração de evento e exclusão

Alteração de data e exclusão devem usar o mesmo protocolo de bloqueio dos fluxos de assignments e aprovação de ausência. A cascata de exclusão não pode deixar arquivo histórico inconsistente nem apagar snapshots. A exclusão de evento deve tratar explicitamente assignments e solicitações vinculadas.

### 4. Ordem de bloqueio

Não foi aprovada ainda uma ordem final. A ordem deve ser única em todas as RPCs e triggers. A especificação de implementação deve escolher uma estratégia que evite o ciclo evento → membro em um fluxo e membro → evento em outro. Bloquear apenas linhas de members não resolve a corrida com alteração de data do evento.

A estratégia deve ser provada com sessões PostgreSQL concorrentes. Testes JavaScript e revisão estática não demonstram ausência de deadlocks ou janelas de corrida.

## Segurança e privilégios

- RLS e grants devem ser revisados separadamente.
- Remover INSERT/UPDATE/DELETE direto de authenticated somente após migração de todos os caminhos e verificação de dependências.
- SECURITY DEFINER não deve ser usado por conveniência. Se indispensável, owner, search_path vazio, nomes qualificados, checagem explícita de auth.uid()/perfil admin e EXECUTE restrito precisam ser verificados.
- Integrantes não podem definir member_id, user_id, status, reviewer, timestamps ou resposta administrativa.
- A RPC não deve confiar em dados de autorização enviados pelo navegador.
- Não expor service_role ou segredos no frontend.

## Plano de migração do frontend

1. Implementar e testar as RPCs no banco isolado.
2. Criar wrappers JS únicos para chamadas RPC, sem fallback para escrita direta.
3. Migrar montagem manual.
4. Migrar geração automática em lote.
5. Migrar transferência de troca para uma RPC atômica.
6. Migrar sincronização inicial ou desativá-la com mensagem explícita; não manter UPSERT direto.
7. Migrar alteração de data e exclusão de evento/participação.
8. Só então restringir grants diretos.
9. Carregar períodos aprovados com estados loading/ready/error; erro ou schema ausente deve bloquear ações dependentes.
10. Integrar disponibilidade, agenda ativa e arquivo histórico.
11. Ativar interface somente após testes completos.

## Testes obrigatórios

- gravação individual e lote válidos;
- rollback integral quando um item do lote falha;
- ausência aprovada bloqueia atribuição;
- pendente/recusada não bloqueia;
- transferência de troca respeita ausência e preserva atomicidade;
- falha ao concluir pedido desfaz transferência;
- alteração de data dentro da ausência é recusada;
- alteração para fora do período é permitida;
- concorrência entre aprovação e INSERT/UPDATE;
- concorrência entre aprovação e mudança de data;
- operações em eventos distintos não provocam deadlock;
- exclusão de evento e snapshot histórico;
- repetição idempotente da mesma operação;
- acesso direto por integrante negado;
- SELECT limitado por RLS;
- tentativa de chamar RPC como anon negada;
- carga de ausência indisponível bloqueia escrita.

## Bloqueios atuais

- O rascunho SQL existente ainda não implementa a RPC central de escrita e não comprova uma ordem global de bloqueios.
- O ambiente desta sessão não dispõe de PostgreSQL isolado confirmado para executar testes concorrentes.
- Portanto, não é seguro substituir agora as escritas do frontend por nomes de RPC ainda não testadas, nem revogar grants existentes.
- Nenhuma alteração no Supabase, dados reais, main ou produção foi feita.


## Auditoria complementar — banco compartilhado (somente leitura)

Verificação feita por consultas SELECT ao projeto Supabase existente. Nenhuma tabela, policy, função, trigger, grant ou dado foi alterado.

### Estrutura confirmada

- `assignments` contém `id`, `event_id`, `member_id`, `role_id`, `created_at`.
- A unicidade atual é `assignments_event_member_role_unique` sobre evento + integrante + função. Portanto, a base permite o mesmo integrante em funções diferentes no mesmo evento, salvo validação adicional; a regra funcional de uma função por integrante precisa ser aplicada na RPC.
- `member_roles` tem chave primária composta e FKs para integrantes e funções.
- `absence_swap_requests` já contém snapshots do evento, status, dados de substituto, resposta administrativa e exclusão lógica.
- A policy de `assignments` permite SELECT aos integrantes e ALL somente para quem passa por `is_admin()`. A tabela ainda concede INSERT/UPDATE/DELETE a `authenticated`, mas as policies RLS restringem a escrita administrativa. Os grants não devem ser revogados antes da migração de todos os fluxos.

### Triggers e funções já existentes

- `preserve_requests_before_event_delete` é executada antes de excluir um evento. Ela preserva snapshot dos pedidos de troca/ausência, cancela pedidos pendentes e desvincula `event_id`.
- `guard_absence_swap_request_update` valida transições de solicitante, substituto e administrador.
- Existem duas sobrecargas de `get_active_members_for_swap`, ambas SECURITY DEFINER com `search_path` vazio. Não fazem parte da alteração desta etapa, mas devem ser incluídas na revisão geral de permissões quando a migração for preparada.
- Não foi encontrada ainda nenhuma tabela, função ou trigger de ausência prolongada no banco compartilhado.

### Protocolo de bloqueio — hipótese para teste, não aprovada

A auditoria mostrou que o trigger atual de mudança de data de evento recebe a linha de evento já bloqueada pelo próprio UPDATE e depois bloqueia integrantes. Por isso, um fluxo que bloqueie integrante primeiro e evento depois pode criar ciclo de deadlock.

A hipótese mais coerente para validar em PostgreSQL isolado é uma ordem global **evento(s) em ordem crescente → solicitação(ões) → integrante(s) em ordem crescente**. A aprovação de ausência precisaria identificar e bloquear os eventos potencialmente afetados, bloquear a solicitação e o integrante, e então reler as participações depois dos bloqueios. Os fluxos de atribuição, transferência, mudança de data e exclusão precisariam seguir a mesma ordem e revalidar seus dados após bloquear.

Essa ordem ainda é apenas uma hipótese: precisa ser testada com transações concorrentes reais, incluindo evento criado enquanto a aprovação está em andamento, duas operações sobre eventos diferentes, exclusão de evento e transferência de troca. Não alterar os triggers existentes com base apenas nesta análise.

### Limitação de teste encontrada

O ambiente de execução desta sessão tem Node.js, mas não tem `psql`, servidor PostgreSQL, Docker, Podman ou Supabase CLI. Não há instância PostgreSQL isolada disponível confirmada nesta sessão. Usar o Supabase compartilhado para simular concorrência seria inadequado, pois os testes poderiam modificar dados reais. Um mock/SQLite não comprovaria locks, triggers ou deadlocks do PostgreSQL.

### Próxima sequência segura

1. Disponibilizar ambiente PostgreSQL isolado e gratuito, sem conectar ao projeto compartilhado.
2. Construir o esquema mínimo reproduzindo constraints, RLS relevante, triggers e FKs reais.
3. Implementar a RPC central de participações e as RPCs de transferência, alteração de data e exclusão sob o protocolo de bloqueio testável.
4. Executar testes transacionais e concorrentes em sessões separadas; registrar resultados e revisar deadlocks.
5. Só após sucesso, integrar wrappers no frontend e remover cada escrita direta.
6. Fazer revisão de segurança de owner, `search_path`, SECURITY DEFINER, EXECUTE, grants e RLS.
7. Preparar migration final e pedir autorização separada antes de qualquer aplicação ao Supabase compartilhado.

**Status:** auditoria estática do frontend e leitura do schema compartilhado concluídas; protocolo de bloqueio ainda não validado; RPCs centrais ainda não implementadas; nenhuma ativação realizada.


---

## Atualização de implementação — 28/12/2026

### Resultado da centralização

A preparação da escrita centralizada foi concluída na branch `desenvolvimento/usuarios-acessos`.

O frontend em `script.js` passou a usar as RPCs administrativas para todas as gravações de `events` e `assignments`. O teste estático confirma que não há mais chamadas diretas `insert`, `upsert`, `update` ou `delete` nessas duas tabelas.

- `admin_upsert_event`: cria/atualiza evento; criação usa UUID do cliente e advisory lock para repetição segura. A atualização de data valida ausência e a regra Jairo/Tiane.
- `admin_add_event_assignment`: inclusão manual transacional; valida função, disponibilidade e regra conjunta. Ao adicionar Jairo ou Tiane, inclui automaticamente o outro com sua função, exceto quando existe ausência aprovada do parceiro.
- `admin_remove_event_assignment`: remove a dupla quando ambos estão disponíveis; durante ausência aprovada do parceiro, remove somente o integrante presente.
- `admin_delete_event`: exclusão centralizada e preservação do snapshot das solicitações relacionadas.
- `admin_review_member_request`: aprovação de troca e transferência da participação na mesma transação; impede troca individual que separe Jairo/Tiane, salvo ausência aprovada do outro.
- `admin_create_schedules_batch`: gravação transacional e idempotente de todas as escalas/participações da prévia; valida vínculos de função, duplicidade, ausência aprovada e presença conjunta de Jairo/Tiane.

A tela administrativa atualiza a agenda depois de uma transferência aprovada. A montagem manual recarrega as escalas depois de adicionar/remover uma participação, para refletir automaticamente a inclusão ou remoção da dupla.

### Segurança e testes

Foram preparados três SQLs de rascunho, todos fora de `supabase/migrations`, em `supabase/drafts/`. Assim, um futuro `supabase db push` não os aplica por engano:

1. `202612280001_absence_periods_draft.sql`
2. `202612280002_assignment_write_api_draft.sql`
3. `202612280003_revoke_direct_event_assignment_writes_draft.sql`

O terceiro rascunho mantém SELECT para `authenticated`, revoga escrita direta e TRUNCATE em `events`/`assignments` de `PUBLIC`, `anon`, `authenticated` e `service_role`. As RPCs ficam como superfície de escrita para usuários autenticados administradores.

Validações concluídas:

- PostgreSQL 16 temporário: migrations de rascunho aplicadas e testes de ausência, histórico, API central, privilégios, Jairo/Tiane, idempotência, rollback e concorrência aprovados.
- Workflow PostgreSQL: run `52411357074`, SHA `8551aed2dda177fdb7babfc0d9456e0efca20c98`, conclusão `success`.
- Frontend da API centralizada: run `52411465802`, SHA `0fb0b457a15b02f05f74253ad58650493b5b2986`, conclusão `success`.
- Gerador automático: run `52411465730`, mesmo SHA, conclusão `success`.
- Ausência prolongada (testes Node): run `52411465676`, mesmo SHA, conclusão `success`.

### Limites atuais e ativação

Esta etapa está preparada e validada em ambiente descartável, mas **não está ativada no Supabase compartilhado nem na aplicação publicada**. Nenhum SQL foi aplicado ao projeto real; não houve alteração em `main`, merge ou deploy.

A interface de ausência prolongada continua desabilitada. A prévia automática ainda não carrega períodos reais de ausência e chama a validação local com lista vazia; a camada PostgreSQL bloqueia gravações incompatíveis, mas a integração visual para gerar automaticamente a exceção de Jairo/Tiane durante uma ausência ainda precisa ser ligada antes de habilitar essa funcionalidade.

Sequência segura de ativação, mediante autorizações específicas:

1. Aplicar no Supabase compartilhado somente os rascunhos 0001 e 0002, mantendo os privilégios diretos antigos temporariamente para a versão publicada continuar funcionando.
2. Com autorização separada, publicar a versão frontend que já usa as RPCs.
3. Verificar a aplicação publicada e só então aplicar o rascunho 0003, que revoga as escritas diretas.
4. A interface de ausência prolongada só poderá ser habilitada depois da integração da leitura dos períodos reais e da validação da prévia automática.

**Não executar os arquivos em `supabase/drafts/` sem autorização explícita e sem seguir essa ordem.**


---

## Ativação parcial no Supabase — 28/12/2026

Com autorização específica do usuário, os rascunhos 0001 e 0002 foram aplicados ao projeto Supabase compartilhado `lsetgezcbpdlsrkceymy`:

- Migration `absence_periods`, versão registrada `20261228235059`.
- Migration `assignment_write_api`, versão registrada `20261228235105`.

Verificações somente de leitura após a aplicação confirmaram:

- Tabelas `absence_period_requests`, `absence_period_assignment_archive` e `assignment_write_operations` existem.
- As duas tabelas de ausência têm RLS habilitado.
- Usuários autenticados têm somente SELECT direto nas tabelas de ausência; não têm INSERT/UPDATE/DELETE direto. A tabela de idempotência não concede acesso direto a anon/authenticated.
- As RPCs novas pertencem a `postgres`, usam `SECURITY DEFINER` com `search_path` vazio, não são executáveis por `anon`, e somente as RPCs de aplicação são executáveis por `authenticated`. As funções de trigger não são executáveis diretamente.
- A migration 0002 não revogou os grants diretos antigos de `events` e `assignments`; a aplicação publicada continua compatível enquanto o frontend antigo estiver ativo.
- Nenhum registro de integrante, evento, escala ou solicitação foi inserido/alterado por esta ativação.

O Database Advisor agora lista avisos para as novas funções `SECURITY DEFINER` executáveis por `authenticated`. Isso é intencional para as RPCs: cada rotina administrativa verifica o perfil admin internamente; `create_absence_period_request` permite a um usuário autenticado criar apenas a própria solicitação. Os avisos devem permanecer documentados e ser revistos junto com a validação de autorização na aplicação. Também foram observados avisos preexistentes no projeto, incluindo a view `members_directory` com SECURITY DEFINER, proteção de senha vazada desativada e função antiga com search_path mutável. Esses itens não foram alterados nesta etapa.

**Estado:** backend centralizado e estruturas de ausência instalados no Supabase, mas ainda não integrados à aplicação publicada. Não aplicar a migration 0003, não revogar escrita direta e não habilitar a interface de ausência até publicar e validar o frontend compatível. Nenhum merge, deploy ou alteração em `main` ocorreu.
