# Ausência prolongada — revisão de integração do frontend

Revisão feita na branch `desenvolvimento/usuarios-acessos`. Nenhum código de produção ou banco foi alterado nesta revisão.

## Pontos atuais identificados

1. **Montagem manual de escala** — `populateAssignmentMembers()` filtra integrantes apenas por `status === "Ativo"` e função cadastrada. Será necessário aplicar também a indisponibilidade por período para a data do evento.
2. **Geração automática** — `generateAutomaticSchedules()` monta as equipes usando o cadastro de integrantes e suas funções. A regra de ausência deve ser aplicada em cada data gerada, não somente no formulário de montagem manual.
3. **Prévia automática** — `renderAutomaticPreview()` oferece seletores de integrantes ativos por função. A lista precisa respeitar a data da escala de cada linha, e a validação final precisa impedir que uma escolha manual reintroduza integrante indisponível.
4. **Salvamento** — `saveAssignmentToCloud()` grava diretamente em `assignments`. A proteção no banco é indispensável para impedir gravações fora da interface ou concorrentes.
5. **Agenda administrativa e agenda do integrante** — `loadCloudEvents()` carrega diretamente `assignments`; `get_my_schedule_details()` também consulta participações ativas. A implementação precisa mostrar somente escalas ativas e consultar o arquivo histórico em uma visão administrativa separada.
6. **Histórico atual** — `renderHistory()` usa os eventos e participações carregados de `assignments`. Como a proposta arquiva e retira participações ativas, o histórico precisará combinar as participações normais com o arquivo de ausência, preservando o nome, a função e a escala original.
7. **Solicitações administrativas** — `renderAdminRequests()` lista atualmente apenas `absence_swap_requests`. A tela precisará incluir os pedidos de ausência prolongada, com análise e resposta administrativa.

## Ajustes necessários no rascunho SQL antes de qualquer aplicação

- Rever a função que aprova: além de arquivar e remover atribuições, deve validar novamente o vínculo, status pendente e ausência de conflito no momento da decisão.
- Definir a política de exclusão/alteração/cancelamento de pedidos e o comportamento de períodos passados.
- Definir proteção contra alteração de data de um evento para dentro de um período já aprovado. O trigger proposto em `assignments` protege inserções/atualizações de participação, mas não cobre sozinho mudanças posteriores em `events.event_date`.
- Revisar concorrência entre a aprovação da ausência, montagem manual e salvamento de escala. A validação precisa ser garantida no banco, não apenas no navegador.
- A proposta de arquivar e remover `assignments` preserva os dados em uma tabela própria, mas exige que o histórico administrativo consulte essa tabela. Não deve ser considerada pronta até essa integração estar implementada e testada.
- Revisar privilégios e RLS de todas as tabelas e funções, incluindo quem pode chamar as RPCs e quais campos podem ser alterados por cada perfil.

## Próxima implementação segura

Preparar a camada de interface e consultas para a nova entidade, mas manter a funcionalidade desabilitada enquanto a migration não for revisada e aplicada com autorização. Não criar solicitações de teste nem alterar registros reais no Supabase. Não publicar nem fazer merge.
