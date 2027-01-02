# Matriz de testes — restauração segura do backup integral

**Escopo:** matriz de segurança e testes da restauração por mesclagem. Existe uma primeira RPC versionada na branch de desenvolvimento, mas ela ainda não foi aplicada ao Supabase real nem conectada à interface. A restauração continua indisponível no aplicativo.

**Ambiente obrigatório:** PostgreSQL 16 descartável, isolado do Supabase compartilhado pela produção e pelo Preview. Usar exclusivamente dados fictícios.

## Regra de restauração

- Inserir somente registros ausentes.
- Preservar integralmente registros já existentes, inclusive IDs, timestamps, snapshots, históricos e exclusões lógicas.
- Não atualizar, substituir ou apagar registros existentes.
- Se houver conflito de identidade, conteúdo ou relacionamento, interromper a operação.
- Validar o arquivo e sua integridade antes de iniciar gravações.
- Executar todas as inserções em uma única transação; qualquer erro deve produzir rollback integral.
- Não importar credenciais nem registros de `auth.users`. Os perfis em `user_profiles` só podem ser restaurados se a conta Auth referenciada já existir; caso contrário, abortar sem alterações.
- Não alterar a política de custo zero, não exigir serviços pagos e não publicar em produção.

## Matriz de cenários

| ID | Cenário | Preparação | Resultado obrigatório |
|---|---|---|---|
| RST-01 | Backup íntegro com registros ausentes | Banco vazio compatível e backup fictício válido | Inserir todos os registros elegíveis, preservando IDs e valores |
| RST-02 | Mesclagem parcial | Banco contém parte dos registros, backup contém os mesmos mais registros novos | Inserir somente os ausentes; preservar os existentes |
| RST-03 | Registro existente idêntico | Mesmo ID e mesmo conteúdo no banco e no backup | Tratar como já existente, sem UPDATE |
| RST-04 | Mesmo ID com conteúdo diferente | Um registro tem mesmo ID, mas ao menos um campo difere | Abortar e rollback integral |
| RST-05 | Conflito de chave única | IDs diferentes, mas mesma chave única, por exemplo `roles.name` | Abortar e rollback integral |
| RST-06 | Conflito de atribuição | IDs diferentes para a mesma combinação `(event_id, member_id, role_id)` | Abortar e rollback integral |
| RST-07 | Conflito de função do integrante | Chave composta `(member_id, role_id)` já existe com outra identidade/representação | Abortar e rollback integral |
| RST-08 | Referência estrangeira ausente | Registro depende de evento, integrante, função ou pedido que não existe no backup nem no banco | Abortar e rollback integral |
| RST-09 | Perfil sem conta Auth | `user_profiles.id` não existe em `auth.users` | Abortar; não criar conta nem credenciais; rollback integral |
| RST-10 | Histórico e exclusão lógica | Backup contém solicitações tratadas/canceladas, snapshots e integrantes com `deleted_at` | Preservar status, motivos, timestamps, snapshots e exclusões lógicas |
| RST-11 | Falha após algumas inserções | Injetar erro deliberado no meio da transação | Nenhuma inserção da tentativa permanece |
| RST-12 | Backup sem tabela ou com contagem incorreta | Remover uma tabela ou adulterar `counts` | Rejeitar antes de gravar |
| RST-13 | Checksum ausente ou inválido | Remover ou alterar `integrity`/conteúdo | Rejeitar antes de gravar |
| RST-14 | Formato/versão desconhecidos | Alterar `format` ou `schema_version` | Rejeitar antes de gravar |
| RST-15 | Repetição do mesmo backup | Restaurar o mesmo backup duas vezes | Segunda execução não duplica nem modifica registros |
| RST-16 | Backup com dados adicionais válidos | Banco contém registros que não estão no backup | Preservar os registros adicionais do banco; nunca apagar |

## Tabelas cobertas

A suíte deve verificar as 11 tabelas exportadas:

1. `roles`
2. `members`
3. `events`
4. `user_profiles`
5. `member_roles`
6. `assignments`
7. `absence_period_requests`
8. `absence_swap_requests`
9. `absence_event_assignment_archive`
10. `absence_period_assignment_archive`
11. `assignment_write_operations`

## Verificações transversais obrigatórias

- Conferir contagens antes e depois por tabela.
- Comparar os registros preexistentes antes/depois e provar que nenhum foi alterado.
- Conferir todas as FKs e chaves únicas relevantes.
- Verificar a preservação de IDs, timestamps, snapshots, estados, motivos e campos de exclusão lógica.
- Em todo cenário de falha, comparar um snapshot pré-teste com o estado posterior e provar igualdade total.
- Confirmar que a operação não executa DELETE nem UPDATE sobre dados existentes.
- Não usar dados reais do Supabase em fixtures, testes ou logs.

## Ordem de dependências para planejar a inserção

A ordem final deve respeitar as FKs efetivas do schema. Como orientação inicial: `roles`, `members` e `events`; depois `member_roles` e tabelas dependentes; `user_profiles` somente quando a conta Auth referenciada já existir; por fim os arquivos históricos e a tabela técnica, respeitando suas referências reais. A ordem não substitui a validação das constraints do banco.

## Critério de aprovação

A matriz só será considerada aprovada quando cada cenário tiver um teste automatizado reproduzível no PostgreSQL descartável e os resultados forem confirmados em CI. Até lá, restauração permanece indisponível. Nenhum teste desta matriz autoriza restaurar dados reais ou publicar em produção.


## Implementação técnica em desenvolvimento

A migration `20261231170000_add_full_backup_restore.sql` contém a RPC administrativa `admin_restore_full_backup(text,text)`. Ela ainda não foi aplicada ao projeto Supabase real.

A RPC:
- recebe o payload compacto e o checksum SHA-256 separadamente;
- recalcula o SHA-256 no PostgreSQL usando `pgcrypto` antes de gravar;
- exige exatamente o envelope e as 11 tabelas esperadas, com contagens correspondentes;
- valida os campos de cada linha contra as colunas reais da tabela;
- insere apenas registros ausentes e compara o conteúdo de registros já existentes;
- aborta em conflito de ID, chave única, FK, Auth ou regra de negócio;
- não importa `auth.users` nem permite criar novos perfis administradores;
- trata o ciclo `members.deleted_by` / `user_profiles.member_id` inserindo membros novos com `deleted_by` temporariamente nulo e completando somente essas linhas recém-inseridas;
- preserva snapshots e vínculos históricos de integrantes excluídos sem desligar constraints;
- mantém ativa a regra que impede uma atribuição conflitante com ausência aprovada;
- usa uma configuração transacional temporária para os gatilhos que normalmente recalculam snapshots ou bloqueiam vínculos históricos. O modo é restaurado antes do retorno;
- não executa DELETE e não atualiza registros preexistentes.

### Testes de integração da RPC

O arquivo `tests/postgres/restore-rpc-integration.sql` usa exclusivamente identidades e dados fictícios. Inclui:
- ciclo de FKs entre integrantes e perfis;
- repetição idempotente;
- conflito de mesmo ID com conteúdo diferente;
- checksum inválido;
- perfil sem identidade Auth;
- rollback após falha tardia de FK;
- bloqueio de usuário não administrador;
- preservação de vínculos e snapshots de integrantes excluídos;
- confirmação de que os gatilhos normais continuam ativos após a chamada;
- rejeição e rollback de atribuição em período de ausência aprovada;
- prevenção de criação de novo administrador e verificação de permissões.

**Status:** testes automatizados da restauração aprovados no GitHub Actions para o commit de implementação `40016c04c6e8bafc82ac47a5a78fb9fe2a727180`, execução `53009125444`. Todas as etapas passaram: preparação do PostgreSQL descartável, exportação, aplicação da RPC de restauração, integração, contratos das 11 tabelas e limpeza do ambiente. Os testes de ausência prolongada (`53008833265`) e PostgreSQL de ausências/exclusão lógica (`53008833390`) também passaram para a versão de código que preparou o frontend. A preparação local do payload e checksum está coberta por testes, mas permanece sem chamada à RPC; a entrada de arquivo continua desabilitada. A aprovação comprova o comportamento no PostgreSQL descartável, não uma restauração de dados reais. Ainda é necessária autorização expressa antes de aplicar a migration no Supabase real, habilitar a interface, usar Preview com banco compartilhado ou publicar em produção.
