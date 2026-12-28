# Ausência prolongada — revisão de segurança e contrato de integração

Status: documento de preparação. Nenhuma consulta ou alteração foi executada no Supabase.

## Resultado da revisão

O rascunho SQL inicial ainda não deve ser aplicado. Foram identificados pontos que precisam ser resolvidos antes de ligar os formulários da interface às RPCs.

### 1. Concorrência entre ausência aprovada e novas escalas

O trigger proposto em `assignments` verifica se existe ausência aprovada, mas não serializa a verificação com a aprovação de ausência. Uma inserção concorrente poderia passar pela verificação enquanto a aprovação ainda está em andamento.

A solução precisa usar o mesmo bloqueio por integrante nas duas operações: aprovação da ausência e inserção/alteração de assignment. O trigger também deve validar o vínculo entre evento e integrante de forma consistente.

### 2. Alteração posterior da data do evento

O trigger em `assignments` não cobre uma alteração posterior de `events.event_date`. Um administrador poderia mover uma escala para dentro de um período de ausência já aprovado sem tocar nas assignments.

É necessário validar a mudança de data do evento no banco e impedir a alteração quando qualquer integrante atribuído estiver indisponível na nova data. A operação precisa seguir a mesma estratégia de bloqueio para evitar corrida com aprovação de ausência.

### 3. Preservação de todas as participações arquivadas

A consulta de arquivamento atual usa INNER JOIN com `roles`. Se uma função relacionada não for encontrada, a participação poderia ser removida sem que o snapshot fosse gravado. O arquivamento deve preservar a participação mesmo se dados auxiliares estiverem ausentes, usando snapshots seguros e validação de contagem antes de remover qualquer assignment.

A função de aprovação deve confirmar que todas as participações que serão removidas foram arquivadas; caso contrário, deve abortar a transação.

### 4. Histórico e exclusão de escalas

O histórico atual é alimentado por `assignments`, então as participações removidas precisam ser combinadas com o arquivo de auditoria. A exclusão de um evento não pode apagar nem deixar ilegível esse registro. O histórico deve continuar mostrando o integrante e a função originais, identificando que a participação foi liberada por ausência prolongada.

### 5. Permissões e RLS

Antes da aplicação, revisar:
- privilégios de execução das RPCs e proprietário das funções SECURITY DEFINER;
- políticas de leitura e inserção para pedidos;
- impedir que integrante altere status, resposta administrativa, revisor ou datas após enviar;
- impedir que integrante leia arquivo histórico de outros integrantes;
- permitir que somente admin decida e consulte o arquivo;
- limites de tamanho para motivo e resposta administrativa;
- comportamento de pedidos duplicados, sobrepostos, passados e cancelamento.

### 6. Contrato de integração da interface

**Integrante**
- Enviar pedido somente com início e término válidos; motivo opcional.
- Chamar a RPC de criação, nunca inserir diretamente na tabela.
- Listar somente os próprios pedidos, com período, motivo, status e resposta administrativa.
- Não oferecer edição ou exclusão de pedido após o envio nesta primeira versão.
- Exibir claramente que pedido pendente não altera a escala.

**Administrador**
- Listar pedidos pendentes e tratados, com nome do integrante, intervalo, motivo, data de envio e status.
- Aprovar ou recusar exigindo resposta administrativa.
- Chamar a RPC transacional de revisão, nunca atualizar status diretamente.
- Após aprovação, atualizar os dados carregados da agenda e apresentar quais participações foram liberadas.

**Disponibilidade e histórico**
- Montagem manual e geração automática devem filtrar por data do evento.
- Prévia automática deve filtrar candidatos individualmente por cada data.
- O banco deve ser a autoridade final e rejeitar qualquer atribuição incompatível.
- Agenda ativa não deve mostrar a participação suspensa.
- Histórico administrativo deve combinar participações ativas e snapshots arquivados, sem duplicar uma participação.

## Critérios mínimos antes de habilitar os formulários

1. Migration revisada com os bloqueios concorrentes e validação de data de evento.
2. RPCs com permissões restritas e testes de RLS.
3. Consultas de agenda, geração, montagem manual e histórico integradas.
4. Testes autorizados para pedido pendente, recusa, aprovação sem escala no período, aprovação com uma ou várias escalas, tentativa de escalar durante ausência, mudança de data de evento e retorno após o término.
5. Revisão do impacto no plano gratuito antes de qualquer operação; não habilitar recursos pagos nem aceitar cobrança.
6. Autorização explícita do usuário antes de executar qualquer migration no Supabase compartilhado.

Até que todos esses itens estejam concluídos, os campos da interface permanecem desabilitados.
