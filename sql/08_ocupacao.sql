-- =====================================================================
-- 08_ocupacao.sql — Função taxa_ocupacao e materialized view (Pessoa B)
--
-- Pré-requisitos: 01_schema.sql e 07_carga.sql.
--
-- Regra de cálculo da taxa de ocupação mensal:
--   * Horário útil   : segunda a sexta-feira, das 08:00 às 18:00 (10 h/dia).
--   * Horas ocupadas : soma da interseção de cada reserva ATIVA da sala
--                      com o expediente útil de cada dia do mês.
--   * Fórmula        : 100 × horas_ocupadas / (dias_úteis × 10), arredondado
--                      para 2 casas decimais.
--
-- Segurança:
--   taxa_ocupacao usa SECURITY DEFINER + search_path fixo para que a role
--   app_reservas possa executá-la sem ter SELECT direto em reserva.
-- =====================================================================

\set ON_ERROR_STOP on

-- ---------------------------------------------------------------------
-- 1. Função taxa_ocupacao(p_sala_id, p_mes)
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION taxa_ocupacao(
    p_sala_id bigint,
    p_mes     date
)
RETURNS numeric
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
WITH
    -- 1) Normaliza p_mes para o intervalo semifechado [1º dia do mês, 1º dia do próximo mês).
    limites_mes AS (
        SELECT
            date_trunc('month', p_mes)::date                         AS inicio_mes,
            (date_trunc('month', p_mes) + interval '1 month')::date  AS fim_mes
    ),

    -- 2) Gera todos os dias úteis do mês (isodow: 1=segunda ... 5=sexta)
    --    já com os limites de expediente [08:00, 18:00) no fuso de Fortaleza.
    dias_uteis AS (
        SELECT
            d::date                                                 AS dia,
            (d::date + time '08:00') AT TIME ZONE 'America/Fortaleza' AS expediente_inicio,
            (d::date + time '18:00') AT TIME ZONE 'America/Fortaleza' AS expediente_fim
        FROM limites_mes AS l
        CROSS JOIN LATERAL generate_series(
            l.inicio_mes::timestamp,
            (l.fim_mes - 1)::timestamp,
            interval '1 day'
        ) AS d
        WHERE extract(isodow FROM d) < 6
    ),

    -- 3) Calcula o total de horas ocupadas recortando cada reserva ATIVA
    --    aos limites [expediente_inicio, expediente_fim) de cada dia útil.
    horas_ocupadas AS (
        SELECT
            coalesce(
                sum(
                    extract(
                        epoch FROM (
                            least(upper(r.periodo), d.expediente_fim)
                            - greatest(lower(r.periodo), d.expediente_inicio)
                        )
                    ) / 3600.0
                ),
                0
            ) AS horas
        FROM dias_uteis AS d
        JOIN reserva    AS r
          ON r.sala_id = p_sala_id
         AND r.status  = 'ATIVA'
         AND r.periodo && tstzrange(d.expediente_inicio, d.expediente_fim, '[)')
    )

-- 4) Converte em percentual; NULLIF evita divisão por zero quando p_mes IS NULL.
SELECT
    round(
        100.0 * ho.horas / NULLIF((SELECT count(*) FROM dias_uteis) * 10.0, 0),
        2
    )
FROM horas_ocupadas AS ho;
$$;

COMMENT ON FUNCTION taxa_ocupacao(bigint, date) IS
    'Percentual de ocupação da sala no mês (dias úteis, 08:00–18:00).';

-- Por ser SECURITY DEFINER, revogamos o EXECUTE padrão de PUBLIC.
-- A permissão para app_reservas é concedida em 11_role.sql.
REVOKE ALL ON FUNCTION taxa_ocupacao(bigint, date) FROM PUBLIC;

-- ---------------------------------------------------------------------
-- 2. Materialized view mv_ocupacao_mensal (1 linha por sala × mês)
-- ---------------------------------------------------------------------
DROP MATERIALIZED VIEW IF EXISTS mv_ocupacao_mensal;

CREATE MATERIALIZED VIEW mv_ocupacao_mensal AS
WITH
    -- Meses presentes na tabela reserva unidos ao mês atual (UNION deduplica).
    meses_disponiveis AS (
        SELECT DISTINCT
            date_trunc(
                'month',
                (lower(periodo) AT TIME ZONE 'America/Fortaleza')::timestamp
            )::date AS mes
        FROM reserva

        UNION

        SELECT date_trunc('month', current_date::timestamp)::date AS mes
    )
SELECT
    s.id                       AS sala_id,
    s.nome                     AS sala_nome,
    s.tipo,
    m.mes,
    taxa_ocupacao(s.id, m.mes) AS taxa_pct,
    (
        SELECT count(*)
        FROM reserva AS r
        WHERE r.sala_id = s.id
          AND r.status  = 'ATIVA'
          AND r.periodo && tstzrange(
                (m.mes::timestamp                        AT TIME ZONE 'America/Fortaleza'),
                ((m.mes + interval '1 month')::timestamp AT TIME ZONE 'America/Fortaleza'),
                '[)'
              )
    ) AS total_reservas
FROM sala              AS s
CROSS JOIN meses_disponiveis AS m;

COMMENT ON MATERIALIZED VIEW mv_ocupacao_mensal IS
    'Ocupação mensal por sala. Atualizar com REFRESH MATERIALIZED VIEW [CONCURRENTLY].';

-- Índice único obrigatório para suportar REFRESH MATERIALIZED VIEW CONCURRENTLY.
CREATE UNIQUE INDEX IF NOT EXISTS mv_ocupacao_mensal_sala_mes_uidx
    ON mv_ocupacao_mensal (sala_id, mes);

ANALYZE mv_ocupacao_mensal;
