-- =====================================================================
-- 03_exclude.sql — impede reservas ATIVAS sobrepostas na mesma sala
-- Pré-requisito: 01_schema.sql já aplicado. Idempotente.
-- =====================================================================

-- Suporte GiST para tipos escalares (bigint com "="), necessário para
-- misturar sala_id WITH = e periodo WITH && no mesmo índice GiST.
CREATE EXTENSION IF NOT EXISTS btree_gist;

ALTER TABLE reserva DROP CONSTRAINT IF EXISTS reserva_sem_sobreposicao_ex;

-- Duas linhas conflitam se: mesma sala (=) E períodos se sobrepõem (&&).
-- O WHERE torna a regra parcial: só reservas ATIVA ocupam a sala;
-- CANCELADA não bloqueia ninguém.
-- Violação -> SQLSTATE 23P01 (exclusion_violation).
ALTER TABLE reserva
    ADD CONSTRAINT reserva_sem_sobreposicao_ex
    EXCLUDE USING gist (sala_id WITH =, periodo WITH &&)
    WHERE (status = 'ATIVA');
