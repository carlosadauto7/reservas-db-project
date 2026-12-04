#!/usr/bin/env bash
# =====================================================================
# sql/tests/concorrencia_conflito.sh
#
# Versão automática dos cenários (a) e (b) de docs/demo_concorrencia.md,
# com DUAS sessões psql reais chamando criar_reserva para a MESMA sala e o
# MESMO horário, em usuários diferentes.
#
#   (a) A abre BEGIN e cria a reserva (sem confirmar); B tenta o mesmo
#       horário e ESPERA; A dá COMMIT; B recebe RN010 (sala já reservada).
#   (b) igual, mas A dá ROLLBACK; B passa e a reserva de B é criada.
#
# Quem garante isso é o EXCLUDE reserva_sem_sobreposicao_ex: sem ele, B passa
# na hora (sem esperar) e a sala fica reservada duas vezes.
#
# Uso (a partir da raiz do repositório):
#   bash sql/tests/concorrencia_conflito.sh              # nomes temporários automáticos
#   bash sql/tests/concorrencia_conflito.sh meu_prefixo  # prefixo (sem @) dos dados temporários
#
# Variáveis opcionais:
#   DB_URL  conexão (padrão: banco reservas_test do docker-compose, porta 5440)
#   HOLD    segundos que a sessão A segura a transação (padrão: 3; use >= 2)
#
# Pré-requisitos: banco cujo nome termine em "_test", com 01_schema.sql,
# 03_exclude.sql, 04_triggers.sql e 05_functions.sql já aplicados (por exemplo,
# depois de rodar sql/tests/05_functions_test.sql). O script cria dois usuários
# e uma sala temporários e remove tudo ao final (também em caso de erro).
# Se o EXCLUDE estiver ausente, o script NÃO recusa: ele FALHA, que é a
# demonstração de que a restrição é necessária.
#
# Saída: veredito PASS/FAIL por cenário e geral.
# Exit: 0 = PASS, 1 = FAIL, 2 = pré-requisito/trava.
# =====================================================================
set -u

DB_URL="${DB_URL:-postgresql://reservas:reservas@localhost:5440/reservas_test}"
HOLD="${HOLD:-3}"
SUF="${1:-conf_$$}"
EMAIL_A="${SUF}_a@ufpb.br"
EMAIL_B="${SUF}_b@ufpb.br"
SALA="S-$SUF"
MIN_ESPERA_MS=$(( (HOLD - 1) * 500 ))     # B começa 1 s depois de A e deve esperar ~ (HOLD-1) s

P() { psql -X -q -v ON_ERROR_STOP=1 -v VERBOSITY=verbose "$DB_URL" "$@"; }

# ---------- trava: só roda em banco de teste -------------------------
DBNAME=$(psql -X -At "$DB_URL" -c "SELECT current_database()" 2>/dev/null)
case "$DBNAME" in
  *_test) ;;
  *) echo "TRAVA: banco '${DBNAME:-?}' não termina em _test (ou conexão falhou); abortado." >&2; exit 2 ;;
esac
FUNC=$(P -At -c "SELECT count(*) FROM pg_proc WHERE proname = 'criar_reserva'" 2>/dev/null)
if [ "${FUNC:-0}" != "1" ]; then
  echo "Pré-requisito: aplique 01_schema.sql, 03_exclude.sql, 04_triggers.sql e 05_functions.sql em $DBNAME." >&2
  exit 2
fi

cleanup() {
  P -c "DELETE FROM log_reserva WHERE reserva_id IN
          (SELECT r.id FROM reserva r JOIN sala s ON s.id = r.sala_id WHERE s.nome = '$SALA');
        DELETE FROM reserva WHERE sala_id = (SELECT id FROM sala WHERE nome = '$SALA');
        DELETE FROM sala    WHERE nome  = '$SALA';
        DELETE FROM usuario WHERE email IN ('$EMAIL_A', '$EMAIL_B');" >/dev/null 2>&1
}

P -c "INSERT INTO usuario(nome,email,perfil) VALUES ('$SUF A','$EMAIL_A','PROFESSOR'),('$SUF B','$EMAIL_B','PROFESSOR');
      INSERT INTO sala(nome,tipo,capacidade) VALUES ('$SALA','LABORATORIO',30);" || exit 2
trap cleanup EXIT

UA=$(P -At -c "SELECT id FROM usuario WHERE email = '$EMAIL_A'")
UB=$(P -At -c "SELECT id FROM usuario WHERE email = '$EMAIL_B'")
SID=$(P -At -c "SELECT id FROM sala WHERE nome = '$SALA'")
EXCLUDE_OK=$(P -At -c "SELECT count(*) FROM pg_constraint WHERE conname = 'reserva_sem_sobreposicao_ex'")

echo "Banco: $DBNAME | sala temporária: $SALA | EXCLUDE presente: $([ "$EXCLUDE_OK" = 1 ] && echo sim || echo NÃO) | A segura a transação por ${HOLD}s"

FALHAS=0

# cenario <nome> <dias à frente> <COMMIT|ROLLBACK>
cenario() {
  local nome=$1 dias=$2 fim_a=$3
  local ini fim
  ini=$(P -At -c "SELECT date_trunc('hour', now()) + interval '$dias days'")
  fim=$(P -At -c "SELECT date_trunc('hour', now()) + interval '$dias days 2 hours'")
  chama() { echo "SELECT criar_reserva($1, $SID, '$ini', '$fim', 5, '$2')"; }

  echo
  echo "== Cenário $nome: A dá $fim_a  (horário $ini .. $fim)"

  # sessão A (background): cria, segura a transação aberta e então COMMIT/ROLLBACK
  P -c "BEGIN; $(chama "$UA" 'A'); SELECT pg_sleep($HOLD); $fim_a;" >/dev/null 2>&1 &
  local pid_a=$!
  sleep 1

  # sessão B: mesma sala e horário enquanto A ainda não confirmou
  local t0 t1 out rc
  t0=$(date +%s%3N)
  out=$(P -c "$(chama "$UB" 'B')" 2>&1); rc=$?
  t1=$(date +%s%3N)
  wait "$pid_a"
  local espera=$((t1 - t0))

  local donos
  donos=$(P -At -c "SELECT coalesce(string_agg(u.email, ',' ORDER BY u.email), '-')
                    FROM reserva r JOIN usuario u ON u.id = r.usuario_id
                    WHERE r.sala_id = $SID AND r.status = 'ATIVA' AND lower(r.periodo) = '$ini'::timestamptz")

  echo "  [B] esperou ${espera} ms (mínimo esperado: ${MIN_ESPERA_MS} ms); rc=$rc"
  echo "$out" | head -1 | sed 's/^/  [B] /'
  echo "  reservas ATIVAS neste horário: $donos"

  local ok=1
  [ "$espera" -ge "$MIN_ESPERA_MS" ] || { echo "  x B NÃO esperou pela transação pendente de A"; ok=0; }
  if [ "$fim_a" = "COMMIT" ]; then
    { [ "$rc" -ne 0 ] && echo "$out" | grep -q 'RN010'; } || { echo "  x B deveria receber RN010"; ok=0; }
    [ "$donos" = "$EMAIL_A" ] || { echo "  x deveria restar só a reserva de A"; ok=0; }
  else
    [ "$rc" -eq 0 ] || { echo "  x B deveria conseguir criar a reserva"; ok=0; }
    [ "$donos" = "$EMAIL_B" ] || { echo "  x deveria restar só a reserva de B"; ok=0; }
  fi

  if [ "$ok" = 1 ]; then echo "  PASS ($nome)"; else echo "  FAIL ($nome)"; FALHAS=$((FALHAS + 1)); fi
}

cenario "(a) A COMMIT   -> B recebe RN010" 41 COMMIT
cenario "(b) A ROLLBACK -> B cria a reserva" 42 ROLLBACK

echo
if [ "$FALHAS" -eq 0 ]; then
  echo "PASS: B esperou a transação de A e o resultado dependeu do COMMIT/ROLLBACK de A."
  exit 0
else
  echo "FAIL: $FALHAS cenário(s) falharam (sem o EXCLUDE a sala é reservada duas vezes)."
  exit 1
fi
