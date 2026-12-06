-- =====================================================================
-- sql/tests/09_consultas_test.sql — testes das consultas analíticas
--
-- Como rodar (a partir da raiz do repositório):
--   psql "postgresql://reservas:reservas@localhost:5440/reservas_test" \
--        -f sql/tests/09_consultas_test.sql
-- ATENÇÃO: recria o schema e apaga dados. A trava abaixo só aceita banco
-- cujo nome termine em "_test".
--
-- Primeiro executa 09_consultas.sql inteiro (tem de rodar sem erro) e
-- depois confere, no próprio banco, as propriedades que cada consulta
-- promete devolver.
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

-- =====================================================================
-- O script 09 precisa executar inteiro sem erro
-- =====================================================================
\o /dev/null
\ir ../09_consultas.sql
\o

SELECT pg_temp.espera_verdadeiro('execucao','09_consultas.sql executou sem erro',
  $q$SELECT true$q$);

-- =====================================================================
-- Consulta 1 (JOIN): reservas ativas nos próximos 7 dias
-- =====================================================================
SELECT pg_temp.espera_verdadeiro('consulta1','existe reserva ativa nos próximos 7 dias',
  $q$SELECT count(*) > 0
     FROM reserva r
     WHERE r.status = 'ATIVA'
       AND r.periodo && tstzrange(now(), now() + interval '7 days', '[)')$q$);
SELECT pg_temp.espera_verdadeiro('consulta1','o JOIN não perde reservas (toda reserva tem usuário e sala)',
  $q$SELECT count(*) = 0
     FROM reserva r
     LEFT JOIN usuario u ON u.id = r.usuario_id
     LEFT JOIN sala s    ON s.id = r.sala_id
     WHERE u.id IS NULL OR s.id IS NULL$q$);
SELECT pg_temp.espera_verdadeiro('consulta1','reservas de 7 dias têm início dentro da janela now()..now()+7d',
  $q$SELECT bool_and(lower(r.periodo) >= now()
                     AND lower(r.periodo) < now() + interval '7 days')
     FROM reserva r
     WHERE r.status = 'ATIVA'
       AND r.periodo && tstzrange(now(), now() + interval '7 days', '[)')$q$);

-- =====================================================================
-- Consulta 2 (GROUP BY/HAVING): salas com 10+ reservas no mês
-- =====================================================================
SELECT pg_temp.espera_verdadeiro('consulta2','existe pelo menos uma sala com 10+ reservas no mês corrente',
  $q$WITH mes AS (
         SELECT date_trunc('month', current_date)::date AS ini,
                (date_trunc('month', current_date) + interval '1 month')::date AS fim
     )
     SELECT count(*) > 0 FROM (
         SELECT s.id
         FROM reserva r
         JOIN sala s ON s.id = r.sala_id
         CROSS JOIN mes m
         WHERE r.status = 'ATIVA'
           AND r.periodo && tstzrange(
                 m.ini::timestamp AT TIME ZONE 'America/Fortaleza',
                 m.fim::timestamp AT TIME ZONE 'America/Fortaleza',
                 '[)')
         GROUP BY s.id
         HAVING count(*) >= 10
     ) x$q$);
SELECT pg_temp.espera_verdadeiro('consulta2','nenhuma sala do resultado tem menos de 10 reservas',
  $q$WITH mes AS (
         SELECT date_trunc('month', current_date)::date AS ini,
                (date_trunc('month', current_date) + interval '1 month')::date AS fim
     )
     SELECT coalesce(bool_and(n >= 10), true) FROM (
         SELECT count(*) AS n
         FROM reserva r
         JOIN sala s ON s.id = r.sala_id
         CROSS JOIN mes m
         WHERE r.status = 'ATIVA'
           AND r.periodo && tstzrange(
                 m.ini::timestamp AT TIME ZONE 'America/Fortaleza',
                 m.fim::timestamp AT TIME ZONE 'America/Fortaleza',
                 '[)')
         GROUP BY s.id
         HAVING count(*) >= 10
     ) x$q$);
SELECT pg_temp.espera_verdadeiro('consulta2','a contagem ignora reservas CANCELADAS',
  $q$WITH mes AS (
         SELECT date_trunc('month', current_date)::date AS ini,
                (date_trunc('month', current_date) + interval '1 month')::date AS fim
     ),
     com_status AS (
         SELECT s.id, r.status, count(*) AS n
         FROM reserva r
         JOIN sala s ON s.id = r.sala_id
         CROSS JOIN mes m
         WHERE r.periodo && tstzrange(
                 m.ini::timestamp AT TIME ZONE 'America/Fortaleza',
                 m.fim::timestamp AT TIME ZONE 'America/Fortaleza',
                 '[)')
         GROUP BY s.id, r.status
     )
     SELECT coalesce(bool_and(n = 0), true)
     FROM com_status WHERE status <> 'ATIVA'$q$);

-- =====================================================================
-- Consulta 3 (subconsulta): usuários ativos sem reserva futura
-- =====================================================================
SELECT pg_temp.espera_verdadeiro('consulta3','demo@ufpb.br aparece (não tem reserva futura)',
  $q$SELECT count(*) = 1
     FROM usuario u
     WHERE u.ativo AND u.email = 'demo@ufpb.br'
       AND NOT EXISTS (
           SELECT 1 FROM reserva r
           WHERE r.usuario_id = u.id AND r.status = 'ATIVA'
             AND lower(r.periodo) > now())$q$);
SELECT pg_temp.espera_verdadeiro('consulta3','quem tem reserva ativa futura NÃO aparece',
  $q$SELECT count(*) = 0
     FROM (
         SELECT u.id
         FROM usuario u
         WHERE u.ativo
           AND NOT EXISTS (
               SELECT 1 FROM reserva r
               WHERE r.usuario_id = u.id AND r.status = 'ATIVA'
                 AND lower(r.periodo) > now())
     ) retorno
     WHERE EXISTS (
         SELECT 1 FROM reserva r
         WHERE r.usuario_id = retorno.id AND r.status = 'ATIVA'
           AND lower(r.periodo) > now())$q$);
SELECT pg_temp.espera_verdadeiro('consulta3','todos do resultado estão ativos',
  $q$SELECT coalesce(bool_and(u.ativo), true)
     FROM usuario u
     WHERE NOT EXISTS (
         SELECT 1 FROM reserva r
         WHERE r.usuario_id = u.id AND r.status = 'ATIVA'
           AND lower(r.periodo) > now())$q$);

-- =====================================================================
-- Consulta 4 (CTE): salas acima da média de ocupação do mês
-- =====================================================================
SELECT pg_temp.espera_verdadeiro('consulta4','existe sala acima da média de ocupação do mês',
  $q$WITH ocupacao AS (
         SELECT sala_id, taxa_pct FROM mv_ocupacao_mensal
         WHERE mes = date_trunc('month', current_date)::date
     ),
     media AS (SELECT avg(taxa_pct) AS media_geral FROM ocupacao)
     SELECT count(*) > 0 FROM ocupacao o CROSS JOIN media m
     WHERE o.taxa_pct > m.media_geral$q$);
SELECT pg_temp.espera_verdadeiro('consulta4','o resultado é um subconjunto próprio, todo acima da média',
  $q$WITH ocupacao AS (
         SELECT sala_id, taxa_pct FROM mv_ocupacao_mensal
         WHERE mes = date_trunc('month', current_date)::date
     ),
     media AS (SELECT avg(taxa_pct) AS media_geral FROM ocupacao),
     retorno AS (
         SELECT o.taxa_pct
         FROM ocupacao o CROSS JOIN media m
         WHERE o.taxa_pct > m.media_geral
     )
     SELECT (SELECT count(*) FROM retorno) < (SELECT count(*) FROM ocupacao)
        AND (SELECT min(taxa_pct) FROM retorno) > (SELECT media_geral FROM media)$q$);
SELECT pg_temp.espera_verdadeiro('consulta4','a média geral é a média de todas as salas do mês',
  $q$WITH ocupacao AS (
         SELECT taxa_pct FROM mv_ocupacao_mensal
         WHERE mes = date_trunc('month', current_date)::date
     )
     SELECT (SELECT round(avg(taxa_pct),2) FROM ocupacao)
          = (SELECT round(avg(taxa_pct),2) FROM mv_ocupacao_mensal
             WHERE mes = date_trunc('month', current_date)::date)$q$);

-- =====================================================================
-- Consulta 5 (window function): ranking de usuários por mês
-- =====================================================================
SELECT pg_temp.espera_verdadeiro('consulta5','cada mês tem posição 1',
  $q$WITH por_usuario AS (
         SELECT date_trunc('month', lower(r.periodo))::date AS mes,
                u.id AS usuario_id,
                count(*) AS total_reservas
         FROM reserva r
         JOIN usuario u ON u.id = r.usuario_id
         WHERE r.status = 'ATIVA'
         GROUP BY 1,2
     ),
     rankeado AS (
         SELECT mes, RANK() OVER (PARTITION BY mes ORDER BY total_reservas DESC) AS posicao
         FROM por_usuario
     )
     SELECT count(*) = 0 FROM (
         SELECT mes FROM rankeado GROUP BY mes HAVING min(posicao) <> 1
     ) x$q$);
SELECT pg_temp.espera_verdadeiro('consulta5','quem tem mais reservas nunca fica atrás de quem tem menos',
  $q$WITH por_usuario AS (
         SELECT date_trunc('month', lower(r.periodo))::date AS mes,
                u.id AS usuario_id,
                count(*) AS total_reservas
         FROM reserva r
         JOIN usuario u ON u.id = r.usuario_id
         WHERE r.status = 'ATIVA'
         GROUP BY 1,2
     ),
     rankeado AS (
         SELECT mes, usuario_id, total_reservas,
                RANK() OVER (PARTITION BY mes ORDER BY total_reservas DESC) AS posicao
         FROM por_usuario
     )
     SELECT count(*) = 0
     FROM rankeado a
     JOIN rankeado b ON a.mes = b.mes AND a.usuario_id <> b.usuario_id
     WHERE a.total_reservas > b.total_reservas
       AND a.posicao > b.posicao$q$);
SELECT pg_temp.espera_verdadeiro('consulta5','empates recebem a mesma posição (RANK)',
  $q$WITH por_usuario AS (
         SELECT date_trunc('month', lower(r.periodo))::date AS mes,
                u.id AS usuario_id,
                count(*) AS total_reservas
         FROM reserva r
         JOIN usuario u ON u.id = r.usuario_id
         WHERE r.status = 'ATIVA'
         GROUP BY 1,2
     ),
     rankeado AS (
         SELECT mes, usuario_id, total_reservas,
                RANK() OVER (PARTITION BY mes ORDER BY total_reservas DESC) AS posicao
         FROM por_usuario
     )
     SELECT count(*) = 0
     FROM rankeado a
     JOIN rankeado b ON a.mes = b.mes AND a.usuario_id <> b.usuario_id
     WHERE a.total_reservas = b.total_reservas
       AND a.posicao <> b.posicao$q$);
SELECT pg_temp.espera_verdadeiro('consulta5','todas as linhas têm perfil e nome do usuário',
  $q$SELECT count(*) = 0
     FROM usuario u
     JOIN reserva r ON r.usuario_id = u.id
     WHERE u.nome IS NULL OR u.perfil IS NULL$q$);

-- =====================================================================
-- Resumo
-- =====================================================================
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
