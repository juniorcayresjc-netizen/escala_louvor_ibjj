# Ausência prolongada — protocolo de consistência do banco

Status: especificação técnica para revisão. Não é migration executável e não altera o Supabase.

Este documento detalha as proteções que precisam existir antes de ativar a funcionalidade. A migration atual continua sendo apenas um rascunho e não deve ser aplicada.

## 1. Regra única de bloqueio por integrante

A aprovação de ausência, a criação/alteração de uma participação e a mudança da data de um evento precisam usar o mesmo mecanismo de serialização por integrante.

Protocolo recomendado:
- Obter um bloqueio transacional por integrante antes de consultar ausências aprovadas ou alterar participações.
- Usar o mesmo identificador/chave de bloqueio em todos os caminhos (RPC de aprovação, trigger de assignments e trigger de mudança de data do evento).
- Manter o bloqueio até o fim da transação.
- Em operações envolvendo mais de um integrante, adquirir os bloqueios em ordem determinística (UUID ordenado) para reduzir risco de deadlock.
- Depois de obter o bloqueio, consultar novamente o estado atual; não confiar em uma verificação feita antes do bloqueio.

Um advisory lock transacional derivado do UUID do integrante é uma opção técnica, desde que todas as rotinas usem exatamente a mesma derivação. Colisões ocasionais apenas serializam operações adicionais, mas não podem permitir que duas operações do mesmo integrante usem chaves diferentes.

## 2. Inserção ou alteração de assignment

Antes de inserir ou alterar uma participação:
1. Confirmar que o evento existe e obter a data atual do evento.
2. Obter o bloqueio do integrante que ficará associado à participação.
3. Consultar ausências aprovadas para a data do evento.
4. Rejeitar a operação se houver interseção.
5. Em alteração de integrante, validar o novo integrante; em alteração de evento, validar a data do novo evento.

Se uma operação trocar o integrante de uma assignment, a regra de bloqueio deve ser aplicada ao integrante de destino. Se também houver lógica dependente do integrante anterior, bloquear ambos em ordem determinística.

## 3. Mudança de data do evento

Um trigger em `events` deve proteger mudanças de `event_date`:
- Identificar todos os integrantes atualmente atribuídos ao evento.
- Bloquear os integrantes em ordem determinística.
- Verificar ausência aprovada para a nova data.
- Impedir a mudança se qualquer integrante estiver indisponível.
- Não remover nem arquivar participações automaticamente por uma simples mudança de data.

A aprovação de ausência também deve bloquear o integrante antes de arquivar/remover suas participações. Assim, uma mudança de data e uma aprovação concorrentes não conseguem passar por verificações incompatíveis.

## 4. Arquivamento completo antes da liberação da vaga

A aprovação precisa ser uma única transação:
1. Bloquear a linha do pedido e a linha do integrante.
2. Confirmar que o pedido continua pendente, que o vínculo do solicitante ainda corresponde ao integrante e que as datas são válidas.
3. Confirmar que não existe outro período aprovado sobreposto.
4. Identificar todas as assignments do integrante em eventos dentro do intervalo.
5. Inserir snapshots de todas elas no arquivo de auditoria.
6. Comparar a quantidade de assignments afetadas com a quantidade de snapshots gravados para aquele pedido e aquelas assignments.
7. Se houver qualquer diferença, abortar a transação.
8. Somente então remover as assignments ativas e marcar o pedido como aprovado.

O arquivamento não deve depender de INNER JOIN com tabelas auxiliares. Quando um nome de função ou outro dado auxiliar não estiver disponível, gravar um fallback explícito (por exemplo, identificador textual) e preservar o ID original. A ausência de um dado descritivo nunca pode fazer uma participação ser ignorada pelo arquivo.

O arquivo deve ser imutável para usuários comuns. Não criar política de UPDATE ou DELETE para integrantes. Exclusão de evento, membro ou função não deve apagar snapshots históricos.

## 5. Permissões e proteção das RPCs

- A tabela de pedidos não deve conceder UPDATE direto a `authenticated`.
- Integrante cria pedido exclusivamente pela RPC e só pode consultar pedidos cujo `user_id` seja o próprio.
- O integrante não pode escolher `member_id`, `user_id`, status, resposta administrativa, revisor ou timestamps.
- A RPC de criação deriva o integrante do perfil autenticado no servidor.
- A RPC de revisão valida perfil admin no servidor e aceita apenas decisão permitida e resposta não vazia.
- A revisão deve impedir segunda decisão de pedido já tratado.
- As funções `SECURITY DEFINER` devem ter `search_path` vazio, nomes de objetos totalmente qualificados, proprietário controlado e EXECUTE revogado de `PUBLIC`; conceder apenas aos papéis necessários.
- RLS deve proteger leitura mesmo quando a tabela for consultada diretamente.
- Conferir privilégios SQL efetivos, não apenas as policies RLS.
- Definir limites explícitos para motivo e resposta administrativa e validar datas passadas conforme a regra de produto.

## 6. Contrato das consultas da aplicação

- Agenda e escala ativa: consultar somente assignments ainda ativas.
- Seletores e geração: verificar disponibilidade para a data específica do evento.
- O banco é a autoridade final; filtros de interface são apenas conveniência.
- Histórico administrativo: combinar participações atuais e snapshots arquivados, com identificador de origem e indicação de liberação por ausência.
- Evitar duplicidade: uma participação arquivada não pode ser apresentada também como ativa.
- Ao fim do período, a disponibilidade retorna automaticamente por comparação de data. Não requer cron ou serviço adicional.

## 7. Casos de teste obrigatórios antes de habilitar

- Pedido pendente não altera agenda nem disponibilidade.
- Recusa não altera assignments.
- Aprovação sem assignments no período.
- Aprovação com uma e com várias assignments.
- Falha proposital no arquivamento: nenhuma assignment é removida e pedido permanece pendente.
- Tentativa de nova assignment durante ausência.
- Tentativa de mover evento para dentro de ausência aprovada.
- Aprovação concorrente com criação/alteração de assignment.
- Aprovação concorrente com mudança de data de evento.
- Dois pedidos sobrepostos para o mesmo integrante.
- Integrante tentando alterar status/resposta/revisor diretamente.
- Integrante tentando ler arquivo de outro integrante.
- Histórico após liberação e após exclusão posterior do evento.
- Disponibilidade antes, durante e depois do intervalo.

## 8. Limites de escopo

Este protocolo não autoriza execução no Supabase, alteração de dados, testes com contas reais, merge, deploy ou publicação. A regra de custo zero permanece: não usar cron externo, serviços pagos ou add-ons. Qualquer aplicação da migration exige apresentação prévia do SQL final, verificação do plano gratuito e autorização explícita separada.


## 8. Exclusão transacional de integrante

A função `public.admin_delete_member(uuid)` está preparada em `supabase/drafts/admin_delete_member_atomic_draft.sql` e foi exercitada em PostgreSQL 16 descartável pelo workflow de integração. Os testes cobrem as cinco categorias de vínculos, autorização, exclusão sem referências e duas ordens concorrentes entre exclusão e montagem manual de escala.

No frontend, a chamada RPC está preparada em `deleteMemberFromCloud`, mas `USE_ATOMIC_MEMBER_DELETE` permanece explicitamente `false`. O aplicativo continua usando o preflight atual seguido de DELETE direto. Não ativar a constante antes de aplicar e validar a função no Supabase compartilhado.

Sequência obrigatória para ativação futura:
1. Revisar e autorizar separadamente a aplicação do SQL no Supabase compartilhado.
2. Aplicar a função e confirmar owner, SECURITY DEFINER, `search_path`, ACL, comportamento com perfil admin/member e advisors.
3. Alterar a constante para `true` em branch de desenvolvimento.
4. Rodar testes automatizados e validar o fluxo em ambiente controlado.
5. Só depois avaliar publicação, sempre com autorização explícita.


### Concorrência com revogação de privilégios administrativos

A RPC `admin_delete_member` valida `auth.uid()` e adquire `FOR SHARE` sobre a linha correspondente em `user_profiles`, exigindo `access_role = 'admin'`. Esse bloqueio permanece até o fim da transação: uma atualização concorrente que rebaixe ou remova o perfil aguarda a operação já autorizada; se a revogação confirmar primeiro, a RPC reavalia a condição após aguardar o lock e nega a exclusão. Os dois sentidos dessa corrida são cobertos pelo teste PostgreSQL descartável `admin-delete-member-concurrency.sh`. Isso protege especificamente a autorização desta RPC; não implica que todas as outras RPCs administrativas já tenham a mesma serialização.


### Auditoria de novas referências concorrentes

Foram revisadas as rotas de criação de vínculos com integrantes:
- assignments: trigger guard_assignment_absence_period adquire FOR UPDATE no integrante; as RPCs administrativas de montagem usam o mesmo bloqueio.
- member_roles: FK para members com ON DELETE CASCADE. Se a exclusão vencer, o novo vínculo falha por FK; se o vínculo confirmar primeiro, a cascata o remove junto com o cadastro.
- user_profiles.member_id, absence_period_requests.member_id e os dois campos de integrante em absence_swap_requests: as FKs exigem lock compatível com FOR KEY SHARE, que conflita com o FOR UPDATE da exclusão.
- absence_period_assignment_archive.member_id é snapshot sem FK, mas sua única rotina de criação é a aprovação de ausência, que bloqueia o integrante; além disso, o pedido de ausência obrigatório já é uma referência que impede a exclusão até que o pedido e seu histórico deixem de existir. A exclusão também conta explicitamente os snapshots.
- A edição do cadastro atualiza members e só depois substitui member_roles; a FK impede inserir função órfã se uma exclusão ganhar a corrida. A rotina compensatória do frontend pode não conseguir restaurar os dados se o cadastro tiver sido excluído nesse intervalo; o erro deve ser tratado como conflito e conferido pelo administrador, não como sucesso.

O workflow PostgreSQL agora exercita corridas de exclusão contra INSERT em member_roles, user_profiles, absence_period_requests, absence_swap_requests.member_id e absence_swap_requests.replacement_member_id. Todos os casos exigem falha de FK do escritor após a exclusão confirmar e ausência do integrante excluído. Isso testa o banco descartável; não altera o Supabase compartilhado.


### Salvamento atômico de integrante e funções

O rascunho `supabase/drafts/admin_save_member_atomic_draft.sql` prepara a RPC `admin_save_member`. Ela valida o perfil administrativo e os IDs das funções, bloqueia a linha do integrante em edições e grava `members` + substituição completa de `member_roles` em uma transação. Qualquer erro reverte dados e vínculos juntos. O frontend possui integração condicionada por `USE_ATOMIC_MEMBER_SAVE = false`, portanto continua usando o fluxo atual até que a RPC seja revisada, aplicada e validada no Supabase compartilhado. O workflow PostgreSQL executa os testes apenas em banco descartável.
