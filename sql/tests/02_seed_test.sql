-- =====================================================================
-- sql/tests/02_seed_test.sql — testes do seed base (02_seed_base.sql)
--
-- Como rodar (a partir da raiz do repositório):
--   psql "postgresql://reservas:reservas@localhost:5440/reservas_test" \
--        -f sql/tests/02_seed_test.sql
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
\ir ../02_seed_base.sql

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
-- Contagens e idempotência
-- =====================================================================
SELECT pg_temp.espera_verdadeiro('contagens','57 usuários (7 fixos + 50 alunos)',
  $q$SELECT count(*) = 57 FROM usuario$q$);
SELECT pg_temp.espera_verdadeiro('contagens','24 salas (16 salas + 8 laboratórios)',
  $q$SELECT count(*) = 24 FROM sala$q$);
SELECT pg_temp.espera_verdadeiro('contagens','8 recursos',
  $q$SELECT count(*) = 8 FROM recurso$q$);
SELECT pg_temp.espera_verdadeiro('contagens','88 vínculos sala_recurso (16×3 + 8×5)',
  $q$SELECT count(*) = 88 FROM sala_recurso$q$);

-- Reexecuta o seed: ON CONFLICT deve manter as mesmas contagens.
\ir ../02_seed_base.sql

SELECT pg_temp.espera_verdadeiro('idempotencia','reexecutar o seed não duplica usuários',
  $q$SELECT count(*) = 57 FROM usuario$q$);
SELECT pg_temp.espera_verdadeiro('idempotencia','reexecutar o seed não duplica salas',
  $q$SELECT count(*) = 24 FROM sala$q$);
SELECT pg_temp.espera_verdadeiro('idempotencia','reexecutar o seed não duplica sala_recurso',
  $q$SELECT count(*) = 88 FROM sala_recurso$q$);

-- =====================================================================
-- Usuários
-- =====================================================================
SELECT pg_temp.espera_verdadeiro('usuarios','os 7 e-mails fixos existem',
  $q$SELECT count(*) = 7 FROM usuario
     WHERE email IN ('admin@ufpb.br','ana@ufpb.br','beto@ufpb.br','carla@ufpb.br',
                     'davi@ufpb.br','elisa@ufpb.br','demo@ufpb.br')$q$);
SELECT pg_temp.espera_verdadeiro('usuarios','os 50 alunos sintéticos existem (aluno01..aluno50)',
  $q$SELECT count(*) = 50 FROM usuario
     WHERE email ~ '^aluno[0-9]{2}@ufpb\.br$'$q$);
SELECT pg_temp.espera_verdadeiro('usuarios','demo@ufpb.br é ALUNO ativo',
  $q$SELECT perfil = 'ALUNO' AND ativo FROM usuario WHERE email = 'demo@ufpb.br'$q$);
SELECT pg_temp.espera_verdadeiro('usuarios','admin@ufpb.br é ADMIN',
  $q$SELECT perfil = 'ADMIN' FROM usuario WHERE email = 'admin@ufpb.br'$q$);
SELECT pg_temp.espera_verdadeiro('usuarios','todos os usuários do seed estão ativos',
  $q$SELECT bool_and(ativo) FROM usuario$q$);

-- =====================================================================
-- Salas
-- =====================================================================
SELECT pg_temp.espera_verdadeiro('salas','16 salas do Bloco A (Sala 101..116)',
  $q$SELECT count(*) = 16 FROM sala WHERE tipo = 'SALA' AND localizacao = 'Bloco A'$q$);
SELECT pg_temp.espera_verdadeiro('salas','8 laboratórios do Bloco B',
  $q$SELECT count(*) = 8 FROM sala WHERE tipo = 'LABORATORIO' AND localizacao = 'Bloco B'$q$);
SELECT pg_temp.espera_verdadeiro('salas','capacidades das salas são 20/30/40/50',
  $q$SELECT count(*) = 16 AND min(capacidade) = 20 AND max(capacidade) = 50
     FROM sala WHERE tipo = 'SALA'$q$);
SELECT pg_temp.espera_verdadeiro('salas','capacidades dos laboratórios são 20/30/40',
  $q$SELECT count(*) = 8 AND min(capacidade) = 20 AND max(capacidade) = 40
     FROM sala WHERE tipo = 'LABORATORIO'$q$);
SELECT pg_temp.espera_verdadeiro('salas','todas as salas estão ativas',
  $q$SELECT bool_and(ativa) FROM sala$q$);

-- =====================================================================
-- Recursos
-- =====================================================================
SELECT pg_temp.espera_verdadeiro('recursos','os 8 recursos esperados existem',
  $q$SELECT count(*) = 8 FROM recurso
     WHERE nome IN ('Projetor','Ar-condicionado','Quadro branco','Computador',
                    'Bancada','Microscópio','Impressora 3D','Lousa digital')$q$);
SELECT pg_temp.espera_verdadeiro('recursos','toda sala tem 3 recursos comuns',
  $q$SELECT count(*) = 24 FROM (
       SELECT s.id FROM sala s JOIN sala_recurso sr ON sr.sala_id = s.id
       JOIN recurso r ON r.id = sr.recurso_id
       WHERE r.nome IN ('Projetor','Ar-condicionado','Quadro branco')
       GROUP BY s.id HAVING count(*) = 3
     ) x$q$);
SELECT pg_temp.espera_verdadeiro('recursos','todo laboratório tem 5 recursos (3 comuns + 2 de lab)',
  $q$SELECT count(*) = 8 FROM (
       SELECT s.id FROM sala s JOIN sala_recurso sr ON sr.sala_id = s.id
       WHERE s.tipo = 'LABORATORIO'
       GROUP BY s.id HAVING count(*) = 5
     ) x$q$);
SELECT pg_temp.espera_verdadeiro('recursos','toda quantidade é 1',
  $q$SELECT bool_and(quantidade = 1) FROM sala_recurso$q$);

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
