# Configuração do Supabase — Escala de Louvor

Esta pasta contém a primeira versão do esquema do banco de dados.

## Estado atual

- O arquivo `schema.sql` foi preparado e versionado na branch `desenvolvimento/escala-louvor`.
- **O banco ainda não foi criado nem configurado.** O SQL não foi executado em nenhuma conta Supabase.
- A aplicação publicada continua usando `localStorage`; nenhum dado existente foi migrado ou alterado.

## Próximos passos

1. Criar um projeto no [Supabase](https://supabase.com/).
2. Abrir **SQL Editor** no painel do projeto.
3. Copiar o conteúdo de `schema.sql` e executar.
4. Configurar autenticação por e-mail e criar a conta inicial do administrador.
5. Cadastrar o perfil do administrador e associar os integrantes aos respectivos usuários.
6. Integrar o frontend ao Supabase usando apenas a chave pública (anon/publishable) no navegador e mantendo qualquer chave secreta exclusivamente no servidor.
7. Implementar cache offline e sincronização, preservando backup e migração dos dados locais.

## Segurança

As tabelas têm Row Level Security (RLS). Administradores podem gerenciar os dados. Integrantes autenticados podem consultar o diretório e somente as escalas em que estão escalados. A política atual não permite que integrantes alterem escalas.

Antes de usar com dados reais, revisar as políticas e testar os acessos com uma conta de administrador e duas contas de integrantes diferentes.
