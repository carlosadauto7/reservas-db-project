-- =====================================================================
-- sql/tests/10_indices_test.sql — testes dos índices (10_indices.sql)
--
-- Como rodar (a partir da raiz do repositório):
--   psql "postgresql://reservas:reservas@localhost:5440/reservas_test" \
--        -f sql/tests/10_indices_test.sql
-- ATENÇÃO: recria o schema e apaga dados. A trava abaixo só aceita banco
-- cujo nome termine em "_test".
--
-- Confere que os índices não existem antes, existem depois, têm a
-- definição esperada e aparecem no plano do EXPLAIN das consultas-alvo.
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
\ir ../07_carga.sql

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

-- Devolve o plano do EXPLAIN em JSON (uma linha) como texto.
CREATE FUNCTION pg_temp.plano(p_sql text) RETURNS text
LANGUAGE plpgsql AS $f$
DECLARE v json;
BEGIN
    EXECUTE 'EXPLAIN (COSTS OFF, FORMAT JSON) ' || p_sql INTO v;
    RETURN v::text;
END $f$;

\o /dev/null

-- =====================================================================
-- Antes do 10_indices.sql: os índices ainda não existem
-- =====================================================================
SELECT pg_temp.espera_verdadeiro('antes','idx_reserva_usuario_ativo_futuro ainda não existe',
  $q$SELECT to_regclass('idx_reserva_usuario_ativo_futuro') IS NULL$q$);
SELECT pg_temp.espera_verdadeiro('antes','idx_log_reserva_reserva_data ainda não existe',
  $q$SELECT to_regclass('idx_log_reserva_reserva_data') IS NULL$q$);
SELECT pg_temp.espera_verdadeiro('antes','a carga tem 10.000 reservas e 10.000 logs para medir',
  $q$SELECT (SELECT count(*) FROM reserva) = 10000
        AND (SELECT count(*) FROM log_reserva) = 10000$q$);

-- =====================================================================
-- Aplica o script e confere a criação
-- =====================================================================
\ir ../10_indices.sql

SELECT pg_temp.espera_verdadeiro('depois','idx_reserva_usuario_ativo_futuro existe',
  $q$SELECT to_regclass('idx_reserva_usuario_ativo_futuro') IS NOT NULL$q$);
SELECT pg_temp.espera_verdadeiro('depois','idx_log_reserva_reserva_data existe',
  $q$SELECT to_regclass('idx_log_reserva_reserva_data') IS NOT NULL$q$);
SELECT pg_temp.espera_verdadeiro('definicao','índice 1 é btree (usuario_id, lower(periodo)) parcial para ATIVA',
  $q$SELECT indexdef LIKE 'CREATE INDEX%ON public.reserva USING btree (usuario_id, lower(periodo))%'
        AND indexdef LIKE '%WHERE%ATIVA%'
     FROM pg_indexes WHERE indexname = 'idx_reserva_usuario_ativo_futuro'$q$);
SELECT pg_temp.espera_verdadeiro('definicao','índice 2 é btree (reserva_id, registrado_em DESC)',
  $q$SELECT indexdef LIKE 'CREATE INDEX%ON public.log_reserva USING btree (reserva_id, registrado_em DESC)'
     FROM pg_indexes WHERE indexname = 'idx_log_reserva_reserva_data'$q$);
SELECT pg_temp.espera_verdadeiro('definicao','os dois índices têm comentário',
  $q$SELECT count(*) = 2 FROM pg_description d
     JOIN pg_class c ON c.oid = d.objoid
     WHERE c.relname IN ('idx_reserva_usuario_ativo_futuro','idx_log_reserva_reserva_data')$q$);
SELECT pg_temp.espera_verdadeiro('definicao','o índice GiST do EXCLUDE continua existindo (não foi substituído)',
  $q$SELECT count(*) = 1 FROM pg_indexes
     WHERE tablename = 'reserva' AND indexname = 'reserva_sem_sobreposicao_ex'$q$);

-- =====================================================================
-- EXPLAIN: o planejador escolhe os índices
-- =====================================================================
SELECT pg_temp.espera_verdadeiro('explain','consulta do usuário usa idx_reserva_usuario_ativo_futuro',
  $q$SELECT pg_temp.plano(
         'SELECT id FROM reserva
          WHERE usuario_id = 50 AND status = ''ATIVA''
            AND lower(periodo) > now()')
     ILIKE '%idx_reserva_usuario_ativo_futuro%'$q$);
SELECT pg_temp.espera_verdadeiro('explain','histórico de auditoria usa idx_log_reserva_reserva_data',
  $q$SELECT pg_temp.plano(
         'SELECT id, operacao FROM log_reserva
          WHERE reserva_id = 1
          ORDER BY registrado_em DESC LIMIT 10')
     ILIKE '%idx_log_reserva_reserva_data%'$q$);
SELECT pg_temp.espera_verdadeiro('explain','o índice 1 filtra só reservas ATIVAS (recheck no plano)',
  $q$SELECT pg_temp.plano(
         'SELECT id FROM reserva
          WHERE usuario_id = 50 AND status = ''ATIVA''
            AND lower(periodo) > now()')
     ILIKE '%ATIVA%'$q$);

-- =====================================================================
-- Idempotência: reaplicar não recria nem quebra nada
-- =====================================================================
\ir ../10_indices.sql

SELECT pg_temp.espera_verdadeiro('idempotencia','reaplicar mantém exatamente os mesmos 2 índices',
  $q$SELECT count(*) = 2 FROM pg_indexes
     WHERE indexname IN ('idx_reserva_usuario_ativo_futuro','idx_log_reserva_reserva_data')$q$);
SELECT pg_temp.espera_verdadeiro('idempotencia','a carga continua com 10.000 reservas',
  $q$SELECT count(*) = 10000 FROM reserva$q$);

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
