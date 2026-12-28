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
