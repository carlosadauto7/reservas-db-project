# Demo ao vivo: concorrência na reserva de salas

Objetivo: mostrar **duas sessões simultâneas tentando reservar o mesmo horário na mesma sala**, com uma
falha por conflito, e provar que **quem decide é o banco** (EXCLUDE), não a aplicação.
As duas sessões chamam `criar_reserva`, como a aplicação faria.

## 1. Base conceitual (o que acontece por baixo)

- **Por que a segunda sessão espera.** O EXCLUDE é imposto por um índice GiST. O INSERT da sessão A já
  gravou a sua entrada nesse índice, mas A ainda não deu COMMIT. Quando B insere um período que sobrepõe,
  o índice acha uma entrada de uma transação **em andamento**. Ela pode virar conflito (COMMIT) ou sumir
  (ROLLBACK), então B não decide sozinha e **bloqueia até o fim da transação de A**. Por fora aparece em
  `pg_stat_activity` como `wait_event = transactionid`.
- **O que B recebe depois.** COMMIT de A: B acorda, revê o conflito e leva `exclusion_violation` (`23P01`),
  que `criar_reserva` traduz em **`RN010`**. ROLLBACK de A: o conflito some e o INSERT de B **conclui**.
  Se o conflito **já estava confirmado** quando B chega, B **não espera** e falha na hora.
- **Por que `SELECT` de verificação + `INSERT` na aplicação não serve.** O `SELECT` só enxerga dados
  confirmados: não vê a reserva pendente de A e responde "livre". Entre o `SELECT` e o `INSERT` nada é
  travado, e as duas reservas entram. Só o índice do EXCLUDE olha as transações pendentes de forma atômica.

> As duas sessões usam **usuários diferentes** (Ana e Beto). O trigger de limite trava a linha do usuário
> de quem reserva. Com o mesmo usuário nas duas sessões, B esperaria nesse lock, antes de chegar ao índice,
> e a demo mostraria o mecanismo errado.

## 2. Pré-requisitos

- Docker no ar: `docker compose up -d` (Postgres na porta 5440).
- Banco **descartável** com os scripts 01, 03, 04 e 05 aplicados. Use `reservas_test` (o `01_schema.sql`
  **apaga os dados**, nunca rode no banco principal com dados reais):

```bash
export DEMO_URL="postgresql://reservas:reservas@localhost:5440/reservas_test"
for f in 01_schema 03_exclude 04_triggers 05_functions; do psql "$DEMO_URL" -v ON_ERROR_STOP=1 -q -f sql/$f.sql; done
```

- Dois terminais lado a lado, rotulados **Sessão A** e **Sessão B**.

## 3. Preparação (uma vez, antes da banca chegar)

**Qualquer terminal** (cria dois usuários e uma sala só para a demo):

```bash
psql "$DEMO_URL" <<'EOF'
INSERT INTO usuario (nome, email, perfil) VALUES
  ('Demo Ana',  'demo_ana@ufpb.br',  'PROFESSOR'),
  ('Demo Beto', 'demo_beto@ufpb.br', 'PROFESSOR');
INSERT INTO sala (nome, tipo, capacidade) VALUES ('DEMO-LAB', 'LABORATORIO', 30);
EOF
```

Deve aparecer `INSERT 0 2` e `INSERT 0 1`.

**Abra as duas sessões** (`psql "$DEMO_URL"` em cada terminal) e, **em ambas**, carregue os ids:

```sql
SELECT id AS ana_id  FROM usuario WHERE email = 'demo_ana@ufpb.br'  \gset
SELECT id AS beto_id FROM usuario WHERE email = 'demo_beto@ufpb.br' \gset
SELECT id AS sala_id FROM sala    WHERE nome  = 'DEMO-LAB'          \gset
\echo ana=:ana_id beto=:beto_id sala=:sala_id
```

**Só na Sessão B**, para mostrar o tempo de espera e o código do erro:

```sql
\timing on
\set VERBOSITY verbose
```

> Com `VERBOSITY verbose` as linhas `CONTEXTO` e `LOCALIZAÇÃO` do erro aparecem; podem ser ignoradas. O que
> importa é a primeira linha: `ERROR:  RN010: ...`. O rótulo (`ERROR`/`ERRO`) depende do idioma do cliente.
> Os ids e os tempos abaixo variam a cada execução.

---

## 4. Cenários

### (a) A abre a transação, B espera, A dá COMMIT → B recebe `RN010`

| # | Sessão | Comando exato | O que deve aparecer |
|---|---|---|---|
| 1 | A | `BEGIN;` | `BEGIN` |
| 2 | A | `SELECT pg_backend_pid() AS pid_a \gset` e depois `\echo pid de A = :pid_a` | `pid de A = 18386` (o seu será outro) |
| 3 | A | `\set ini '2030-03-10 10:00+00'`<br>`\set fim '2030-03-10 12:00+00'`<br>`SELECT criar_reserva(:ana_id, :sala_id, :'ini', :'fim', 10, 'demo A');` | uma linha com o id da reserva (ex.: `29`). **A reserva existe, mas NÃO foi confirmada.** |
| 4 | B | `\set ini '2030-03-10 10:00+00'`<br>`\set fim '2030-03-10 12:00+00'`<br>`SELECT criar_reserva(:beto_id, :sala_id, :'ini', :'fim', 10, 'demo B');` | **nada**: o cursor fica parado, sem voltar ao prompt. B está esperando. |
| 5 | A | `SELECT pid, state, wait_event_type, wait_event, pg_blocking_pids(pid) AS bloqueada_por FROM pg_stat_activity WHERE datname = current_database() AND wait_event_type = 'Lock';` | 1 linha: `wait_event_type = Lock`, `wait_event = transactionid`, `bloqueada_por = {18386}` (o pid de A). |
| 6 | A | `COMMIT;` | `COMMIT` |
| 7 | B | *(nada a digitar)* | o erro aparece na hora: `ERROR:  RN010: A sala NN já está reservada neste horário.` + `DICA:  Escolha outro horário ou outra sala.` e `Time: ~NNNN ms` (o tempo que B ficou esperando). |
| 8 | B | `SELECT r.id, u.email, r.status FROM reserva r JOIN usuario u ON u.id = r.usuario_id WHERE r.sala_id = :sala_id AND r.periodo && tstzrange('2030-03-10 00:00+00', '2030-03-11 00:00+00');` | **1 linha**: só a reserva de `demo_ana@ufpb.br`, `ATIVA`. |

**Pontos de print**
- **[PRINT 1], antes do COMMIT:** depois do passo 4: A com o id devolvido (passo 3) e B parada sem prompt.
- **[PRINT 2], durante a espera:** passo 5: a linha de `pg_stat_activity` com `transactionid` e `bloqueada_por`.
- **[PRINT 3], depois do erro:** passo 7: o `RN010` e o `Time:` de vários segundos, com o passo 8 mostrando 1 só reserva.

**O que dizer à banca:** *"A reserva da Ana ainda não foi confirmada, mas já ocupa o índice do EXCLUDE.
O Beto não falhou na hora nem passou: ficou esperando, porque o banco só sabe se há conflito quando a
Ana decidir. Com o COMMIT, o conflito virou real e o Beto recebeu RN010. Quem decidiu foi o banco."*

### (b) igual, mas A dá ROLLBACK → B passa

Use outro dia, para não colidir com o cenário (a).

| # | Sessão | Comando exato | O que deve aparecer |
|---|---|---|---|
| 1 | A | `BEGIN;` | `BEGIN` |
| 2 | A | `\set ini '2030-03-11 10:00+00'`<br>`\set fim '2030-03-11 12:00+00'`<br>`SELECT criar_reserva(:ana_id, :sala_id, :'ini', :'fim', 10, 'demo A');` | id da reserva (ex.: `31`), ainda não confirmada |
| 3 | B | `\set ini '2030-03-11 10:00+00'`<br>`\set fim '2030-03-11 12:00+00'`<br>`SELECT criar_reserva(:beto_id, :sala_id, :'ini', :'fim', 10, 'demo B');` | **nada**: B espera |
| 4 | A | `ROLLBACK;` | `ROLLBACK` |
| 5 | B | *(nada a digitar)* | a linha com **o id da reserva de B** (ex.: `32`) e `Time: ~NNNN ms` |
| 6 | B | `SELECT r.id, u.email, r.status FROM reserva r JOIN usuario u ON u.id = r.usuario_id WHERE r.sala_id = :sala_id AND r.periodo && tstzrange('2030-03-11 00:00+00', '2030-03-12 00:00+00');` | **1 linha**: só `demo_beto@ufpb.br`, `ATIVA` (a de A foi desfeita). |

**Pontos de print**
- **[PRINT 1], antes do ROLLBACK:** passo 3: B parada.
- **[PRINT 2], depois:** passo 5: B com o id devolvido e o tempo de espera, e o passo 6 com 1 só linha.

**O que dizer à banca:** *"Mesmo cenário, mas a Ana desistiu. Com o ROLLBACK a entrada dela some do índice, não
há mais conflito, e o Beto conclui. Sem conflito confirmado, não há erro. O resultado depende do que a
transação da Ana decidir."*

### (c) horários diferentes na mesma sala (encostados) → B NÃO espera

Reservas `[10h,12h)` e `[12h,14h)`: o intervalo é fechado à esquerda e aberto à direita, então **não se sobrepõem**.

| # | Sessão | Comando exato | O que deve aparecer |
|---|---|---|---|
| 1 | A | `BEGIN;` | `BEGIN` |
| 2 | A | `\set ini '2030-03-12 10:00+00'`<br>`\set fim '2030-03-12 12:00+00'`<br>`SELECT criar_reserva(:ana_id, :sala_id, :'ini', :'fim', 10, 'demo A');` | id da reserva (ex.: `33`), não confirmada |
| 3 | B | `\set ini '2030-03-12 12:00+00'`<br>`\set fim '2030-03-12 14:00+00'`<br>`SELECT criar_reserva(:beto_id, :sala_id, :'ini', :'fim', 10, 'demo B');` | **volta na hora** com o id de B (ex.: `34`) e `Time:` de **poucos milissegundos** |
| 4 | A | `COMMIT;` | `COMMIT` |
| 5 | B | `SELECT r.id, u.email, r.status, r.periodo FROM reserva r JOIN usuario u ON u.id = r.usuario_id WHERE r.sala_id = :sala_id AND r.periodo && tstzrange('2030-03-12 00:00+00', '2030-03-13 00:00+00') ORDER BY r.periodo;` | **2 linhas**: Ana `[10h,12h)` e Beto `[12h,14h)`, ambas `ATIVA`. |

**Pontos de print**
- **[PRINT 1], durante:** passo 3: B respondeu na hora, com A ainda sem COMMIT, e o `Time:` curto.
- **[PRINT 2], depois:** passo 5: as duas reservas.

**O que dizer à banca:** *"O EXCLUDE só bloqueia quando os períodos se sobrepõem na mesma sala. Aqui os
horários se encostam sem se sobrepor, então o Beto não espera nem falha. O banco não impede mais do que a
regra exige, e a espera só acontece quando há conflito possível."*

### (d) mesma sala e horário, mas a primeira reserva é cancelada antes → B passa

Aqui o conflito está **confirmado** (sem transação pendente), e depois deixa de existir.

| # | Sessão | Comando exato | O que deve aparecer |
|---|---|---|---|
| 1 | A | `\set ini '2030-03-13 10:00+00'`<br>`\set fim '2030-03-13 12:00+00'`<br>`SELECT criar_reserva(:ana_id, :sala_id, :'ini', :'fim', 10, 'demo A') AS reserva_a \gset`<br>`\echo reserva de A criada e confirmada: :reserva_a` | `reserva de A criada e confirmada: 35` (confirmada: sem BEGIN, o comando se confirma sozinho) |
| 2 | B | `\set ini '2030-03-13 10:00+00'`<br>`\set fim '2030-03-13 12:00+00'`<br>`SELECT criar_reserva(:beto_id, :sala_id, :'ini', :'fim', 10, 'demo B');` | **erro imediato**: `ERROR:  RN010: A sala NN já está reservada neste horário.` com `Time:` de **poucos ms** (sem espera: o conflito já está confirmado). |
| 3 | A | `SELECT cancelar_reserva(:reserva_a, :ana_id);` | uma linha vazia (a function devolve `void`) |
| 4 | B | *(repete o comando do passo 2)* `SELECT criar_reserva(:beto_id, :sala_id, :'ini', :'fim', 10, 'demo B');` | agora **passa**: id de B (ex.: `37`) e `Time:` curto |
| 5 | B | `SELECT r.id, u.email, r.status FROM reserva r JOIN usuario u ON u.id = r.usuario_id WHERE r.sala_id = :sala_id AND r.periodo && tstzrange('2030-03-13 00:00+00', '2030-03-14 00:00+00') ORDER BY r.id;` | **2 linhas**: Ana `CANCELADA` e Beto `ATIVA`. |
| 6 | B (opcional) | `SELECT operacao, status_anterior, status_novo FROM log_reserva WHERE reserva_id = :reserva_a ORDER BY id;` | `CRIADA` e depois `CANCELADA` (`ATIVA` → `CANCELADA`): a auditoria do cancelamento. |

**Pontos de print**
- **[PRINT 1], antes de cancelar:** passo 2: o erro imediato.
- **[PRINT 2], depois:** passo 4: B passando, e o passo 5 com a Ana `CANCELADA` e o Beto `ATIVA`.

**O que dizer à banca:** *"Contraste com o cenário (a): lá o Beto esperou, porque o conflito dependia de uma
transação pendente. Aqui o conflito já estava confirmado, então a falha foi imediata. Depois que a Ana
cancelou, o horário foi liberado: o EXCLUDE tem `WHERE status = 'ATIVA'`, então reserva cancelada não ocupa a
sala. O cancelamento também ficou registrado no log."*

---

## 5. Limpeza (ao terminar, e entre ensaios)

Feche as transações abertas (`COMMIT;` ou `ROLLBACK;` nas duas sessões) e, em qualquer terminal:

```bash
psql "$DEMO_URL" <<'EOF'
DELETE FROM log_reserva WHERE reserva_id IN
  (SELECT r.id FROM reserva r JOIN sala s ON s.id = r.sala_id WHERE s.nome = 'DEMO-LAB');
DELETE FROM reserva WHERE sala_id = (SELECT id FROM sala WHERE nome = 'DEMO-LAB');
DELETE FROM sala    WHERE nome = 'DEMO-LAB';
DELETE FROM usuario WHERE email IN ('demo_ana@ufpb.br', 'demo_beto@ufpb.br');
EOF
```

**Para ensaiar de novo, rode a Limpeza e a Preparação (seção 3).** Sem isso: reservar os mesmos horários dá
`RN010` imediato (os de um ensaio anterior continuam lá), e a Ana ou o Beto podem bater no limite de 3 reservas
futuras (`RN001`).

## 6. Se algo não sair como esperado

- **B não espera, passa na hora no cenário (a):** o EXCLUDE não existe nesse banco. Confira com
  `\d reserva` (deve listar `reserva_sem_sobreposicao_ex`) ou reaplique `sql/03_exclude.sql`.
- **B fica esperando e nunca acorda:** A esqueceu de dar `COMMIT`/`ROLLBACK`. Digite na Sessão A.
- **Erro `RN001` inesperado:** sobrou reserva de um ensaio anterior. Rode a Limpeza e a Preparação.
- **"current transaction is aborted":** um erro dentro de `BEGIN` deixa a transação inválida. Digite
  `ROLLBACK;` e recomece o cenário.
- **Erro de variável (`:ana_id` sem valor):** as linhas `\gset` não foram executadas nessa sessão. Repita a seção 3.

## 7. Resultado documentado

Execução de referência (PostgreSQL 16.14 em Docker, banco `reservas_test`, 2026-12-04). Os tempos variam
conforme quanto A demora para confirmar.

| Cenário | Sessão B | Tempo em B | Resultado final no horário |
|---|---|---|---|
| (a) A pendente, depois COMMIT | espera, depois `RN010` | ~3 000 ms | 1 reserva ATIVA (de A) |
| (b) A pendente, depois ROLLBACK | espera, depois conclui | ~2 000 ms | 1 reserva ATIVA (de B) |
| (c) horários encostados | passa direto | ~5 ms | 2 reservas ATIVAS |
| (d) conflito já confirmado | `RN010` imediato | ~4 ms | A `CANCELADA`, depois B `ATIVA` (~7 ms) |

No cenário (a), em `pg_stat_activity`: `wait_event_type = Lock`, `wait_event = transactionid`,
`pg_blocking_pids` = pid da Sessão A. **Sem o EXCLUDE**, a mesma sequência deixa B passar em ~60 ms e a sala
fica **reservada duas vezes** (verificado pelo script automático, que falha nesse caso).

## 8. Versão automática

Os cenários (a) e (b) rodam sem digitar nada, com duas sessões `psql` reais:

```bash
bash sql/tests/concorrencia_conflito.sh
```

Saída esperada: `PASS` nos dois cenários (exit 0). Se o EXCLUDE for removido, o script falha (exit 1).
Só roda em banco cujo nome termina em `_test`, e remove os dados temporários ao final.
