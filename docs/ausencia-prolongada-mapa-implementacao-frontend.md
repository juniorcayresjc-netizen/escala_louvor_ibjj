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


## Conferência do código atual — pontos concretos encontrados

A leitura de `script.js` confirmou os seguintes pontos de integração (levantamento estático, sem executar o app):

- `populateAssignmentMembers()` está na linha aproximada 1928 e filtra apenas `status === "Ativo"` e função. O evento atual está disponível por `currentEventId`, então a data pode ser obtida do evento, mas a função também precisa falhar de forma fechada se os períodos aprovados não tiverem sido carregados.
- `openAssignments()` configura a mudança de função e chama o filtro; será necessário atualizar o filtro também quando a data/evento mudar e revalidar a escolha no envio.
- `generateAutomaticSchedules()` monta equipes para várias datas. A distribuição especial de domingo/quinta-feira copia a equipe de domingo para quinta-feira. Essa cópia não pode ignorar uma ausência que comece ou termine entre as duas datas: cada atribuição copiada precisa ser revalidada para a data da quinta-feira.
- Há regras especiais de dupla/rodízio (incluindo integrantes identificados pelo nome) no gerador. A elegibilidade por ausência precisa ser aplicada antes dessas regras, para impedir que uma exceção de rodízio reinsira integrante indisponível.
- `renderAutomaticPreview()` atualmente oferece opções apenas por status e função. A edição da prévia pode reintroduzir uma pessoa indisponível mesmo que a geração inicial seja corrigida.
- O botão `auto-save` monta todos os eventos e atribuições em lote. Antes de inserir eventos, deve validar todas as escolhas por data; a proteção definitiva continua sendo o banco. Se o banco rejeitar qualquer atribuição, a rotina de compensação precisa ser revisada para não apagar dados que não foram criados naquela operação.
- `saveEventToCloud()` atualiza a data do evento diretamente. A trigger planejada para mudança de data é necessária para cobrir esse caminho e qualquer atualização externa.
- `loadCloudEvents()` monta a agenda a partir de `events` e `assignments`; o arquivo histórico de ausências deverá ser carregado separadamente, sem recolocar participações arquivadas na agenda ativa.
- `renderHistory()` atualmente exibe somente participações carregadas em `db.events[].assignments`; precisará unir os snapshots de ausência ao histórico, mantendo a marcação de liberação.

### Condição para integração segura

Não basta adicionar um array global de períodos com valor padrão vazio. Se a consulta falhar, estiver incompleta ou o schema ainda não existir, o sistema deve bloquear a montagem/geração/salvamento de novas atribuições nessa sessão, ou manter explicitamente o recurso desativado; nunca interpretar falha de carregamento como “nenhuma ausência”.

A revisão acima identifica onde o frontend precisará mudar, mas não implementa nem ativa essas mudanças. A interface permanece desabilitada até que o backend tenha sido testado em banco isolado e autorizado no ambiente compartilhado.


## Helper de validação fail-closed preparado

Foi ajustado `script.js` para que as funções auxiliares não interpretem uma consulta ausente como “nenhuma ausência”:

- `isMemberUnavailableOnDate()` agora exige que a lista de períodos seja um array; se ela não foi carregada, lança erro explícito.
- `getAvailableMembersForDate()` aplica a mesma exigência antes de devolver integrantes elegíveis.
- Novo helper puro `validateAssignmentsAgainstAbsence()` valida cada atribuição pela data própria do evento e retorna o primeiro conflito encontrado. Isso permite validar individualmente eventos de domingo, quinta-feira e qualquer outra data, inclusive na prévia antes de salvar.

Os testes em `tests/absence-period.test.cjs` foram ampliados para cobrir lista não carregada, lista vazia carregada, atribuições em datas distintas, e dados incompletos.

**Importante:** esses helpers ainda não estão ligados às telas nem à geração automática. O frontend continua desabilitado para ausência prolongada; o helper não substitui a proteção do banco. A tentativa de executar os testes nesta sessão não foi possível porque o ambiente não conseguiu acessar GitHub pela rede. Não declarar os novos testes aprovados até uma execução real do workflow ou local.


## Integração inicial com períodos aprovados — 28/12/2026

Preparada na branch `desenvolvimento/usuarios-acessos`, sem escrita no Supabase:

- O carregamento administrativo consulta `absence_period_requests` e seleciona apenas `member_id`, `start_date`, `end_date` e `status` dos pedidos aprovados.
- A leitura usa paginação ordenada, evitando o limite padrão de 1.000 linhas do Data API.
- O carregamento é fail-closed: se a consulta falhar, a lista fica indisponível e o diretório administrativo não é marcado como pronto.
- A geração automática remove da prévia participantes com ausência aprovada na data exata; as funções removidas são registradas como vagas abertas e informadas na prévia.
- A edição da prévia e o salvamento validam contra a mesma lista carregada, sem usar array vazio artificial.
- A montagem manual filtra integrantes indisponíveis pela data do evento e revalida a seleção antes da chamada de gravação.
- A regra de quinta-feira considera a exceção do par Jairo/Tiane quando uma ausência aprovada cobre uma das duas datas da mesma semana.

Testes adicionais preparados para geração com ausência, ausência somente na quinta, filtro de opções e falha fechada. A execução dos workflows ainda precisa ser conferida para o commit mais recente.

### Ainda pendente

- Abrir/gerenciar pedidos de ausência prolongada na área do integrante e na administração; os formulários continuam desabilitados.
- Mostrar participações arquivadas no histórico administrativo, com snapshot e marcação de vaga liberada.
- Validar se consultas e tela de agenda ativa apresentam corretamente eventos sem assignments ativos.
- Revisar vagas abertas para que o administrador possa preenchê-las diretamente na prévia, se essa interação for desejada.
- Testar no navegador em ambiente de preview, sem gravar dados reais.
- Não habilitar o recurso nem publicar até concluir as etapas acima e obter autorização específica para deploy.


### Verificação automatizada — 28/12/2026

A leitura de ausências foi atualizada para ocorrer novamente antes de gerar a prévia, salvar o lote e abrir a montagem manual, reduzindo o risco de usar uma lista desatualizada durante a sessão.

Workflows concluídos com sucesso:

- Gerador automático, SHA `361b66105df4873b27b28c149eb412c793369c7a`, run `52412645221`: 16 testes aprovados, 0 falhas.
- Ausência prolongada (helpers), mesmo SHA, run `52412645206`: 18 testes aprovados, 0 falhas.
- Sintaxe e API centralizada, SHA `5862f7924f8f0da24fcd61e41973c6e1f63ef2bf`, run `52412626447`: `node --check script.js` e testes da API aprovados.

O teste de integração de frontend é automatizado e estático; não substitui validação visual no navegador. Nenhum pedido, evento, integrante ou assignment foi criado ou alterado no Supabase durante esta etapa. O total de solicitações na tabela de ausência foi consultado apenas de forma agregada e retornou zero.

**Status desta etapa:** leitura real dos períodos aprovados conectada ao frontend administrativo; geração, prévia, validação, montagem manual e salvamento protegidos com fail-closed. O módulo de solicitação/decisão, histórico de participações arquivadas e revisão completa da agenda ainda não estão prontos. A interface continua desabilitada e nada foi publicado.


## Fluxos de solicitação, análise e histórico preparados — 28/12/2026

Na branch `desenvolvimento/usuarios-acessos`, foram conectados os componentes de interface às RPCs já instaladas:

- Área do integrante: formulário de período/motivo chama `create_absence_period_request`; a lista própria consulta os pedidos e mostra status e resposta. O navegador não envia `member_id` nem `user_id` como autoridade.
- Área administrativa: lista pedidos, mostra integrante/período/motivo e permite aprovar ou recusar com resposta obrigatória por meio de `review_absence_period_request`. Não há UPDATE direto da tabela de pedidos.
- Após uma decisão, o frontend atualiza períodos aprovados, recarrega eventos/participações e atualiza o histórico.
- Histórico administrativo: consulta `absence_period_assignment_archive` em páginas, usa os snapshots originais e marca cada participação como “Vaga liberada por ausência prolongada”.
- Painel: o contador de solicitações pendentes soma pedidos de troca/ausência por evento e pedidos de ausência prolongada.
- As listagens de pedidos e períodos usam paginação para não depender do limite padrão de 1.000 linhas.

Validação automatizada para o código da interface:

- Run `52412981125`, SHA `ad1f3730e242685a1f9d88ca44c692819849a4e0`: 21 testes de ausência/UI aprovados, 0 falhas.
- Run `52413056012`, SHA `05a2c17275dc786150ea559d4067c9582b2ba739`: 21 testes de ausência/UI aprovados, 0 falhas.
- Run `52413056041`, mesmo SHA: sintaxe JavaScript e testes da API centralizada aprovados.
- Run `52413056236`, mesmo SHA: testes do gerador automático aprovados.

**Limite importante:** estes são testes automatizados e inspeção estática. Não foram criados pedidos reais nem aprovadas ausências no banco compartilhado; a tabela continua sem registros. Ainda falta um teste ponta a ponta controlado no preview, que gravaria dados reais e por isso exigirá autorização específica. Não houve deploy, merge ou alteração em `main`; a interface preparada existe somente na branch de desenvolvimento.


### Ajustes finais da etapa — 29/12/2026

- A agenda do integrante agora é recarregada do banco ao voltar para a aba e periodicamente enquanto o app está aberto. Assim, quando uma ausência é aprovada e as participações são removidas, o evento deixa de aparecer na agenda do integrante sem depender de logout/login.
- As listagens de pedidos do integrante e da administração foram paginadas.
- A aprovação administrativa exige confirmação explícita, explica que a participação será retirada da agenda ativa e preservada no histórico, e limita a resposta a 2.000 caracteres.
- O schema real foi consultado em modo somente leitura; os nomes e tipos das colunas usados pelas telas coincidem com as tabelas instaladas.

Validação final desta rodada:

- Run `52413418615`, SHA `7fe0661c0b89fef98e8c55d3094447952ccbfea6`: 24 testes de ausência/UI aprovados, 0 falhas.
- Run `52413408571`, SHA `2091815d46b467fe92f2a7b4ca8aacdc5733b113`: sintaxe JavaScript e testes da API centralizada aprovados.
- Run `52413408611`, mesmo SHA: testes do gerador automático aprovados.
- Run `52413408752`, mesmo SHA: testes de ausência aprovados.

Vercel foi inspecionado somente para leitura: não há deployment novo desta branch após o último deployment antigo registrado, e nenhum deployment de produção foi criado nesta etapa. O projeto continua sem publicação desta interface.


### Preparação do teste ponta a ponta — 28/12/2026

A solicitação de continuidade foi recebida e foram feitas apenas verificações de leitura antes de qualquer teste com dados reais.

- A equipe Vercel está no plano Hobby. A documentação oficial confirma que Hobby é gratuito, não permite cobrança por uso excedente e pausa o uso quando limites gratuitos são excedidos. Fonte: https://vercel.com/docs/plans/hobby e https://vercel.com/docs/limits.
- A consulta dos deployments mostrou 100 registros no intervalo móvel de 24 horas, atingindo o limite diário de 100 deployments do plano Hobby. Não foi criado outro deployment para não tentar contornar/forçar o limite.
- O último deployment disponível da branch está 83 commits atrás do HEAD atual; portanto, não serve como preview da versão que contém a interface de ausência.
- Leitura no Supabase confirmou `absence_period_requests = 0`, `absence_period_assignment_archive = 0` e `pending_requests = 0`. Nenhum pedido nem participação arquivada foi criado.
- O integrante fictício de teste “Testes” possui escalas futuras; aprovar uma ausência de teste mudaria atribuições reais da base compartilhada, mesmo sendo um perfil fictício. Essa etapa ficará para quando o preview correto estiver disponível e será limitada a um intervalo de teste controlado, com verificação de restauração/arquivo.

**Bloqueio atual:** aguardar a janela móvel de 24 horas liberar capacidade de deployment no Hobby. Depois, criar somente um preview da branch `desenvolvimento/usuarios-acessos` (sem produção), validar a interface, e então executar o teste ponta a ponta autorizado com o integrante fictício. Nenhuma mudança de plano, add-on, compra ou cobrança será feita.
