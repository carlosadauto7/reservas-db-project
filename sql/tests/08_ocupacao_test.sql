-- =====================================================================
-- sql/tests/08_ocupacao_test.sql — testes de taxa_ocupacao + matview
--
-- Como rodar (a partir da raiz do repositório):
--   psql "postgresql://reservas:reservas@localhost:5440/reservas_test" \
--        -f sql/tests/08_ocupacao_test.sql
-- ATENÇÃO: recria o schema e apaga dados. A trava abaixo só aceita banco
-- cujo nome termine em "_test".
--
-- Usa janeiro/2026 (passado em relação à data do projeto) para que o trigger
-- de limite não interfira: reservas passadas não ocupam cota.
-- =====================================================================
\set QUIET on
SET client_min_messages = notice;

-- ---------- TRAVA DE SEGURANÇA --------------------------------------
\set ON_ERROR_STOP on
DO $$
BEGIN
    IF current_database() NOT LIKE '%\_test' THEN
        RAISE EXCEPTION 'TRAVA: banco "%" não termina em _test; teste abortado para não apagar dados reais.',
                        current_database();
    END IF;
END $$;

\ir ../01_schema.sql
\ir ../03_exclude.sql
\ir ../04_triggers.sql
\ir ../02_seed_base.sql
\ir ../08_ocupacao.sql

-- ---------- helpers temporários (mesmo padrão dos outros testes) -----
CREATE TEMP TABLE resultado (
    n         serial PRIMARY KEY,
    tabela    text,
    descricao text,
    ok        boolean,
    obtido    text
);

CREATE FUNCTION pg_temp.espera_verdadeiro(p_tabela text, p_desc text, p_sql text) RETURNS void
LANGUAGE plpgsql AS $f$
DECLARE v boolean;
BEGIN
    EXECUTE p_sql INTO v;
    INSERT INTO resultado(tabela, descricao, ok, obtido) VALUES (p_tabela, p_desc, coalesce(v,false), coalesce(v::text,'NULL'));
    IF coalesce(v,false) THEN RAISE NOTICE '[OK]     % | % -> verdadeiro', p_tabela, p_desc;
    ELSE RAISE NOTICE '[FALHA]  % | % -> esperado verdadeiro, obtido %', p_tabela, p_desc, coalesce(v::text,'NULL'); END IF;
END $f$;

\o /dev/null

-- =====================================================================
-- Dados de teste (janeiro/2026, passado)
-- =====================================================================

-- Sala 101: ocupa TODOS os dias úteis, 08:00–18:00, em blocos de 1 hora.
INSERT INTO reserva (sala_id, usuario_id, periodo, status, num_participantes, finalidade)
SELECT
    (SELECT id FROM sala WHERE nome='Sala 101'),
    (SELECT id FROM usuario WHERE email='ana@ufpb.br'),
    tstzrange(
        (d.dia + h.hora) AT TIME ZONE 'America/Fortaleza',
        (d.dia + h.hora + interval '1 hour') AT TIME ZONE 'America/Fortaleza',
        '[)'
    ),
    'ATIVA', 5, 'full-101'
FROM (
    SELECT d::date AS dia
    FROM generate_series('2026-01-01'::timestamp, '2026-01-31'::timestamp, interval '1 day') d
    WHERE extract(isodow FROM d) < 6
) d
CROSS JOIN (
    SELECT make_time(g, 0, 0) AS hora FROM generate_series(8, 17) g
) h;

-- Sala 102: 2 horas dentro do horário útil.
INSERT INTO reserva (sala_id, usuario_id, periodo, status, num_participantes, finalidade)
VALUES ((SELECT id FROM sala WHERE nome='Sala 102'),
        (SELECT id FROM usuario WHERE email='ana@ufpb.br'),
        tstzrange('2026-01-05 10:00-03','2026-01-05 12:00-03','[)'), 'ATIVA', 5, '2h-102');

-- Sala 103: fora do horário útil (19–21).
INSERT INTO reserva (sala_id, usuario_id, periodo, status, num_participantes, finalidade)
VALUES ((SELECT id FROM sala WHERE nome='Sala 103'),
        (SELECT id FROM usuario WHERE email='ana@ufpb.br'),
        tstzrange('2026-01-05 19:00-03','2026-01-05 21:00-03','[)'), 'ATIVA', 5, 'fora-103');

-- Sala 104: CANCELADA não conta.
INSERT INTO reserva (sala_id, usuario_id, periodo, status, num_participantes, finalidade)
VALUES ((SELECT id FROM sala WHERE nome='Sala 104'),
        (SELECT id FROM usuario WHERE email='ana@ufpb.br'),
        tstzrange('2026-01-05 10:00-03','2026-01-05 12:00-03','[)'), 'CANCELADA', 5, 'canc-104');

-- Sala 105: 07–09 só intersecta 1 hora do horário útil (08–09).
INSERT INTO reserva (sala_id, usuario_id, periodo, status, num_participantes, finalidade)
VALUES ((SELECT id FROM sala WHERE nome='Sala 105'),
        (SELECT id FROM usuario WHERE email='ana@ufpb.br'),
        tstzrange('2026-01-05 07:00-03','2026-01-05 09:00-03','[)'), 'ATIVA', 5, 'parcial-105');

-- Sala 106: sexta 17h -> segunda 09h; conta 1h na sexta + 1h na segunda.
INSERT INTO reserva (sala_id, usuario_id, periodo, status, num_participantes, finalidade)
VALUES ((SELECT id FROM sala WHERE nome='Sala 106'),
        (SELECT id FROM usuario WHERE email='ana@ufpb.br'),
        tstzrange('2026-01-02 17:00-03','2026-01-05 09:00-03','[)'), 'ATIVA', 5, 'fim-semana-106');

-- Sala 107: virada de mês; janeiro não conta, fevereiro conta 1h.
INSERT INTO reserva (sala_id, usuario_id, periodo, status, num_participantes, finalidade)
VALUES ((SELECT id FROM sala WHERE nome='Sala 107'),
        (SELECT id FROM usuario WHERE email='ana@ufpb.br'),
        tstzrange('2026-01-31 17:00-03','2026-02-02 09:00-03','[)'), 'ATIVA', 5, 'virada-107');

-- =====================================================================
-- Infraestrutura da função
-- =====================================================================
SELECT pg_temp.espera_verdadeiro('infra','taxa_ocupacao(bigint,date) existe e devolve numeric',
  $q$SELECT prorettype = 'numeric'::regtype FROM pg_proc
     WHERE oid = to_regprocedure('taxa_ocupacao(bigint,date)')$q$);
SELECT pg_temp.espera_verdadeiro('infra','taxa_ocupacao é SECURITY DEFINER',
  $q$SELECT prosecdef FROM pg_proc WHERE oid = to_regprocedure('taxa_ocupacao(bigint,date)')$q$);
SELECT pg_temp.espera_verdadeiro('infra','taxa_ocupacao tem search_path fixo',
  $q$SELECT 'search_path=public, pg_temp' = ANY (proconfig)
     FROM pg_proc WHERE oid = to_regprocedure('taxa_ocupacao(bigint,date)')$q$);
SELECT pg_temp.espera_verdadeiro('infra','taxa_ocupacao é STABLE',
  $q$SELECT provolatile = 's' FROM pg_proc
     WHERE oid = to_regprocedure('taxa_ocupacao(bigint,date)')$q$);

-- =====================================================================
-- Cálculos
-- =====================================================================
SELECT pg_temp.espera_verdadeiro('calculo','Sala 101 com todos os dias úteis cheios = 100%',
  $q$SELECT taxa_ocupacao((SELECT id FROM sala WHERE nome='Sala 101'), date '2026-01-01') = 100.00$q$);
SELECT pg_temp.espera_verdadeiro('calculo','Sala 102 com 2h = 2/(dias_uteis*10)',
  $q$SELECT taxa_ocupacao((SELECT id FROM sala WHERE nome='Sala 102'), date '2026-01-01')
            = round(100.0 * 2 / (
                (SELECT count(*) FROM generate_series('2026-01-01'::timestamp,'2026-01-31'::timestamp,interval '1 day') d
                 WHERE extract(isodow FROM d) < 6) * 10), 2)$q$);
SELECT pg_temp.espera_verdadeiro('calculo','Sala 103 fora do horário útil = 0',
  $q$SELECT taxa_ocupacao((SELECT id FROM sala WHERE nome='Sala 103'), date '2026-01-01') = 0$q$);
SELECT pg_temp.espera_verdadeiro('calculo','Sala 104 com reserva CANCELADA = 0',
  $q$SELECT taxa_ocupacao((SELECT id FROM sala WHERE nome='Sala 104'), date '2026-01-01') = 0$q$);
SELECT pg_temp.espera_verdadeiro('calculo','Sala 105 com 07–09 conta só 1h (08–09)',
  $q$SELECT taxa_ocupacao((SELECT id FROM sala WHERE nome='Sala 105'), date '2026-01-01')
            = round(100.0 * 1 / (
                (SELECT count(*) FROM generate_series('2026-01-01'::timestamp,'2026-01-31'::timestamp,interval '1 day') d
                 WHERE extract(isodow FROM d) < 6) * 10), 2)$q$);
SELECT pg_temp.espera_verdadeiro('calculo','Sala 106 (sexta 17h -> segunda 09h) conta 2h',
  $q$SELECT taxa_ocupacao((SELECT id FROM sala WHERE nome='Sala 106'), date '2026-01-01')
            = round(100.0 * 2 / (
                (SELECT count(*) FROM generate_series('2026-01-01'::timestamp,'2026-01-31'::timestamp,interval '1 day') d
                 WHERE extract(isodow FROM d) < 6) * 10), 2)$q$);
SELECT pg_temp.espera_verdadeiro('calculo','Sala 107 na virada: janeiro = 0, fevereiro > 0',
  $q$SELECT taxa_ocupacao((SELECT id FROM sala WHERE nome='Sala 107'), date '2026-01-01') = 0
         AND taxa_ocupacao((SELECT id FROM sala WHERE nome='Sala 107'), date '2026-02-01') > 0$q$);
SELECT pg_temp.espera_verdadeiro('calculo','mês NULL devolve NULL',
  $q$SELECT taxa_ocupacao((SELECT id FROM sala WHERE nome='Sala 101'), NULL) IS NULL$q$);
SELECT pg_temp.espera_verdadeiro('calculo','sala inexistente devolve 0',
  $q$SELECT taxa_ocupacao(999999, date '2026-01-01') = 0$q$);

-- =====================================================================
-- Materialized view
-- =====================================================================
SELECT pg_temp.espera_verdadeiro('matview','mv_ocupacao_mensal é uma materialized view',
  $q$SELECT relkind = 'm' FROM pg_class WHERE oid = 'mv_ocupacao_mensal'::regclass$q$);
SELECT pg_temp.espera_verdadeiro('matview','a matview tem índice único (sala_id, mes)',
  $q$SELECT count(*) = 1 FROM pg_indexes
     WHERE schemaname='public' AND tablename='mv_ocupacao_mensal'
       AND indexname='mv_ocupacao_mensal_sala_mes_uidx'$q$);
-- REFRESH CONCURRENTLY é top-level (não pode rodar dentro de função/transação).
REFRESH MATERIALIZED VIEW CONCURRENTLY mv_ocupacao_mensal;

SELECT pg_temp.espera_verdadeiro('matview','a matview tem uma linha por sala/mês',
  $q$SELECT count(*) = (SELECT count(*) FROM sala) * (
       SELECT count(*) FROM (
         SELECT DISTINCT date_trunc('month', (lower(periodo) AT TIME ZONE 'America/Fortaleza')::timestamp)::date AS mes
         FROM reserva
         UNION
         SELECT date_trunc('month', current_date::timestamp)::date
       ) m
     ) FROM mv_ocupacao_mensal$q$);
SELECT pg_temp.espera_verdadeiro('matview','após o refresh, Sala 101/jan = 100% e Sala 102/jan = 2h',
  $q$SELECT
       (SELECT taxa_pct FROM mv_ocupacao_mensal
        WHERE sala_nome='Sala 101' AND mes=date '2026-01-01') = 100.00
       AND
       (SELECT taxa_pct FROM mv_ocupacao_mensal
        WHERE sala_nome='Sala 102' AND mes=date '2026-01-01')
       = round(100.0 * 2 / (
           (SELECT count(*) FROM generate_series('2026-01-01'::timestamp,'2026-01-31'::timestamp,interval '1 day') d
            WHERE extract(isodow FROM d) < 6) * 10), 2)$q$);
SELECT pg_temp.espera_verdadeiro('matview','a matview concorda com a function em Sala 106',
  $q$SELECT taxa_pct = taxa_ocupacao(sala_id, mes)
     FROM mv_ocupacao_mensal WHERE sala_nome='Sala 106' AND mes=date '2026-01-01'$q$);

-- Nova reserva + refresh deve atualizar a matview.
INSERT INTO reserva (sala_id, usuario_id, periodo, status, num_participantes, finalidade)
VALUES ((SELECT id FROM sala WHERE nome='Sala 108'),
        (SELECT id FROM usuario WHERE email='ana@ufpb.br'),
        tstzrange('2026-01-06 10:00-03','2026-01-06 12:00-03','[)'), 'ATIVA', 5, 'refresh-108');
REFRESH MATERIALIZED VIEW CONCURRENTLY mv_ocupacao_mensal;
SELECT pg_temp.espera_verdadeiro('matview','refresh refletiu a nova reserva da Sala 108',
  $q$SELECT taxa_pct = round(100.0 * 2 / (
           (SELECT count(*) FROM generate_series('2026-01-01'::timestamp,'2026-01-31'::timestamp,interval '1 day') d
            WHERE extract(isodow FROM d) < 6) * 10), 2)
     FROM mv_ocupacao_mensal WHERE sala_nome='Sala 108' AND mes=date '2026-01-01'$q$);

-- =====================================================================
-- Resumo
-- =====================================================================
\o
\echo
\echo '================ RESUMO POR GRUPO ================'
SELECT tabela AS grupo,
       count(*)                       AS casos,
       count(*) FILTER (WHERE ok)     AS ok,
       count(*) FILTER (WHERE NOT ok) AS falhas
FROM resultado GROUP BY tabela
ORDER BY min(n);

DO $$
DECLARE f int;
BEGIN
    SELECT count(*) INTO f FROM resultado WHERE NOT ok;
    IF f > 0 THEN
        RAISE EXCEPTION '% caso(s) de teste FALHARAM', f;
    END IF;
    RAISE NOTICE 'TODOS OS CASOS PASSARAM (% casos)', (SELECT count(*) FROM resultado);
END $$;
