-- =====================================================================
-- 01_schema.sql — Sistema de Reserva de Salas e Laboratórios
-- Apenas tabelas, PK/FK/UNIQUE/NOT NULL/CHECK.
-- (EXCLUDE, triggers, functions, views e índices extras: etapas seguintes)
-- Idempotente: pode ser reexecutado.
-- =====================================================================

-- ---------- Limpeza (ordem inversa de dependência) -------------------
DROP TABLE IF EXISTS log_reserva  CASCADE;
DROP TABLE IF EXISTS reserva      CASCADE;
DROP TABLE IF EXISTS sala_recurso CASCADE;
DROP TABLE IF EXISTS recurso      CASCADE;
DROP TABLE IF EXISTS sala         CASCADE;
DROP TABLE IF EXISTS usuario      CASCADE;
DROP DOMAIN IF EXISTS status_reserva CASCADE;

-- ---------- Domínio de status ----------------------------------------
CREATE DOMAIN status_reserva AS text
    CHECK (VALUE IN ('ATIVA', 'CANCELADA'));

-- ---------- usuario ---------------------------------------------------
CREATE TABLE usuario (
    id        bigint      GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    nome      text        NOT NULL,
    email     text        NOT NULL UNIQUE,
    perfil    text        NOT NULL,
    ativo     boolean     NOT NULL DEFAULT true,
    criado_em timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT usuario_perfil_ck CHECK (perfil IN ('ALUNO', 'PROFESSOR', 'ADMIN'))
);

-- ---------- sala ------------------------------------------------------
CREATE TABLE sala (
    id          bigint  GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    nome        text    NOT NULL UNIQUE,
    tipo        text    NOT NULL,
    capacidade  integer NOT NULL,
    localizacao text,
    ativa       boolean NOT NULL DEFAULT true,
    CONSTRAINT sala_tipo_ck       CHECK (tipo IN ('SALA', 'LABORATORIO')),
    CONSTRAINT sala_capacidade_ck CHECK (capacidade > 0)
);

-- ---------- recurso ---------------------------------------------------
CREATE TABLE recurso (
    id   bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    nome text   NOT NULL UNIQUE
);

-- ---------- sala_recurso (associativa N:N) ---------------------------
CREATE TABLE sala_recurso (
    sala_id    bigint  NOT NULL REFERENCES sala(id)    ON DELETE CASCADE,
    recurso_id bigint  NOT NULL REFERENCES recurso(id) ON DELETE CASCADE,
    quantidade integer NOT NULL DEFAULT 1,
    PRIMARY KEY (sala_id, recurso_id),
    CONSTRAINT sala_recurso_quantidade_ck CHECK (quantidade > 0)
);

-- ---------- reserva ---------------------------------------------------
CREATE TABLE reserva (
    id                bigint         GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    sala_id           bigint         NOT NULL REFERENCES sala(id)    ON DELETE RESTRICT,
    usuario_id        bigint         NOT NULL REFERENCES usuario(id) ON DELETE RESTRICT,
    periodo           tstzrange      NOT NULL,
    status            status_reserva NOT NULL DEFAULT 'ATIVA',
    num_participantes integer        NOT NULL,
    finalidade        text,
    criado_em         timestamptz    NOT NULL DEFAULT now(),
    CONSTRAINT reserva_participantes_ck    CHECK (num_participantes > 0),
    CONSTRAINT reserva_periodo_fim_finito_ck CHECK (NOT upper_inf(periodo)),
    -- lower_inc já barra range vazio e início infinito (limites infinitos nunca são inclusivos)
    CONSTRAINT reserva_periodo_formato_ck  CHECK (lower_inc(periodo) AND NOT upper_inc(periodo))
);

-- ---------- log_reserva ----------------------------------------------
CREATE TABLE log_reserva (
    id              bigint         GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    reserva_id      bigint         NOT NULL REFERENCES reserva(id) ON DELETE RESTRICT,
    operacao        text           NOT NULL,
    status_anterior status_reserva,
    status_novo     status_reserva,
    detalhe         jsonb,
    registrado_em   timestamptz    NOT NULL DEFAULT now(),
    CONSTRAINT log_reserva_operacao_ck CHECK (operacao IN ('CRIADA', 'ALTERADA', 'CANCELADA'))
);
