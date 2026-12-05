-- =====================================================================
-- sql/tests/07_carga_test.sql — testes da carga de 10 mil reservas
--
-- Como rodar (a partir da raiz do repositório):
--   psql "postgresql://reservas:reservas@localhost:5440/reservas_test" \
--        -f sql/tests/07_carga_test.sql
-- ATENÇÃO: recria o schema e apaga dados. A trava abaixo só aceita banco
-- cujo nome termine em "_test".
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

\o /dev/null

-- =====================================================================
-- Volume e conteúdo
-- =====================================================================
SELECT pg_temp.espera_verdadeiro('volume','exatamente 10.000 reservas',
  $q$SELECT count(*) = 10000 FROM reserva$q$);
SELECT pg_temp.espera_verdadeiro('volume','todas as reservas estão ATIVAS',
  $q$SELECT bool_and(status = 'ATIVA') FROM reserva$q$);
SELECT pg_temp.espera_verdadeiro('volume','todas as reservas são futuras',
  $q$SELECT bool_and(lower(periodo) > now()) FROM reserva$q$);
SELECT pg_temp.espera_verdadeiro('volume','todas duram exatamente 2 horas',
  $q$SELECT bool_and(upper(periodo) - lower(periodo) = interval '2 hours') FROM reserva$q$);
SELECT pg_temp.espera_verdadeiro('volume','cada slot (sala, início) é único',
  $q$SELECT count(*) = count(DISTINCT (sala_id, lower(periodo))) FROM reserva$q$);
SELECT pg_temp.espera_verdadeiro('volume','não há sobreposição na mesma sala',
  $q$SELECT count(*) = 0
     FROM reserva a JOIN reserva b
       ON a.sala_id = b.sala_id AND a.id < b.id AND a.periodo && b.periodo
     WHERE a.status='ATIVA' AND b.status='ATIVA'$q$);

-- =====================================================================
-- Regras e dados derivados
-- =====================================================================
SELECT pg_temp.espera_verdadeiro('regras','o trigger de limite terminou habilitado (tgenabled = O)',
  $q$SELECT tgenabled = 'O' FROM pg_trigger
     WHERE tgrelid='reserva'::regclass AND tgname='trg_reserva_limite'$q$);
SELECT pg_temp.espera_verdadeiro('regras','a constraint EXCLUDE existe',
  $q$SELECT count(*) = 1 FROM pg_constraint
     WHERE conname='reserva_sem_sobreposicao_ex' AND contype='x'
       AND conrelid='reserva'::regclass$q$);
SELECT pg_temp.espera_verdadeiro('regras','btree_gist está instalada',
  $q$SELECT count(*) = 1 FROM pg_extension WHERE extname='btree_gist'$q$);
SELECT pg_temp.espera_verdadeiro('regras','demo@ufpb.br não recebeu reservas',
  $q$SELECT count(*) = 0 FROM reserva r JOIN usuario u ON u.id=r.usuario_id
     WHERE u.email='demo@ufpb.br'$q$);
SELECT pg_temp.espera_verdadeiro('regras','todos os donos de reserva estão ativos e não são demo',
  $q$SELECT bool_and(u.ativo) AND bool_and(u.email NOT LIKE 'demo%')
     FROM reserva r JOIN usuario u ON u.id=r.usuario_id$q$);
SELECT pg_temp.espera_verdadeiro('regras','participantes entre 1 e a capacidade da sala',
  $q$SELECT bool_and(r.num_participantes BETWEEN 1 AND s.capacidade)
     FROM reserva r JOIN sala s ON s.id=r.sala_id$q$);
SELECT pg_temp.espera_verdadeiro('regras','finalidade pertence ao conjunto esperado',
  $q$SELECT bool_and(finalidade IN ('Aula','Pesquisa','Reunião')) FROM reserva$q$);

-- =====================================================================
-- Distribuição e auditoria
-- =====================================================================
SELECT pg_temp.espera_verdadeiro('distribuicao','as reservas se espalham por pelo menos 50 usuários',
  $q$SELECT count(DISTINCT usuario_id) >= 50 FROM reserva$q$);
SELECT pg_temp.espera_verdadeiro('distribuicao','as reservas se espalham por pelo menos 2 meses',
  $q$SELECT count(DISTINCT date_trunc('month', lower(periodo))) >= 2 FROM reserva$q$);
SELECT pg_temp.espera_verdadeiro('auditoria','a auditoria gravou 10.000 logs',
  $q$SELECT count(*) = 10000 FROM log_reserva$q$);
SELECT pg_temp.espera_verdadeiro('auditoria','todos os logs são CRIADA, de NULL para ATIVA',
  $q$SELECT count(*) = 10000 FROM log_reserva
     WHERE operacao='CRIADA' AND status_anterior IS NULL AND status_novo='ATIVA'$q$);
SELECT pg_temp.espera_verdadeiro('auditoria','cada reserva tem exatamente 1 log',
  $q$SELECT count(*) = 10000 FROM (
       SELECT r.id FROM reserva r JOIN log_reserva l ON l.reserva_id=r.id
       GROUP BY r.id HAVING count(*) = 1
     ) x$q$);

-- =====================================================================
-- Idempotência: rodar a carga de novo zera e recarrega 10.000
-- =====================================================================
\ir ../07_carga.sql

SELECT pg_temp.espera_verdadeiro('idempotencia','reexecutar a carga mantém 10.000 reservas',
  $q$SELECT count(*) = 10000 FROM reserva$q$);
SELECT pg_temp.espera_verdadeiro('idempotencia','reexecutar a carga religa o trigger',
  $q$SELECT tgenabled = 'O' FROM pg_trigger
     WHERE tgrelid='reserva'::regclass AND tgname='trg_reserva_limite'$q$);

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
