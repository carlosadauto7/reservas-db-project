-- =====================================================================
-- 02_seed_base.sql — Dados-base do sistema (Pessoa B)
--
-- Pré-requisito : 01_schema.sql aplicado.
-- Idempotência  : garantida via ON CONFLICT (...) DO NOTHING.
--
-- O que este script popula:
--   * 57 usuários (7 fixos para demonstração + 50 alunos sintéticos);
--   * 24 espaços (16 salas no Bloco A + 8 laboratórios no Bloco B);
--   * 8 recursos físicos e 88 vínculos na associativa sala_recurso.
--
-- Regra da demo:
--   O usuário demo@ufpb.br NÃO recebe reservas em 07_carga.sql para
--   começar zerado e permitir criar/cancelar sem bater no limite de 3.
-- =====================================================================

\set ON_ERROR_STOP on

BEGIN;

-- ---------------------------------------------------------------------
-- 1. Usuários fixos de demonstração (7 registros)
-- ---------------------------------------------------------------------
INSERT INTO usuario (nome, email, perfil)
VALUES
    ('Admin Demo',       'admin@ufpb.br', 'ADMIN'),
    ('Ana Professora',   'ana@ufpb.br',   'PROFESSOR'),
    ('Beto Aluno',       'beto@ufpb.br',  'ALUNO'),
    ('Carla Professora', 'carla@ufpb.br', 'PROFESSOR'),
    ('Davi Aluno',       'davi@ufpb.br',  'ALUNO'),
    ('Elisa Aluna',      'elisa@ufpb.br', 'ALUNO'),
    ('Usuário Demo',     'demo@ufpb.br',  'ALUNO')
ON CONFLICT (email) DO NOTHING;

-- ---------------------------------------------------------------------
-- 2. Alunos sintéticos: aluno01@ufpb.br até aluno50@ufpb.br (50 registros)
--    lpad(..., 2, '0') padroniza com zero à esquerda para ordenação correta.
-- ---------------------------------------------------------------------
INSERT INTO usuario (nome, email, perfil)
SELECT
    'Aluno ' || lpad(numero::text, 2, '0')                   AS nome,
    'aluno'  || lpad(numero::text, 2, '0') || '@ufpb.br'     AS email,
    'ALUNO'                                                  AS perfil
FROM generate_series(1, 50) AS numero
ON CONFLICT (email) DO NOTHING;

-- ---------------------------------------------------------------------
-- 3. Salas de aula: Sala 101 até Sala 116 (16 registros)
--    A expressão 20 + ((numero - 1) % 4) * 10 alterna capacidades:
--    20, 30, 40 e 50 lugares.
-- ---------------------------------------------------------------------
INSERT INTO sala (nome, tipo, capacidade, localizacao)
SELECT
    'Sala ' || (100 + numero)           AS nome,
    'SALA'                              AS tipo,
    20 + ((numero - 1) % 4) * 10        AS capacidade,
    'Bloco A'                           AS localizacao
FROM generate_series(1, 16) AS numero
ON CONFLICT (nome) DO NOTHING;

-- ---------------------------------------------------------------------
-- 4. Laboratórios: Laboratório 01 até Laboratório 08 (8 registros)
--    A expressão 20 + ((numero - 1) % 3) * 10 alterna capacidades:
--    20, 30 e 40 lugares.
-- ---------------------------------------------------------------------
INSERT INTO sala (nome, tipo, capacidade, localizacao)
SELECT
    'Laboratório ' || lpad(numero::text, 2, '0') AS nome,
    'LABORATORIO'                                AS tipo,
    20 + ((numero - 1) % 3) * 10                 AS capacidade,
    'Bloco B'                                    AS localizacao
FROM generate_series(1, 8) AS numero
ON CONFLICT (nome) DO NOTHING;

-- ---------------------------------------------------------------------
-- 5. Catálogo de recursos físicos (8 registros)
-- ---------------------------------------------------------------------
INSERT INTO recurso (nome)
VALUES
    ('Projetor'),
    ('Ar-condicionado'),
    ('Quadro branco'),
    ('Computador'),
    ('Bancada'),
    ('Microscópio'),
    ('Impressora 3D'),
    ('Lousa digital')
ON CONFLICT (nome) DO NOTHING;

-- ---------------------------------------------------------------------
-- 6. Vínculos sala_recurso (24×3 + 8×2 = 88 registros)
--    Os IDs são resolvidos por JOIN (sem valores fixos no código).
-- ---------------------------------------------------------------------

-- 6.1 Recursos básicos presentes em todas as 24 salas e laboratórios
INSERT INTO sala_recurso (sala_id, recurso_id, quantidade)
SELECT
    s.id AS sala_id,
    r.id AS recurso_id,
    1    AS quantidade
FROM sala AS s
JOIN recurso AS r
  ON r.nome IN ('Projetor', 'Ar-condicionado', 'Quadro branco')
ON CONFLICT (sala_id, recurso_id) DO NOTHING;

-- 6.2 Recursos extras exclusivos dos 8 laboratórios
INSERT INTO sala_recurso (sala_id, recurso_id, quantidade)
SELECT
    s.id AS sala_id,
    r.id AS recurso_id,
    1    AS quantidade
FROM sala AS s
JOIN recurso AS r
  ON r.nome IN ('Computador', 'Bancada')
WHERE s.tipo = 'LABORATORIO'
ON CONFLICT (sala_id, recurso_id) DO NOTHING;

COMMIT;

-- Atualiza estatísticas das tabelas recém-populada para o planejador.
ANALYZE usuario;
ANALYZE sala;
ANALYZE recurso;
ANALYZE sala_recurso;
