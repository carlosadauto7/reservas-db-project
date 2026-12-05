# Sistema de Reserva de Salas e Laboratórios

Projeto de Banco de Dados (UFPB, 2026.2), feito em dupla. PostgreSQL 16 com uma aplicação-casca em
Python (psycopg, sem ORM).

**Regra de ouro:** a aplicação **não** valida conflito de horário, limite de reservas nem capacidade.
Tudo isso é responsabilidade do banco (constraints, `EXCLUDE`, triggers e functions).

## Estrutura

```
sql/            scripts numerados (01_schema.sql, 03_exclude.sql, ...)
sql/tests/      suítes de teste (*_test.sql), instalador e scripts de concorrência
app/            aplicação-casca em Python (psycopg, sem ORM)
docs/           der.md (DER conceitual e lógico e decisões), 3fn.md (justificativa de 3FN),
                demo_concorrencia.md (roteiro da demo ao vivo),
                prints/ (prints do EXPLAIN ANALYZE antes/depois e testes de concorrência)
docker-compose.yml
```

## Subir o banco

```bash
docker compose up -d
psql "postgresql://reservas:reservas@localhost:5440/reservas" -c "select version();"
```

O Postgres sobe na porta **5440** do host (5432 costuma estar ocupada por outros bancos locais).
Usuário, senha e banco: `reservas` (apenas para desenvolvimento).

## Instalação completa (do zero)

```bash
export DB_URL="postgresql://reservas:reservas@localhost:5440/reservas"
psql "$DB_URL" -v ON_ERROR_STOP=1 -f sql/00_install.sql
```

> **Não use `psql -1`** com o instalador: o `07_carga.sql` abre transação própria para desligar e
> religar o trigger de limite com segurança.

O `00_install.sql` aplica, nesta ordem:

| Ordem | Script | O que faz | Responsável |
|---|---|---|---|
| 1 | `sql/01_schema.sql` | tabelas, chaves, CHECKs, DOMAIN (**apaga e recria tudo**) | A |
| 2 | `sql/03_exclude.sql` | `EXCLUDE` que impede reservas ativas sobrepostas na mesma sala | A |
| 3 | `sql/04_triggers.sql` | limite de 3 reservas futuras (BEFORE) e auditoria (AFTER) | A |
| 4 | `sql/02_seed_base.sql` | 57 usuários, 24 salas, 8 recursos, 88 vínculos | B |
| 5 | `sql/05_functions.sql` | `criar_reserva` e `cancelar_reserva` (`SECURITY DEFINER`) | A |
| 6 | `sql/06_views.sql` | `v_agenda_dia` e `v_reservas_usuario` | B |
| 7 | `sql/07_carga.sql` | 10.000 reservas sintéticas, sem sobreposição | B |
| 8 | `sql/08_ocupacao.sql` | `taxa_ocupacao` e `mv_ocupacao_mensal` + índice único | B |
| 9 | `sql/10_indices.sql` | índices de reservas por usuário e auditoria | B |
| 10 | `sql/11_role.sql` | role `app_reservas` e privilégios mínimos | B |
| — | `REFRESH MATERIALIZED VIEW mv_ocupacao_mensal` | atualiza a matview após a carga | B |

`09_consultas.sql` é analítico (não instala nada) e pode ser rodado depois da instalação.

### Instalação manual (script por script)

```bash
for f in 01_schema 03_exclude 04_triggers 02_seed_base 05_functions \
         06_views 07_carga 08_ocupacao 10_indices 11_role; do
  psql "$DB_URL" -v ON_ERROR_STOP=1 -q -f sql/$f.sql || exit 1
done
psql "$DB_URL" -c "REFRESH MATERIALIZED VIEW mv_ocupacao_mensal;"
```

- O `01_schema.sql` faz `DROP ... CASCADE`: rodá-lo de novo apaga os dados. Os scripts seguintes são
  idempotentes.
- A role `app_reservas` é criada no **11_role.sql**, depois do `05_functions.sql`. O 05 apenas avisa que
  a role ainda não existe; o 11 concede `EXECUTE` no final. Se você rodar o 05 depois do 11, os
  `GRANT` continuam válidos.
- Na carga de dados é permitido `ALTER TABLE reserva DISABLE TRIGGER trg_reserva_limite` (reabilite
  depois). O `EXCLUDE` não pode ser desligado, e a capacidade só é validada em `criar_reserva`.

## Consultas analíticas

```bash
psql "$DB_URL" -v ON_ERROR_STOP=1 -f sql/09_consultas.sql
```

O arquivo traz as cinco consultas: JOIN (1), GROUP BY/HAVING (2), subconsulta (3), CTE (4) e window
function (5). As três primeiras são da Pessoa A; as duas últimas, da Pessoa B.

## Aplicação

```bash
python3 -m venv .venv
.venv/bin/pip install -r app/requirements.txt
export DATABASE_URL="postgresql://app_reservas:app_reservas_dev@localhost:5440/reservas"
.venv/bin/python app/main.py
```

Menu:

```
1 - Agenda de uma sala em um dia
2 - Criar reserva
3 - Cancelar reserva
4 - Relatório de ocupação por sala/mês
0 - Sair
```

A aplicação conecta como `app_reservas` e só usa as views, a matview e as functions. Ela **não** lê
tabelas e **não** valida conflito/limite/capacidade: apenas repassa o SQLSTATE do banco.

## Testes

**Os testes só rodam em bancos cujo nome termina em `_test`.** Eles recriam o schema e apagam dados; cada
arquivo tem uma trava que aborta se o banco não terminar em `_test`. O banco principal (`reservas`) nunca
deve ser usado.

Criar o banco de testes (uma vez):

```bash
psql "postgresql://reservas:reservas@localhost:5440/reservas" -c "CREATE DATABASE reservas_test;"
```

### Suíte completa da Pessoa B

```bash
export TEST_URL="postgresql://reservas:reservas@localhost:5440/reservas_test"
bash sql/tests/run_b.sh
```

O `run_b.sh` roda, em ordem: `02_seed_test`, `06_views_test`, `07_carga_test`, `08_ocupacao_test`,
`09_consultas_test`, `10_indices_test`, `11_role_test` e `00_install_test.sh`.

### Suítes individuais

```bash
# Pessoa A
psql "$TEST_URL" -f sql/tests/01_schema_test.sql      # tabelas e restrições (56 casos)
psql "$TEST_URL" -f sql/tests/03_exclude_test.sql     # EXCLUDE (24 casos)
psql "$TEST_URL" -f sql/tests/04_triggers_test.sql    # limite e auditoria (60 casos)
psql "$TEST_URL" -f sql/tests/05_functions_test.sql   # criar/cancelar reserva (72 casos)

# Pessoa B
psql "$TEST_URL" -f sql/tests/02_seed_test.sql        # seed (21 casos)
psql "$TEST_URL" -f sql/tests/06_views_test.sql       # views (17 casos)
psql "$TEST_URL" -f sql/tests/07_carga_test.sql       # carga (20 casos)
psql "$TEST_URL" -f sql/tests/08_ocupacao_test.sql    # ocupação (19 casos)
psql "$TEST_URL" -f sql/tests/09_consultas_test.sql   # consultas (17 casos)
psql "$TEST_URL" -f sql/tests/10_indices_test.sql     # índices e EXPLAIN (14 casos)
psql "$TEST_URL" -f sql/tests/11_role_test.sql        # role e privilégios (32 casos)

# Instalação do zero + reaplicação
bash sql/tests/00_install_test.sh
```

Cada suíte termina com `TODOS OS CASOS PASSARAM` ou falha com erro (exit diferente de 0).

### Scripts de concorrência

Usam duas sessões `psql` reais e dão veredito `PASS`/`FAIL` por exit code (0 = PASS, 1 = FAIL, 2 =
pré-requisito ou trava). Exigem um banco `_test` com os scripts 01, 03, 04 e 05 já aplicados:

```bash
for f in 01_schema 03_exclude 04_triggers 05_functions; do psql "$TEST_URL" -v ON_ERROR_STOP=1 -q -f sql/$f.sql; done

bash sql/tests/concorrencia_limite.sh     # corrida do limite de 3 reservas (lock na linha do usuário)
bash sql/tests/concorrencia_cancelar.sh   # dois cancelamentos simultâneos (FOR UPDATE)
bash sql/tests/concorrencia_conflito.sh   # mesma sala e horário: espera, COMMIT/ROLLBACK
```

Para outra conexão, use `DB_URL=... bash sql/tests/<script>.sh`. O roteiro da demo ao vivo, para dois
terminais, está em [`docs/demo_concorrencia.md`](docs/demo_concorrencia.md).

## Erros de negócio (SQLSTATE `RN001` a `RN014`)

A aplicação deve decidir pelo **código**, não pelo texto da mensagem.

| Código | Regra | Origem |
|---|---|---|
| `RN001` | limite de 3 reservas ativas futuras por usuário | trigger `trg_reserva_limite` |
| `RN002` | usuário inexistente | `criar_reserva`, `cancelar_reserva` |
| `RN003` | usuário inativo | `criar_reserva`, `cancelar_reserva` |
| `RN004` | sala inexistente | `criar_reserva` |
| `RN005` | sala inativa | `criar_reserva` |
| `RN006` | período inválido (fim ≤ início, nulo ou infinito) | `criar_reserva` |
| `RN007` | início não está no futuro | `criar_reserva` |
| `RN008` | participantes ≤ 0 ou nulo | `criar_reserva` |
| `RN009` | participantes acima da capacidade da sala | `criar_reserva` |
| `RN010` | sala já reservada neste horário (EXCLUDE) | `criar_reserva` |
| `RN011` | reserva inexistente | `cancelar_reserva` |
| `RN012` | sem permissão (só o dono ou um ADMIN cancela) | `cancelar_reserva` |
| `RN013` | reserva já cancelada | `cancelar_reserva` |
| `RN014` | reserva já iniciada (só se cancela ATIVA e futura) | `cancelar_reserva` |

O status da reserva só aceita `ATIVA` ou `CANCELADA`.

## Convenções

- Nomes em `snake_case`; tabelas no **singular** (`usuario`, `sala`, `reserva`).
- Scripts SQL **numerados** (`01_`, `02_`, ...), idempotentes sempre que possível.
- **Uma mudança de esquema = um novo script numerado**, avisado à dupla no mesmo dia. Não se edita um
  script já aplicado pela outra pessoa.
- Cada script tem sua suíte em `sql/tests/NN_nome_test.sql`, com casos que devem funcionar e casos que devem
  falhar.
