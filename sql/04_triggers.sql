-- =====================================================================
-- 04_triggers.sql — regra de limite (BEFORE) e auditoria (AFTER) em reserva
-- Pré-requisito: 01_schema.sql e 03_exclude.sql já aplicados. Idempotente.
--
-- Nomes explícitos, para poder desabilitar na carga de dados:
--   ALTER TABLE reserva DISABLE TRIGGER trg_reserva_limite;
--   ALTER TABLE reserva ENABLE  TRIGGER trg_reserva_limite;
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1) REGRA: no máximo 3 reservas ATIVAS FUTURAS por usuário (BEFORE)
--    SQLSTATE próprio: RN001 (a aplicação distingue de 23P01 = EXCLUDE).
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_reserva_limite() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    c_limite CONSTANT integer := 3;
    v_total  integer;
BEGIN
    -- Só importa quando a linha resultante for ATIVA e FUTURA ("futura" =
    -- início > now()). Reserva cancelada ou já passada não ocupa cota.
    -- Obs.: now() é o instante de INÍCIO da transação.
    IF NEW.status <> 'ATIVA' OR NOT (lower(NEW.periodo) > now()) THEN
        RETURN NEW;
    END IF;

    -- UPDATE: só valida se a operação pode AUMENTAR a contagem de ativas
    -- futuras do usuário. Se a linha já contava (mesmo dono, já ATIVA e já
    -- futura), mudar finalidade, sala, participantes ou mover o horário
    -- futuro não aumenta a contagem e não é validado. Fica validado: dono
    -- mudou, status passou de não-ATIVA para ATIVA, ou início passou de
    -- passado para futuro. INSERT é sempre validado.
    IF TG_OP = 'UPDATE'
       AND OLD.usuario_id = NEW.usuario_id
       AND OLD.status = 'ATIVA'
       AND lower(OLD.periodo) > now() THEN
        RETURN NEW;
    END IF;

    -- Serializa as reservas do MESMO usuário: sem isso, duas transações
    -- simultâneas contariam 2 e ambas passariam (total 4). A segunda espera
    -- a primeira terminar; em READ COMMITTED o count abaixo roda com
    -- snapshot novo e já enxerga a reserva commitada pela primeira.
    -- NO KEY UPDATE: conflita consigo mesmo, mas não com o FOR KEY SHARE
    -- das FKs. O lock é liberado sozinho no fim da transação.
    PERFORM 1 FROM usuario WHERE id = NEW.usuario_id FOR NO KEY UPDATE;

    SELECT count(*) INTO v_total
    FROM reserva
    WHERE usuario_id = NEW.usuario_id
      AND status = 'ATIVA'
      AND lower(periodo) > now()
      AND id <> NEW.id;               -- defensivo: nos UPDATEs validados a própria linha nunca está na contagem

    IF v_total >= c_limite THEN
        RAISE EXCEPTION 'Limite de reservas excedido: o usuário % já possui % reservas ativas futuras (máximo permitido: %).',
                        NEW.usuario_id, v_total, c_limite
              USING ERRCODE = 'RN001',
                    HINT    = 'Cancele uma reserva futura antes de criar ou reativar outra.';
    END IF;

    RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS trg_reserva_limite ON reserva;
CREATE TRIGGER trg_reserva_limite
    BEFORE INSERT OR UPDATE ON reserva
    FOR EACH ROW EXECUTE FUNCTION fn_reserva_limite();

-- ---------------------------------------------------------------------
-- 2) AUDITORIA: registra em log_reserva (AFTER: a reserva já existe, então
--    a FK log_reserva.reserva_id é satisfeita)
--    Autor = dono da reserva (usuario_id), dentro do jsonb "detalhe".
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_reserva_auditoria() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    v_alteracoes jsonb := '{}'::jsonb;
    v_operacao   text;
BEGIN
    IF TG_OP = 'INSERT' THEN
        INSERT INTO log_reserva (reserva_id, operacao, status_anterior, status_novo, detalhe)
        VALUES (NEW.id, 'CRIADA', NULL, NEW.status,
                jsonb_build_object(
                    'usuario_id', NEW.usuario_id,
                    'novo', jsonb_build_object('sala_id', NEW.sala_id,
                                               'periodo', NEW.periodo::text,
                                               'num_participantes', NEW.num_participantes)));
        RETURN NULL;
    END IF;

    -- UPDATE: monta {campo: {antigo, novo}} só para os campos relevantes.
    -- (finalidade é texto livre e não conta como mudança relevante.)
    IF OLD.periodo IS DISTINCT FROM NEW.periodo THEN
        v_alteracoes := v_alteracoes || jsonb_build_object('periodo',
            jsonb_build_object('antigo', OLD.periodo::text, 'novo', NEW.periodo::text));
    END IF;
    IF OLD.sala_id IS DISTINCT FROM NEW.sala_id THEN
        v_alteracoes := v_alteracoes || jsonb_build_object('sala_id',
            jsonb_build_object('antigo', OLD.sala_id, 'novo', NEW.sala_id));
    END IF;
    IF OLD.num_participantes IS DISTINCT FROM NEW.num_participantes THEN
        v_alteracoes := v_alteracoes || jsonb_build_object('num_participantes',
            jsonb_build_object('antigo', OLD.num_participantes, 'novo', NEW.num_participantes));
    END IF;
    IF OLD.usuario_id IS DISTINCT FROM NEW.usuario_id THEN
        v_alteracoes := v_alteracoes || jsonb_build_object('usuario_id',
            jsonb_build_object('antigo', OLD.usuario_id, 'novo', NEW.usuario_id));
    END IF;
    IF OLD.status IS DISTINCT FROM NEW.status THEN
        v_alteracoes := v_alteracoes || jsonb_build_object('status',
            jsonb_build_object('antigo', OLD.status::text, 'novo', NEW.status::text));
    END IF;

    IF v_alteracoes = '{}'::jsonb THEN
        RETURN NULL;                  -- nada relevante mudou: não registra
    END IF;

    IF OLD.status = 'ATIVA' AND NEW.status = 'CANCELADA' THEN
        v_operacao := 'CANCELADA';
    ELSE
        v_operacao := 'ALTERADA';     -- inclui reativação (CANCELADA -> ATIVA)
    END IF;

    INSERT INTO log_reserva (reserva_id, operacao, status_anterior, status_novo, detalhe)
    VALUES (NEW.id, v_operacao, OLD.status, NEW.status,
            jsonb_build_object('usuario_id', NEW.usuario_id, 'alteracoes', v_alteracoes));
    RETURN NULL;
END $$;

DROP TRIGGER IF EXISTS trg_reserva_auditoria ON reserva;
CREATE TRIGGER trg_reserva_auditoria
    AFTER INSERT OR UPDATE ON reserva
    FOR EACH ROW EXECUTE FUNCTION fn_reserva_auditoria();
