-- =====================================================================
-- 07_carga.sql — Carga sintética de 10.000 reservas (Pessoa B)
--
-- Pré-requisitos: 02_seed_base.sql, 03_exclude.sql e 04_triggers.sql.
--
-- Estratégia para gerar 10.000 reservas válidas sem violar o EXCLUDE:
--   * 24 salas ativas × 120 dias futuros × 7 faixas de 2h = 20.160 slots
--     mutuamente exclusivos (nenhum par colide na mesma sala/horário).
--   * Sorteamos 10.000 slots com ORDER BY random() LIMIT 10000 para criar
--     variação realista de ocupação entre salas e meses.
--   * Apenas trg_reserva_limite é desabilitado dentro da transação e
--     religado antes do COMMIT. O EXCLUDE e a auditoria permanecem ativos.
--
-- ATENÇÃO: apaga reservas e logs existentes (uso em base de demonstração).
-- =====================================================================

\set ON_ERROR_STOP on

BEGIN;

-- Limpa reservas e logs reiniciando as sequences de ID para 1.
TRUNCATE TABLE reserva, log_reserva RESTART IDENTITY CASCADE;

-- Desliga somente o limite de 3 reservas por usuário durante o lote.
-- Se houver erro na carga, o ROLLBACK restaura o trigger automaticamente.
ALTER TABLE reserva DISABLE TRIGGER trg_reserva_limite;

WITH
    -- 1) Usuários ativos elegíveis, numerados de 0 a N-1 para sorteio uniforme.
    --    demo@ufpb.br fica fora para começar zerado na apresentação.
    usuarios_elegiveis AS (
        SELECT
            id,
            row_number() OVER (ORDER BY id) - 1 AS indice
        FROM usuario
        WHERE ativo
          AND email NOT LIKE 'demo%'
    ),

    -- 2) Horizonte de 120 dias futuros (a partir de amanhã).
    calendario AS (
        SELECT (current_date + deslocamento)::date AS dia
        FROM generate_series(1, 120) AS deslocamento
    ),

    -- 3) Sete faixas diárias fixas de 2 horas cada (sem sobreposição entre si).
    horarios_diarios (hora_inicio) AS (
        VALUES
            (time '07:00'),
            (time '09:00'),
            (time '11:00'),
            (time '13:00'),
            (time '15:00'),
            (time '17:00'),
            (time '19:00')
    ),

    -- 4) Produto cartesiano: 24 salas × 120 dias × 7 horários = 20.160 slots únicos.
    slots_candidatos AS (
        SELECT
            s.id                                                                          AS sala_id,
            s.capacidade,
            ((c.dia + h.hora_inicio)                    AT TIME ZONE 'America/Fortaleza') AS inicio,
            ((c.dia + h.hora_inicio + interval '2 hours') AT TIME ZONE 'America/Fortaleza') AS fim,
            floor(random() * (SELECT count(*) FROM usuarios_elegiveis))::int              AS indice_usuario
        FROM sala                 AS s
        CROSS JOIN calendario     AS c
        CROSS JOIN horarios_diarios AS h
        WHERE s.ativa
    ),

    -- 5) Amostra aleatória de exatamente 10.000 slots disjuntos.
    slots_sorteados AS (
        SELECT *
        FROM slots_candidatos
        ORDER BY random()
        LIMIT 10000
    )

-- 6) Inserção em lote (arrays em PostgreSQL começam no índice 1).
INSERT INTO reserva (
    sala_id,
    usuario_id,
    periodo,
    status,
    num_participantes,
    finalidade
)
SELECT
    sl.sala_id,
    u.id                                                                    AS usuario_id,
    tstzrange(sl.inicio, sl.fim, '[)')                                      AS periodo,
    'ATIVA'                                                                 AS status,
    (1 + floor(random() * sl.capacidade))::int                              AS num_participantes,
    (ARRAY['Aula', 'Pesquisa', 'Reunião'])[1 + floor(random() * 3)::int]    AS finalidade
FROM slots_sorteados    AS sl
JOIN usuarios_elegiveis AS u
  ON u.indice = sl.indice_usuario;

-- Religa o trigger de limite antes de confirmar a transação.
ALTER TABLE reserva ENABLE TRIGGER trg_reserva_limite;

COMMIT;

-- Atualiza estatísticas para o otimizador após inserir 10 mil reservas e 10 mil logs.
ANALYZE reserva;
ANALYZE log_reserva;

-- ---------------------------------------------------------------------
-- Conferência automática pós-carga: volume mínimo e zero sobreposições
-- ---------------------------------------------------------------------
DO $$
DECLARE
    v_total         integer;
    v_sobreposicoes integer;
BEGIN
    SELECT count(*)
      INTO v_total
      FROM reserva;

    IF v_total < 10000 THEN
        RAISE EXCEPTION 'Carga incompleta: apenas % reservas.', v_total;
    END IF;

    -- Self-join buscando pares distintos (a.id < b.id) na mesma sala com sobreposição.
    SELECT count(*)
      INTO v_sobreposicoes
      FROM reserva AS a
      JOIN reserva AS b
        ON a.sala_id = b.sala_id
       AND a.id < b.id
       AND a.periodo && b.periodo
     WHERE a.status = 'ATIVA'
       AND b.status = 'ATIVA';

    IF v_sobreposicoes > 0 THEN
        RAISE EXCEPTION 'Existem % pares de reservas sobrepostas.', v_sobreposicoes;
    END IF;

    RAISE NOTICE 'Carga OK: % reservas, 0 sobreposições.', v_total;
END $$;
