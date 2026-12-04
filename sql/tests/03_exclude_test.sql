-- =====================================================================
-- sql/tests/03_exclude_test.sql — testes do EXCLUDE (03_exclude.sql)
--
-- Como rodar (a partir da raiz do repositório):
--   psql "postgresql://reservas:reservas@localhost:5440/reservas_test" \
--        -f sql/tests/03_exclude_test.sql
-- ATENÇÃO: recria o schema (apaga dados). A trava abaixo só aceita banco
-- cujo nome termine em "_test".
-- Aplica 01_schema.sql e depois 03_exclude.sql (nessa ordem).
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

-- ---------- helpers temporários (mesmo padrão do 01_schema_test) -----
CREATE TEMP TABLE resultado (
    n         serial PRIMARY KEY,
    tabela    text,
    descricao text,
    ok        boolean,
    obtido    text
);

CREATE FUNCTION pg_temp.espera_ok(p_tabela text, p_desc text, p_sql text) RETURNS void
LANGUAGE plpgsql AS $f$
BEGIN
    BEGIN
        EXECUTE p_sql;
        INSERT INTO resultado(tabela, descricao, ok, obtido) VALUES (p_tabela, p_desc, true, 'sucesso');
        RAISE NOTICE '[OK]     % | % -> sucesso', p_tabela, p_desc;
    EXCEPTION WHEN OTHERS THEN
        INSERT INTO resultado(tabela, descricao, ok, obtido) VALUES (p_tabela, p_desc, false, SQLSTATE || ' ' || SQLERRM);
        RAISE NOTICE '[FALHA]  % | % -> deveria funcionar, mas deu: % %', p_tabela, p_desc, SQLSTATE, SQLERRM;
    END;
END $f$;

CREATE FUNCTION pg_temp.espera_erro(p_tabela text, p_desc text, p_sql text,
                                    p_sqlstate text, p_alvo text DEFAULT NULL) RETURNS void
LANGUAGE plpgsql AS $f$
DECLARE
    v_cons text; v_col text; v_msg text; v_ok boolean;
BEGIN
    BEGIN
        EXECUTE p_sql;
        INSERT INTO resultado(tabela, descricao, ok, obtido) VALUES (p_tabela, p_desc, false, 'executou sem erro');
        RAISE NOTICE '[FALHA]  % | % -> deveria falhar (%), mas executou', p_tabela, p_desc, p_sqlstate;
        RETURN;
    EXCEPTION WHEN OTHERS THEN
        GET STACKED DIAGNOSTICS v_cons = CONSTRAINT_NAME, v_col = COLUMN_NAME, v_msg = MESSAGE_TEXT;
        v_ok := SQLSTATE = p_sqlstate
                AND (p_alvo IS NULL OR p_alvo IN (coalesce(v_cons,''), coalesce(v_col,'')));
        INSERT INTO resultado(tabela, descricao, ok, obtido)
        VALUES (p_tabela, p_desc, v_ok, SQLSTATE || ' ' || coalesce(nullif(v_cons,''), nullif(v_col,''), '-'));
        IF v_ok THEN
            RAISE NOTICE '[OK]     % | % -> falhou como esperado: % (%)', p_tabela, p_desc, SQLSTATE, coalesce(nullif(v_cons,''), nullif(v_col,''), v_msg);
        ELSE
            RAISE NOTICE '[FALHA]  % | % -> esperado % / %, obtido % / % (%)', p_tabela, p_desc,
                         p_sqlstate, coalesce(p_alvo,'(qualquer)'), SQLSTATE, coalesce(nullif(v_cons,''), nullif(v_col,''), '-'), v_msg;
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

-- Monta o INSERT de uma reserva (usa o usuário Ana). Horários em UTC, '[)'.
-- p_tag vai em "finalidade" e serve para localizar a linha depois.
CREATE FUNCTION pg_temp.reserva_sql(p_sala text, p_ini text, p_fim text,
                                    p_status text DEFAULT 'ATIVA', p_tag text DEFAULT NULL) RETURNS text
LANGUAGE sql AS $f$
    SELECT format($q$INSERT INTO reserva(sala_id,usuario_id,periodo,status,num_participantes,finalidade)
                     VALUES ((SELECT id FROM sala WHERE nome=%L),
                             (SELECT id FROM usuario WHERE email='ana@ufpb.br'),
                             tstzrange(%L,%L,'[)'),%L,5,%L)$q$,
                  p_sala, p_ini || '+00', p_fim || '+00', p_status, p_tag)
$f$;

\o /dev/null

-- ---------- dados-base ------------------------------------------------
INSERT INTO usuario(nome,email,perfil) VALUES ('Ana','ana@ufpb.br','PROFESSOR');
INSERT INTO sala(nome,tipo,capacidade) VALUES ('LAB-01','LABORATORIO',30),('SALA-101','SALA',40);

-- =====================================================================
-- Infraestrutura
-- =====================================================================
SELECT pg_temp.espera_verdadeiro('infra','extensão btree_gist instalada',
  $q$SELECT count(*)=1 FROM pg_extension WHERE extname='btree_gist'$q$);
SELECT pg_temp.espera_verdadeiro('infra','constraint EXCLUDE existe (contype = x) em reserva',
  $q$SELECT count(*)=1 FROM pg_constraint
     WHERE conname='reserva_sem_sobreposicao_ex' AND contype='x' AND conrelid='reserva'::regclass$q$);

-- =====================================================================
-- Conflitos na mesma sala (devem ser rejeitados: 23P01)
-- Base: LAB-01, 2026-12-10, [10h,12h)
-- =====================================================================
SELECT pg_temp.espera_ok('exclude','reserva-base [10h,12h) em LAB-01',
  pg_temp.reserva_sql('LAB-01','2026-12-10 10:00','2026-12-10 12:00'));
SELECT pg_temp.espera_erro('exclude','sobreposição parcial [11h,13h)',
  pg_temp.reserva_sql('LAB-01','2026-12-10 11:00','2026-12-10 13:00'),'23P01','reserva_sem_sobreposicao_ex');
SELECT pg_temp.espera_erro('exclude','sobreposição parcial pelo início [09h,11h)',
  pg_temp.reserva_sql('LAB-01','2026-12-10 09:00','2026-12-10 11:00'),'23P01','reserva_sem_sobreposicao_ex');
SELECT pg_temp.espera_erro('exclude','contida na base [10h30,11h30)',
  pg_temp.reserva_sql('LAB-01','2026-12-10 10:30','2026-12-10 11:30'),'23P01','reserva_sem_sobreposicao_ex');
SELECT pg_temp.espera_erro('exclude','contém a base [09h,13h)',
  pg_temp.reserva_sql('LAB-01','2026-12-10 09:00','2026-12-10 13:00'),'23P01','reserva_sem_sobreposicao_ex');
SELECT pg_temp.espera_erro('exclude','faixa idêntica [10h,12h)',
  pg_temp.reserva_sql('LAB-01','2026-12-10 10:00','2026-12-10 12:00'),'23P01','reserva_sem_sobreposicao_ex');

-- =====================================================================
-- Casos que devem passar
-- =====================================================================
SELECT pg_temp.espera_ok('exclude','encostada depois [12h,14h) (fim aberto)',
  pg_temp.reserva_sql('LAB-01','2026-12-10 12:00','2026-12-10 14:00'));
SELECT pg_temp.espera_ok('exclude','encostada antes [08h,10h)',
  pg_temp.reserva_sql('LAB-01','2026-12-10 08:00','2026-12-10 10:00'));
SELECT pg_temp.espera_ok('exclude','mesma faixa [10h,12h) em OUTRA sala',
  pg_temp.reserva_sql('SALA-101','2026-12-10 10:00','2026-12-10 12:00'));
SELECT pg_temp.espera_ok('exclude','mesma sala em OUTRO dia, mesmo horário',
  pg_temp.reserva_sql('LAB-01','2026-12-11 10:00','2026-12-11 12:00'));

-- =====================================================================
-- Reservas CANCELADAS não bloqueiam (efeito do WHERE status = 'ATIVA')
-- =====================================================================
SELECT pg_temp.espera_ok('exclude','CANCELADA sobre faixa ocupada por ATIVA é aceita',
  pg_temp.reserva_sql('LAB-01','2026-12-10 10:00','2026-12-10 12:00','CANCELADA'));
SELECT pg_temp.espera_ok('exclude','duas CANCELADAS sobrepostas coexistem',
  pg_temp.reserva_sql('LAB-01','2026-12-10 10:30','2026-12-10 11:30','CANCELADA'));
SELECT pg_temp.espera_ok('exclude','ATIVA sobre faixa com apenas CANCELADA [15h,17h)',
  pg_temp.reserva_sql('LAB-01','2026-12-10 15:00','2026-12-10 17:00','CANCELADA'));
SELECT pg_temp.espera_ok('exclude','... nova ATIVA [16h,18h) passa por cima da CANCELADA',
  pg_temp.reserva_sql('LAB-01','2026-12-10 16:00','2026-12-10 18:00'));

-- =====================================================================
-- Cancelar libera o horário (dia 12, tag "alvo")
-- =====================================================================
SELECT pg_temp.espera_ok('cancelamento','reserva alvo ATIVA [10h,12h) dia 12',
  pg_temp.reserva_sql('LAB-01','2026-12-12 10:00','2026-12-12 12:00','ATIVA','alvo'));
SELECT pg_temp.espera_erro('cancelamento','antes de cancelar: nova reserva no mesmo horário é rejeitada',
  pg_temp.reserva_sql('LAB-01','2026-12-12 10:00','2026-12-12 12:00','ATIVA','nova'),'23P01','reserva_sem_sobreposicao_ex');
SELECT pg_temp.espera_ok('cancelamento','cancelar a reserva alvo (UPDATE status)',
  $q$UPDATE reserva SET status='CANCELADA' WHERE finalidade='alvo'$q$);
SELECT pg_temp.espera_ok('cancelamento','depois de cancelar: nova reserva no mesmo horário passa',
  pg_temp.reserva_sql('LAB-01','2026-12-12 10:00','2026-12-12 12:00','ATIVA','nova'));
SELECT pg_temp.espera_erro('cancelamento','reativar a cancelada colide com a nova ATIVA',
  $q$UPDATE reserva SET status='ATIVA' WHERE finalidade='alvo'$q$,'23P01','reserva_sem_sobreposicao_ex');

-- =====================================================================
-- A regra vale também em UPDATE de período
-- =====================================================================
SELECT pg_temp.espera_ok('update','reserva móvel [18h,19h) dia 10',
  pg_temp.reserva_sql('LAB-01','2026-12-10 19:00','2026-12-10 20:00','ATIVA','movel'));
SELECT pg_temp.espera_erro('update','mover a reserva para cima de [16h,18h) é rejeitado',
  $q$UPDATE reserva SET periodo = tstzrange('2026-12-10 17:00+00','2026-12-10 19:30+00','[)') WHERE finalidade='movel'$q$,
  '23P01','reserva_sem_sobreposicao_ex');
SELECT pg_temp.espera_ok('update','mover para horário livre [20h,21h) passa',
  $q$UPDATE reserva SET periodo = tstzrange('2026-12-10 20:00+00','2026-12-10 21:00+00','[)') WHERE finalidade='movel'$q$);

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
