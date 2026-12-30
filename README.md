# ♪ Escala de Louvor

Aplicação web para gestão de escalas de músicos e cantores de igrejas.

## Funcionalidades

- Cadastro e gestão de integrantes, funções e eventos.
- Montagem manual e geração automática de escalas.
- Regras de rodízio e validação de disponibilidade.
- Configuração de funções obrigatórias por evento.
- Solicitações de ausência e troca, com análise administrativa.
- Perfis de administrador e integrante.
- Histórico, filtros, impressão e recursos de backup.

## Arquitetura

- Interface: HTML, CSS e JavaScript.
- Backend e autenticação: Supabase.
- Publicação dos ambientes: Vercel.
- O navegador utiliza somente a chave pública (publishable) do Supabase, configurada em `supabaseClient.js`. Chaves secretas não devem ser adicionadas ao frontend.
- As operações protegidas são validadas por políticas RLS e funções RPC no banco.

## Desenvolvimento

O projeto é uma aplicação web estática, sem etapa de compilação obrigatória. Para desenvolvimento local, sirva os arquivos por um servidor HTTP local e abra `index.html`.

A configuração do cliente Supabase está em `supabaseClient.js`. Não publique credenciais secretas nem dados de produção em arquivos versionados.

## Banco de dados e migrações

- `supabase/migrations/`: migrações SQL versionadas que descrevem alterações aplicadas ao banco.
- `supabase/drafts/`: rascunhos e artefatos históricos usados no desenvolvimento; não devem ser tratados como migrações prontas para reaplicação.
- `tests/postgres/`: fixtures e testes SQL executados em uma instância PostgreSQL temporária pelos workflows do GitHub Actions.
- `supabase/README.md`: orientações e limites para trabalhar com o banco.

As migrações devem ser revisadas e testadas em banco descartável. Não execute arquivos SQL no projeto Supabase compartilhado sem autorização explícita e conferência do estado atual.

## Testes automatizados

Os workflows em `.github/workflows/` executam testes JavaScript, verificações da Edge Function e testes PostgreSQL. O workflow PostgreSQL aplica os rascunhos necessários para montar o cenário de teste e, em seguida, aplica as migrações versionadas em um banco temporário.

## Ambientes

O Preview da Vercel é destinado à validação das alterações da branch de desenvolvimento. A produção deve permanecer separada e não deve ser atualizada sem autorização explícita.

## Custo e segurança

Priorize ferramentas e recursos gratuitos. Não inclua chaves secretas, tokens, senhas ou dados pessoais em commits, logs ou documentação.
