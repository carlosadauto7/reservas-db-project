#!/usr/bin/env bash
# =====================================================================
# sql/tests/concorrencia_limite.sh
#
# Demonstra, com DUAS sessões psql reais, que o trigger trg_reserva_limite
# impede a "corrida do limite": um usuário com 2 reservas ativas futuras
# tenta criar a 3ª e a 4ª ao mesmo tempo.
#
#   Sessão A: insere a 3ª reserva e segura a transação aberta por HOLD s.
#   Sessão B: 1 s depois tenta a 4ª. Com o lock (FOR NO KEY UPDATE na linha
#             do usuário) B ESPERA A terminar, enxerga a 3ª e é rejeitada
#             com RN001. Sem o lock, B passa e o usuário termina com 4.
#
# Uso (a partir da raiz do repositório):
#   bash sql/tests/concorrencia_limite.sh              # usuário temporário automático
#   bash sql/tests/concorrencia_limite.sh meu_usuario  # nome (sem @) do usuário temporário
#
# Variáveis opcionais:
#   DB_URL  conexão (padrão: banco reservas_test do docker-compose, porta 5440)
#   HOLD    segundos que a sessão A segura a transação (padrão: 3)
#
# Pré-requisitos: banco cujo nome termine em "_test", com 01_schema.sql,
# 03_exclude.sql e 04_triggers.sql já aplicados (por exemplo, depois de rodar
# sql/tests/04_triggers_test.sql). O script cria um usuário e uma sala
# temporários e os remove ao final (também em caso de erro).
#
# Saída: veredito PASS/FAIL.  Exit: 0 = PASS, 1 = FAIL, 2 = pré-requisito.
# =====================================================================
set -u

DB_URL="${DB_URL:-postgresql://reservas:reservas@localhost:5440/reservas_test}"
HOLD="${HOLD:-3}"
U="${1:-conc_$$}"
EMAIL="$U@ufpb.br"
SALA="S-$U"

P() { psql -X -q -v ON_ERROR_STOP=1 -v VERBOSITY=verbose "$DB_URL" "$@"; }

# ---------- trava: só roda em banco de teste -------------------------
DBNAME=$(psql -X -At "$DB_URL" -c "SELECT current_database()" 2>/dev/null)
case "$DBNAME" in
  *_test) ;;
  *) echo "TRAVA: banco '${DBNAME:-?}' não termina em _test (ou conexão falhou); abortado." >&2; exit 2 ;;
esac
TRG=$(P -At -c "SELECT count(*) FROM pg_trigger WHERE tgrelid = 'reserva'::regclass AND tgname = 'trg_reserva_limite' AND tgenabled = 'O'" 2>/dev/null)
if [ "${TRG:-0}" != "1" ]; then
  echo "Pré-requisito: aplique 01_schema.sql, 03_exclude.sql e 04_triggers.sql em $DBNAME." >&2
  exit 2
fi

# INSERT de uma reserva ativa daqui a $1 dias (2 h de duração)
ins() {
  echo "INSERT INTO reserva(sala_id,usuario_id,periodo,num_participantes)
        VALUES ((SELECT id FROM sala WHERE nome='$SALA'),
                (SELECT id FROM usuario WHERE email='$EMAIL'),
                tstzrange(date_trunc('hour',now()) + interval '$1 days',
                          date_trunc('hour',now()) + interval '$1 days 2 hours','[)'), 5)"
}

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

echo "Banco: $DBNAME | usuário temporário: $EMAIL | A segura a transação por ${HOLD}s"
P -c "$(ins 1); $(ins 2)"                    # o usuário já tem 2 reservas ativas futuras
echo "  estado inicial: 2 reservas ativas futuras"

# ---------- sessão A (em background): 3ª reserva + transação aberta ---
P -c "$(ins 3); SELECT pg_sleep($HOLD);" >/dev/null 2>&1 &
PID_A=$!
sleep 1

# ---------- sessão B: tenta a 4ª reserva enquanto A ainda não commitou
T0=$(date +%s%3N)
OUT_B=$(P -c "$(ins 4)" 2>&1); RC_B=$?
T1=$(date +%s%3N)
wait "$PID_A"
ESPERA_MS=$((T1 - T0))

TOTAL=$(P -At -c "SELECT count(*) FROM reserva r JOIN usuario u ON u.id = r.usuario_id
                  WHERE u.email = '$EMAIL' AND r.status = 'ATIVA' AND lower(r.periodo) > now()")

echo "  [B] esperou ${ESPERA_MS} ms; rc=$RC_B"
echo "$OUT_B" | head -2 | sed 's/^/  [B] /'
echo "  reservas ativas futuras ao final: $TOTAL (esperado: 3)"

if [ "$TOTAL" = "3" ] && [ "$RC_B" -ne 0 ] && echo "$OUT_B" | grep -q 'RN001'; then
  echo "PASS: a sessão B foi serializada e rejeitada com RN001."
  exit 0
else
  echo "FAIL: o limite de 3 foi furado ou a rejeição não veio do trigger."
  exit 1
fi
