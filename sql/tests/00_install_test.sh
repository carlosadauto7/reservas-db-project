#!/usr/bin/env bash
# =====================================================================
# sql/tests/00_install_test.sh — teste ponta a ponta do 00_install.sql
#
# Sobe o projeto do ZERO em um banco cujo nome termina em "_test", confere
# contagens, objetos e privilégios, roda as consultas analíticas e testa a
# aplicação conectando como a role app_reservas. No fim, reaplica o
# instalador para provar que ele é idempotente.
#
# Uso (a partir da raiz do repositório):
#   bash sql/tests/00_install_test.sh
#
# Variável opcional:
#   DB_URL  conexão (padrão: reservas_test do docker-compose, porta 5440)
#
# Saída: PASS/FAIL por verificação. Exit: 0 = PASS, 1 = FAIL,
#        2 = pré-requisito (banco real, conexão ou psql ausente).
# =====================================================================
set -u

DB_URL="${DB_URL:-postgresql://reservas:reservas@localhost:5440/reservas_test}"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
APP_URL="${APP_URL:-$(printf '%s' "$DB_URL" | sed -E 's#//[^/@]+@#//app_reservas:app_reservas_dev@#')}"

PASS=0
FAIL=0

ok()   { PASS=$((PASS + 1)); printf 'PASS  %s\n' "$1"; }
bad()  { FAIL=$((FAIL + 1)); printf 'FAIL  %s (obtido: %s, esperado: %s)\n' "$1" "$2" "$3"; }

# psql do dono do banco (roda DDL/consultas)
P() { psql -X -q -v ON_ERROR_STOP=1 "$DB_URL" "$@"; }

# ---------------------------------------------------------------------
# Trava: só roda em banco de teste
# ---------------------------------------------------------------------
if ! command -v psql >/dev/null 2>&1; then
  echo "Pré-requisito: psql não encontrado." >&2
  exit 2
fi

DBNAME=$(psql -X -At "$DB_URL" -c "SELECT current_database()" 2>/dev/null)
case "$DBNAME" in
  *_test) ;;
  *) echo "TRAVA: banco '${DBNAME:-?}' não termina em _test (ou conexão falhou); abortado." >&2; exit 2 ;;
esac

# check <descrição> <SQL> <valor esperado>
check() {
  local desc="$1" sql="$2" exp="$3" got
  got=$(P -At -c "$sql" 2>/dev/null)
  if [ "$got" = "$exp" ]; then ok "$desc"; else bad "$desc" "${got:-<vazio>}" "$exp"; fi
}

# check_falha <descrição> <SQL> <SQLSTATE esperado> [URL]
# Passa se o SQL falhar com o SQLSTATE esperado.
check_falha() {
  local desc="$1" sql="$2" exp="$3" url="${4:-$DB_URL}" out
  out=$(psql -X -q -v ON_ERROR_STOP=1 -v VERBOSITY=verbose "$url" -c "$sql" 2>&1)
  if [ $? -eq 0 ]; then
    bad "$desc" "executou sem erro" "erro $exp"
  elif printf '%s' "$out" | grep -q "$exp"; then
    ok "$desc"
  else
    bad "$desc" "$(printf '%s' "$out" | head -1)" "erro $exp"
  fi
}

# =====================================================================
# 1) Instalação do zero
# =====================================================================
echo "== Instalando em $DBNAME =="
if ! P -f "$ROOT/sql/00_install.sql" >/tmp/install_b_$$.log 2>&1; then
  echo "FALHA: 00_install.sql abortou. Últimas linhas:" >&2
  tail -20 /tmp/install_b_$$.log >&2
  rm -f /tmp/install_b_$$.log
  exit 1
fi
rm -f /tmp/install_b_$$.log
ok "00_install.sql executou do zero"

# =====================================================================
# 2) Contagens e dados
# =====================================================================
check "57 usuários"            "SELECT count(*) FROM usuario" 57
check "24 salas"               "SELECT count(*) FROM sala" 24
check "8 recursos"             "SELECT count(*) FROM recurso" 8
check "88 vínculos sala_recurso" "SELECT count(*) FROM sala_recurso" 88
check "10.000 reservas"        "SELECT count(*) FROM reserva" 10000
check "10.000 logs de auditoria" "SELECT count(*) FROM log_reserva" 10000
check "0 sobreposições"        "SELECT count(*) FROM reserva a JOIN reserva b ON a.sala_id=b.sala_id AND a.id<b.id AND a.periodo && b.periodo WHERE a.status='ATIVA' AND b.status='ATIVA'" 0
check "trigger de limite habilitado" "SELECT tgenabled FROM pg_trigger WHERE tgrelid='reserva'::regclass AND tgname='trg_reserva_limite'" O
check "demo@ufpb.br sem reservas" "SELECT count(*) FROM reserva r JOIN usuario u ON u.id=r.usuario_id WHERE u.email='demo@ufpb.br'" 0

# =====================================================================
# 3) Objetos de banco
# =====================================================================
check "2 views"                "SELECT count(*) FROM pg_class WHERE relname IN ('v_agenda_dia','v_reservas_usuario') AND relkind='v'" 2
check "materialized view de ocupação" "SELECT count(*) FROM pg_class WHERE relname='mv_ocupacao_mensal' AND relkind='m'" 1
check "índice único da matview" "SELECT count(*) FROM pg_indexes WHERE indexname='mv_ocupacao_mensal_sala_mes_uidx'" 1
check "índice de reservas por usuário" "SELECT count(*) FROM pg_indexes WHERE indexname='idx_reserva_usuario_ativo_futuro'" 1
check "índice de auditoria"    "SELECT count(*) FROM pg_indexes WHERE indexname='idx_log_reserva_reserva_data'" 1
check "função taxa_ocupacao é SECURITY DEFINER" "SELECT prosecdef FROM pg_proc WHERE oid=to_regprocedure('taxa_ocupacao(bigint,date)')" t
check "matview cobre uma linha por sala/mês" "SELECT count(*) = 24 * (SELECT count(*) FROM (SELECT DISTINCT date_trunc('month',(lower(periodo) AT TIME ZONE 'America/Fortaleza')::timestamp)::date FROM reserva UNION SELECT date_trunc('month',current_date::timestamp)::date) m) FROM mv_ocupacao_mensal" t

# =====================================================================
# 4) Privilégios da role app_reservas
# =====================================================================
check "app_reservas pode logar" "SELECT rolcanlogin FROM pg_roles WHERE rolname='app_reservas'" t
check "app_reservas lê a agenda" "SELECT has_table_privilege('app_reservas','v_agenda_dia','SELECT')" t
check "app_reservas lê a matview" "SELECT has_table_privilege('app_reservas','mv_ocupacao_mensal','SELECT')" t
check "app_reservas NÃO lê reserva" "SELECT has_table_privilege('app_reservas','reserva','SELECT')" f
check "app_reservas executa criar_reserva" "SELECT has_function_privilege('app_reservas','criar_reserva(bigint,bigint,timestamptz,timestamptz,integer,text)','EXECUTE')" t
check "PUBLIC NÃO executa criar_reserva" "SELECT has_function_privilege('public','criar_reserva(bigint,bigint,timestamptz,timestamptz,integer,text)','EXECUTE')" f

# =====================================================================
# 5) Consultas analíticas executam
# =====================================================================
if P -f "$ROOT/sql/09_consultas.sql" >/tmp/consultas_b_$$.log 2>&1; then
  ok "09_consultas.sql executou sem erro"
else
  bad "09_consultas.sql executou sem erro" "$(tail -1 /tmp/consultas_b_$$.log)" "sucesso"
fi
rm -f /tmp/consultas_b_$$.log

# =====================================================================
# 6) Aplicação conectando como app_reservas
# =====================================================================
APP_OK=$(psql -X -At "$APP_URL" -c "SELECT count(*) > 0 FROM v_agenda_dia" 2>/dev/null)
if [ "$APP_OK" = "t" ]; then ok "app_reservas lê v_agenda_dia pela conexão da aplicação";
else bad "app_reservas lê v_agenda_dia pela conexão da aplicação" "${APP_OK:-sem conexão}" "t"; fi

APP_TAXA=$(psql -X -At "$APP_URL" -c "SELECT taxa_ocupacao(1, date_trunc('month', current_date)::date) IS NOT NULL" 2>/dev/null)
if [ "$APP_TAXA" = "t" ]; then ok "app_reservas executa taxa_ocupacao";
else bad "app_reservas executa taxa_ocupacao" "${APP_TAXA:-erro}" "t"; fi

check_falha "app_reservas NÃO lê reserva direto" "SELECT count(*) FROM reserva" "42501" "$APP_URL"

# =====================================================================
# 7) Idempotência: reaplicar o instalador
# =====================================================================
echo "== Reaplicando 00_install.sql =="
if P -f "$ROOT/sql/00_install.sql" >/tmp/install2_b_$$.log 2>&1; then
  ok "00_install.sql é reaplicável"
else
  bad "00_install.sql é reaplicável" "$(tail -1 /tmp/install2_b_$$.log)" "sucesso"
fi
rm -f /tmp/install2_b_$$.log

check "reaplicar mantém 10.000 reservas" "SELECT count(*) FROM reserva" 10000
check "reaplicar mantém 10.000 logs"     "SELECT count(*) FROM log_reserva" 10000
check "reaplicar mantém a role e os grants" "SELECT has_table_privilege('app_reservas','v_agenda_dia','SELECT')" t
check "reaplicar mantém a matview consistente" "SELECT count(*) = 24 * (SELECT count(*) FROM (SELECT DISTINCT date_trunc('month',(lower(periodo) AT TIME ZONE 'America/Fortaleza')::timestamp)::date FROM reserva UNION SELECT date_trunc('month',current_date::timestamp)::date) m) FROM mv_ocupacao_mensal" t

# =====================================================================
# Resumo
# =====================================================================
echo
echo "================ RESUMO ================"
echo "PASS: $PASS   FAIL: $FAIL"
if [ "$FAIL" -gt 0 ]; then
  echo "VEREDITO: FAIL"
  exit 1
fi
echo "VEREDITO: PASS"
exit 0
