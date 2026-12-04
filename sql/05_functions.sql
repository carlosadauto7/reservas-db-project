-- =====================================================================
-- 05_functions.sql — criar_reserva e cancelar_reserva
-- Pré-requisito: 01, 03 e 04 aplicados. Idempotente (CREATE OR REPLACE).
--
-- Regras de negócio e seus SQLSTATEs (a aplicação decide pelo código):
--   RN001 limite de 3 reservas ativas futuras   (trigger trg_reserva_limite)
--   RN002 usuário inexistente        RN003 usuário inativo
--   RN004 sala inexistente           RN005 sala inativa
--   RN006 período inválido           RN007 início não está no futuro
--   RN008 participantes <= 0         RN009 participantes > capacidade
--   RN010 sala já reservada neste horário (EXCLUDE reserva_sem_sobreposicao_ex)
--   RN011 reserva inexistente        RN012 sem permissão para cancelar
--   RN013 reserva já cancelada       RN014 reserva já iniciada
--
-- Os marcadores "-- [V:...]" identificam cada validação (documentação e
-- alvo do teste de mutação).
--
-- SECURITY DEFINER: roda com os privilégios do DONO, então a role da
-- aplicação só precisa de EXECUTE (sem acesso às tabelas). search_path fixo
-- (pg_temp por último) para evitar que objetos falsos do chamador sejam usados.
-- =====================================================================

-- ---------------------------------------------------------------------
-- criar_reserva: valida e insere; devolve o id da reserva.
-- O limite de 3 reservas NÃO é verificado aqui: é do trigger (RN001), que
-- dispara no INSERT e passa direto para a aplicação (não é capturado).
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION criar_reserva(
    p_usuario_id    bigint,
    p_sala_id       bigint,
    p_inicio        timestamptz,
    p_fim           timestamptz,
    p_participantes integer,
    p_finalidade    text
) RETURNS bigint
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_usuario_ativo boolean;
    v_sala_ativa    boolean;
    v_capacidade    integer;
    v_id            bigint;
    v_constraint    text;
BEGIN
    -- 1) usuário
    SELECT ativo INTO v_usuario_ativo FROM usuario WHERE id = p_usuario_id;
    -- [V:RN002] usuário existe
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Usuário % não existe.', p_usuario_id
              USING ERRCODE = 'RN002';
    END IF;
    -- [V:RN003] usuário ativo
    IF NOT v_usuario_ativo THEN
        RAISE EXCEPTION 'Usuário % está inativo e não pode reservar.', p_usuario_id
              USING ERRCODE = 'RN003';
    END IF;

    -- 2) sala
    SELECT ativa, capacidade INTO v_sala_ativa, v_capacidade FROM sala WHERE id = p_sala_id;
    -- [V:RN004] sala existe
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Sala % não existe.', p_sala_id
              USING ERRCODE = 'RN004';
    END IF;
    -- [V:RN005] sala ativa
    IF NOT v_sala_ativa THEN
        RAISE EXCEPTION 'Sala % está inativa e não aceita reservas.', p_sala_id
              USING ERRCODE = 'RN005';
    END IF;

    -- 3) período
    -- [V:RN006] período válido (fim depois do início, valores finitos)
    IF p_inicio IS NULL OR p_fim IS NULL
       OR NOT isfinite(p_inicio) OR NOT isfinite(p_fim)
       OR p_fim <= p_inicio THEN
        RAISE EXCEPTION 'Período inválido: o fim deve ser posterior ao início (início=%, fim=%).', p_inicio, p_fim
              USING ERRCODE = 'RN006';
    END IF;
    -- [V:RN007] início no futuro
    IF p_inicio <= now() THEN
        RAISE EXCEPTION 'O início da reserva (%) deve estar no futuro.', p_inicio
              USING ERRCODE = 'RN007';
    END IF;

    -- 4) capacidade
    -- [V:RN008] participantes positivo
    IF p_participantes IS NULL OR p_participantes <= 0 THEN
        RAISE EXCEPTION 'O número de participantes deve ser maior que zero (recebido: %).', p_participantes
              USING ERRCODE = 'RN008';
    END IF;
    -- [V:RN009] participantes dentro da capacidade
    IF p_participantes > v_capacidade THEN
        RAISE EXCEPTION 'A sala % comporta %, mas foram informados % participantes.', p_sala_id, v_capacidade, p_participantes
              USING ERRCODE = 'RN009';
    END IF;

    -- 5) INSERT. O trigger de limite (RN001) roda aqui e NÃO é capturado.
    --    O bloco EXCEPTION (subtransação) existe só para traduzir o erro do EXCLUDE.
    BEGIN
        INSERT INTO reserva (sala_id, usuario_id, periodo, num_participantes, finalidade)
        VALUES (p_sala_id, p_usuario_id, tstzrange(p_inicio, p_fim, '[)'), p_participantes, p_finalidade)
        RETURNING id INTO v_id;
    EXCEPTION WHEN exclusion_violation THEN
        GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
        -- [V:RN010] traduz a violação do EXCLUDE de sobreposição
        IF v_constraint = 'reserva_sem_sobreposicao_ex' THEN
            RAISE EXCEPTION 'A sala % já está reservada neste horário.', p_sala_id
                  USING ERRCODE = 'RN010',
                        HINT    = 'Escolha outro horário ou outra sala.';
        END IF;
        RAISE;  -- qualquer outro EXCLUDE: relança o erro original
    END;

    RETURN v_id;
END $$;

-- ---------------------------------------------------------------------
-- cancelar_reserva: só o dono ou um ADMIN; só reserva ATIVA e FUTURA.
-- O UPDATE para CANCELADA dispara a auditoria (trg_reserva_auditoria).
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION cancelar_reserva(
    p_reserva_id bigint,
    p_usuario_id bigint
) RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_ativo  boolean;
    v_perfil text;
    r        reserva%ROWTYPE;
BEGIN
    -- quem está pedindo
    SELECT ativo, perfil INTO v_ativo, v_perfil FROM usuario WHERE id = p_usuario_id;
    -- [V:C-RN002] solicitante existe
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Usuário % não existe.', p_usuario_id
              USING ERRCODE = 'RN002';
    END IF;
    -- [V:C-RN003] solicitante ativo
    IF NOT v_ativo THEN
        RAISE EXCEPTION 'Usuário % está inativo e não pode cancelar reservas.', p_usuario_id
              USING ERRCODE = 'RN003';
    END IF;

    -- FOR UPDATE: dois cancelamentos simultâneos da mesma reserva se serializam;
    -- o segundo espera, relê a linha já CANCELADA e cai em RN013.
    SELECT * INTO r FROM reserva WHERE id = p_reserva_id FOR UPDATE;
    -- [V:RN011] reserva existe
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Reserva % não existe.', p_reserva_id
              USING ERRCODE = 'RN011';
    END IF;

    -- permissão ANTES do estado: quem não é dono não descobre o estado da reserva alheia
    -- [V:RN012] dono ou ADMIN
    IF r.usuario_id <> p_usuario_id AND v_perfil <> 'ADMIN' THEN
        RAISE EXCEPTION 'Sem permissão: apenas o dono da reserva ou um ADMIN pode cancelá-la.'
              USING ERRCODE = 'RN012';
    END IF;
    -- [V:RN013] ainda não cancelada
    IF r.status = 'CANCELADA' THEN
        RAISE EXCEPTION 'A reserva % já está cancelada.', p_reserva_id
              USING ERRCODE = 'RN013';
    END IF;
    -- [V:RN014] ainda não iniciada
    IF lower(r.periodo) <= now() THEN
        RAISE EXCEPTION 'A reserva % já foi iniciada e não pode ser cancelada.', p_reserva_id
              USING ERRCODE = 'RN014';
    END IF;

    UPDATE reserva SET status = 'CANCELADA' WHERE id = p_reserva_id;
END $$;

-- ---------------------------------------------------------------------
-- Privilégios: funções nascem com EXECUTE para PUBLIC. Como são SECURITY
-- DEFINER, isso deixaria qualquer role invocá-las; revoga e libera só a
-- role da aplicação (quando existir).
-- ---------------------------------------------------------------------
REVOKE ALL ON FUNCTION criar_reserva(bigint, bigint, timestamptz, timestamptz, integer, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION cancelar_reserva(bigint, bigint) FROM PUBLIC;

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'app_reservas') THEN
        GRANT EXECUTE ON FUNCTION criar_reserva(bigint, bigint, timestamptz, timestamptz, integer, text) TO app_reservas;
        GRANT EXECUTE ON FUNCTION cancelar_reserva(bigint, bigint) TO app_reservas;
    ELSE
        RAISE NOTICE 'role app_reservas ainda não existe: faça o GRANT EXECUTE quando ela for criada.';
    END IF;
END $$;
