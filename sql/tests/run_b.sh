#!/usr/bin/env bash
# =====================================================================
# sql/tests/run_b.sh — roda toda a suíte da Pessoa B em ordem.
#
# Uso (a partir da raiz do repositório):
#   bash sql/tests/run_b.sh
#
# Variável opcional:
#   DB_URL  conexão (padrão: reservas_test do docker-compose, porta 5440)
#
# Cada suíte recria o schema, então a ordem não interfere. O teste do
# instalador (00) roda por último porque deixa a base pronta para a demo.
# Exit: 0 se tudo passar; 1 se alguma suíte falhar; 2 se faltar pré-requisito.
# =====================================================================
set -u

DB_URL="${DB_URL:-postgresql://reservas:reservas@localhost:5440/reservas_test}"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
FAILED=""

if ! command -v psql >/dev/null 2>&1; then
  echo "Pré-requisito: psql não encontrado." >&2
  exit 2
fi

DBNAME=$(psql -X -At "$DB_URL" -c "SELECT current_database()" 2>/dev/null)
case "$DBNAME" in
  *_test) ;;
  *) echo "TRAVA: banco '${DBNAME:-?}' não termina em _test; abortado." >&2; exit 2 ;;
esac

run() {
  local nome="$1" cmd="$2"
  echo
  echo "==================================================================="
  echo "== $nome"
  echo "==================================================================="
  if eval "$cmd"; then
    echo "== $nome: PASS"
  else
    echo "== $nome: FAIL" >&2
    FAILED="$FAILED $nome"
  fi
}

run "02_seed_test"   "psql -X -q -v ON_ERROR_STOP=1 '$DB_URL' -f '$ROOT/sql/tests/02_seed_test.sql'"
run "06_views_test"  "psql -X -q -v ON_ERROR_STOP=1 '$DB_URL' -f '$ROOT/sql/tests/06_views_test.sql'"
run "07_carga_test"  "psql -X -q -v ON_ERROR_STOP=1 '$DB_URL' -f '$ROOT/sql/tests/07_carga_test.sql'"
run "08_ocupacao_test" "psql -X -q -v ON_ERROR_STOP=1 '$DB_URL' -f '$ROOT/sql/tests/08_ocupacao_test.sql'"
run "09_consultas_test" "psql -X -q -v ON_ERROR_STOP=1 '$DB_URL' -f '$ROOT/sql/tests/09_consultas_test.sql'"
run "10_indices_test" "psql -X -q -v ON_ERROR_STOP=1 '$DB_URL' -f '$ROOT/sql/tests/10_indices_test.sql'"
run "11_role_test"   "psql -X -q -v ON_ERROR_STOP=1 '$DB_URL' -f '$ROOT/sql/tests/11_role_test.sql'"
run "00_install_test" "DB_URL='$DB_URL' bash '$ROOT/sql/tests/00_install_test.sh'"

echo
echo "================ RESUMO DA SUÍTE B ================"
if [ -n "$FAILED" ]; then
  echo "FALHARAM:$FAILED"
  exit 1
fi
echo "TODAS AS SUÍTES DA PESSOA B PASSARAM"
