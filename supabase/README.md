# Supabase — Escala de Louvor

O Supabase fornece autenticação, banco PostgreSQL e operações protegidas utilizadas pelo aplicativo.

## Arquitetura atual

- O frontend conecta-se ao projeto Supabase configurado em `supabaseClient.js`.
- O navegador usa somente a chave pública (publishable). Nunca coloque uma Secret key ou credencial de serviço no frontend.
- O banco utiliza Row Level Security (RLS) e funções RPC para operações administrativas e de integrante.
- A autenticação é feita pelo Supabase Auth.
- O aplicativo não é mais baseado somente em `localStorage`; os dados operacionais são persistidos no Supabase.

## Organização desta pasta

- `migrations/`: alterações SQL versionadas do banco. Cada arquivo representa uma mudança que deve ser revisada e aplicada de forma controlada.
- `drafts/`: scripts históricos/rascunhos usados como base para alguns testes automatizados. Não são uma sequência de migração pronta para execução no projeto compartilhado.
- `README.md`: esta documentação.

## Segurança e operação

1. Não adicione chaves secretas, tokens ou senhas a arquivos versionados.
2. Não execute migrações no projeto Supabase compartilhado apenas para testar.
3. Revise a ordem, as dependências e o estado atual do schema antes de qualquer aplicação.
4. Teste alterações SQL em PostgreSQL temporário primeiro.
5. Preserve RLS e confira as permissões `EXECUTE` das funções RPC.
6. Não remova tabelas, funções, políticas ou dados sem autorização explícita.
7. Alterações no banco compartilhado exigem autorização específica e separada.

## Testes automatizados

O workflow `.github/workflows/absence-period-postgres-tests.yml` prepara um PostgreSQL 16 descartável, aplica fixtures e scripts de teste, e então aplica as três migrações versionadas mais recentes:

- Cancelamento de ausência aprovada.
- Salvamento atômico de evento e funções obrigatórias.
- Validação do rodízio no salvamento de escalas em lote.

O teste `tests/postgres/production-migrations-smoke.sql` verifica a presença das estruturas e RPCs, além das permissões de execução. A execução ocorre somente no serviço PostgreSQL temporário do GitHub Actions; não usa a URL nem credenciais do projeto Supabase compartilhado.

Os arquivos em `drafts/` são pré-requisitos de fixture para reproduzir a base de teste. Não os execute manualmente no projeto Supabase.
