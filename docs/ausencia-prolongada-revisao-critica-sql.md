# Ausência prolongada — revisão crítica do rascunho SQL

Status: revisão documental na branch de desenvolvimento. **Não executar este documento nem a migration no Supabase.** Nenhuma alteração foi feita no banco.

## Conclusão

O arquivo `supabase/migrations/202612280001_absence_periods_draft.sql` é um ponto de partida, mas ainda não está pronto para aplicação. A interface deve continuar desabilitada até que os bloqueios abaixo sejam resolvidos e testados.

## Bloqueadores encontrados

### 1. Corrida entre aprovação e criação/alteração de escala

O trigger `guard_assignment_absence_period` apenas consulta períodos aprovados. Ele não adquire o mesmo bloqueio por integrante que a função de aprovação. Assim, uma atribuição concorrente pode verificar a ausência antes de a aprovação confirmar o período e ser gravada em seguida.

Correção necessária:
- A aprovação e o trigger de `assignments` devem serializar operações pelo registro correspondente em `members`.
- Em INSERT, bloquear o integrante antes de consultar a disponibilidade.
- Em UPDATE, considerar tanto o integrante antigo quanto o novo; adquirir os bloqueios em ordem determinística de UUID para reduzir deadlocks.
- Revalidar a ausência depois de adquirir os bloqueios.
- Não confiar em filtro JavaScript como proteção final: a validação do banco é obrigatória.

### 2. Mudança da data de um evento

O trigger proposto cobre INSERT/UPDATE de `assignments`, mas não cobre UPDATE de `events.event_date`. Um evento pode ser movido para dentro de um período aprovado sem alterar suas atribuições.

Correção necessária:
- Criar validação no banco para mudança de data do evento.
- Verificar todos os integrantes atribuídos na nova data.
- Coordenar os bloqueios com os triggers de atribuição e aprovação, definindo e documentando uma ordem de bloqueio consistente.
- Abortar toda a alteração de data se algum integrante ficar indisponível.

### 3. Arquivamento pode não capturar todas as atribuições

O INSERT de arquivo usa INNER JOIN com `members` e `roles`. Se uma linha auxiliar não for encontrada, a atribuição pode ficar fora do snapshot e ainda assim ser removida pelo DELETE subsequente.

Correção necessária:
- Arquivar a partir de `assignments` e usar LEFT JOIN para dados auxiliares.
- Preencher nome/função ausentes com um marcador explícito, sem perder os IDs originais.
- Contar as atribuições afetadas e comparar com os snapshots gravados para a solicitação.
- Só executar DELETE quando a contagem for idêntica; em qualquer divergência, lançar erro e reverter a transação.
- Manter a unicidade por solicitação e ID original para que uma repetição não duplique snapshots.

### 4. Integridade histórica e exclusão de eventos

O arquivo histórico precisa continuar legível mesmo se o evento, integrante ou função forem posteriormente removidos ou alterados. Os campos de snapshot devem ser suficientes para reconstruir a informação exibida, sem depender de JOIN com tabelas atuais.

Correção necessária:
- Confirmar que todos os dados apresentados no histórico estão armazenados como snapshot.
- Definir o comportamento de exclusão de evento e evitar que isso apague ou torne ilegível o arquivo.
- Exibir a participação arquivada como “liberada por ausência prolongada”, sem confundi-la com uma atribuição ativa.
- Evitar duplicidade quando o histórico combinar `assignments` atuais e snapshots arquivados.

### 5. Validações de entrada e estados

A função de criação valida datas nulas e ordem, mas ainda não define todas as regras de negócio. Também não há limites explícitos para textos.

Antes da implementação, decidir e impor no banco:
- se datas passadas podem ser solicitadas;
- tamanho máximo do motivo e da resposta administrativa;
- prevenção de pedidos pendentes duplicados ou intervalos incompatíveis;
- se um pedido pode ser cancelado e em quais estados;
- se pedidos pendentes sobrepostos são permitidos;
- tratamento explícito de decisão nula ou inválida;
- comportamento para pedido inexistente ou já analisado.

A aprovação já verifica sobreposição com outro período aprovado, mas isso não substitui a política completa para pedidos pendentes.

### 6. Proteção de campos administrativos

A interface não pode ser a única barreira. Integrantes não devem conseguir alterar diretamente status, resposta administrativa, revisor, datas de revisão ou vínculo do pedido depois de criá-lo.

Correção necessária:
- Manter a criação através de RPC validada.
- Manter a decisão administrativa através de RPC transacional.
- Não conceder UPDATE direto a integrantes.
- Revisar policies e grants efetivos, inclusive acesso herdado por PUBLIC/anon.
- Confirmar proprietário, `search_path` vazio e EXECUTE das funções `SECURITY DEFINER`; manter todas as referências de objetos qualificadas.
- Confirmar que somente usuários autenticados com perfil admin podem decidir.

### 7. Consistência da disponibilidade em todas as rotas

Mesmo com o trigger, as telas e consultas precisam representar a mesma regra.

Locais que precisam ser integrados e testados:
- montagem manual de escala;
- geração automática e prévia, filtrando por data de cada evento;
- salvamento de atribuições;
- agenda administrativa;
- RPC `get_my_schedule_details()`;
- histórico administrativo;
- alteração da data do evento;
- qualquer rotina de cópia, importação ou restauração de escalas.

Não ativar um filtro de frontend usando uma lista vazia ou dados incompletos de ausências: isso pode apresentar um integrante indisponível como se estivesse livre.

## Atualização da revisão — rascunho técnico ampliado

O rascunho SQL recebeu uma primeira rodada de melhorias na branch, sem execução no banco:

- O trigger de atribuições agora tenta serializar a validação bloqueando o registro do integrante; em troca de integrante, solicita os bloqueios em ordem determinística.
- Foi acrescentado um trigger para impedir mudança da data do evento quando a nova data conflita com ausência aprovada de alguém escalado.
- O arquivamento passou a usar LEFT JOIN para dados auxiliares e a conferir a quantidade de snapshots antes de excluir atribuições.
- Foram incluídos limites de tamanho para motivo e resposta administrativa e validação explícita de decisão nula.

**Isso ainda não torna a migration pronta para aplicação.** A interação entre bloqueios de evento, integrante, atribuição e aprovação precisa ser exercitada em PostgreSQL isolado com transações concorrentes. Em particular, a alteração da data do evento e a criação de atribuição podem disputar bloqueios em ordens diferentes; o banco pode abortar uma das transações por deadlock. O resultado precisa ser previsível, seguro e documentado antes de liberar o SQL.

Também permanecem pendentes:
- revisar a política de pedidos passados, pendentes sobrepostos e duplicados;
- revisar privilégios efetivos e a exposição das funções SECURITY DEFINER;
- testar snapshots e rollback com cenários de falha reais em banco isolado;
- revisar a compatibilidade com exclusão/alteração de eventos e o histórico;
- integrar todas as rotas do frontend somente depois de uma fonte de dados aprovada e segura.

A verificação desta rodada foi estática: confirmei que os blocos esperados estão presentes no arquivo. **Não foi executado PostgreSQL, não houve teste de concorrência e nenhuma migration foi aplicada.**

## Sequência segura recomendada

1. Revisar e corrigir o desenho SQL em arquivo na branch de desenvolvimento.
2. Definir o protocolo de bloqueios e validar cenários concorrentes.
3. Criar testes automatizados para as regras puras de datas e elegibilidade.
4. Preparar testes de banco isolados, sem conexão com o projeto compartilhado.
5. Integrar as consultas e rotas do frontend somente quando existir uma fonte real e segura dos períodos aprovados.
6. Revisar RLS, privilégios, funções e impacto no plano gratuito.
7. Apresentar migration e plano de teste para aprovação explícita antes de qualquer execução no Supabase.

## Cenários mínimos de teste

- Pedido pendente não altera agenda nem disponibilidade.
- Pedido recusado não altera atribuições.
- Aprovação sem atribuições no período.
- Aprovação com uma e com várias atribuições.
- Todas as atribuições removidas são preservadas no arquivo.
- Falha durante o arquivamento reverte a aprovação e não remove atribuições.
- Tentativa concorrente de atribuir integrante durante aprovação.
- UPDATE de assignment trocando integrante durante ausência.
- Mudança de data de evento para dentro e para fora do período.
- Período inclusivo no primeiro e no último dia.
- Sobreposição de períodos aprovados.
- Retorno automático da disponibilidade depois do término.
- Integrante não consegue consultar arquivo de outra pessoa nem alterar campos administrativos.
- Histórico continua legível após mudanças nos dados atuais.

## Limites desta etapa

- Nenhuma consulta SQL executada.
- Nenhuma migration aplicada.
- Nenhuma policy, função, trigger ou tabela alterada no Supabase.
- Nenhum dado real modificado.
- Nenhum deploy, merge ou alteração na branch principal.
- Nenhum serviço pago ou recurso adicional habilitado.


## Atualização da revisão — privilégios e criação por RPC

Na branch `desenvolvimento/usuarios-acessos`, o rascunho SQL recebeu uma segunda rodada de endurecimento:

- Removida a policy que permitia INSERT direto por usuários autenticados. A criação deve ocorrer exclusivamente pela RPC, que valida autenticação e vínculo com o integrante.
- Revogados os privilégios de tabela anteriores para `public`, `anon` e `authenticated`; concedido somente SELECT a `authenticated`, sujeito às policies RLS.
- As RPCs de criação e decisão têm suas ACLs anteriores limpas para `public`, `anon` e `authenticated`; EXECUTE é concedido somente a `authenticated`, com validação interna de perfil e identidade.
- EXECUTE direto nas funções de trigger foi revogado para esses papéis; as funções continuam vinculadas aos triggers criados pela migration.

Esses ajustes reduzem a possibilidade de contornar as validações por gravação direta e evitam depender de ACLs antigas preservadas por `CREATE OR REPLACE FUNCTION`.

**Limitação ainda aberta:** não foi possível validar o comportamento em PostgreSQL isolado neste ambiente. Não estão disponíveis `psql`, `postgres`, Docker ou Supabase CLI; há somente Node.js. Portanto, ainda precisamos testar a migration em banco descartável, incluindo permissões efetivas, owner das funções `SECURITY DEFINER`, disparo dos triggers sob papéis autenticados, RLS, rollback e concorrência. Não presumir que o rascunho está pronto para produção.

Nenhuma alteração foi aplicada no Supabase compartilhado, e nenhuma operação de deploy, merge ou publicação foi realizada.
