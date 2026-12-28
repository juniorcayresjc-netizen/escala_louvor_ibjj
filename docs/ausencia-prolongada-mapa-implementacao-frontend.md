# Ausência prolongada — mapa de implementação do frontend

Status: levantamento técnico na branch `desenvolvimento/usuarios-acessos`. Documento de preparação; não ativa a funcionalidade nem altera o banco.

## Componentes atuais e mudanças necessárias

### 1. Montagem manual — `populateAssignmentMembers()`

Hoje a lista é filtrada por integrante ativo e função vinculada. A função não recebe a data do evento; por isso não consegue aplicar a regra de ausência por período.

Mudança necessária:
- Receber a data do evento (ou o objeto evento).
- Filtrar também os períodos aprovados que cubram aquela data.
- Atualizar a lista quando evento ou função mudar.
- Revalidar a seleção no envio do formulário.
- Manter o tratamento de erro do banco como autoridade final.

### 2. Geração recorrente — `generateAutomaticSchedules(event)`

A geração produz uma lista de eventos com datas individuais e depois distribui integrantes. A elegibilidade precisa ser calculada para cada data, não para o intervalo inteiro da geração.

Mudança necessária:
- Carregar uma lista de períodos aprovados antes de gerar a prévia.
- Para cada data gerada, construir o conjunto de integrantes ativos, com a função necessária e sem ausência naquela data.
- Se não houver candidato, deixar a vaga sem integrante e informar a função/data; não reutilizar alguém indisponível.
- Preservar regras já existentes de distribuição e equilíbrio entre integrantes.

### 3. Prévia automática — `renderAutomaticPreview()`

Hoje as opções são montadas apenas por status e função. Isso pode permitir que a edição manual da prévia escolha alguém indisponível.

Mudança necessária:
- Calcular opções usando a data do evento da linha.
- Não mostrar integrantes em ausência aprovada na data.
- Antes de salvar, validar novamente todas as linhas; não confiar apenas no seletor.
- Se a lista de opções ficar vazia, manter a vaga aberta e explicar o motivo.

### 4. Salvamento — `saveAssignmentToCloud(event, member, role)`

Hoje a função grava diretamente em `assignments` depois de validar vínculo com a função.

Mudança necessária:
- Manter validação de vínculo.
- Não tratar uma consulta frontend de disponibilidade como proteção suficiente.
- A trigger/RPC final no banco deve bloquear a atribuição se houver ausência aprovada, inclusive em chamadas diretas ou concorrentes.
- Exibir mensagem amigável quando o banco rejeitar por ausência.

### 5. Carregamento de escalas — `loadCloudEvents()`

Hoje as escalas ativas são compostas diretamente de `events` e `assignments`. Após aprovação, a transação do banco deve deixar em `assignments` somente as participações ativas; o arquivo de auditoria não deve ser reinserido na agenda.

Mudança necessária:
- Manter agenda operacional baseada nas participações ativas.
- Não mesclar arquivo de ausência em `db.events[].assignments`.
- Tratar snapshots arquivados em uma consulta separada, exclusiva do histórico administrativo.

### 6. Histórico — `renderHistory()`

Hoje o histórico usa eventos e assignments carregados. Isso não recupera as participações liberadas por ausência.

Mudança necessária:
- Buscar snapshots arquivados para o intervalo/filtro selecionado.
- Apresentar integrante, função, evento, data e indicação “Vaga liberada por ausência prolongada”.
- Evitar duplicidade entre uma participação ativa e um snapshot.
- Não depender de joins atuais para reconstruir dados históricos; usar os snapshots preservados.

### 7. Solicitações administrativas — `renderAdminRequests()`

Hoje a consulta administrativa lê apenas `absence_swap_requests`.

Mudança necessária:
- Carregar pedidos de troca/ausência existentes e pedidos de ausência prolongada em consultas separadas.
- Identificar claramente tipo e intervalo.
- Para pedidos pendentes, oferecer aprovar/recusar com resposta administrativa obrigatória.
- Chamar exclusivamente a RPC de decisão transacional; nunca atualizar status diretamente pela interface.
- Atualizar agenda e histórico após sucesso.

### 8. Área do integrante

A interface de solicitação prolongada já foi adicionada ao `index.html`, mas permanece com fieldset e botão desabilitados.

Antes de habilitar:
- Carregar e exibir somente os pedidos do próprio integrante.
- Enviar datas e motivo pela RPC de criação.
- Não permitir que o navegador envie member_id ou user_id como autoridade.
- Exibir status pendente e resposta administrativa.
- Explicar que um pedido pendente não altera a agenda.

## Ordem segura de desenvolvimento

1. Fechar o contrato e a revisão da migration, sem executá-la.
2. Preparar funções frontend isoladas para interpretar intervalos de ausência, com testes locais puros e sem chamadas ao Supabase.
3. Preparar consultas e componentes de leitura ainda desativados, sem gravar dados.
4. Integrar montagem manual e geração automática somente quando o schema/RPC estiver aprovado e disponível.
5. Integrar agenda e histórico com os dados de produção somente após autorização específica.
6. Habilitar envio e decisão apenas depois da migration aplicada com autorização, revisão de RLS e testes controlados.

## Limites mantidos

- Não executar SQL, migrations, RPCs ou alterações de schema no Supabase.
- Não criar solicitações reais de teste nem modificar dados existentes.
- Não habilitar os formulários.
- Não fazer merge, deploy ou publicação.
- Não usar serviços pagos, cron externo ou add-ons.
