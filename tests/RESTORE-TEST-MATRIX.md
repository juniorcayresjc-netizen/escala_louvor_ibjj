# Matriz de testes — restauração segura do backup integral

**Escopo:** especificar e preparar testes para futura restauração por mesclagem. Este documento não implementa nem executa restauração.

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
