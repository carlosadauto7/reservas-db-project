-- =====================================================================
-- sql/tests/05_functions_test.sql — testes de criar_reserva / cancelar_reserva
--
-- Como rodar (a partir da raiz do repositório):
--   psql "postgresql://reservas:reservas@localhost:5440/reservas_test" \
--        -f sql/tests/05_functions_test.sql
-- ATENÇÃO: recria o schema (apaga dados). A trava abaixo só aceita banco
-- cujo nome termine em "_test". Aplica 01, 03, 04 e 05, nessa ordem.
-- Cria e remove duas roles descartáveis (app_reservas_teste e outro_teste)
-- para provar SECURITY DEFINER / REVOKE. Datas relativas a now().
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

-- Remove roles de uma execução anterior interrompida (roles são do cluster)
DO $$
DECLARE r text;
BEGIN
    FOREACH r IN ARRAY ARRAY['app_reservas_teste', 'outro_teste'] LOOP
        IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r) THEN
            EXECUTE format('DROP OWNED BY %I', r);
            EXECUTE format('DROP ROLE %I', r);
        END IF;
    END LOOP;
END $$;

\ir ../01_schema.sql
\ir ../03_exclude.sql
\ir ../04_triggers.sql

-- CREATE OR REPLACE preserva a ACL (privilégios) da function. Derruba as duas antes de
-- aplicar o 05 para que o teste parta de um estado realmente novo (senão um REVOKE
-- feito numa execução anterior mascararia a ausência dele no script).
DROP FUNCTION IF EXISTS criar_reserva(bigint, bigint, timestamptz, timestamptz, integer, text);
DROP FUNCTION IF EXISTS cancelar_reserva(bigint, bigint);
\ir ../05_functions.sql

-- ---------- helpers temporários --------------------------------------
CREATE TEMP TABLE resultado (
    n         serial PRIMARY KEY,
    tabela    text,
    descricao text,
    ok        boolean,
    obtido    text
);

-- p_papel (opcional): executa o SQL com SET LOCAL ROLE <papel>. Se o SQL falhar,
-- a subtransação desfaz o SET ROLE; no sucesso, RESET ROLE explícito.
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
                                    p_sqlstate text, p_alvo text DEFAULT NULL,
                                    p_papel text DEFAULT NULL) RETURNS void
LANGUAGE plpgsql AS $f$
DECLARE
    v_cons text; v_col text; v_msg text; v_ok boolean;
BEGIN
    BEGIN
        IF p_papel IS NOT NULL THEN EXECUTE format('SET LOCAL ROLE %I', p_papel); END IF;
        EXECUTE p_sql;
        IF p_papel IS NOT NULL THEN RESET ROLE; END IF;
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

-- Executa uma chamada a criar_reserva e confere que o id devolvido é o da
-- reserva gravada (localizada pela finalidade = p_tag).
CREATE FUNCTION pg_temp.espera_id(p_tabela text, p_desc text, p_sql text, p_tag text) RETURNS void
LANGUAGE plpgsql AS $f$
DECLARE v_ret bigint; v_real bigint;
BEGIN
    BEGIN
        EXECUTE p_sql INTO v_ret;
    EXCEPTION WHEN OTHERS THEN
        INSERT INTO resultado(tabela, descricao, ok, obtido) VALUES (p_tabela, p_desc, false, SQLSTATE || ' ' || SQLERRM);
        RAISE NOTICE '[FALHA]  % | % -> deveria funcionar, mas deu: % %', p_tabela, p_desc, SQLSTATE, SQLERRM;
        RETURN;
    END;
    SELECT id INTO v_real FROM reserva WHERE finalidade = p_tag;
    INSERT INTO resultado(tabela, descricao, ok, obtido)
    VALUES (p_tabela, p_desc, v_ret IS NOT NULL AND v_ret = v_real, coalesce(v_ret::text,'NULL') || ' vs ' || coalesce(v_real::text,'NULL'));
    IF v_ret IS NOT NULL AND v_ret = v_real THEN
        RAISE NOTICE '[OK]     % | % -> sucesso, id devolvido = %', p_tabela, p_desc, v_ret;
    ELSE
        RAISE NOTICE '[FALHA]  % | % -> id devolvido % <> id gravado %', p_tabela, p_desc, v_ret, v_real;
    END IF;
END $f$;

-- SQL de criar_reserva. Os ids são resolvidos AGORA (como superusuário), então o
-- texto gerado tem ids literais e pode rodar sob uma role sem acesso às tabelas.
-- p_dias/p_off: início = hora cheia atual + p_dias dias + p_off horas; dura p_horas.
CREATE FUNCTION pg_temp.cr(p_user text, p_sala text, p_dias int, p_off int DEFAULT 0,
                           p_horas numeric DEFAULT 2, p_part int DEFAULT 5, p_fin text DEFAULT NULL) RETURNS text
LANGUAGE sql AS $f$
    SELECT format($q$SELECT criar_reserva(%L,%L,
                       date_trunc('hour',now()) + %s * interval '1 day' + %s * interval '1 hour',
                       date_trunc('hour',now()) + %s * interval '1 day' + %s * interval '1 hour' + %s * interval '1 hour',
                       %L,%L)$q$,
        (SELECT id FROM usuario WHERE email = p_user || '@ufpb.br'),
        (SELECT id FROM sala WHERE nome = p_sala),
        p_dias, p_off, p_dias, p_off, p_horas, p_part, p_fin)
$f$;

-- SQL de cancelar_reserva (reserva localizada pela finalidade = tag).
CREATE FUNCTION pg_temp.cn(p_tag text, p_user text) RETURNS text
LANGUAGE sql AS $f$
    SELECT format($q$SELECT cancelar_reserva(%L,%L)$q$,
        (SELECT id FROM reserva WHERE finalidade = p_tag),
        (SELECT id FROM usuario WHERE email = p_user || '@ufpb.br'))
$f$;

-- Log da reserva (por tag) como array jsonb, em ordem.
CREATE FUNCTION pg_temp.logs_tag(p_tag text) RETURNS jsonb
LANGUAGE sql STABLE AS $f$
    SELECT coalesce(jsonb_agg(to_jsonb(l) ORDER BY l.id), '[]'::jsonb)
    FROM log_reserva l JOIN reserva r ON r.id = l.reserva_id WHERE r.finalidade = p_tag $f$;

\o /dev/null

-- ---------- dados-base ------------------------------------------------
INSERT INTO usuario(nome,email,perfil,ativo) VALUES
  ('Ana','ana@ufpb.br','PROFESSOR',true), ('Beto','beto@ufpb.br','ALUNO',true),
  ('Carla','carla@ufpb.br','PROFESSOR',true), ('Davi','davi@ufpb.br','PROFESSOR',true),
  ('Eva','eva@ufpb.br','PROFESSOR',true), ('Fabio','fabio@ufpb.br','PROFESSOR',true),
  ('Adm','adm@ufpb.br','ADMIN',true), ('Bia','bia@ufpb.br','ALUNO',false);
INSERT INTO sala(nome,tipo,capacidade,ativa) VALUES
  ('LAB-01','LABORATORIO',30,true), ('S-peq','SALA',10,true), ('S-inativa','SALA',20,false),
  ('S-carla','SALA',30,true), ('S-davi','SALA',30,true), ('S-eva','SALA',30,true),
  ('S-bia','SALA',30,true), ('S-fabio','SALA',30,true);

-- =====================================================================
-- Infraestrutura
-- =====================================================================
SELECT pg_temp.espera_verdadeiro('infra','criar_reserva(bigint,bigint,timestamptz,timestamptz,integer,text) existe e devolve bigint',
  $q$SELECT prorettype = 'bigint'::regtype FROM pg_proc
     WHERE oid = to_regprocedure('criar_reserva(bigint,bigint,timestamptz,timestamptz,integer,text)')$q$);
SELECT pg_temp.espera_verdadeiro('infra','cancelar_reserva(bigint,bigint) existe e devolve void',
  $q$SELECT prorettype = 'void'::regtype FROM pg_proc WHERE oid = to_regprocedure('cancelar_reserva(bigint,bigint)')$q$);
SELECT pg_temp.espera_verdadeiro('infra','as duas são SECURITY DEFINER',
  $q$SELECT count(*) = 2 AND bool_and(prosecdef) FROM pg_proc WHERE proname IN ('criar_reserva','cancelar_reserva')$q$);
SELECT pg_temp.espera_verdadeiro('infra','as duas têm search_path fixo com pg_temp por último',
  $q$SELECT count(*) = 2 FROM pg_proc WHERE proname IN ('criar_reserva','cancelar_reserva')
       AND 'search_path=public, pg_temp' = ANY (proconfig)$q$);
SELECT pg_temp.espera_verdadeiro('infra','EXECUTE foi revogado de PUBLIC (ACL explícita, sem entrada de PUBLIC)',
  $q$SELECT count(*) = 2 FROM pg_proc p WHERE proname IN ('criar_reserva','cancelar_reserva')
       AND proacl IS NOT NULL AND NOT EXISTS (SELECT 1 FROM aclexplode(p.proacl) a WHERE a.grantee = 0)$q$);

-- =====================================================================
-- criar_reserva: sucesso
-- =====================================================================
SELECT pg_temp.espera_id('criar_ok','ana: reserva válida em LAB-01 (+1 dia, 2h, 5 pessoas)',
  pg_temp.cr('ana','LAB-01',1,0,2,5,'a1'), 'a1');
SELECT pg_temp.espera_verdadeiro('criar_ok','a linha gravada tem os dados certos (período [) , ATIVA, dono, sala)',
  $q$SELECT r.status = 'ATIVA' AND r.num_participantes = 5
        AND r.usuario_id = (SELECT id FROM usuario WHERE email='ana@ufpb.br')
        AND r.sala_id = (SELECT id FROM sala WHERE nome='LAB-01')
        AND lower(r.periodo) = date_trunc('hour',now()) + interval '1 day'
        AND upper(r.periodo) = date_trunc('hour',now()) + interval '1 day 2 hours'
        AND lower_inc(r.periodo) AND NOT upper_inc(r.periodo)
     FROM reserva r WHERE r.finalidade = 'a1'$q$);
SELECT pg_temp.espera_verdadeiro('criar_ok','o trigger de auditoria gerou 1 log CRIADA com o dono em detalhe',
  $q$SELECT jsonb_array_length(pg_temp.logs_tag('a1')) = 1
        AND pg_temp.logs_tag('a1')->0->>'operacao' = 'CRIADA'
        AND (pg_temp.logs_tag('a1')->0->'detalhe'->>'usuario_id')::bigint = (SELECT id FROM usuario WHERE email='ana@ufpb.br')$q$);
SELECT pg_temp.espera_id('criar_ok','participantes = capacidade (30 em LAB-01) é aceito',
  pg_temp.cr('ana','LAB-01',2,0,2,30,'a2'), 'a2');
SELECT pg_temp.espera_id('criar_ok','reservas encostadas [..12h) e [12h..) na mesma sala passam',
  pg_temp.cr('ana','LAB-01',1,2,2,5,'a3'), 'a3');
SELECT pg_temp.espera_id('criar_ok','beto: mesma faixa de a1, mas em OUTRA sala (S-peq, 10 = capacidade)',
  pg_temp.cr('beto','S-peq',1,0,2,10,'b1'), 'b1');

-- =====================================================================
-- criar_reserva: cada validação, com o ERRCODE esperado
-- =====================================================================
SELECT pg_temp.espera_erro('criar_erro','RN002 usuário inexistente',
  $q$SELECT criar_reserva(999999,(SELECT id FROM sala WHERE nome='LAB-01'),now()+interval '5 days',now()+interval '5 days 2 hours',5,'x')$q$, 'RN002');
SELECT pg_temp.espera_erro('criar_erro','RN002 usuário NULL',
  $q$SELECT criar_reserva(NULL,(SELECT id FROM sala WHERE nome='LAB-01'),now()+interval '5 days',now()+interval '5 days 2 hours',5,'x')$q$, 'RN002');
SELECT pg_temp.espera_erro('criar_erro','RN003 usuário inativo (bia)',
  pg_temp.cr('bia','S-bia',5), 'RN003');
SELECT pg_temp.espera_erro('criar_erro','RN004 sala inexistente',
  $q$SELECT criar_reserva((SELECT id FROM usuario WHERE email='beto@ufpb.br'),999999,now()+interval '5 days',now()+interval '5 days 2 hours',5,'x')$q$, 'RN004');
SELECT pg_temp.espera_erro('criar_erro','RN005 sala inativa',
  pg_temp.cr('beto','S-inativa',5), 'RN005');
SELECT pg_temp.espera_erro('criar_erro','RN006 fim = início',
  pg_temp.cr('beto','LAB-01',5,0,0), 'RN006');
SELECT pg_temp.espera_erro('criar_erro','RN006 fim anterior ao início',
  pg_temp.cr('beto','LAB-01',5,0,-1), 'RN006');
SELECT pg_temp.espera_erro('criar_erro','RN006 fim NULL',
  $q$SELECT criar_reserva((SELECT id FROM usuario WHERE email='beto@ufpb.br'),(SELECT id FROM sala WHERE nome='LAB-01'),now()+interval '5 days',NULL,5,'x')$q$, 'RN006');
SELECT pg_temp.espera_erro('criar_erro','RN006 início NULL',
  $q$SELECT criar_reserva((SELECT id FROM usuario WHERE email='beto@ufpb.br'),(SELECT id FROM sala WHERE nome='LAB-01'),NULL,now()+interval '5 days',5,'x')$q$, 'RN006');
SELECT pg_temp.espera_erro('criar_erro','RN006 fim infinito',
  $q$SELECT criar_reserva((SELECT id FROM usuario WHERE email='beto@ufpb.br'),(SELECT id FROM sala WHERE nome='LAB-01'),now()+interval '5 days','infinity',5,'x')$q$, 'RN006');
SELECT pg_temp.espera_erro('criar_erro','RN007 início no passado',
  pg_temp.cr('beto','LAB-01',-1), 'RN007');
SELECT pg_temp.espera_erro('criar_erro','RN008 0 participantes',
  pg_temp.cr('beto','LAB-01',5,0,2,0), 'RN008');
SELECT pg_temp.espera_erro('criar_erro','RN008 participantes negativo',
  pg_temp.cr('beto','LAB-01',5,0,2,-3), 'RN008');
SELECT pg_temp.espera_erro('criar_erro','RN008 participantes NULL',
  pg_temp.cr('beto','LAB-01',5,0,2,NULL), 'RN008');
SELECT pg_temp.espera_erro('criar_erro','RN009 31 participantes em LAB-01 (capacidade 30)',
  pg_temp.cr('beto','LAB-01',5,0,2,31), 'RN009');
SELECT pg_temp.espera_erro('criar_erro','RN009 11 participantes em S-peq (capacidade 10)',
  pg_temp.cr('beto','S-peq',5,0,2,11), 'RN009');
SELECT pg_temp.espera_verdadeiro('criar_erro','nenhuma reserva foi criada pelos erros acima (só a1,a2,a3,b1)',
  $q$SELECT count(*) = 4 FROM reserva$q$);

-- =====================================================================
-- Ordem das validações (quando duas regras são violadas, vence a mais barata/clara)
-- =====================================================================
SELECT pg_temp.espera_erro('ordem','usuário E sala inexistentes -> RN002 (usuário vem primeiro)',
  $q$SELECT criar_reserva(999999,999999,now()+interval '5 days',now()+interval '5 days 2 hours',5,'x')$q$, 'RN002');
SELECT pg_temp.espera_erro('ordem','usuário inativo E sala inexistente -> RN003',
  $q$SELECT criar_reserva((SELECT id FROM usuario WHERE email='bia@ufpb.br'),999999,now()+interval '5 days',now()+interval '5 days 2 hours',5,'x')$q$, 'RN003');
SELECT pg_temp.espera_erro('ordem','sala inativa E início no passado -> RN005',
  pg_temp.cr('beto','S-inativa',-1), 'RN005');
SELECT pg_temp.espera_erro('ordem','fim = início E início no passado -> RN006',
  pg_temp.cr('beto','LAB-01',-1,0,0), 'RN006');
SELECT pg_temp.espera_erro('ordem','início no passado E 0 participantes -> RN007',
  pg_temp.cr('beto','LAB-01',-1,0,2,0), 'RN007');
SELECT pg_temp.espera_erro('ordem','capacidade excedida E horário ocupado -> RN009 (antes do INSERT/EXCLUDE)',
  pg_temp.cr('beto','LAB-01',1,0,2,31), 'RN009');

-- =====================================================================
-- Sobreposição (EXCLUDE traduzido) e limite (trigger, passa direto)
-- =====================================================================
SELECT (SELECT count(*) FROM reserva) AS r0, (SELECT count(*) FROM log_reserva) AS l0 \gset
SELECT pg_temp.espera_erro('sobreposicao','RN010 beto tenta LAB-01 sobreposto a a1 (mensagem amigável, não 23P01)',
  pg_temp.cr('beto','LAB-01',1,1,2,5,'rej-over'), 'RN010');
SELECT (SELECT count(*) FROM reserva) AS r1, (SELECT count(*) FROM log_reserva) AS l1 \gset
SELECT pg_temp.espera_verdadeiro('sobreposicao','a falha RN010 não deixou reserva nem log (atômico)',
  format($q$SELECT %s = %s AND %s = %s$q$, :r0, :r1, :l0, :l1));
SELECT pg_temp.espera_erro('sobreposicao','RN010 faixa idêntica a a1',
  pg_temp.cr('beto','LAB-01',1,0,2,5,'rej-ident'), 'RN010');

SELECT pg_temp.espera_verdadeiro('limite','ana já tem 3 ATIVAS futuras (a1,a2,a3)',
  $q$SELECT count(*) = 3 FROM reserva r JOIN usuario u ON u.id=r.usuario_id
     WHERE u.email='ana@ufpb.br' AND r.status='ATIVA' AND lower(r.periodo) > now()$q$);
SELECT pg_temp.espera_erro('limite','RN001 (trigger) chega à aplicação: 4ª reserva de ana, horário livre',
  pg_temp.cr('ana','LAB-01',6,0,2,5,'a4'), 'RN001');
SELECT pg_temp.espera_erro('limite','RN001 vence RN010: ana no limite em horário ocupado (BEFORE trigger roda antes do EXCLUDE)',
  pg_temp.cr('ana','LAB-01',1,1,2,5,'a5'), 'RN001');

-- =====================================================================
-- cancelar_reserva
-- =====================================================================
SELECT pg_temp.espera_id('cancelar','carla cria c1 (S-carla +1d)', pg_temp.cr('carla','S-carla',1,0,2,5,'c1'), 'c1');
SELECT pg_temp.espera_id('cancelar','carla cria c2 (S-carla +2d)', pg_temp.cr('carla','S-carla',2,0,2,5,'c2'), 'c2');
SELECT pg_temp.espera_id('cancelar','carla cria c3 (S-carla +3d)', pg_temp.cr('carla','S-carla',3,0,2,5,'c3'), 'c3');

SELECT pg_temp.espera_ok('cancelar','DONO cancela c1', pg_temp.cn('c1','carla'));
SELECT pg_temp.espera_verdadeiro('cancelar','c1 ficou CANCELADA e o log tem [CRIADA, CANCELADA] ATIVA->CANCELADA',
  $q$SELECT (SELECT status FROM reserva WHERE finalidade='c1') = 'CANCELADA'
        AND jsonb_array_length(pg_temp.logs_tag('c1')) = 2
        AND pg_temp.logs_tag('c1')->1->>'operacao' = 'CANCELADA'
        AND pg_temp.logs_tag('c1')->1->>'status_anterior' = 'ATIVA'
        AND pg_temp.logs_tag('c1')->1->>'status_novo' = 'CANCELADA'$q$);
SELECT pg_temp.espera_ok('cancelar','ADMIN (que não é o dono) cancela c2', pg_temp.cn('c2','adm'));
SELECT pg_temp.espera_verdadeiro('cancelar','c2 CANCELADA; o log registra o DONO (carla), não o admin',
  $q$SELECT (SELECT status FROM reserva WHERE finalidade='c2') = 'CANCELADA'
        AND pg_temp.logs_tag('c2')->1->>'operacao' = 'CANCELADA'
        AND (pg_temp.logs_tag('c2')->1->'detalhe'->>'usuario_id')::bigint = (SELECT id FROM usuario WHERE email='carla@ufpb.br')$q$);

SELECT pg_temp.espera_erro('cancelar','RN012 beto (nem dono nem ADMIN) tenta cancelar c3', pg_temp.cn('c3','beto'), 'RN012');
SELECT pg_temp.espera_verdadeiro('cancelar','c3 continua ATIVA e sem log extra',
  $q$SELECT (SELECT status FROM reserva WHERE finalidade='c3') = 'ATIVA' AND jsonb_array_length(pg_temp.logs_tag('c3')) = 1$q$);
SELECT pg_temp.espera_erro('cancelar','RN013 cancelar c1 uma segunda vez', pg_temp.cn('c1','carla'), 'RN013');
SELECT pg_temp.espera_verdadeiro('cancelar','o segundo cancelamento não gerou novo log (continua 2)',
  $q$SELECT jsonb_array_length(pg_temp.logs_tag('c1')) = 2$q$);
SELECT pg_temp.espera_erro('cancelar','RN012 vence RN013: não-dono cancelando reserva já cancelada (não vaza o estado)',
  pg_temp.cn('c1','beto'), 'RN012');
SELECT pg_temp.espera_erro('cancelar','RN011 reserva inexistente',
  $q$SELECT cancelar_reserva(999999,(SELECT id FROM usuario WHERE email='carla@ufpb.br'))$q$, 'RN011');
SELECT pg_temp.espera_erro('cancelar','RN011 reserva NULL',
  $q$SELECT cancelar_reserva(NULL,(SELECT id FROM usuario WHERE email='carla@ufpb.br'))$q$, 'RN011');
SELECT pg_temp.espera_erro('cancelar','RN002 solicitante inexistente',
  $q$SELECT cancelar_reserva((SELECT id FROM reserva WHERE finalidade='c3'),999999)$q$, 'RN002');

-- reservas que criar_reserva não aceitaria (inseridas direto, como dono do banco)
INSERT INTO reserva(sala_id,usuario_id,periodo,num_participantes,finalidade) VALUES
  ((SELECT id FROM sala WHERE nome='S-bia'),(SELECT id FROM usuario WHERE email='bia@ufpb.br'),
   tstzrange(date_trunc('hour',now()) + interval '5 days', date_trunc('hour',now()) + interval '5 days 2 hours','[)'),5,'bia-r'),
  ((SELECT id FROM sala WHERE nome='S-eva'),(SELECT id FROM usuario WHERE email='eva@ufpb.br'),
   tstzrange(now() - interval '1 hour', now() + interval '1 hour','[)'),5,'andamento'),
  ((SELECT id FROM sala WHERE nome='S-eva'),(SELECT id FROM usuario WHERE email='eva@ufpb.br'),
   tstzrange(now() - interval '3 days', now() - interval '3 days' + interval '2 hours','[)'),5,'passada');
SELECT pg_temp.espera_erro('cancelar','RN003 solicitante inativo (bia, dona de bia-r)', pg_temp.cn('bia-r','bia'), 'RN003');
SELECT pg_temp.espera_erro('cancelar','RN014 reserva em andamento (início no passado, fim no futuro)', pg_temp.cn('andamento','eva'), 'RN014');
SELECT pg_temp.espera_erro('cancelar','RN014 reserva já passada', pg_temp.cn('passada','eva'), 'RN014');
SELECT pg_temp.espera_erro('cancelar','RN014 ADMIN também não cancela reserva iniciada', pg_temp.cn('andamento','adm'), 'RN014');
SELECT pg_temp.espera_id('cancelar','cancelar libera o horário e a cota: carla recria no slot de c1 (c1b)',
  pg_temp.cr('carla','S-carla',1,0,2,5,'c1b'), 'c1b');

-- =====================================================================
-- ROLLBACK de verdade desfaz reserva e log
-- =====================================================================
SELECT (SELECT count(*) FROM reserva) AS rb_r0, (SELECT count(*) FROM log_reserva) AS rb_l0 \gset
BEGIN;
SELECT pg_temp.cr('fabio','S-fabio',9,0,2,5,'rb1') \gexec
SELECT (SELECT count(*) FROM reserva) AS rb_r1, (SELECT count(*) FROM log_reserva) AS rb_l1 \gset
ROLLBACK;
SELECT (SELECT count(*) FROM reserva) AS rb_r2, (SELECT count(*) FROM log_reserva) AS rb_l2 \gset
SELECT pg_temp.espera_verdadeiro('rollback','criar_reserva + ROLLBACK: reserva e log somem',
  format($q$SELECT %s = %s + 1 AND %s = %s + 1 AND %s = %s AND %s = %s$q$,
         :rb_r1, :rb_r0, :rb_l1, :rb_l0, :rb_r2, :rb_r0, :rb_l2, :rb_l0));

SELECT pg_temp.espera_id('rollback','fabio cria fab-rb', pg_temp.cr('fabio','S-fabio',8,0,2,5,'fab-rb'), 'fab-rb');
BEGIN;
SELECT pg_temp.cn('fab-rb','fabio') \gexec
SELECT (SELECT status FROM reserva WHERE finalidade='fab-rb') AS rb_st_dentro, jsonb_array_length(pg_temp.logs_tag('fab-rb')) AS rb_n_dentro \gset
ROLLBACK;
SELECT pg_temp.espera_verdadeiro('rollback','cancelar_reserva + ROLLBACK: reserva volta a ATIVA e o log CANCELADA some',
  format($q$SELECT %L = 'CANCELADA' AND %s = 2
              AND (SELECT status FROM reserva WHERE finalidade='fab-rb') = 'ATIVA'
              AND jsonb_array_length(pg_temp.logs_tag('fab-rb')) = 1$q$, :'rb_st_dentro', :rb_n_dentro));

-- =====================================================================
-- Papéis: a aplicação só tem EXECUTE (SECURITY DEFINER + REVOKE FROM PUBLIC)
-- =====================================================================
CREATE ROLE app_reservas_teste NOLOGIN;
CREATE ROLE outro_teste NOLOGIN;
GRANT EXECUTE ON FUNCTION criar_reserva(bigint, bigint, timestamptz, timestamptz, integer, text) TO app_reservas_teste;
GRANT EXECUTE ON FUNCTION cancelar_reserva(bigint, bigint) TO app_reservas_teste;

SELECT pg_temp.espera_ok('papeis','role só com EXECUTE cria reserva via function (SECURITY DEFINER)',
  pg_temp.cr('davi','S-davi',1,0,2,5,'d1'), 'app_reservas_teste');
SELECT pg_temp.espera_erro('papeis','a mesma role NÃO lê a tabela reserva diretamente',
  $q$SELECT count(*) FROM reserva$q$, '42501', NULL, 'app_reservas_teste');
SELECT pg_temp.espera_erro('papeis','a mesma role NÃO insere direto em reserva',
  $q$INSERT INTO reserva(sala_id,usuario_id,periodo,num_participantes) VALUES (1,1,tstzrange(now()+interval '30 days',now()+interval '30 days 1 hour','[)'),1)$q$,
  '42501', NULL, 'app_reservas_teste');
SELECT pg_temp.espera_erro('papeis','a mesma role NÃO lê log_reserva',
  $q$SELECT count(*) FROM log_reserva$q$, '42501', NULL, 'app_reservas_teste');
SELECT pg_temp.espera_erro('papeis','erros de negócio chegam à role com o ERRCODE (RN009)',
  pg_temp.cr('davi','S-davi',2,0,2,31), 'RN009', NULL, 'app_reservas_teste');
SELECT pg_temp.espera_ok('papeis','role só com EXECUTE cancela via function',
  pg_temp.cn('d1','davi'), 'app_reservas_teste');
SELECT pg_temp.espera_verdadeiro('papeis','a auditoria gravou CRIADA e CANCELADA mesmo sem a role ter acesso ao log',
  $q$SELECT jsonb_array_length(pg_temp.logs_tag('d1')) = 2
        AND pg_temp.logs_tag('d1')->0->>'operacao' = 'CRIADA'
        AND pg_temp.logs_tag('d1')->1->>'operacao' = 'CANCELADA'$q$);
SELECT pg_temp.espera_erro('papeis','role SEM grant não executa criar_reserva (REVOKE FROM PUBLIC)',
  pg_temp.cr('davi','S-davi',3,0,2,5,'d2'), '42501', NULL, 'outro_teste');
SELECT pg_temp.espera_erro('papeis','role SEM grant não executa cancelar_reserva',
  pg_temp.cn('c3','carla'), '42501', NULL, 'outro_teste');

DROP OWNED BY app_reservas_teste, outro_teste;
DROP ROLE app_reservas_teste, outro_teste;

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
