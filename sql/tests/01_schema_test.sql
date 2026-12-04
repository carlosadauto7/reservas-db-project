-- =====================================================================
-- sql/tests/01_schema_test.sql — testes isolados do 01_schema.sql
--
-- Como rodar (a partir da raiz do repositório):
--   psql "postgresql://reservas:reservas@localhost:5440/reservas_test" \
--        -f sql/tests/01_schema_test.sql
-- ATENÇÃO: roda no banco reservas_test (o script RECRIA o schema e apaga
-- dados). Uma trava abaixo recusa qualquer banco cujo nome não termine em
-- "_test". Criar o banco (uma vez):  CREATE DATABASE reservas_test;
--
-- Cada caso declara o que ESPERA (sucesso, ou erro com SQLSTATE e nome da
-- restrição/coluna) e o script compara com o que o banco REALMENTE devolveu.
-- Termina com erro se algum caso falhar.
-- =====================================================================
\set QUIET on
SET client_min_messages = notice;

-- ---------- TRAVA DE SEGURANÇA --------------------------------------
-- O script abaixo faz DROP/CREATE das tabelas. Só pode rodar em banco de teste.
-- ON_ERROR_STOP é ligado aqui dentro para a trava valer mesmo se o usuário
-- esquecer de passar -v ON_ERROR_STOP=1 na linha de comando.
\set ON_ERROR_STOP on
DO $$
BEGIN
    IF current_database() NOT LIKE '%\_test' THEN
        RAISE EXCEPTION 'TRAVA: banco "%" não termina em _test; teste abortado para não apagar dados reais.',
                        current_database();
    END IF;
END $$;

-- Recria o schema do zero (idempotente) -> testes sempre partem de base limpa
\ir ../01_schema.sql
-- O EXCLUDE (anti-sobreposição) vive em outro script, aplicado após o schema.
\ir ../03_exclude.sql

-- ---------- helpers temporários (somem ao fim da sessão) -------------
CREATE TEMP TABLE resultado (
    n         serial PRIMARY KEY,
    tabela    text,
    descricao text,
    ok        boolean,
    obtido    text
);

-- Espera que o SQL execute sem erro.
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

-- Espera que o SQL FALHE com o SQLSTATE dado e, se informado, com a
-- restrição (constraint_name) ou coluna (column_name) indicada.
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

-- Espera que uma consulta escalar booleana retorne TRUE.
CREATE FUNCTION pg_temp.espera_verdadeiro(p_tabela text, p_desc text, p_sql text) RETURNS void
LANGUAGE plpgsql AS $f$
DECLARE v boolean;
BEGIN
    EXECUTE p_sql INTO v;
    INSERT INTO resultado(tabela, descricao, ok, obtido) VALUES (p_tabela, p_desc, coalesce(v,false), coalesce(v::text,'NULL'));
    IF coalesce(v,false) THEN RAISE NOTICE '[OK]     % | % -> verdadeiro', p_tabela, p_desc;
    ELSE RAISE NOTICE '[FALHA]  % | % -> esperado verdadeiro, obtido %', p_tabela, p_desc, coalesce(v::text,'NULL'); END IF;
END $f$;

-- Silencia as tabelas vazias que o SELECT das funções imprimiria (os NOTICE continuam)
\o /dev/null

-- SQLSTATEs usados:
--   23505 unique_violation | 23503 foreign_key_violation | 23502 not_null_violation
--   23514 check_violation  | 428C9 generated_always (identity) | 22000 range inválido

-- =====================================================================
-- usuario
-- =====================================================================
SELECT pg_temp.espera_ok('usuario','válido (PROFESSOR)',
  $q$INSERT INTO usuario(nome,email,perfil) VALUES ('Ana','ana@ufpb.br','PROFESSOR')$q$);
SELECT pg_temp.espera_erro('usuario','email duplicado',
  $q$INSERT INTO usuario(nome,email,perfil) VALUES ('Ana2','ana@ufpb.br','ALUNO')$q$, '23505','usuario_email_key');
SELECT pg_temp.espera_erro('usuario','perfil fora da lista',
  $q$INSERT INTO usuario(nome,email,perfil) VALUES ('Beto','beto@ufpb.br','VISITANTE')$q$, '23514','usuario_perfil_ck');
SELECT pg_temp.espera_erro('usuario','nome NULL',
  $q$INSERT INTO usuario(nome,email,perfil) VALUES (NULL,'c@ufpb.br','ALUNO')$q$, '23502','nome');
SELECT pg_temp.espera_erro('usuario','email NULL',
  $q$INSERT INTO usuario(nome,email,perfil) VALUES ('D',NULL,'ALUNO')$q$, '23502','email');
SELECT pg_temp.espera_erro('usuario','id manual (GENERATED ALWAYS)',
  $q$INSERT INTO usuario(id,nome,email,perfil) VALUES (999,'E','e@ufpb.br','ALUNO')$q$, '428C9');
SELECT pg_temp.espera_verdadeiro('usuario','defaults: ativo=true e criado_em preenchido',
  $q$SELECT ativo AND criado_em IS NOT NULL FROM usuario WHERE email='ana@ufpb.br'$q$);

-- =====================================================================
-- sala
-- =====================================================================
SELECT pg_temp.espera_ok('sala','válida com localizacao',
  $q$INSERT INTO sala(nome,tipo,capacidade,localizacao) VALUES ('LAB-01','LABORATORIO',30,'Bloco A')$q$);
SELECT pg_temp.espera_ok('sala','válida sem localizacao (nullable)',
  $q$INSERT INTO sala(nome,tipo,capacidade) VALUES ('SALA-101','SALA',40)$q$);
SELECT pg_temp.espera_erro('sala','capacidade 0',
  $q$INSERT INTO sala(nome,tipo,capacidade) VALUES ('SALA-X','SALA',0)$q$, '23514','sala_capacidade_ck');
SELECT pg_temp.espera_erro('sala','capacidade negativa',
  $q$INSERT INTO sala(nome,tipo,capacidade) VALUES ('SALA-Y','SALA',-5)$q$, '23514','sala_capacidade_ck');
SELECT pg_temp.espera_erro('sala','tipo desconhecido',
  $q$INSERT INTO sala(nome,tipo,capacidade) VALUES ('AUD-1','AUDITORIO',100)$q$, '23514','sala_tipo_ck');
SELECT pg_temp.espera_erro('sala','nome duplicado',
  $q$INSERT INTO sala(nome,tipo,capacidade) VALUES ('LAB-01','SALA',10)$q$, '23505','sala_nome_key');
SELECT pg_temp.espera_erro('sala','capacidade NULL',
  $q$INSERT INTO sala(nome,tipo,capacidade) VALUES ('SALA-Z','SALA',NULL)$q$, '23502','capacidade');
SELECT pg_temp.espera_verdadeiro('sala','default: ativa=true',
  $q$SELECT ativa FROM sala WHERE nome='LAB-01'$q$);

-- =====================================================================
-- recurso
-- =====================================================================
SELECT pg_temp.espera_ok('recurso','válido',
  $q$INSERT INTO recurso(nome) VALUES ('Projetor'),('Quadro')$q$);
SELECT pg_temp.espera_erro('recurso','nome duplicado',
  $q$INSERT INTO recurso(nome) VALUES ('Projetor')$q$, '23505','recurso_nome_key');
SELECT pg_temp.espera_erro('recurso','nome NULL',
  $q$INSERT INTO recurso(nome) VALUES (NULL)$q$, '23502','nome');

-- =====================================================================
-- sala_recurso
-- =====================================================================
SELECT pg_temp.espera_ok('sala_recurso','válido com quantidade 2',
  $q$INSERT INTO sala_recurso(sala_id,recurso_id,quantidade)
     VALUES ((SELECT id FROM sala WHERE nome='LAB-01'),(SELECT id FROM recurso WHERE nome='Projetor'),2)$q$);
SELECT pg_temp.espera_ok('sala_recurso','válido, quantidade default',
  $q$INSERT INTO sala_recurso(sala_id,recurso_id)
     VALUES ((SELECT id FROM sala WHERE nome='LAB-01'),(SELECT id FROM recurso WHERE nome='Quadro'))$q$);
SELECT pg_temp.espera_verdadeiro('sala_recurso','default quantidade = 1',
  $q$SELECT quantidade = 1 FROM sala_recurso WHERE recurso_id=(SELECT id FROM recurso WHERE nome='Quadro')$q$);
SELECT pg_temp.espera_erro('sala_recurso','par (sala,recurso) repetido',
  $q$INSERT INTO sala_recurso(sala_id,recurso_id)
     VALUES ((SELECT id FROM sala WHERE nome='LAB-01'),(SELECT id FROM recurso WHERE nome='Projetor'))$q$, '23505','sala_recurso_pkey');
SELECT pg_temp.espera_erro('sala_recurso','sala inexistente',
  $q$INSERT INTO sala_recurso(sala_id,recurso_id) VALUES (999999,(SELECT id FROM recurso WHERE nome='Projetor'))$q$, '23503','sala_recurso_sala_id_fkey');
SELECT pg_temp.espera_erro('sala_recurso','recurso inexistente',
  $q$INSERT INTO sala_recurso(sala_id,recurso_id) VALUES ((SELECT id FROM sala WHERE nome='SALA-101'),999999)$q$, '23503','sala_recurso_recurso_id_fkey');
SELECT pg_temp.espera_erro('sala_recurso','quantidade 0',
  $q$INSERT INTO sala_recurso(sala_id,recurso_id,quantidade)
     VALUES ((SELECT id FROM sala WHERE nome='SALA-101'),(SELECT id FROM recurso WHERE nome='Projetor'),0)$q$, '23514','sala_recurso_quantidade_ck');
SELECT pg_temp.espera_erro('sala_recurso','sala_id NULL',
  $q$INSERT INTO sala_recurso(sala_id,recurso_id) VALUES (NULL,(SELECT id FROM recurso WHERE nome='Projetor'))$q$, '23502','sala_id');
-- CASCADE: sala descartável com vínculo; ao apagar a sala o vínculo some
SELECT pg_temp.espera_ok('sala_recurso','prepara sala descartável com vínculo',
  $q$WITH s AS (INSERT INTO sala(nome,tipo,capacidade) VALUES ('SALA-TMP','SALA',5) RETURNING id)
     INSERT INTO sala_recurso(sala_id,recurso_id) SELECT s.id,(SELECT id FROM recurso WHERE nome='Quadro') FROM s$q$);
SELECT pg_temp.espera_ok('sala_recurso','DELETE da sala (CASCADE)',
  $q$DELETE FROM sala WHERE nome='SALA-TMP'$q$);
SELECT pg_temp.espera_verdadeiro('sala_recurso','CASCADE removeu o vínculo',
  $q$SELECT count(*)=0 FROM sala_recurso WHERE sala_id NOT IN (SELECT id FROM sala)$q$);
SELECT pg_temp.espera_verdadeiro('sala_recurso','vínculos de outras salas intactos (2)',
  $q$SELECT count(*)=2 FROM sala_recurso$q$);

-- =====================================================================
-- reserva
-- =====================================================================
SELECT pg_temp.espera_ok('reserva','válida [10h,12h), status default',
  $q$INSERT INTO reserva(sala_id,usuario_id,periodo,num_participantes)
     VALUES ((SELECT id FROM sala WHERE nome='LAB-01'),(SELECT id FROM usuario WHERE email='ana@ufpb.br'),
             tstzrange('2026-12-10 10:00+00','2026-12-10 12:00+00','[)'),20)$q$);
SELECT pg_temp.espera_verdadeiro('reserva','default status = ATIVA',
  $q$SELECT status = 'ATIVA' FROM reserva ORDER BY id LIMIT 1$q$);
SELECT pg_temp.espera_ok('reserva','válida encostada [12h,14h)',
  $q$INSERT INTO reserva(sala_id,usuario_id,periodo,num_participantes)
     VALUES ((SELECT id FROM sala WHERE nome='LAB-01'),(SELECT id FROM usuario WHERE email='ana@ufpb.br'),
             tstzrange('2026-12-10 12:00+00','2026-12-10 14:00+00','[)'),20)$q$);
-- Lacuna fechada pelo 03_exclude.sql: sobreposição na mesma sala é rejeitada.
-- (A bateria completa de casos do EXCLUDE está em 03_exclude_test.sql.)
SELECT pg_temp.espera_erro('reserva','sobreposta a [10h,12h) na mesma sala é rejeitada (EXCLUDE)',
  $q$INSERT INTO reserva(sala_id,usuario_id,periodo,num_participantes)
     VALUES ((SELECT id FROM sala WHERE nome='LAB-01'),(SELECT id FROM usuario WHERE email='ana@ufpb.br'),
             tstzrange('2026-12-10 11:00+00','2026-12-10 13:00+00','[)'),20)$q$, '23P01','reserva_sem_sobreposicao_ex');
SELECT pg_temp.espera_erro('reserva','fim < início (rejeitado pelo próprio tstzrange)',
  $q$INSERT INTO reserva(sala_id,usuario_id,periodo,num_participantes)
     VALUES ((SELECT id FROM sala WHERE nome='LAB-01'),(SELECT id FROM usuario WHERE email='ana@ufpb.br'),tstzrange('2026-12-10 14:00+00','2026-12-10 10:00+00','[)'),20)$q$, '22000');
SELECT pg_temp.espera_erro('reserva','range vazio (barrado por lower_inc)',
  $q$INSERT INTO reserva(sala_id,usuario_id,periodo,num_participantes)
     VALUES ((SELECT id FROM sala WHERE nome='LAB-01'),(SELECT id FROM usuario WHERE email='ana@ufpb.br'),'empty'::tstzrange,20)$q$, '23514','reserva_periodo_formato_ck');
SELECT pg_temp.espera_erro('reserva','sem limite inferior (barrado por lower_inc)',
  $q$INSERT INTO reserva(sala_id,usuario_id,periodo,num_participantes)
     VALUES ((SELECT id FROM sala WHERE nome='LAB-01'),(SELECT id FROM usuario WHERE email='ana@ufpb.br'),tstzrange(NULL,'2026-12-10 12:00+00','[)'),20)$q$, '23514','reserva_periodo_formato_ck');
SELECT pg_temp.espera_erro('reserva','sem limite superior',
  $q$INSERT INTO reserva(sala_id,usuario_id,periodo,num_participantes)
     VALUES ((SELECT id FROM sala WHERE nome='LAB-01'),(SELECT id FROM usuario WHERE email='ana@ufpb.br'),tstzrange('2026-12-10 10:00+00',NULL,'[)'),20)$q$, '23514','reserva_periodo_fim_finito_ck');
SELECT pg_temp.espera_erro('reserva','formato [] (fechado nos dois lados)',
  $q$INSERT INTO reserva(sala_id,usuario_id,periodo,num_participantes)
     VALUES ((SELECT id FROM sala WHERE nome='LAB-01'),(SELECT id FROM usuario WHERE email='ana@ufpb.br'),tstzrange('2026-12-11 10:00+00','2026-12-11 12:00+00','[]'),20)$q$, '23514','reserva_periodo_formato_ck');
SELECT pg_temp.espera_erro('reserva','formato () (aberto nos dois lados)',
  $q$INSERT INTO reserva(sala_id,usuario_id,periodo,num_participantes)
     VALUES ((SELECT id FROM sala WHERE nome='LAB-01'),(SELECT id FROM usuario WHERE email='ana@ufpb.br'),tstzrange('2026-12-11 10:00+00','2026-12-11 12:00+00','()'),20)$q$, '23514','reserva_periodo_formato_ck');
SELECT pg_temp.espera_erro('reserva','periodo NULL',
  $q$INSERT INTO reserva(sala_id,usuario_id,periodo,num_participantes) VALUES ((SELECT id FROM sala WHERE nome='LAB-01'),(SELECT id FROM usuario WHERE email='ana@ufpb.br'),NULL,20)$q$, '23502','periodo');
SELECT pg_temp.espera_erro('reserva','0 participantes',
  $q$INSERT INTO reserva(sala_id,usuario_id,periodo,num_participantes)
     VALUES ((SELECT id FROM sala WHERE nome='LAB-01'),(SELECT id FROM usuario WHERE email='ana@ufpb.br'),tstzrange('2026-12-12 10:00+00','2026-12-12 12:00+00','[)'),0)$q$, '23514','reserva_participantes_ck');
SELECT pg_temp.espera_erro('reserva','status fora do DOMAIN (CONCLUIDA foi removido)',
  $q$INSERT INTO reserva(sala_id,usuario_id,periodo,status,num_participantes)
     VALUES ((SELECT id FROM sala WHERE nome='LAB-01'),(SELECT id FROM usuario WHERE email='ana@ufpb.br'),tstzrange('2026-12-12 10:00+00','2026-12-12 12:00+00','[)'),'CONCLUIDA',5)$q$, '23514','status_reserva_check');
SELECT pg_temp.espera_erro('reserva','sala inexistente',
  $q$INSERT INTO reserva(sala_id,usuario_id,periodo,num_participantes)
     VALUES (999999,(SELECT id FROM usuario WHERE email='ana@ufpb.br'),tstzrange('2026-12-12 10:00+00','2026-12-12 12:00+00','[)'),5)$q$, '23503','reserva_sala_id_fkey');
SELECT pg_temp.espera_erro('reserva','usuário inexistente',
  $q$INSERT INTO reserva(sala_id,usuario_id,periodo,num_participantes)
     VALUES ((SELECT id FROM sala WHERE nome='LAB-01'),999999,tstzrange('2026-12-12 10:00+00','2026-12-12 12:00+00','[)'),5)$q$, '23503','reserva_usuario_id_fkey');
SELECT pg_temp.espera_erro('reserva','RESTRICT: apagar sala com reservas',
  $q$DELETE FROM sala WHERE nome='LAB-01'$q$, '23503','reserva_sala_id_fkey');
SELECT pg_temp.espera_erro('reserva','RESTRICT: apagar usuário com reservas',
  $q$DELETE FROM usuario WHERE email='ana@ufpb.br'$q$, '23503','reserva_usuario_id_fkey');

-- =====================================================================
-- log_reserva
-- =====================================================================
SELECT pg_temp.espera_ok('log_reserva','CRIADA com status_anterior NULL',
  $q$INSERT INTO log_reserva(reserva_id,operacao,status_novo)
     VALUES ((SELECT min(id) FROM reserva),'CRIADA','ATIVA')$q$);
SELECT pg_temp.espera_ok('log_reserva','CANCELADA ATIVA->CANCELADA com jsonb',
  $q$INSERT INTO log_reserva(reserva_id,operacao,status_anterior,status_novo,detalhe)
     VALUES ((SELECT min(id) FROM reserva),'CANCELADA','ATIVA','CANCELADA','{"motivo":"professor ausente"}')$q$);
SELECT pg_temp.espera_verdadeiro('log_reserva','default registrado_em preenchido',
  $q$SELECT bool_and(registrado_em IS NOT NULL) FROM log_reserva$q$);
SELECT pg_temp.espera_erro('log_reserva','reserva inexistente',
  $q$INSERT INTO log_reserva(reserva_id,operacao) VALUES (999999,'CRIADA')$q$, '23503','log_reserva_reserva_id_fkey');
SELECT pg_temp.espera_erro('log_reserva','operacao fora da lista',
  $q$INSERT INTO log_reserva(reserva_id,operacao) VALUES ((SELECT min(id) FROM reserva),'EXCLUIDA')$q$, '23514','log_reserva_operacao_ck');
SELECT pg_temp.espera_erro('log_reserva','operacao NULL',
  $q$INSERT INTO log_reserva(reserva_id,operacao) VALUES ((SELECT min(id) FROM reserva),NULL)$q$, '23502','operacao');
SELECT pg_temp.espera_erro('log_reserva','reserva_id NULL',
  $q$INSERT INTO log_reserva(reserva_id,operacao) VALUES (NULL,'CRIADA')$q$, '23502','reserva_id');
SELECT pg_temp.espera_erro('log_reserva','status_novo fora do DOMAIN',
  $q$INSERT INTO log_reserva(reserva_id,operacao,status_novo) VALUES ((SELECT min(id) FROM reserva),'ALTERADA','CONCLUIDA')$q$, '23514','status_reserva_check');
SELECT pg_temp.espera_erro('log_reserva','RESTRICT: apagar reserva que tem log',
  $q$DELETE FROM reserva WHERE id=(SELECT min(id) FROM reserva)$q$, '23503','log_reserva_reserva_id_fkey');

-- =====================================================================
-- Resumo
-- =====================================================================
\o
\echo
\echo '================ RESUMO POR TABELA ================'
SELECT tabela,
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
