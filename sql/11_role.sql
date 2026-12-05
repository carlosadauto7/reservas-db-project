-- =====================================================================
-- 11_role.sql — Role da aplicação com privilégio mínimo (Pessoa B)
--
-- Pré-requisitos: 05_functions.sql, 06_views.sql e 08_ocupacao.sql.
--
-- Política de acesso da role app_reservas:
--   * PODE executar : criar_reserva, cancelar_reserva e taxa_ocupacao;
--   * PODE ler      : v_agenda_dia, v_reservas_usuario e mv_ocupacao_mensal;
--   * NÃO PODE      : ler, inserir, alterar ou apagar tabelas diretamente,
--                     nem criar objetos no schema public (erro 42501).
--
-- Segurança:
--   A senha abaixo é apenas para desenvolvimento local. Em produção,
--   injete credenciais por variável de ambiente ou gerenciador de segredos.
-- =====================================================================

\set ON_ERROR_STOP on

-- ---------------------------------------------------------------------
-- 1. Criação ou atualização idempotente da role de login
-- ---------------------------------------------------------------------
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'app_reservas') THEN
        CREATE ROLE app_reservas LOGIN PASSWORD 'app_reservas_dev';
    ELSE
        ALTER ROLE app_reservas LOGIN PASSWORD 'app_reservas_dev';
    END IF;
END $$;

-- ---------------------------------------------------------------------
-- 2. Permissão de conexão no banco atual (funciona em reservas e reservas_test)
-- ---------------------------------------------------------------------
DO $$
BEGIN
    EXECUTE format(
        'GRANT CONNECT ON DATABASE %I TO app_reservas',
        current_database()
    );
END $$;

-- ---------------------------------------------------------------------
-- 3. Permissão mínima no schema public e no domínio customizado
-- ---------------------------------------------------------------------
GRANT  USAGE  ON SCHEMA public TO   app_reservas;
REVOKE CREATE ON SCHEMA public FROM app_reservas;

-- Necessário porque as views expõem a coluna status (DOMAIN status_reserva).
GRANT USAGE ON DOMAIN status_reserva TO app_reservas;

-- ---------------------------------------------------------------------
-- 4. Revogação preventiva de qualquer acesso direto a tabelas/sequências
-- ---------------------------------------------------------------------
REVOKE ALL ON ALL TABLES    IN SCHEMA public FROM app_reservas;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM app_reservas;

-- ---------------------------------------------------------------------
-- 5. Leitura autorizada apenas nas views e na materialized view
-- ---------------------------------------------------------------------
GRANT SELECT ON
    v_agenda_dia,
    v_reservas_usuario,
    mv_ocupacao_mensal
TO app_reservas;

-- ---------------------------------------------------------------------
-- 6. Execução autorizada apenas nas functions da API do banco
-- ---------------------------------------------------------------------
GRANT EXECUTE ON FUNCTION criar_reserva(bigint, bigint, timestamptz, timestamptz, integer, text)
    TO app_reservas;
GRANT EXECUTE ON FUNCTION cancelar_reserva(bigint, bigint)
    TO app_reservas;
GRANT EXECUTE ON FUNCTION taxa_ocupacao(bigint, date)
    TO app_reservas;

-- ---------------------------------------------------------------------
-- 7. Fixação do search_path da role (pg_temp por último contra sombreamento)
-- ---------------------------------------------------------------------
ALTER ROLE app_reservas SET search_path = public, pg_temp;
