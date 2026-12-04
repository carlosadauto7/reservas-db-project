# Sistema de Reserva de Salas e Laboratórios

Projeto de Banco de Dados (UFPB, 2026.2), feito em dupla. PostgreSQL 16 com uma aplicação-casca em
Python (psycopg, sem ORM).

**Regra de ouro:** a aplicação **não** valida conflito de horário, limite de reservas nem capacidade.
Tudo isso é responsabilidade do banco (constraints, `EXCLUDE`, triggers e functions).

## Estrutura

```
sql/            scripts numerados (01_schema.sql, 03_exclude.sql, ...)
sql/tests/      suítes de teste (*_test.sql) e scripts de concorrência (*.sh)
app/            aplicação-casca em Python
docs/           der.md (DER e decisões), 3fn.md (justificativa de 3FN),
                demo_concorrencia.md (roteiro da demo ao vivo)
docker-compose.yml
```

## Subir o banco

```bash
docker compose up -d
psql "postgresql://reservas:reservas@localhost:5440/reservas" -c "select version();"
```

O Postgres sobe na porta **5440** do host (5432 costuma estar ocupada por outros bancos locais).
Usuário, senha e banco: `reservas` (apenas para desenvolvimento).

## Ordem de aplicação dos scripts

| Ordem | Script | O que faz |
|---|---|---|
| 1 | `sql/01_schema.sql` | tabelas, chaves, CHECKs (**apaga e recria tudo**) |
| 2 | `sql/02_seed_base.sql` | dados-base e carga (a cargo da Pessoa B; ainda não existe) |
| 3 | `sql/03_exclude.sql` | `EXCLUDE` que impede reservas ativas sobrepostas na mesma sala |
| 4 | `sql/04_triggers.sql` | limite de reservas (BEFORE) e auditoria em `log_reserva` (AFTER) |
| 5 | `sql/05_functions.sql` | `criar_reserva` e `cancelar_reserva` (`SECURITY DEFINER`) |

```bash
for f in 01_schema 03_exclude 04_triggers 05_functions; do
  psql "postgresql://reservas:reservas@localhost:5440/reservas" -v ON_ERROR_STOP=1 -q -f sql/$f.sql
done
```

- O `01_schema.sql` faz `DROP ... CASCADE`: rodá-lo de novo apaga os dados. Os scripts seguintes são
  idempotentes.
- A role `app_reservas` deve existir **antes** do `05_functions.sql` (ou reaplique os `GRANT EXECUTE`
  depois). As functions revogam `EXECUTE` de `PUBLIC`, e só ela deve poder executá-las.
- Na carga de dados é permitido `ALTER TABLE reserva DISABLE TRIGGER trg_reserva_limite` (reabilite
  depois). O `EXCLUDE` não pode ser desligado, e a capacidade só é validada em `criar_reserva`.

## Testes

**Os testes só rodam em bancos cujo nome termina em `_test`.** Eles recriam o schema e apagam dados; cada
arquivo tem uma trava que aborta se o banco não terminar em `_test`. O banco principal (`reservas`) nunca
deve ser usado.

Criar o banco de testes (uma vez):

```bash
psql "postgresql://reservas:reservas@localhost:5440/reservas" -c "CREATE DATABASE reservas_test;"
```

Rodar as suítes (a partir da raiz do repositório). Cada uma aplica os scripts de que precisa:

```bash
export TEST_URL="postgresql://reservas:reservas@localhost:5440/reservas_test"

psql "$TEST_URL" -f sql/tests/01_schema_test.sql      # tabelas e restrições
psql "$TEST_URL" -f sql/tests/03_exclude_test.sql     # EXCLUDE (sobreposição)
psql "$TEST_URL" -f sql/tests/04_triggers_test.sql    # limite e auditoria
psql "$TEST_URL" -f sql/tests/05_functions_test.sql   # criar/cancelar reserva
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
