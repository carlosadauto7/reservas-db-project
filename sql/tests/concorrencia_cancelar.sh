#!/usr/bin/env bash
# =====================================================================
# sql/tests/concorrencia_cancelar.sh
#
# Demonstra, com DUAS sessões psql reais, que cancelar_reserva usa
# SELECT ... FOR UPDATE para serializar cancelamentos simultâneos da
# MESMA reserva.
#
#   Sessão A: cancela a reserva e segura a transação aberta por HOLD s.
#   Sessão B: 1 s depois tenta cancelar a mesma reserva. Com o lock, B
#             ESPERA A terminar, relê a reserva já CANCELADA e é rejeitada
#             com RN013. Sem o lock, B passa pelas validações lendo ATIVA
#             (A ainda não commitou), espera só no UPDATE e termina com
#             SUCESSO: um segundo cancelamento silencioso da mesma reserva.
#
# Uso (a partir da raiz do repositório):
#   bash sql/tests/concorrencia_cancelar.sh              # usuário temporário automático
#   bash sql/tests/concorrencia_cancelar.sh meu_usuario  # nome (sem @) do usuário temporário
#
# Variáveis opcionais:
#   DB_URL  conexão (padrão: banco reservas_test do docker-compose, porta 5440)
#   HOLD    segundos que a sessão A segura a transação (padrão: 3)
#
# Pré-requisitos: banco cujo nome termine em "_test", com 01_schema.sql,
# 03_exclude.sql, 04_triggers.sql e 05_functions.sql já aplicados (por exemplo,
# depois de rodar sql/tests/05_functions_test.sql). O script cria um usuário,
# uma sala e uma reserva temporários e os remove ao final (também em caso de erro).
#
# Saída: veredito PASS/FAIL.  Exit: 0 = PASS, 1 = FAIL, 2 = pré-requisito.
# =====================================================================
set -u

DB_URL="${DB_URL:-postgresql://reservas:reservas@localhost:5440/reservas_test}"
HOLD="${HOLD:-3}"
U="${1:-canc_$$}"
EMAIL="$U@ufpb.br"
SALA="S-$U"

P() { psql -X -q -v ON_ERROR_STOP=1 -v VERBOSITY=verbose "$DB_URL" "$@"; }

# ---------- trava: só roda em banco de teste -------------------------
DBNAME=$(psql -X -At "$DB_URL" -c "SELECT current_database()" 2>/dev/null)
case "$DBNAME" in
  *_test) ;;
  *) echo "TRAVA: banco '${DBNAME:-?}' não termina em _test (ou conexão falhou); abortado." >&2; exit 2 ;;
esac
FUNC=$(P -At -c "SELECT count(*) FROM pg_proc WHERE proname IN ('criar_reserva','cancelar_reserva')" 2>/dev/null)
TRG=$(P -At -c "SELECT count(*) FROM pg_trigger WHERE tgrelid = 'reserva'::regclass AND tgname = 'trg_reserva_auditoria' AND tgenabled = 'O'" 2>/dev/null)
if [ "${FUNC:-0}" != "2" ] || [ "${TRG:-0}" != "1" ]; then
  echo "Pré-requisito: aplique 01_schema.sql, 03_exclude.sql, 04_triggers.sql e 05_functions.sql em $DBNAME." >&2
  exit 2
fi

cleanup() {
  P -c "DELETE FROM log_reserva WHERE reserva_id IN
          (SELECT r.id FROM reserva r JOIN usuario u ON u.id = r.usuario_id WHERE u.email = '$EMAIL');
        DELETE FROM reserva WHERE usuario_id = (SELECT id FROM usuario WHERE email = '$EMAIL');
        DELETE FROM sala    WHERE nome  = '$SALA';
        DELETE FROM usuario WHERE email = '$EMAIL';" >/dev/null 2>&1
}

P -c "INSERT INTO usuario(nome,email,perfil) VALUES ('$U','$EMAIL','ALUNO');
      INSERT INTO sala(nome,tipo,capacidade)  VALUES ('$SALA','SALA',30);" || exit 2
trap cleanup EXIT

UID_=$(P -At -c "SELECT id FROM usuario WHERE email = '$EMAIL'")
RID=$(P -At -c "SELECT criar_reserva($UID_, (SELECT id FROM sala WHERE nome = '$SALA'),
                                     now() + interval '40 days', now() + interval '40 days 2 hours', 5, 'concorrencia')") \
  || { echo "Falha ao criar a reserva de teste." >&2; exit 2; }

echo "Banco: $DBNAME | usuário temporário: $EMAIL | reserva $RID (ATIVA) | A segura a transação por ${HOLD}s"

# ---------- sessão A (em background): cancela e segura a transação ----
P -c "SELECT cancelar_reserva($RID, $UID_); SELECT pg_sleep($HOLD);" >/dev/null 2>&1 &
PID_A=$!
sleep 1

# ---------- sessão B: tenta cancelar a MESMA reserva enquanto A não commitou
T0=$(date +%s%3N)
OUT_B=$(P -c "SELECT cancelar_reserva($RID, $UID_)" 2>&1); RC_B=$?
T1=$(date +%s%3N)
wait "$PID_A"
ESPERA_MS=$((T1 - T0))

STATUS=$(P -At -c "SELECT status FROM reserva WHERE id = $RID")
LOGS=$(P -At -c "SELECT string_agg(operacao, ', ' ORDER BY id) FROM log_reserva WHERE reserva_id = $RID")

echo "  [B] esperou ${ESPERA_MS} ms; rc=$RC_B"
echo "$OUT_B" | head -1 | sed 's/^/  [B] /'
echo "  status final: $STATUS | log: $LOGS"

if [ "$STATUS" = "CANCELADA" ] && [ "$RC_B" -ne 0 ] && echo "$OUT_B" | grep -q 'RN013'; then
  echo "PASS: a sessão B foi serializada e rejeitada com RN013 (já cancelada)."
  exit 0
else
  echo "FAIL: o segundo cancelamento não foi rejeitado com RN013 (corrida não tratada)."
  exit 1
fi
