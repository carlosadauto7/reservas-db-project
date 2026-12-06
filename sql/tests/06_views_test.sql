-- =====================================================================
-- sql/tests/06_views_test.sql — testes das views (06_views.sql)
--
-- Como rodar (a partir da raiz do repositório):
--   psql "postgresql://reservas:reservas@localhost:5440/reservas_test" \
--        -f sql/tests/06_views_test.sql
-- ATENÇÃO: recria o schema (apaga dados). A trava abaixo só aceita banco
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
\ir ../06_views.sql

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

-- ---------- dados para as views --------------------------------------
-- Datas em America/Fortaleza (-03). O dia local é 2026-12-10.
INSERT INTO reserva (sala_id, usuario_id, periodo, status, num_participantes, finalidade) VALUES
  ((SELECT id FROM sala WHERE nome='Sala 101'),
   (SELECT id FROM usuario WHERE email='ana@ufpb.br'),
   tstzrange('2026-12-10 10:00-03','2026-12-10 12:00-03','[)'), 'ATIVA', 20, 'ana-1'),
  ((SELECT id FROM sala WHERE nome='Sala 101'),
   (SELECT id FROM usuario WHERE email='ana@ufpb.br'),
   tstzrange('2026-12-11 10:00-03','2026-12-11 12:00-03','[)'), 'ATIVA', 20, 'ana-2'),
  ((SELECT id FROM sala WHERE nome='Sala 102'),
   (SELECT id FROM usuario WHERE email='beto@ufpb.br'),
   tstzrange('2026-12-10 10:00-03','2026-12-10 12:00-03','[)'), 'CANCELADA', 10, 'beto-canc'),
  ((SELECT id FROM sala WHERE nome='Sala 103'),
   (SELECT id FROM usuario WHERE email='carla@ufpb.br'),
   tstzrange('2025-01-10 10:00-03','2025-01-10 12:00-03','[)'), 'ATIVA', 10, 'carla-passada'),
  ((SELECT id FROM sala WHERE nome='Sala 104'),
   (SELECT id FROM usuario WHERE email='davi@ufpb.br'),
   tstzrange('2026-12-10 23:00-03','2026-12-11 01:00-03','[)'), 'ATIVA', 10, 'davi-tz');

-- =====================================================================
-- Infraestrutura
-- =====================================================================
SELECT pg_temp.espera_verdadeiro('infra','v_agenda_dia é uma view',
  $q$SELECT relkind = 'v' FROM pg_class WHERE oid = 'v_agenda_dia'::regclass$q$);
SELECT pg_temp.espera_verdadeiro('infra','v_reservas_usuario é uma view',
  $q$SELECT relkind = 'v' FROM pg_class WHERE oid = 'v_reservas_usuario'::regclass$q$);
SELECT pg_temp.espera_verdadeiro('infra','v_agenda_dia tem as colunas esperadas',
  $q$SELECT count(*) = 14 FROM information_schema.columns
     WHERE table_schema='public' AND table_name='v_agenda_dia'
       AND column_name IN ('reserva_id','sala_id','sala_nome','sala_tipo','localizacao',
                           'dia','inicio','fim','usuario_id','usuario_nome','usuario_email',
                           'status','num_participantes','finalidade')$q$);
SELECT pg_temp.espera_verdadeiro('infra','v_reservas_usuario tem as colunas esperadas',
  $q$SELECT count(*) = 16 FROM information_schema.columns
     WHERE table_schema='public' AND table_name='v_reservas_usuario'
       AND column_name IN ('usuario_id','usuario_nome','usuario_email','perfil',
                           'reserva_id','sala_id','sala_nome','sala_tipo','periodo',
                           'inicio','fim','dia','status','num_participantes','finalidade',
                           'criado_em')$q$);
SELECT pg_temp.espera_verdadeiro('infra','a view tem comentário',
  $q$SELECT obj_description('v_agenda_dia'::regclass, 'pg_class') IS NOT NULL$q$);

-- =====================================================================
-- v_agenda_dia
-- =====================================================================
SELECT pg_temp.espera_verdadeiro('agenda','ana-1 aparece com sala, usuário, dia e status',
  $q$SELECT count(*) = 1 FROM v_agenda_dia
     WHERE finalidade='ana-1' AND sala_nome='Sala 101'
       AND usuario_nome='Ana Professora' AND status='ATIVA'
       AND dia = date '2026-12-10'$q$);
SELECT pg_temp.espera_verdadeiro('agenda','inicio/fim são timestamptz corretos (10:00-03 = 13:00 UTC)',
  $q$SELECT inicio = '2026-12-10 13:00:00+00'::timestamptz
         AND fim    = '2026-12-10 15:00:00+00'::timestamptz
     FROM v_agenda_dia WHERE finalidade='ana-1'$q$);
SELECT pg_temp.espera_verdadeiro('agenda','a view NÃO filtra status: a CANCELADA aparece',
  $q$SELECT count(*) = 1 FROM v_agenda_dia
     WHERE finalidade='beto-canc' AND status='CANCELADA'$q$);
SELECT pg_temp.espera_verdadeiro('agenda','dia usa o fuso local: 23:00-03 ainda é dia 10',
  $q$SELECT dia = date '2026-12-10'
     FROM v_agenda_dia WHERE finalidade='davi-tz'$q$);
SELECT pg_temp.espera_verdadeiro('agenda','a view traz o tipo e a localização da sala',
  $q$SELECT sala_tipo='SALA' AND localizacao='Bloco A'
     FROM v_agenda_dia WHERE finalidade='ana-1'$q$);

-- =====================================================================
-- v_reservas_usuario
-- =====================================================================
SELECT pg_temp.espera_verdadeiro('usuario','ana aparece com 2 reservas',
  $q$SELECT count(*) = 2 FROM v_reservas_usuario
     WHERE usuario_email='ana@ufpb.br' AND reserva_id IS NOT NULL$q$);
SELECT pg_temp.espera_verdadeiro('usuario','elisa (sem reservas) aparece com reserva_id NULL (LEFT JOIN)',
  $q$SELECT count(*) = 1 AND bool_and(reserva_id IS NULL)
     FROM v_reservas_usuario WHERE usuario_email='elisa@ufpb.br'$q$);
SELECT pg_temp.espera_verdadeiro('usuario','a linha traz perfil, sala, período e status',
  $q$SELECT perfil='ALUNO' AND sala_nome='Sala 102' AND status='CANCELADA'
         AND lower(periodo) = '2026-12-10 13:00:00+00'::timestamptz
     FROM v_reservas_usuario WHERE usuario_email='beto@ufpb.br'$q$);
SELECT pg_temp.espera_verdadeiro('usuario','dia local correto na v_reservas_usuario',
  $q$SELECT dia = date '2026-12-10' FROM v_reservas_usuario WHERE finalidade='davi-tz'$q$);
SELECT pg_temp.espera_verdadeiro('usuario','reserva passada também aparece (a view não filtra tempo)',
  $q$SELECT count(*) = 1 FROM v_reservas_usuario WHERE finalidade='carla-passada'$q$);

-- =====================================================================
-- Idempotência: recriar as views não perde dados
-- =====================================================================
\ir ../06_views.sql

SELECT pg_temp.espera_verdadeiro('idempotencia','recriar as views mantém as 5 reservas',
  $q$SELECT count(*) = 5 FROM reserva$q$);
SELECT pg_temp.espera_verdadeiro('idempotencia','a view continua respondendo após recriar',
  $q$SELECT count(*) = 5 FROM v_agenda_dia$q$);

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
