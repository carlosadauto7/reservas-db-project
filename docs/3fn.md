# Justificativa de 3FN — esquema atual (`sql/01_schema.sql`)

> Rascunho para a defesa oral. Referência: `docs/der.md` e `sql/01_schema.sql`.

## 0. Critérios usados

- **1FN:** valores atômicos (sem listas dentro de uma coluna), sem grupos repetidos, tabela com chave.
- **2FN:** 1FN + nenhum atributo não-chave depende de **parte** de uma chave composta.
- **3FN:** 2FN + nenhum atributo não-chave depende de **outro atributo não-chave** (sem `chave → A → B`).
- **DF (dependência funcional)** `X -> Y`: o valor de X determina o de Y.

Verificação adicional: em todas as tabelas, **todo determinante é uma chave candidata**. Logo o esquema atende até a **BCNF**, o que é mais forte que a 3FN.

## 1. Resumo

| Tabela | Chave primária | Outras chaves candidatas | 2FN | 3FN |
|---|---|---|---|---|
| `usuario` | `id` | `email` | trivial (chave simples) | sim |
| `sala` | `id` | `nome` | trivial | sim |
| `recurso` | `id` | `nome` | trivial | sim |
| `sala_recurso` | `(sala_id, recurso_id)` | — | **sim (ver 4)** | sim |
| `reserva` | `id` | — | trivial | sim |
| `log_reserva` | `id` | — | trivial | sim |

Chave primária simples (`id`) torna a 2FN automática: não existe "parte" de uma chave de uma coluna só. A atenção da 2FN fica na `sala_recurso`.

## 2. `usuario`

- **Chave:** `id`. Chave candidata: `email`.
- **DFs:**
  - `id -> nome, email, perfil, ativo, criado_em`
  - `email -> id, nome, perfil, ativo, criado_em`
- **2FN:** não se aplica, a chave é simples.
- **3FN:** os dois determinantes (`id` e `email`) são chaves candidatas. Nenhum atributo comum (`nome`, `perfil`, `ativo`, `criado_em`) determina outro: o nome não determina o perfil, e o perfil não determina nada, pois não há atributos descritivos do perfil na tabela.

### (c) Por que `perfil` como texto com CHECK, sem tabela separada
- **A 3FN não exige.** Uma tabela `perfil` só é obrigatória quando existe uma DF `perfil -> outro_atributo` (por exemplo, `perfil -> limite_de_reservas`). Aí `limite_de_reservas` estaria em `usuario` por transitividade (`id -> perfil -> limite`) e teria de sair.
- **Hoje essa DF não existe.** `perfil` é um atributo atômico e puro do usuário, e nenhum outro atributo depende dele. Uma tabela `perfil(id, nome)` seria só uma tabela de consulta, sem informação nova.
- **Integridade:** o `CHECK (perfil IN (...))` garante os valores válidos, com o mesmo efeito prático de uma FK para uma lista fixa.
- **Trade-off assumido:** mudar a lista exige `ALTER TABLE` (DDL), não um `INSERT`. Se um dia o perfil ganhar parâmetros próprios (limite de horas, permissões), vira tabela. A mesma lógica vale para `sala.tipo` e para o DOMAIN `status_reserva`.

## 3. `sala`, `recurso`

**`sala`**
- **Chave:** `id`. Chave candidata: `nome`.
- **DFs:**
  - `id -> nome, tipo, capacidade, localizacao, ativa`
  - `nome -> id, tipo, capacidade, localizacao, ativa`
- **3FN:** nenhum atributo não-chave determina outro. `tipo` não determina `capacidade` (laboratórios têm tamanhos diferentes), e `localizacao` não determina nada.

**`recurso`**
- **Chave:** `id`. Chave candidata: `nome`.
- **DFs:** `id -> nome` e `nome -> id`.
- **3FN:** só há um atributo não-chave, então uma dependência transitiva é impossível.
- **Por que `quantidade` não está aqui:** quantos projetores uma sala tem depende do par (sala, recurso), não do recurso isolado. Por isso fica na associativa.

## 4. `sala_recurso` (o caso da 2FN)

- **Chave:** `(sala_id, recurso_id)`.
- **DF:** `(sala_id, recurso_id) -> quantidade`.
- **2FN, o ponto central:** o único atributo não-chave é `quantidade`.
  - `sala_id -> quantidade`? **Não.** Uma sala tem quantidades diferentes de recursos diferentes.
  - `recurso_id -> quantidade`? **Não.** Um recurso aparece em muitas salas com quantidades diferentes.
  - Logo `quantidade` depende da chave **inteira**, e não há dependência parcial.
- **Contra-exemplo (o que violaria a 2FN):** se a tabela tivesse `nome_sala` ou `capacidade_sala`, esses atributos dependeriam só de `sala_id` (parte da chave). Eles ficaram em `sala`, e a tabela tem só os atributos do **relacionamento**.
- **3FN:** com um único atributo não-chave, não há transitividade.

## 5. `reserva`

- **Chave:** `id`. Não há outra chave candidata.
  - `(sala_id, periodo)` é único apenas entre reservas `ATIVA` (EXCLUDE parcial). Reservas canceladas podem repetir a combinação, então **não** é uma chave.
- **DF:** `id -> sala_id, usuario_id, periodo, status, num_participantes, finalidade, criado_em`.
- **3FN:** os atributos de `sala` e `usuario` **não são copiados** para cá, só as FKs. Se estivessem (`nome_sala`, `email_usuario`), teríamos `id -> sala_id -> nome_sala`, uma transitiva. Fora as FKs, nenhum atributo determina outro.
- **`periodo` (1FN):** `tstzrange` é **um** valor de um tipo de intervalo, e não uma lista nem um grupo repetido. Início e fim não são fatos independentes: são derivados por `lower(periodo)` e `upper(periodo)`. Não há dado duplicado.

### (a) `reserva.num_participantes` × `sala.capacidade`: por que não é redundância
- **São dois fatos distintos**, de entidades distintas:
  - `capacidade` é um atributo da **sala** (quantos lugares existem).
  - `num_participantes` é um atributo da **reserva** (quantas pessoas vão usar naquele dia).
- **Não há DF entre eles.**
  - `sala_id -> num_participantes`? **Não.** A mesma sala é reservada por turmas de tamanhos diferentes.
  - `num_participantes -> capacidade`? **Não.**
  - Nenhum dos dois pode ser calculado a partir do outro.
- **Redundância** é guardar o *mesmo fato* duas vezes. Aqui há uma **restrição entre dois fatos** (`num_participantes <= capacidade`), uma regra de negócio. Ela é imposta pelo banco na function `criar_reserva` (Dia 5), que compara `num_participantes` com `sala.capacidade` antes do INSERT, e não por cópia de dado.

## 6. `log_reserva`

- **Chave:** `id`.
- **DF:** `id -> reserva_id, operacao, status_anterior, status_novo, detalhe, registrado_em`.
- **3FN:** `reserva_id` **não** determina `status_anterior` nem `status_novo`. Uma reserva tem várias linhas de log, cada uma com valores diferentes (`CRIADA` → `ATIVA`, depois `CANCELADA`...). Os atributos dependem do **evento** (`id`), não da reserva. Os dados da reserva (sala, usuário, período) não são copiados para o log.

### (b) `status_anterior` / `status_novo`: fotografia histórica, não redundância
- **Fatos diferentes:** `reserva.status` é o estado **atual**. O log registra o estado **naquele momento**. Eles divergem naturalmente: após o cancelamento, a reserva diz `CANCELADA`, e a linha antiga do log continua dizendo `ATIVA → ...`.
- **Se o log não guardasse a fotografia**, o histórico só poderia ser reconstruído por joins com a `reserva`, que mostra apenas o estado atual, e a trilha de auditoria se perderia.
- **Honestidade sobre o trade-off:** o `status_anterior` de um evento costuma coincidir com o `status_novo` do evento anterior da mesma reserva. É uma redundância **controlada**, que facilita a auditoria. Ela não viola a 3FN, porque o valor depende do evento (a chave) e não de outro atributo não-chave da própria tabela.
- **`operacao` × `status_novo`:** poderia parecer uma DF (`operacao -> status_novo`). Para `CRIADA` e `CANCELADA` os valores combinam, mas `ALTERADA` admite mais de um `status_novo`. A relação não é uma DF do esquema, e sim uma correlação de negócio.
- **`detalhe jsonb` (1FN):** é um campo de payload livre da auditoria, que não é consultado como relação. Os campos estruturados e consultáveis (`reserva_id`, `operacao`, status, instante) são colunas normais.

## 7. Conclusão

Todas as tabelas estão em **1FN, 2FN e 3FN** (e em BCNF, já que todo determinante é chave candidata).
- Os atributos de cada tabela descrevem **apenas** a entidade ou o relacionamento da própria tabela.
- Nenhum dado de `sala`, `usuario` ou `reserva` é copiado para outra tabela, só chaves estrangeiras.
- As duas duplicações aparentes (`num_participantes` × `capacidade` e `status` na `reserva` × no `log`) são **fatos diferentes**, e não repetição.
