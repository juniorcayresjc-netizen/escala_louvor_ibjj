# Ausência prolongada — plano técnico (rascunho)

## Objetivo e regras

- O integrante solicita um período com data inicial e final.
- A solicitação fica pendente até um administrador aprovar ou recusar.
- Enquanto estiver pendente, a disponibilidade e as escalas não mudam.
- Quando aprovada, o integrante fica indisponível para novas escalas em todo o intervalo.
- Participações já atribuídas em eventos dentro do intervalo deixam de ocupar a vaga ativa; a função fica livre para o administrador designar outra pessoa.
- A participação original deve permanecer registrada para auditoria. Não apagar o histórico.
- Fora do intervalo, o integrante permanece disponível normalmente.
- Solicitações e decisões devem ter autor, datas e resposta administrativa registrados.

## Leitura da implementação atual

- A ausência existente em `absence_swap_requests` está vinculada a um `event_id` e a uma participação específica; ela não representa um intervalo de datas.
- A tela administrativa atual lista os pedidos dessa tabela.
- A agenda administrativa carrega diretamente `assignments`; a agenda do integrante usa a RPC `get_my_schedule_details()`.
- Portanto, apenas esconder nomes no navegador não seria suficiente: a regra de disponibilidade precisa ser aplicada também no banco para impedir novas atribuições e manter o mesmo resultado para todos os usuários.

## Arquitetura proposta

1. Criar uma entidade própria para períodos de ausência, sem reaproveitar o modelo de ausência por evento.
2. Registrar início, término, integrante, usuário solicitante, status, decisão administrativa e timestamps.
3. Criar um registro de auditoria para cada participação retirada de uma escala por uma ausência aprovada. Guardar pelo menos o ID original da participação, evento, integrante, função, datas e referência à solicitação de ausência.
4. Na aprovação, executar uma operação transacional no banco: validar o pedido, registrar as participações afetadas na auditoria, liberar as vagas ativas e marcar a solicitação como aprovada. Se qualquer etapa falhar, nenhuma etapa deve ficar parcialmente aplicada.
5. Atualizar a consulta de disponibilidade usada na montagem/geração de escalas para excluir integrantes com ausência aprovada que cubra a data do evento.
6. Atualizar as consultas das agendas e do histórico para não apresentar a participação suspensa como escala ativa, mas permitir que administradores consultem a participação original no histórico.
7. Ao término do intervalo, a condição de indisponibilidade deixa de valer pela própria comparação de datas; não é necessário job, cron ou serviço pago.

## Ponto importante sobre as participações existentes

A tabela atual `assignments` exige um integrante em cada registro. Para liberar uma vaga sem perder a participação original, a proposta é arquivar a participação original em uma tabela de auditoria e retirar o registro ativo de `assignments` durante a aprovação. Se o administrador escolher outro integrante, a nova atribuição será registrada normalmente e a auditoria continuará preservando quem estava originalmente escalado.

## Etapas de implementação

- Etapa A — preparar a migration SQL e as funções transacionais como arquivos na branch de desenvolvimento; nada será executado no Supabase nesta etapa.
- Etapa B — preparar a interface de solicitação para integrante e a visualização/decisão administrativa.
- Etapa C — revisar as políticas RLS, permissões e consultas afetadas.
- Etapa D — apresentar a migration, as políticas e os impactos para aprovação explícita antes de qualquer execução no projeto Supabase compartilhado.
- Etapa E — somente depois da autorização, aplicar em ambiente apropriado e testar com dados de teste autorizados. Não fazer merge nem publicar em produção sem autorização separada.

## Restrições

- Não alterar dados existentes nem executar SQL no Supabase durante a preparação.
- Não fazer deploy, merge ou alteração na branch principal.
- Preservar histórico; não excluir integrantes, eventos ou registros históricos.
- Manter a solução dentro dos recursos gratuitos existentes; não habilitar serviços pagos, cron externo ou add-ons.
- A aprovação administrativa deve ser atômica no banco, evitando estados parcialmente atualizados.
