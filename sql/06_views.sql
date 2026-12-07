
\set ON_ERROR_STOP on

DROP VIEW IF EXISTS v_agenda_dia;
DROP VIEW IF EXISTS v_reservas_usuario;

-- ---------------------------------------------------------------------
-- 1. Agenda de reservas por sala e dia
-- ---------------------------------------------------------------------
CREATE VIEW v_agenda_dia AS
SELECT
    r.id                                                        AS reserva_id,
    r.sala_id,
    s.nome                                                      AS sala_nome,
    s.tipo                                                      AS sala_tipo,
    s.localizacao,
    (lower(r.periodo) AT TIME ZONE 'America/Fortaleza')::date   AS dia,
    lower(r.periodo)                                            AS inicio,
    upper(r.periodo)                                            AS fim,
    r.usuario_id,
    u.nome                                                      AS usuario_nome,
    u.email                                                     AS usuario_email,
    r.status,
    r.num_participantes,
    r.finalidade
FROM reserva AS r
JOIN sala    AS s ON s.id = r.sala_id
JOIN usuario AS u ON u.id = r.usuario_id;

COMMENT ON VIEW v_agenda_dia IS
    'Agenda de reservas por sala e dia; "dia" no fuso America/Fortaleza.';

-- ---------------------------------------------------------------------
-- 2. Reservas por usuário (LEFT JOIN preserva usuários sem reserva)
-- ---------------------------------------------------------------------
CREATE VIEW v_reservas_usuario AS
SELECT
    u.id                                                        AS usuario_id,
    u.nome                                                      AS usuario_nome,
    u.email                                                     AS usuario_email,
    u.perfil,
    r.id                                                        AS reserva_id,
    r.sala_id,
    s.nome                                                      AS sala_nome,
    s.tipo                                                      AS sala_tipo,
    r.periodo,
    lower(r.periodo)                                            AS inicio,
    upper(r.periodo)                                            AS fim,
    (lower(r.periodo) AT TIME ZONE 'America/Fortaleza')::date   AS dia,
    r.status,
    r.num_participantes,
    r.finalidade,
    r.criado_em
FROM usuario      AS u
LEFT JOIN reserva AS r ON r.usuario_id = u.id
LEFT JOIN sala    AS s ON s.id = r.sala_id;

COMMENT ON VIEW v_reservas_usuario IS
    'Reservas por usuário (inclui usuário sem reservas).';
