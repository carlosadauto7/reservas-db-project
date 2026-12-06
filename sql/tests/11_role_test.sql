-- =====================================================================
-- sql/tests/11_role_test.sql — testes da role app_reservas (11_role.sql)
--
-- Como rodar (a partir da raiz do repositório):
--   psql "postgresql://reservas:reservas@localhost:5440/reservas_test" \
--        -f sql/tests/11_role_test.sql
-- ATENÇÃO: recria o schema e apaga dados. A trava abaixo só aceita banco
-- cujo nome termine em "_test".
--
-- Confere os privilégios no catálogo E o comportamento real: com
-- SET LOCAL ROLE app_reservas, as views/functions funcionam e as tabelas
-- são negadas (42501). Uma role sem GRANT prova que o PUBLIC foi revogado.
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

-- Role auxiliar SEM nenhum grant, para provar que o PUBLIC foi revogado.
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'sem_grant_b_teste') THEN
        EXECUTE format('REVOKE ALL ON DATABASE %I FROM sem_grant_b_teste', current_database());
        DROP OWNED BY sem_grant_b_teste;
        DROP ROLE sem_grant_b_teste;
    END IF;
    CREATE ROLE sem_grant_b_teste LOGIN;
END $$;

\ir ../01_schema.sql
\ir ../03_exclude.sql
\ir ../04_triggers.sql
\ir ../02_seed_base.sql

-- 05 revoga EXECUTE de PUBLIC; 11 recria/ajusta a role e concede o mínimo.
DROP FUNCTION IF EXISTS criar_reserva(bigint, bigint, timestamptz, timestamptz, integer, text);
DROP FUNCTION IF EXISTS cancelar_reserva(bigint, bigint);
\ir ../05_functions.sql
\ir ../06_views.sql
\ir ../07_carga.sql
\ir ../08_ocupacao.sql
\ir ../11_role.sql

-- A role auxiliar só pode conectar e enxergar o schema; nada de objetos.
DO $$
BEGIN
    EXECUTE format('GRANT CONNECT ON DATABASE %I TO sem_grant_b_teste', current_database());
END $$;
GRANT USAGE ON SCHEMA public TO sem_grant_b_teste;

-- ---------- helpers temporários (mesmo padrão dos outros testes) -----
CREATE TEMP TABLE resultado (
    n         serial PRIMARY KEY,
    tabela    text,
    descricao text,
    ok        boolean,
    obtido    text
);

CREATE FUNCTION pg_temp.espera_ok(p_tabela text, p_desc text, p_sql text, p_papel text DEFAULT NULL) RETURNS void
LANGUAGE plpgsql AS $f$
BEGIN
    BEGIN
        IF p_papel IS NOT NULL THEN EXECUTE format('SET LOCAL ROLE %I', p_papel); END IF;
        EXECUTE p_sql;
        IF p_papel IS NOT NULL THEN RESET ROLE; END IF;
        INSERT INTO resultado(tabela, descricao, ok, obtido) VALUES (p_tabela, p_desc, true, 'sucesso');
        RAISE NOTICE '[OK]     % | % -> sucesso', p_tabela, p_desc;
    EXCEPTION WHEN OTHERS THEN
        INSERT INTO resultado(tabela, descricao, ok, obtido) VALUES (p_tabela, p_desc, false, SQLSTATE || ' ' || SQLERRM);
        RAISE NOTICE '[FALHA]  % | % -> deveria funcionar, mas deu: % %', p_tabela, p_desc, SQLSTATE, SQLERRM;
    END;
END $f$;

CREATE FUNCTION pg_temp.espera_erro(p_tabela text, p_desc text, p_sql text,
                                    p_sqlstate text, p_papel text DEFAULT NULL) RETURNS void
LANGUAGE plpgsql AS $f$
DECLARE v_msg text; v_ok boolean;
BEGIN
    BEGIN
        IF p_papel IS NOT NULL THEN EXECUTE format('SET LOCAL ROLE %I', p_papel); END IF;
        EXECUTE p_sql;
        IF p_papel IS NOT NULL THEN RESET ROLE; END IF;
        INSERT INTO resultado(tabela, descricao, ok, obtido) VALUES (p_tabela, p_desc, false, 'executou sem erro');
        RAISE NOTICE '[FALHA]  % | % -> deveria falhar (%), mas executou', p_tabela, p_desc, p_sqlstate;
        RETURN;
    EXCEPTION WHEN OTHERS THEN
        GET STACKED DIAGNOSTICS v_msg = MESSAGE_TEXT;
        v_ok := SQLSTATE = p_sqlstate;
        INSERT INTO resultado(tabela, descricao, ok, obtido)
        VALUES (p_tabela, p_desc, v_ok, SQLSTATE || ' ' || v_msg);
        IF v_ok THEN
            RAISE NOTICE '[OK]     % | % -> falhou como esperado: %', p_tabela, p_desc, SQLSTATE;
        ELSE
            RAISE NOTICE '[FALHA]  % | % -> esperado %, obtido % (%)', p_tabela, p_desc, p_sqlstate, SQLSTATE, v_msg;
        END IF;
    END;
END $f$;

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
-- Catálogo: a role existe e tem o mínimo
-- =====================================================================
SELECT pg_temp.espera_verdadeiro('catalogo','app_reservas existe e pode logar',
  $q$SELECT rolcanlogin FROM pg_roles WHERE rolname = 'app_reservas'$q$);
SELECT pg_temp.espera_verdadeiro('catalogo','app_reservas tem senha definida',
  $q$SELECT rolpassword IS NOT NULL FROM pg_authid WHERE rolname = 'app_reservas'$q$);
SELECT pg_temp.espera_verdadeiro('catalogo','app_reservas tem CONNECT no banco atual',
  $q$SELECT has_database_privilege('app_reservas', current_database(), 'CONNECT')$q$);
SELECT pg_temp.espera_verdadeiro('catalogo','app_reservas tem USAGE no schema public',
  $q$SELECT has_schema_privilege('app_reservas', 'public', 'USAGE')$q$);
SELECT pg_temp.espera_verdadeiro('catalogo','app_reservas NÃO tem CREATE no schema public',
  $q$SELECT NOT has_schema_privilege('app_reservas', 'public', 'CREATE')$q$);
SELECT pg_temp.espera_verdadeiro('catalogo','app_reservas tem USAGE no domain status_reserva',
  $q$SELECT has_type_privilege('app_reservas', 'status_reserva', 'USAGE')$q$);

-- =====================================================================
-- Catálogo: leitura só pelas views
-- =====================================================================
SELECT pg_temp.espera_verdadeiro('catalogo','app_reservas lê v_agenda_dia',
  $q$SELECT has_table_privilege('app_reservas', 'v_agenda_dia', 'SELECT')$q$);
SELECT pg_temp.espera_verdadeiro('catalogo','app_reservas lê v_reservas_usuario',
  $q$SELECT has_table_privilege('app_reservas', 'v_reservas_usuario', 'SELECT')$q$);
SELECT pg_temp.espera_verdadeiro('catalogo','app_reservas lê mv_ocupacao_mensal',
  $q$SELECT has_table_privilege('app_reservas', 'mv_ocupacao_mensal', 'SELECT')$q$);
SELECT pg_temp.espera_verdadeiro('catalogo','app_reservas NÃO lê reserva',
  $q$SELECT NOT has_table_privilege('app_reservas', 'reserva', 'SELECT')$q$);
SELECT pg_temp.espera_verdadeiro('catalogo','app_reservas NÃO lê usuario',
  $q$SELECT NOT has_table_privilege('app_reservas', 'usuario', 'SELECT')$q$);
SELECT pg_temp.espera_verdadeiro('catalogo','app_reservas NÃO lê log_reserva',
  $q$SELECT NOT has_table_privilege('app_reservas', 'log_reserva', 'SELECT')$q$);
SELECT pg_temp.espera_verdadeiro('catalogo','app_reservas NÃO escreve em reserva',
  $q$SELECT NOT has_table_privilege('app_reservas', 'reserva', 'INSERT')
        AND NOT has_table_privilege('app_reservas', 'reserva', 'UPDATE')
        AND NOT has_table_privilege('app_reservas', 'reserva', 'DELETE')$q$);

-- =====================================================================
-- Catálogo: EXECUTE somente nas três functions
-- =====================================================================
SELECT pg_temp.espera_verdadeiro('catalogo','app_reservas executa criar_reserva',
  $q$SELECT has_function_privilege('app_reservas',
       'criar_reserva(bigint,bigint,timestamptz,timestamptz,integer,text)', 'EXECUTE')$q$);
SELECT pg_temp.espera_verdadeiro('catalogo','app_reservas executa cancelar_reserva',
  $q$SELECT has_function_privilege('app_reservas',
       'cancelar_reserva(bigint,bigint)', 'EXECUTE')$q$);
SELECT pg_temp.espera_verdadeiro('catalogo','app_reservas executa taxa_ocupacao',
  $q$SELECT has_function_privilege('app_reservas',
       'taxa_ocupacao(bigint,date)', 'EXECUTE')$q$);
SELECT pg_temp.espera_verdadeiro('catalogo','PUBLIC não executa criar_reserva',
  $q$SELECT NOT has_function_privilege('public',
       'criar_reserva(bigint,bigint,timestamptz,timestamptz,integer,text)', 'EXECUTE')$q$);

-- =====================================================================
-- Comportamento real como app_reservas
-- =====================================================================
SELECT pg_temp.espera_ok('comportamento','app_reservas consulta v_agenda_dia',
  $q$SELECT count(*) FROM v_agenda_dia$q$, 'app_reservas');
SELECT pg_temp.espera_ok('comportamento','app_reservas consulta v_reservas_usuario',
  $q$SELECT count(*) FROM v_reservas_usuario$q$, 'app_reservas');
SELECT pg_temp.espera_ok('comportamento','app_reservas consulta mv_ocupacao_mensal',
  $q$SELECT count(*) FROM mv_ocupacao_mensal$q$, 'app_reservas');
SELECT pg_temp.espera_ok('comportamento','app_reservas chama taxa_ocupacao',
  format($q$SELECT taxa_ocupacao(%s, date_trunc('month', current_date)::date)$q$,
         (SELECT min(id) FROM sala)),
  'app_reservas');

SELECT pg_temp.espera_erro('comportamento','app_reservas NÃO lê reserva direto',
  $q$SELECT count(*) FROM reserva$q$, '42501', 'app_reservas');
SELECT pg_temp.espera_erro('comportamento','app_reservas NÃO insere em reserva',
  $q$INSERT INTO reserva (sala_id, usuario_id, periodo, status, num_participantes)
     VALUES (1, 1, tstzrange(now() + interval '900 days', now() + interval '900 days 2 hours'), 'ATIVA', 1)$q$,
  '42501', 'app_reservas');
SELECT pg_temp.espera_erro('comportamento','app_reservas NÃO cria tabela (sem CREATE no schema)',
  $q$CREATE TABLE tentativa_proibida_b (id int)$q$, '42501', 'app_reservas');

-- =====================================================================
-- Fluxo completo: criar e cancelar via functions, como app_reservas
-- =====================================================================
-- A reserva usa um dia bem no futuro (fora da janela da carga), então não
-- colide com o EXCLUDE. Os ids são resolvidos como superusuário e embutidos
-- no SQL, pois app_reservas não pode ler as tabelas.
SELECT pg_temp.espera_ok('fluxo','app_reservas cria reserva via criar_reserva',
  format($q$SELECT criar_reserva(%s, %s, %L, %L, 5, 'role-criar-b')$q$,
         (SELECT id FROM usuario WHERE email = 'demo@ufpb.br'),
         (SELECT min(id) FROM sala),
         ((current_date + 200)::timestamp + time '08:00') AT TIME ZONE 'America/Fortaleza',
         ((current_date + 200)::timestamp + time '10:00') AT TIME ZONE 'America/Fortaleza'),
  'app_reservas');

SELECT pg_temp.espera_verdadeiro('fluxo','a reserva criada por app_reservas foi gravada',
  $q$SELECT count(*) = 1 FROM reserva WHERE finalidade = 'role-criar-b'$q$);

SELECT pg_temp.espera_ok('fluxo','app_reservas cancela a própria reserva',
  format($q$SELECT cancelar_reserva(%s, %s)$q$,
         (SELECT id FROM reserva WHERE finalidade = 'role-criar-b'),
         (SELECT id FROM usuario WHERE email = 'demo@ufpb.br')),
  'app_reservas');

SELECT pg_temp.espera_verdadeiro('fluxo','a reserva ficou CANCELADA',
  $q$SELECT status = 'CANCELADA' FROM reserva WHERE finalidade = 'role-criar-b'$q$);

-- =====================================================================
-- Role sem GRANT: prova que o PUBLIC foi revogado
-- =====================================================================
SELECT pg_temp.espera_erro('sem_grant','role sem grant NÃO lê v_agenda_dia',
  $q$SELECT count(*) FROM v_agenda_dia$q$, '42501', 'sem_grant_b_teste');
SELECT pg_temp.espera_erro('sem_grant','role sem grant NÃO lê reserva',
  $q$SELECT count(*) FROM reserva$q$, '42501', 'sem_grant_b_teste');
SELECT pg_temp.espera_erro('sem_grant','role sem grant NÃO executa criar_reserva',
  $q$SELECT criar_reserva(1, 1, now() + interval '901 days',
                          now() + interval '901 days 2 hours', 1, 'x')$q$,
  '42501', 'sem_grant_b_teste');
SELECT pg_temp.espera_erro('sem_grant','role sem grant NÃO executa taxa_ocupacao',
  $q$SELECT taxa_ocupacao(1, current_date)$q$, '42501', 'sem_grant_b_teste');

-- =====================================================================
-- Limpeza da role auxiliar
-- =====================================================================
DO $$
BEGIN
    EXECUTE format('REVOKE ALL ON DATABASE %I FROM sem_grant_b_teste', current_database());
    DROP OWNED BY sem_grant_b_teste;
    DROP ROLE sem_grant_b_teste;
END $$;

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
