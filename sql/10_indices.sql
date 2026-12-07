

\set ON_ERROR_STOP on


CREATE INDEX IF NOT EXISTS idx_reserva_usuario_ativo_futuro
    ON reserva (usuario_id, lower(periodo))
    WHERE status = 'ATIVA';

COMMENT ON INDEX idx_reserva_usuario_ativo_futuro IS
    'Reservas futuras por usuário; apoia o trigger de limite e a tela do usuário.';



CREATE INDEX IF NOT EXISTS idx_log_reserva_reserva_data
    ON log_reserva (reserva_id, registrado_em DESC);

COMMENT ON INDEX idx_log_reserva_reserva_data IS
    'Histórico de auditoria de uma reserva, mais recente primeiro.';

-- Recoleta estatísticas (obrigatório para expressões de índice como lower(periodo)).
ANALYZE reserva;
ANALYZE log_reserva;
