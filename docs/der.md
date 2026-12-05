# DER (Conceitual e Lógico) — Sistema de Reserva de Salas e Laboratórios

> Status: **aprovado** (com 3 ajustes: log usa DOMAIN nullable; sem CONCLUIDA; `ativo/ativa/criado_em/registrado_em` NOT NULL DEFAULT).

## 1. DER Conceitual (Modelo Entidade-Relacionamento)

No nível **conceitual**, representamos apenas as **entidades do domínio**, seus atributos essenciais e os **relacionamentos de negócio** (sem chaves estrangeiras, sem tipos físicos do PostgreSQL e sem tabela associativa — o relacionamento `N:N` entre `SALA` e `RECURSO` aparece diretamente com o atributo de relacionamento `quantidade`):

```mermaid
erDiagram
    USUARIO ||--o{ RESERVA : "realiza (1,1) : (0,N)"
    SALA    ||--o{ RESERVA : "recebe (1,1) : (0,N)"
    SALA    }o--o{ RECURSO : "possui [quantidade] (0,N) : (0,N)"
    RESERVA ||--o{ LOG_RESERVA : "registra evento (1,1) : (0,N)"

    USUARIO {
        string nome
        string email
        string perfil
        bool ativo
        datetime criado_em
    }
    SALA {
        string nome
        string tipo
        int capacidade
        string localizacao
        bool ativa
    }
    RECURSO {
        string nome
    }
    RESERVA {
        intervalo periodo
        string status
        int num_participantes
        string finalidade
        datetime criado_em
    }
    LOG_RESERVA {
        string operacao
        string status_anterior
        string status_novo
        json detalhe
        datetime registrado_em
    }
```

**Leitura conceitual das cardinalidades:**
- Um **Usuário** realiza de `0` a `N` **Reservas**; cada **Reserva** pertence a exatamente `1` **Usuário**.
- Uma **Sala** recebe de `0` a `N` **Reservas**; cada **Reserva** ocupa exatamente `1` **Sala**.
- Uma **Sala** possui de `0` a `N` **Recursos**, e um **Recurso** pode equipar de `0` a `N` **Salas** (`N:N`), com o atributo de relacionamento **`quantidade`**.
- Uma **Reserva** gera de `0` a `N` registros de **Log de Reserva**; cada **Log** refere-se a exatamente `1` **Reserva**.

---

## 1.1 DER Lógico (Modelo Relacional)

Na passagem do modelo conceitual para o **DER lógico**, resolvemos o relacionamento `N:N` criando a tabela associativa `sala_recurso` com PK composta `(sala_id, recurso_id)`, definimos chaves primárias substitutas (`bigint GENERATED ALWAYS AS IDENTITY`), chaves estrangeiras (`FK`), domínios (`status_reserva`) e tipos físicos do PostgreSQL (`tstzrange`, `timestamptz`, `jsonb`):

```mermaid
erDiagram
    usuario ||--o{ reserva : "faz"
    sala    ||--o{ reserva : "é reservada em"
    sala    ||--o{ sala_recurso : "possui"
    recurso ||--o{ sala_recurso : "equipa"
    reserva ||--o{ log_reserva : "gera"

    usuario {
        bigint id PK
        text nome "NOT NULL"
        text email UK "NOT NULL"
        text perfil "ALUNO | PROFESSOR | ADMIN"
        boolean ativo "NOT NULL DEFAULT true"
        timestamptz criado_em "NOT NULL DEFAULT now()"
    }
    sala {
        bigint id PK
        text nome UK "NOT NULL"
        text tipo "SALA | LABORATORIO"
        integer capacidade "CHECK > 0"
        text localizacao
        boolean ativa "NOT NULL DEFAULT true"
    }
    recurso {
        bigint id PK
        text nome UK "NOT NULL"
    }
    sala_recurso {
        bigint sala_id PK, FK
        bigint recurso_id PK, FK
        integer quantidade "CHECK > 0"
    }
    reserva {
        bigint id PK
        bigint sala_id FK "NOT NULL"
        bigint usuario_id FK "NOT NULL"
        tstzrange periodo "NOT NULL"
        status_reserva status "ATIVA | CANCELADA"
        integer num_participantes "CHECK > 0"
        text finalidade
        timestamptz criado_em "NOT NULL DEFAULT now()"
    }
    log_reserva {
        bigint id PK
        bigint reserva_id FK "NOT NULL"
        text operacao "CRIADA | ALTERADA | CANCELADA"
        status_reserva status_anterior "nullable"
        status_reserva status_novo "nullable"
        jsonb detalhe
        timestamptz registrado_em "NOT NULL DEFAULT now()"
    }
```

Leitura das cardinalidades (notação pé-de-galinha):
- Um usuário faz **0..N** reservas; cada reserva pertence a **exatamente 1** usuário.
- Uma sala recebe **0..N** reservas; cada reserva é de **exatamente 1** sala.
- `sala` ↔ `recurso` é **N:N**, resolvido pela associativa `sala_recurso`.
- Uma reserva gera **0..N** linhas de log; cada linha de log refere-se a **exatamente 1** reserva.

## 2. Tabelas: atributos, chaves e restrições planejadas

Chaves primárias: `bigint GENERATED ALWAYS AS IDENTITY` (chave substituta, estável e curta para as FKs). Para `sala_recurso` a PK é **composta** `(sala_id, recurso_id)`.

| Tabela | PK | FKs | UNIQUE | NOT NULL / CHECK planejados |
|---|---|---|---|---|
| `usuario` | `id` | — | `email` | `nome`, `email`, `perfil` NOT NULL; `ativo` e `criado_em` NOT NULL DEFAULT (`true` / `now()`); `perfil IN ('ALUNO','PROFESSOR','ADMIN')` |
| `sala` | `id` | — | `nome` | `nome`, `tipo`, `capacidade` NOT NULL; `ativa` NOT NULL DEFAULT `true`; `capacidade > 0`; `tipo IN ('SALA','LABORATORIO')` |
| `recurso` | `id` | — | `nome` | `nome` NOT NULL |
| `sala_recurso` | `(sala_id, recurso_id)` | `sala_id → sala`, `recurso_id → recurso` | (a própria PK) | `quantidade` NOT NULL DEFAULT `1`; `quantidade > 0` |
| `reserva` | `id` | `sala_id → sala`, `usuario_id → usuario` | — | `periodo`, `status`, `num_participantes` NOT NULL; `status` DEFAULT `'ATIVA'`; `criado_em` NOT NULL DEFAULT `now()`; `num_participantes > 0`; checks do período: formato `[)` e `NOT upper_inf` (seção 4) |
| `log_reserva` | `id` | `reserva_id → reserva` | — | `reserva_id`, `operacao` NOT NULL; `registrado_em` NOT NULL DEFAULT `now()`; `status_anterior`/`status_novo` (DOMAIN `status_reserva`) **nullable** (na criação não há status anterior); `operacao IN (...)` |

Nota: `num_participantes` existe em `reserva` porque a regra "capacidade" é validada pelo banco na function `criar_reserva`: ela compara `num_participantes` com `sala.capacidade`. Sem esse atributo não haveria o que validar.

## 3. `ON DELETE` de cada FK

Princípio: **reserva é histórico**. Apagar uma sala ou um usuário não pode apagar (nem "orfanar") reservas silenciosamente. Em vez de deletar, desativa-se (`ativa` / `ativo = false`).

| FK | ON DELETE | Justificativa |
|---|---|---|
| `reserva.sala_id → sala` | **RESTRICT** | Remover uma sala com reservas (inclusive passadas) destruiria o histórico. O banco recusa o `DELETE`; a sala é desativada. `CASCADE` apagaria as reservas; `SET NULL` é impossível, pois a coluna é `NOT NULL` (reserva sem sala não faz sentido e quebraria o `EXCLUDE`). |
| `reserva.usuario_id → usuario` | **RESTRICT** | Mesma lógica: manter quem reservou é necessário para auditoria. `SET NULL` perderia o autor; `CASCADE` apagaria reservas de terceiros no log. O usuário é marcado `ativo = false`. |
| `sala_recurso.sala_id → sala` | **CASCADE** | A linha associativa só descreve "esta sala tem este recurso". Sem a sala ela não tem sentido e não guarda histórico. |
| `sala_recurso.recurso_id → recurso` | **CASCADE** | Idem: ao retirar um recurso do catálogo, somem os vínculos dele. |
| `log_reserva.reserva_id → reserva` | **RESTRICT** | Log é trilha de auditoria e não pode sumir junto com a reserva. Consequência de projeto: **reservas não são deletadas, são canceladas** (`status = 'CANCELADA'`), e o log registra isso. |

Resposta direta à sua pergunta: **se tentarem remover uma sala ou um usuário que tenha reservas, o `DELETE` falha com erro de FK (RESTRICT)**; nada é apagado. Só é possível deletar quem nunca foi referenciado por uma reserva.

## 4. Período da reserva: `tstzrange` ou `(inicio, fim)`?

**Decisão: uma única coluna `periodo tstzrange`.**

| | `tstzrange` (escolhida) | duas colunas `inicio`/`fim` |
|---|---|---|
| Conflito | operador `&&` (sobreposição) direto no `EXCLUDE` | precisa construir `tstzrange(inicio, fim)` dentro do `EXCLUDE` (possível, mas mais verboso) |
| Coerência | o tipo já impede `fim < inicio` (erro na construção) | exige `CHECK (fim > inicio)` |
| Fronteiras | explícitas: `[)` | convenção implícita |
| Legibilidade na app | psycopg mapeia para `Range` | colunas simples e familiares |

Convenção adotada: intervalo **fechado à esquerda, aberto à direita `[inicio, fim)`**. Assim, 10h–12h e 12h–14h **não** conflitam (reservas encostadas são legítimas).

Para a coluna ficar pronta para `EXCLUDE USING gist (sala_id WITH =, periodo WITH &&) WHERE (status = 'ATIVA')` na próxima etapa:
- A coluna é `NOT NULL`.
- CHECKs: `lower_inc(periodo) AND NOT upper_inc(periodo)` (fixa o formato `[)`; `tstzrange` contínuo não normaliza sozinho) e `NOT upper_inf(periodo)`. O primeiro já barra o range vazio e o início infinito (`lower_inc` é falso nesses casos); por isso **não há** CHECKs separados de `isempty` nem de `lower_inf`. O `NOT upper_inf` é necessário porque `NOT upper_inc` é verdadeiro para fim infinito (`[10h,)`).
- Pré-requisito da etapa seguinte: `CREATE EXTENSION btree_gist`, porque o `EXCLUDE` mistura `=` em `bigint` com `&&` em range. **Não será criada nesta etapa.**

`tstzrange` (com fuso) e não `tsrange`: instantes absolutos evitam ambiguidade de horário de verão e fuso entre usuários.

## 5. Status: ENUM ou DOMAIN com CHECK?

| | ENUM | DOMAIN + CHECK |
|---|---|---|
| Alterar valores | só `ADD VALUE`; **não remove** nem renomeia com facilidade | `ALTER DOMAIN ... DROP/ADD CONSTRAINT` |
| Armazenamento | compacto, tem ordem | `text`, comparação normal |
| Uso no `WHERE (status = 'ATIVA')` do EXCLUDE | funciona | funciona |
| Reuso | tipo próprio | tipo próprio, mensagem de erro de CHECK clara |

**Escolha: `DOMAIN status_reserva AS text CHECK (VALUE IN ('ATIVA','CANCELADA'))`.** Se o projeto evoluir (novos estados), um DOMAIN é mais fácil de ajustar. Para `perfil` e `tipo` uso `CHECK` direto na coluna, pois só são usados em uma tabela cada.

## 5.1 Defaults acrescentados na etapa C (aprovados)
- `sala_recurso.quantidade DEFAULT 1`: facilita o seed ("a sala tem o recurso" implica ao menos 1).
- `reserva.status DEFAULT 'ATIVA'`: toda reserva nasce ativa; cancelar é uma mudança explícita.

## 6. Pontos a registrar para a 3FN (detalhado na subetapa E)
- `log_reserva` guarda `status_anterior/status_novo` (DOMAIN `status_reserva`) como **fotografia histórica** do momento. Não é redundância indevida: refletiria valores que mudam depois na `reserva`.
- Atributos de `sala` e `usuario` não são repetidos em `reserva`; só as FKs.
