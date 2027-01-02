# Ausência prolongada — arquitetura segura v2

Status: análise técnica baseada no código da branch de desenvolvimento e em consultas estritamente somente-leitura ao Supabase. Não é migration e não altera o banco.

## Decisão

**Não aplicar a migration atual.** O rascunho existente não oferece uma garantia suficientemente demonstrada de serialização entre aprovação de ausência, gravação de participações e mudança de data de evento. A integração da interface também não deve ser habilitada ainda.

## Evidências da aplicação atual

- A montagem manual grava participações diretamente em `assignments`.
- A geração automática insere eventos e, em uma operação separada, insere as participações diretamente em lote em `assignments`.
- O salvamento de eventos altera `events.event_date` diretamente.
- A RLS atual permite escrita em `assignments` e `events` somente para administradores; integrantes têm leitura.
- A tabela `assignments` tem FK para `events` com ON DELETE CASCADE, FK para `members` com ON DELETE CASCADE, FK para `roles` e unicidade por `(event_id, member_id, role_id)`.
- A tabela `absence_swap_requests` mantém FKs para integrantes e evento; a exclusão de evento já tem um trigger que preserva solicitações.
- O schema atual não tem triggers de proteção de ausência prolongada em `assignments` ou `events`.

Esses pontos foram lidos no repositório e confirmados por consultas de metadados somente-leitura. Nenhuma linha de negócio foi lida ou alterada.

## Arquitetura necessária antes da migration

### 1. Centralizar escrita de participações

Não é suficiente adicionar um trigger e manter vários caminhos de escrita independentes sem uma estratégia de bloqueio comprovada.

A proposta é criar uma RPC administrativa para inserir/alterar participações, e adaptar:
- montagem manual;
- geração automática em lote;
- qualquer outra rotina que grave ou altere `assignments`.

A RPC deve validar a sessão e o perfil admin, verificar vínculo membro/função, validar evento e data, e efetuar a gravação atomicamente. As permissões diretas de INSERT/UPDATE para `authenticated` só poderão ser reduzidas depois que todos os caminhos da aplicação estiverem migrados e testados. Não remover permissões antes disso.

### 2. Ordem de bloqueio única

O desenho transacional precisa documentar e implementar uma ordem global de bloqueio compatível com:
- gravação de participações;
- alteração da data de evento;
- aprovação de ausência;
- exclusão/alteração de evento.

A ordem não pode ser escolhida isoladamente por trigger. Em especial, o caminho de aprovação não pode segurar o bloqueio do integrante e depois esperar por um evento enquanto outro caminho segura o evento e espera pelo integrante.

A estratégia final deve ser testada com duas ou mais sessões PostgreSQL concorrentes, incluindo repetição suficiente para detectar deadlocks e janelas de corrida. Testes unitários JavaScript não substituem esses testes.

### 3. Aprovação transacional e auditoria

A aprovação deve, na mesma transação:
1. validar admin e pedido ainda pendente;
2. bloquear o integrante usando o protocolo global;
3. rejeitar período aprovado sobreposto;
4. identificar as participações do integrante dentro do intervalo;
5. gravar snapshots completos, incluindo IDs e valores descritivos;
6. verificar correspondência exata entre participações-alvo e snapshots;
7. somente então liberar as vagas e marcar o pedido como aprovado.

O arquivo deve sobreviver à exclusão posterior de evento, integrante ou função. A agenda ativa não pode voltar a exibir snapshots como participações correntes.

### 4. Segurança de funções e RLS

Antes de criar as RPCs:
- validar o proprietário efetivo de cada função;
- usar `SECURITY INVOKER` sempre que possível;
- justificar individualmente qualquer `SECURITY DEFINER`;
- fixar `search_path` vazio e qualificar objetos;
- revogar EXECUTE de PUBLIC/anon e conceder somente o necessário;
- revisar grants de tabela e policies separadamente;
- garantir que integrante não consiga escolher `user_id`, `member_id`, status, resposta, revisor ou timestamps;
- garantir que integrante só consulte os próprios pedidos e não consulte snapshots administrativos.

A documentação atual do Supabase alerta que `SECURITY DEFINER` executa com privilégios do proprietário e que grants e RLS são verificações distintas. Referência: https://supabase.com/docs/guides/database/functions e https://supabase.com/docs/guides/database/postgres/row-level-security.

## Integração de frontend — ordem obrigatória

1. Adicionar carregamento explícito de períodos aprovados, com estado `loading/ready/error`; falha ou ausência de schema deve bloquear ações que dependem da disponibilidade.
2. Implementar envio de pedido via RPC e leitura dos próprios pedidos.
3. Implementar painel admin e decisão via RPC transacional.
4. Filtrar montagem manual pela data do evento e validar novamente no envio.
5. Filtrar cada evento da geração automática pela própria data, inclusive a quinta-feira copiada do domingo.
6. Filtrar as opções de edição da prévia e validar a prévia inteira antes de salvar.
7. Manter a agenda ativa baseada somente em assignments ativas.
8. Unir snapshots ao histórico administrativo, com identificação clara de liberação por ausência.
9. Revalidar no banco como autoridade final.

A UI existente permanece desabilitada até backend, consultas, permissões e testes estarem prontos.

## Matriz mínima de testes de banco

- pedido pendente e recusado não alteram agenda;
- aprovação sem escalas no período;
- aprovação com uma e com várias participações;
- falha proposital ao arquivar aborta tudo;
- nova participação durante ausência é recusada;
- mudança da data de evento para dentro da ausência é recusada;
- mudança para fora do período é permitida;
- concorrência entre aprovação e INSERT/UPDATE de assignment;
- concorrência entre aprovação e mudança de data;
- operações concorrentes em eventos diferentes não causam deadlock;
- pedidos sobrepostos;
- tentativas de INSERT/UPDATE direto por integrante;
- tentativa de leitura de pedido/snapshot de outro integrante;
- histórico após exclusão posterior do evento;
- disponibilidade antes, durante e depois do período;
- limites de texto, datas passadas, períodos inválidos e duplicidade.

## Limites e próximos bloqueios

- Este documento não autoriza execução no Supabase.
- Não foi possível executar PostgreSQL isolado nesta sessão; portanto, nenhum teste concorrente de banco pode ser declarado aprovado.
- Não executar migration enquanto os testes de concorrência e a revisão de privilégios não puderem ser feitos.
- Não habilitar formulários, fazer merge ou publicar antes da aprovação do backend e da validação completa.
- Manter o projeto dentro do plano gratuito, sem serviços, extensões ou add-ons pagos.
