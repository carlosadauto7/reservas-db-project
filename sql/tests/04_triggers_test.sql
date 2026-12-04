-- =====================================================================
-- sql/tests/04_triggers_test.sql — testes dos triggers (04_triggers.sql)
--
-- Como rodar (a partir da raiz do repositório):
--   psql "postgresql://reservas:reservas@localhost:5440/reservas_test" \
--        -f sql/tests/04_triggers_test.sql
-- ATENÇÃO: recria o schema (apaga dados). A trava abaixo só aceita banco
-- cujo nome termine em "_test". Aplica 01, 03 e 04, nessa ordem.
-- Datas são relativas a now() (a regra depende do "futuro").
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

-- ---------- helpers temporários (mesmo padrão dos outros testes) -----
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

-- INSERT de reserva do usuário <p_user>@ufpb.br, na sala "S-<p_user>" (uma sala
-- por usuário evita colisão com o EXCLUDE). p_dias é relativo a now():
-- +N = futuro, -N = passado. Cada reserva dura 2h, começando na hora cheia.
CREATE FUNCTION pg_temp.reserva_sql(p_user text, p_dias int, p_status text DEFAULT 'ATIVA',
                                    p_tag text DEFAULT NULL) RETURNS text
LANGUAGE sql AS $f$
    SELECT format($q$INSERT INTO reserva(sala_id,usuario_id,periodo,status,num_participantes,finalidade)
                     VALUES ((SELECT id FROM sala WHERE nome=%L),
                             (SELECT id FROM usuario WHERE email=%L),
                             tstzrange(date_trunc('hour', now()) + %s * interval '1 day',
                                       date_trunc('hour', now()) + %s * interval '1 day' + interval '2 hours','[)'),
                             %L,5,%L)$q$,
                  'S-' || p_user, p_user || '@ufpb.br', p_dias, p_dias, p_status, p_tag)
$f$;

-- Junta vários comandos num só caso de teste (todos ok, ou o caso falha).
CREATE FUNCTION pg_temp.multi(VARIADIC p_sqls text[]) RETURNS text
LANGUAGE sql AS $f$ SELECT array_to_string(p_sqls, '; ') $f$;

-- Nº de linhas de log das reservas do usuário e o log mais recente (como jsonb).
CREATE FUNCTION pg_temp.nlogs(p_user text) RETURNS bigint
LANGUAGE sql STABLE AS $f$
    SELECT count(*) FROM log_reserva l JOIN reserva r ON r.id = l.reserva_id
    JOIN usuario u ON u.id = r.usuario_id WHERE u.email = p_user || '@ufpb.br' $f$;
CREATE FUNCTION pg_temp.ultimo_log(p_user text) RETURNS jsonb
LANGUAGE sql STABLE AS $f$
    SELECT to_jsonb(l) FROM log_reserva l JOIN reserva r ON r.id = l.reserva_id
    JOIN usuario u ON u.id = r.usuario_id WHERE u.email = p_user || '@ufpb.br'
    ORDER BY l.id DESC LIMIT 1 $f$;

\o /dev/null

-- ---------- dados-base ------------------------------------------------
INSERT INTO usuario(nome,email,perfil)
SELECT initcap(n), n || '@ufpb.br', 'PROFESSOR' FROM unnest(ARRAY['ana','beto','carla','davi','eva','fabio','gui','hugo','ivo']) n;
INSERT INTO sala(nome,tipo,capacidade)
SELECT 'S-' || n, 'SALA', 30 FROM unnest(ARRAY['ana','beto','carla','davi','eva','fabio','fabio-b','gui','hugo']) n;

-- =====================================================================
-- Infraestrutura: os dois triggers existem, habilitados e com o tempo certo
-- (tgtype: bit 1 = ROW, bit 2 = BEFORE, bit 4 = INSERT, bit 16 = UPDATE)
-- =====================================================================
SELECT pg_temp.espera_verdadeiro('infra','trg_reserva_limite: BEFORE INSERT OR UPDATE, FOR EACH ROW, habilitado',
  $q$SELECT count(*)=1 FROM pg_trigger
     WHERE tgrelid='reserva'::regclass AND tgname='trg_reserva_limite' AND tgenabled='O'
       AND (tgtype & 1)=1 AND (tgtype & 2)=2 AND (tgtype & 4)=4 AND (tgtype & 16)=16$q$);
SELECT pg_temp.espera_verdadeiro('infra','trg_reserva_auditoria: AFTER INSERT OR UPDATE, FOR EACH ROW, habilitado',
  $q$SELECT count(*)=1 FROM pg_trigger
     WHERE tgrelid='reserva'::regclass AND tgname='trg_reserva_auditoria' AND tgenabled='O'
       AND (tgtype & 1)=1 AND (tgtype & 2)=0 AND (tgtype & 4)=4 AND (tgtype & 16)=16$q$);

-- =====================================================================
-- LIMITE: 3 futuras ativas passam, a 4ª é rejeitada (ERRCODE RN001)
-- =====================================================================
SELECT pg_temp.espera_ok('limite','ana: 3 reservas ATIVAS futuras (+1,+2,+3 dias) passam',
  pg_temp.multi(pg_temp.reserva_sql('ana',1), pg_temp.reserva_sql('ana',2), pg_temp.reserva_sql('ana',3)));
SELECT pg_temp.espera_erro('limite','ana: a 4ª ATIVA futura é rejeitada',
  pg_temp.reserva_sql('ana',4), 'RN001');
SELECT pg_temp.espera_ok('limite','ana: reserva CANCELADA nova não é validada (mesmo no limite)',
  pg_temp.reserva_sql('ana',5,'CANCELADA'));
SELECT pg_temp.espera_ok('limite','beto (outro usuário) não é afetado: 3 reservas passam',
  pg_temp.multi(pg_temp.reserva_sql('beto',1), pg_temp.reserva_sql('beto',2), pg_temp.reserva_sql('beto',3)));

-- CANCELADA não conta
SELECT pg_temp.espera_ok('limite','carla: 3 CANCELADAS futuras existem',
  pg_temp.multi(pg_temp.reserva_sql('carla',1,'CANCELADA'), pg_temp.reserva_sql('carla',2,'CANCELADA'), pg_temp.reserva_sql('carla',3,'CANCELADA')));
SELECT pg_temp.espera_ok('limite','carla: 3 ATIVAS futuras passam (as canceladas não contam)',
  pg_temp.multi(pg_temp.reserva_sql('carla',1), pg_temp.reserva_sql('carla',2), pg_temp.reserva_sql('carla',3)));
SELECT pg_temp.espera_erro('limite','carla: a 4ª ATIVA é rejeitada (a contagem é só das ATIVAS)',
  pg_temp.reserva_sql('carla',4), 'RN001');

-- PASSADA não conta
SELECT pg_temp.espera_ok('limite','davi: 3 ATIVAS já passadas (-1,-2,-3 dias)',
  pg_temp.multi(pg_temp.reserva_sql('davi',-1), pg_temp.reserva_sql('davi',-2), pg_temp.reserva_sql('davi',-3)));
SELECT pg_temp.espera_ok('limite','davi: 3 ATIVAS futuras passam (as passadas não contam)',
  pg_temp.multi(pg_temp.reserva_sql('davi',1), pg_temp.reserva_sql('davi',2), pg_temp.reserva_sql('davi',3)));
SELECT pg_temp.espera_erro('limite','davi: a 4ª futura é rejeitada',
  pg_temp.reserva_sql('davi',4), 'RN001');
SELECT pg_temp.espera_ok('limite','davi: nova ATIVA já PASSADA é aceita mesmo no limite (não ocupa cota)',
  pg_temp.reserva_sql('davi',-5));

-- UPDATE não conta a si mesma / reativar
SELECT pg_temp.espera_ok('limite','eva: 3 ATIVAS futuras (+1,+2,+3)',
  pg_temp.multi(pg_temp.reserva_sql('eva',1,'ATIVA','eva-a'), pg_temp.reserva_sql('eva',2,'ATIVA','eva-b'), pg_temp.reserva_sql('eva',3,'ATIVA','eva-c')));
SELECT pg_temp.espera_ok('limite','eva (no limite): mover o horário de uma reserva futura que já conta não é validado',
  $q$UPDATE reserva SET periodo = tstzrange(date_trunc('hour',now()) + interval '5 days',
                                            date_trunc('hour',now()) + interval '5 days 2 hours','[)')
     WHERE finalidade='eva-a'$q$);
SELECT pg_temp.espera_ok('limite','eva (no limite): UPDATE de campo qualquer de reserva que já conta passa',
  $q$UPDATE reserva SET num_participantes = 7 WHERE finalidade='eva-c'$q$);
SELECT pg_temp.espera_ok('limite','eva: CANCELADA futura (+6) criada para reativar depois',
  pg_temp.reserva_sql('eva',6,'CANCELADA','eva-x'));
SELECT pg_temp.espera_erro('limite','eva (no limite): reativar CANCELADA -> ATIVA é rejeitado',
  $q$UPDATE reserva SET status='ATIVA' WHERE finalidade='eva-x'$q$, 'RN001');
SELECT pg_temp.espera_ok('limite','eva: cancela uma ativa (eva-b)',
  $q$UPDATE reserva SET status='CANCELADA' WHERE finalidade='eva-b'$q$);
SELECT pg_temp.espera_ok('limite','eva: com uma vaga liberada, reativar eva-x passa',
  $q$UPDATE reserva SET status='ATIVA' WHERE finalidade='eva-x'$q$);

-- =====================================================================
-- AUDITORIA (usuário fabio, que terá uma única reserva)
-- =====================================================================
SELECT pg_temp.espera_ok('auditoria','INSERT: cria reserva',
  pg_temp.reserva_sql('fabio',1));
SELECT pg_temp.espera_verdadeiro('auditoria','INSERT gera 1 log CRIADA (anterior NULL, novo ATIVA, usuario_id no detalhe)',
  $q$SELECT pg_temp.nlogs('fabio') = 1
        AND pg_temp.ultimo_log('fabio')->>'operacao' = 'CRIADA'
        AND pg_temp.ultimo_log('fabio')->>'status_anterior' IS NULL
        AND pg_temp.ultimo_log('fabio')->>'status_novo' = 'ATIVA'
        AND (pg_temp.ultimo_log('fabio')->'detalhe'->>'usuario_id')::bigint = (SELECT id FROM usuario WHERE email='fabio@ufpb.br')$q$);

SELECT pg_temp.espera_ok('auditoria','UPDATE do período',
  $q$UPDATE reserva SET periodo = tstzrange(date_trunc('hour',now()) + interval '2 days',
                                            date_trunc('hour',now()) + interval '2 days 3 hours','[)')
     WHERE usuario_id=(SELECT id FROM usuario WHERE email='fabio@ufpb.br')$q$);
SELECT pg_temp.espera_verdadeiro('auditoria','alterar período gera ALTERADA com jsonb antigo/novo (só o campo periodo)',
  $q$SELECT pg_temp.nlogs('fabio') = 2
        AND pg_temp.ultimo_log('fabio')->>'operacao' = 'ALTERADA'
        AND pg_temp.ultimo_log('fabio')->>'status_anterior' = 'ATIVA'
        AND pg_temp.ultimo_log('fabio')->>'status_novo' = 'ATIVA'
        AND pg_temp.ultimo_log('fabio')#>>'{detalhe,alteracoes,periodo,antigo}' <> pg_temp.ultimo_log('fabio')#>>'{detalhe,alteracoes,periodo,novo}'
        AND pg_temp.ultimo_log('fabio')#>>'{detalhe,alteracoes,periodo,novo}' =
            (SELECT periodo::text FROM reserva WHERE usuario_id=(SELECT id FROM usuario WHERE email='fabio@ufpb.br'))
        AND (SELECT count(*) FROM jsonb_object_keys(pg_temp.ultimo_log('fabio')#>'{detalhe,alteracoes}')) = 1$q$);

SELECT pg_temp.espera_ok('auditoria','UPDATE da sala',
  $q$UPDATE reserva SET sala_id=(SELECT id FROM sala WHERE nome='S-fabio-b')
     WHERE usuario_id=(SELECT id FROM usuario WHERE email='fabio@ufpb.br')$q$);
SELECT pg_temp.espera_verdadeiro('auditoria','alterar sala gera ALTERADA com sala_id antigo/novo',
  $q$SELECT pg_temp.nlogs('fabio') = 3
        AND pg_temp.ultimo_log('fabio')->>'operacao' = 'ALTERADA'
        AND (pg_temp.ultimo_log('fabio')#>>'{detalhe,alteracoes,sala_id,novo}')::bigint = (SELECT id FROM sala WHERE nome='S-fabio-b')
        AND (pg_temp.ultimo_log('fabio')#>>'{detalhe,alteracoes,sala_id,antigo}')::bigint = (SELECT id FROM sala WHERE nome='S-fabio')$q$);

SELECT pg_temp.espera_ok('auditoria','UPDATE dos participantes (5 -> 9)',
  $q$UPDATE reserva SET num_participantes=9 WHERE usuario_id=(SELECT id FROM usuario WHERE email='fabio@ufpb.br')$q$);
SELECT pg_temp.espera_verdadeiro('auditoria','alterar participantes gera ALTERADA (antigo 5, novo 9)',
  $q$SELECT pg_temp.nlogs('fabio') = 4
        AND pg_temp.ultimo_log('fabio')->>'operacao' = 'ALTERADA'
        AND pg_temp.ultimo_log('fabio')#>>'{detalhe,alteracoes,num_participantes,antigo}' = '5'
        AND pg_temp.ultimo_log('fabio')#>>'{detalhe,alteracoes,num_participantes,novo}' = '9'$q$);

SELECT pg_temp.espera_ok('auditoria','UPDATE sem mudança relevante (só finalidade)',
  $q$UPDATE reserva SET finalidade='só texto' WHERE usuario_id=(SELECT id FROM usuario WHERE email='fabio@ufpb.br')$q$);
SELECT pg_temp.espera_ok('auditoria','UPDATE sem nenhuma mudança (SET col = col)',
  $q$UPDATE reserva SET num_participantes=num_participantes WHERE usuario_id=(SELECT id FROM usuario WHERE email='fabio@ufpb.br')$q$);
SELECT pg_temp.espera_verdadeiro('auditoria','UPDATE sem mudança relevante NÃO gera log (continua 4 linhas)',
  $q$SELECT pg_temp.nlogs('fabio') = 4$q$);

SELECT pg_temp.espera_ok('auditoria','cancelar a reserva',
  $q$UPDATE reserva SET status='CANCELADA' WHERE usuario_id=(SELECT id FROM usuario WHERE email='fabio@ufpb.br')$q$);
SELECT pg_temp.espera_verdadeiro('auditoria','cancelar gera CANCELADA (anterior ATIVA, novo CANCELADA)',
  $q$SELECT pg_temp.nlogs('fabio') = 5
        AND pg_temp.ultimo_log('fabio')->>'operacao' = 'CANCELADA'
        AND pg_temp.ultimo_log('fabio')->>'status_anterior' = 'ATIVA'
        AND pg_temp.ultimo_log('fabio')->>'status_novo' = 'CANCELADA'$q$);

SELECT pg_temp.espera_ok('auditoria','reativar a reserva (CANCELADA -> ATIVA)',
  $q$UPDATE reserva SET status='ATIVA' WHERE usuario_id=(SELECT id FROM usuario WHERE email='fabio@ufpb.br')$q$);
SELECT pg_temp.espera_verdadeiro('auditoria','reativar gera ALTERADA (anterior CANCELADA, novo ATIVA)',
  $q$SELECT pg_temp.nlogs('fabio') = 6
        AND pg_temp.ultimo_log('fabio')->>'operacao' = 'ALTERADA'
        AND pg_temp.ultimo_log('fabio')->>'status_anterior' = 'CANCELADA'
        AND pg_temp.ultimo_log('fabio')->>'status_novo' = 'ATIVA'$q$);

SELECT pg_temp.espera_erro('auditoria','reserva rejeitada pela regra NÃO deixa log (nada gravado)',
  pg_temp.multi(pg_temp.reserva_sql('ana',4,'ATIVA','ana-rej')), 'RN001');
SELECT pg_temp.espera_verdadeiro('auditoria','... e a tabela não tem a reserva rejeitada',
  $q$SELECT NOT EXISTS (SELECT 1 FROM reserva WHERE finalidade='ana-rej')$q$);

-- =====================================================================
-- ROLLBACK de verdade (BEGIN ... ROLLBACK): desfaz a reserva E o log
-- =====================================================================
SELECT count(*) AS antes FROM log_reserva \gset
BEGIN;
SELECT pg_temp.reserva_sql('fabio', 30, 'ATIVA', 'rb') \gexec
SELECT count(*) AS dentro FROM log_reserva \gset
ROLLBACK;
SELECT count(*) AS depois FROM log_reserva \gset
SELECT pg_temp.espera_verdadeiro('rollback','ROLLBACK desfaz a reserva e a linha de log',
  format($q$SELECT %s = %s + 1 AND %s = %s AND NOT EXISTS (SELECT 1 FROM reserva WHERE finalidade='rb')$q$,
         :dentro, :antes, :depois, :antes));

-- =====================================================================
-- DISABLE / ENABLE do trigger de limite (carga de dados)
-- =====================================================================
SELECT pg_temp.espera_ok('desabilitar','DISABLE TRIGGER trg_reserva_limite',
  $q$ALTER TABLE reserva DISABLE TRIGGER trg_reserva_limite$q$);
SELECT pg_temp.espera_verdadeiro('desabilitar','trigger aparece como desabilitado (tgenabled = D)',
  $q$SELECT tgenabled='D' FROM pg_trigger WHERE tgrelid='reserva'::regclass AND tgname='trg_reserva_limite'$q$);
SELECT pg_temp.espera_ok('desabilitar','ana (já com 3 futuras): a 4ª passa com o trigger desabilitado',
  pg_temp.reserva_sql('ana',4,'ATIVA','ana-4a'));
SELECT pg_temp.espera_verdadeiro('desabilitar','a auditoria continua ativa (a 4ª gerou log CRIADA)',
  $q$SELECT EXISTS (SELECT 1 FROM log_reserva l JOIN reserva r ON r.id=l.reserva_id
                    WHERE r.finalidade='ana-4a' AND l.operacao='CRIADA')$q$);
SELECT pg_temp.espera_ok('desabilitar','ENABLE TRIGGER trg_reserva_limite',
  $q$ALTER TABLE reserva ENABLE TRIGGER trg_reserva_limite$q$);
SELECT pg_temp.espera_verdadeiro('desabilitar','trigger volta a habilitado (tgenabled = O)',
  $q$SELECT tgenabled='O' FROM pg_trigger WHERE tgrelid='reserva'::regclass AND tgname='trg_reserva_limite'$q$);
SELECT pg_temp.espera_erro('desabilitar','depois de reabilitar, nova ATIVA futura volta a ser rejeitada',
  pg_temp.reserva_sql('ana',6), 'RN001');

-- =====================================================================
-- UPDATE só é validado quando pode AUMENTAR a contagem
-- Cenário "carga de dados": usuário com 4 ativas futuras (acima do limite)
-- =====================================================================
SELECT pg_temp.espera_ok('legado','gui: DISABLE TRIGGER (simula carga de dados)',
  $q$ALTER TABLE reserva DISABLE TRIGGER trg_reserva_limite$q$);
SELECT pg_temp.espera_ok('legado','gui: 4 ATIVAS futuras (acima do limite) + 1 CANCELADA futura',
  pg_temp.multi(pg_temp.reserva_sql('gui',1,'ATIVA','g1'), pg_temp.reserva_sql('gui',2,'ATIVA','g2'),
                pg_temp.reserva_sql('gui',3,'ATIVA','g3'), pg_temp.reserva_sql('gui',4,'ATIVA','g4'),
                pg_temp.reserva_sql('gui',5,'CANCELADA','g-x')));
SELECT pg_temp.espera_ok('legado','gui: ENABLE TRIGGER',
  $q$ALTER TABLE reserva ENABLE TRIGGER trg_reserva_limite$q$);
SELECT pg_temp.espera_verdadeiro('legado','gui tem 4 ATIVAS futuras e o trigger está habilitado',
  $q$SELECT (SELECT count(*) FROM reserva r JOIN usuario u ON u.id=r.usuario_id
             WHERE u.email='gui@ufpb.br' AND r.status='ATIVA' AND lower(r.periodo) > now()) = 4
        AND (SELECT tgenabled='O' FROM pg_trigger WHERE tgrelid='reserva'::regclass AND tgname='trg_reserva_limite')$q$);
-- (a) trocar a finalidade
SELECT pg_temp.espera_ok('legado','(a) gui (4 ativas): trocar a finalidade funciona',
  $q$UPDATE reserva SET finalidade='g1-editada' WHERE finalidade='g1'$q$);
SELECT pg_temp.espera_ok('legado','gui (4 ativas): mover o horário de uma reserva futura que já conta funciona',
  $q$UPDATE reserva SET periodo = tstzrange(date_trunc('hour',now()) + interval '7 days',
                                            date_trunc('hour',now()) + interval '7 days 2 hours','[)')
     WHERE finalidade='g2'$q$);
-- (c) reativar rejeitada (4 ativas) 
SELECT pg_temp.espera_erro('legado','(c) gui (4 ativas): reativar a CANCELADA é rejeitado',
  $q$UPDATE reserva SET status='ATIVA' WHERE finalidade='g-x'$q$, 'RN001');
SELECT pg_temp.espera_erro('legado','gui (4 ativas): INSERT de nova ATIVA futura é sempre validado',
  pg_temp.reserva_sql('gui',6), 'RN001');
-- (b) cancelar
SELECT pg_temp.espera_ok('legado','(b) gui: cancelar uma das ativas funciona',
  $q$UPDATE reserva SET status='CANCELADA' WHERE finalidade='g1-editada'$q$);
SELECT pg_temp.espera_erro('legado','(c) gui (agora 3 ativas = limite): reativar a CANCELADA continua rejeitado',
  $q$UPDATE reserva SET status='ATIVA' WHERE finalidade='g-x'$q$, 'RN001');

-- Os outros dois gatilhos de validação em UPDATE: mudança de dono e passado -> futuro
SELECT pg_temp.espera_ok('update_limite','hugo: 1 ATIVA futura (h1)',
  pg_temp.reserva_sql('hugo',1,'ATIVA','h1'));
SELECT pg_temp.espera_erro('update_limite','transferir h1 para eva (já no limite) é rejeitado (dono mudou)',
  $q$UPDATE reserva SET usuario_id=(SELECT id FROM usuario WHERE email='eva@ufpb.br') WHERE finalidade='h1'$q$, 'RN001');
SELECT pg_temp.espera_ok('update_limite','transferir h1 para ivo (sem reservas) passa',
  $q$UPDATE reserva SET usuario_id=(SELECT id FROM usuario WHERE email='ivo@ufpb.br') WHERE finalidade='h1'$q$);
SELECT pg_temp.espera_erro('update_limite','davi (no limite): mover uma ATIVA PASSADA para o futuro é rejeitado',
  $q$UPDATE reserva SET periodo = tstzrange(date_trunc('hour',now()) + interval '10 days',
                                            date_trunc('hour',now()) + interval '10 days 2 hours','[)')
     WHERE id = (SELECT r.id FROM reserva r JOIN usuario u ON u.id=r.usuario_id
                 WHERE u.email='davi@ufpb.br' AND lower(r.periodo) < now() ORDER BY r.id LIMIT 1)$q$, 'RN001');
SELECT pg_temp.espera_ok('update_limite','davi (no limite): mover uma ATIVA PASSADA para outro horário passado passa',
  $q$UPDATE reserva SET periodo = tstzrange(date_trunc('hour',now()) - interval '20 days',
                                            date_trunc('hour',now()) - interval '20 days' + interval '2 hours','[)')
     WHERE id = (SELECT r.id FROM reserva r JOIN usuario u ON u.id=r.usuario_id
                 WHERE u.email='davi@ufpb.br' AND lower(r.periodo) < now() ORDER BY r.id LIMIT 1)$q$);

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
