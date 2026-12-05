-- =====================================================================
-- 09_consultas.sql — Consultas analíticas do projeto
--
-- Consultas 1 a 3 (Pessoa A): JOIN, GROUP BY/HAVING e subconsulta.
--   Mantidas aqui para que o roteiro analítico seja completo e executável.
-- Consultas 4 e 5 (Pessoa B): CTE encadeada e window function (RANK).
--
-- Pré-requisitos: 02_seed_base.sql, 07_carga.sql e 08_ocupacao.sql.
-- Uso:
--   psql "$DB_URL" -v ON_ERROR_STOP=1 -f sql/09_consultas.sql
-- =====================================================================

\set ON_ERROR_STOP on

-- ---------------------------------------------------------------------
-- Consulta 1 (JOIN) — Reservas ativas nos próximos 7 dias
--   Une reserva, usuario e sala; usa && (sobreposição) para incluir
--   também reservas em andamento que ainda terminam na janela.
-- ---------------------------------------------------------------------
\echo
\echo '=== Consulta 1 (JOIN): reservas ativas nos próximos 7 dias ==='
SELECT
    r.id             AS reserva_id,
    s.nome           AS sala,
    s.tipo,
    s.localizacao,
    u.nome           AS usuario,
    u.perfil,
    lower(r.periodo) AS inicio,
    upper(r.periodo) AS fim,
    r.num_participantes,
    r.finalidade
FROM reserva AS r
JOIN usuario AS u ON u.id = r.usuario_id
JOIN sala    AS s ON s.id = r.sala_id
WHERE r.status = 'ATIVA'
  AND r.periodo && tstzrange(now(), now() + interval '7 days', '[)')
ORDER BY inicio, s.nome, u.nome
LIMIT 50;

-- ---------------------------------------------------------------------
-- Consulta 2 (GROUP BY / HAVING) — Salas com 10+ reservas no mês atual
--   Agrega reservas ativas no mês corrente por sala e filtra grupos
--   com pelo menos 10 reservas via HAVING.
-- ---------------------------------------------------------------------
\echo
\echo '=== Consulta 2 (GROUP BY/HAVING): salas com 10+ reservas no mês ==='
WITH mes_atual AS (
    SELECT
        date_trunc('month', current_date)::date                        AS inicio_mes,
        (date_trunc('month', current_date) + interval '1 month')::date AS fim_mes
)
SELECT
    s.nome                       AS sala,
    s.tipo,
    count(*)                     AS reservas,
    sum(r.num_participantes)     AS participantes,
    count(DISTINCT r.usuario_id) AS usuarios
FROM reserva        AS r
JOIN sala           AS s ON s.id = r.sala_id
CROSS JOIN mes_atual AS m
WHERE r.status = 'ATIVA'
  AND r.periodo && tstzrange(
        m.inicio_mes::timestamp AT TIME ZONE 'America/Fortaleza',
        m.fim_mes::timestamp    AT TIME ZONE 'America/Fortaleza',
        '[)'
      )
GROUP BY s.id, s.nome, s.tipo
HAVING count(*) >= 10
ORDER BY reservas DESC, sala;

-- ---------------------------------------------------------------------
-- Consulta 3 (Subconsulta NOT EXISTS) — Usuários ativos sem reserva futura
--   Prefere NOT EXISTS a NOT IN por segurança contra NULL e melhor uso
--   do índice idx_reserva_usuario_ativo_futuro.
-- ---------------------------------------------------------------------
\echo
\echo '=== Consulta 3 (subconsulta): usuários ativos sem reserva futura ==='
SELECT
    u.id,
    u.nome,
    u.email,
    u.perfil
FROM usuario AS u
WHERE u.ativo
  AND NOT EXISTS (
      SELECT 1
      FROM reserva AS r
      WHERE r.usuario_id = u.id
        AND r.status     = 'ATIVA'
        AND lower(r.periodo) > now()
  )
ORDER BY u.nome;

-- ---------------------------------------------------------------------
-- Consulta 4 (CTE) — Salas acima da média de ocupação do mês atual
--   Lê mv_ocupacao_mensal, calcula a média geral em uma segunda CTE e
--   compara cada sala com essa média via CROSS JOIN.
-- ---------------------------------------------------------------------
\echo
\echo '=== Consulta 4 (CTE): salas acima da média de ocupação do mês ==='
WITH
    ocupacao_mes AS (
        SELECT
            sala_id,
            sala_nome,
            tipo,
            taxa_pct,
            total_reservas
        FROM mv_ocupacao_mensal
        WHERE mes = date_trunc('month', current_date)::date
    ),
    media_mes AS (
        SELECT avg(taxa_pct) AS media_geral
        FROM ocupacao_mes
    )
SELECT
    o.sala_nome,
    o.tipo,
    o.taxa_pct,
    o.total_reservas,
    round(m.media_geral, 2) AS media_geral
FROM ocupacao_mes    AS o
CROSS JOIN media_mes AS m
WHERE o.taxa_pct > m.media_geral
ORDER BY o.taxa_pct DESC, o.sala_nome;

-- ---------------------------------------------------------------------
-- Consulta 5 (Window function) — Ranking de usuários por mês
--   Agrega reservas ativas por (mês, usuário) e usa RANK() OVER com
--   PARTITION BY mes para reiniciar o ranking mensal preservando empates.
-- ---------------------------------------------------------------------
\echo
\echo '=== Consulta 5 (window function): ranking de usuários por mês ==='
WITH reservas_por_usuario AS (
    SELECT
        date_trunc('month', lower(r.periodo))::date AS mes,
        u.id                                        AS usuario_id,
        u.nome,
        u.perfil,
        count(*)                                    AS total_reservas,
        count(DISTINCT r.sala_id)                   AS salas_distintas
    FROM reserva AS r
    JOIN usuario AS u ON u.id = r.usuario_id
    WHERE r.status = 'ATIVA'
    GROUP BY
        date_trunc('month', lower(r.periodo))::date,
        u.id,
        u.nome,
        u.perfil
)
SELECT
    mes,
    nome,
    perfil,
    total_reservas,
    salas_distintas,
    RANK() OVER (
        PARTITION BY mes
        ORDER BY total_reservas DESC
    ) AS posicao
FROM reservas_por_usuario
ORDER BY mes DESC, posicao, nome
LIMIT 30;
