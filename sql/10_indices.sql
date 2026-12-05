-- =====================================================================
-- 10_indices.sql — Índices justificados por EXPLAIN ANALYZE (Pessoa B)
--
-- Pré-requisito: 07_carga.sql (base com 10.000 linhas para medição).
--
-- IMPORTANTE:
--   Capture o EXPLAIN (ANALYZE, BUFFERS) "antes" ANTES de rodar este script.
--
-- Decisão consciente sobre o que NÃO indexar aqui:
--   * NÃO criamos índice GiST em (sala_id, periodo): a constraint EXCLUDE
--     de 03_exclude.sql já mantém exatamente esse índice parcial.
--   * NÃO indexamos status sozinho (baixa seletividade: apenas 2 valores).
-- =====================================================================

\set ON_ERROR_STOP on

-- ---------------------------------------------------------------------
-- 1. Reservas ativas futuras por usuário
--    Consulta-alvo:
--      WHERE usuario_id = ? AND status = 'ATIVA' AND lower(periodo) > now()
--    Por que esta estrutura:
--      * usuario_id primeiro (igualdade) e lower(periodo) depois (faixa);
--      * índice funcional em lower(periodo) casa com a expressão do WHERE;
--      * índice parcial (WHERE status = 'ATIVA') exclui canceladas e reduz
--        o tamanho em disco/memória; apoia também o trigger trg_reserva_limite.
-- ---------------------------------------------------------------------
CREATE INDEX IF NOT EXISTS idx_reserva_usuario_ativo_futuro
    ON reserva (usuario_id, lower(periodo))
    WHERE status = 'ATIVA';

COMMENT ON INDEX idx_reserva_usuario_ativo_futuro IS
    'Reservas futuras por usuário; apoia o trigger de limite e a tela do usuário.';

-- ---------------------------------------------------------------------
-- 2. Histórico de auditoria de uma reserva (mais recente primeiro)
--    Consulta-alvo:
--      WHERE reserva_id = ? ORDER BY registrado_em DESC LIMIT 10
--    Por que esta estrutura:
--      * reserva_id filtra diretamente os eventos da reserva;
--      * registrado_em DESC já entrega a ordem desejada, eliminando o nó Sort.
-- ---------------------------------------------------------------------
CREATE INDEX IF NOT EXISTS idx_log_reserva_reserva_data
    ON log_reserva (reserva_id, registrado_em DESC);

COMMENT ON INDEX idx_log_reserva_reserva_data IS
    'Histórico de auditoria de uma reserva, mais recente primeiro.';

-- Recoleta estatísticas (obrigatório para expressões de índice como lower(periodo)).
ANALYZE reserva;
ANALYZE log_reserva;
