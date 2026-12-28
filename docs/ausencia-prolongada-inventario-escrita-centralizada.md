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
