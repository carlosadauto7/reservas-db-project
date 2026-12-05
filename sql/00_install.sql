-- =====================================================================
-- 00_install.sql — Instalação completa do banco a partir do zero
--
-- Responsável: Pessoa B
-- Uso:
--   psql "$DB_URL" -v ON_ERROR_STOP=1 -f sql/00_install.sql
--
-- ATENÇÃO:
--   * Este script é destrutivo na etapa 1 (01_schema.sql faz DROP CASCADE).
--   * NÃO execute com `psql -1` (transação única): o script 07_carga.sql
--     abre transação própria (BEGIN/COMMIT) para desligar e religar o
--     trigger trg_reserva_limite com segurança transacional.
-- =====================================================================

-- Interrompe imediatamente a instalação se qualquer comando falhar.
\set ON_ERROR_STOP on

-- ---------------------------------------------------------------------
-- 1. Estrutura base e integridade (Pessoa A)
--    Tabelas/DOMAIN -> EXCLUDE anti-sobreposição -> triggers de limite/log
-- ---------------------------------------------------------------------
\ir 01_schema.sql
\ir 03_exclude.sql
\ir 04_triggers.sql

-- ---------------------------------------------------------------------
-- 2. Dados-base e interface de escrita/leitura
--    Seed (57 usuários, 24 salas, 8 recursos) -> functions -> views
-- ---------------------------------------------------------------------
\ir 02_seed_base.sql
\ir 05_functions.sql
\ir 06_views.sql

-- ---------------------------------------------------------------------
-- 3. Carga de volume e relatórios de ocupação
--    10.000 reservas sintéticas -> função taxa_ocupacao + materialized view
-- ---------------------------------------------------------------------
\ir 07_carga.sql
\ir 08_ocupacao.sql

-- ---------------------------------------------------------------------
-- 4. Desempenho e controle de acesso mínimo
--    Índices justificados por EXPLAIN -> role app_reservas
-- ---------------------------------------------------------------------
\ir 10_indices.sql
\ir 11_role.sql

-- ---------------------------------------------------------------------
-- 5. Atualização explícita da visão materializada (cobre reexecuções)
-- ---------------------------------------------------------------------
REFRESH MATERIALIZED VIEW mv_ocupacao_mensal;
