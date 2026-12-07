


CREATE EXTENSION IF NOT EXISTS btree_gist;

ALTER TABLE reserva DROP CONSTRAINT IF EXISTS reserva_sem_sobreposicao_ex;


ALTER TABLE reserva
    ADD CONSTRAINT reserva_sem_sobreposicao_ex
    EXCLUDE USING gist (sala_id WITH =, periodo WITH &&)
    WHERE (status = 'ATIVA');
