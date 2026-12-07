#!/usr/bin/env python3
"""Servidor HTTP simples para o Sistema de Reserva de Salas e Laboratórios.

Uso:
    .venv/bin/python app/server.py
    # abra http://127.0.0.1:8000
"""

from datetime import date, datetime
from decimal import Decimal
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
from urllib.parse import parse_qs, urlparse
from zoneinfo import ZoneInfo

import psycopg
from psycopg.rows import dict_row

DB_URL = os.getenv(
    "DATABASE_URL",
    "postgresql://app_reservas:app_reservas_dev@localhost:5440/reservas",
)
HOST = os.getenv("API_HOST", "127.0.0.1")
PORT = int(os.getenv("API_PORT", "8000"))
TZ = ZoneInfo(os.getenv("APP_TIMEZONE", "America/Fortaleza"))
INDEX_HTML = Path(__file__).with_name("index.html")


def json_default(v):
    if isinstance(v, datetime):
        return (v if v.tzinfo else v.replace(tzinfo=TZ)).astimezone(TZ).isoformat()
    if isinstance(v, date):
        return v.isoformat()
    if isinstance(v, Decimal):
        return float(v)
    raise TypeError(type(v))


def parse_dt(s: str) -> datetime:
    dt = datetime.fromisoformat(s.replace("Z", "+00:00"))
    return dt if dt.tzinfo else dt.replace(tzinfo=TZ)


def query(sql: str, params=()):
    with psycopg.connect(DB_URL, row_factory=dict_row) as conn:
        return conn.execute(sql, params).fetchall()


class Handler(BaseHTTPRequestHandler):
    def _send(self, status: int, body: bytes, ctype: str):
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _json(self, status: int, data: dict):
        body = json.dumps(data, ensure_ascii=False, default=json_default).encode()
        self._send(status, body, "application/json; charset=utf-8")

    def _body(self) -> dict:
        n = int(self.headers.get("Content-Length", "0"))
        return json.loads(self.rfile.read(n)) if n else {}

    def _handle(self, fn):
        try:
            fn()
        except psycopg.Error as e:
            diag = getattr(e, "diag", None)
            msg = (diag.message_primary if diag and diag.message_primary else str(e)).strip()
            hint = diag.message_hint if diag else None
            status = 503 if isinstance(e, psycopg.OperationalError) else 400
            self._json(status, {"error": msg, "code": e.sqlstate, "hint": hint})
        except (ValueError, KeyError, json.JSONDecodeError) as e:
            self._json(400, {"error": f"Entrada inválida: {e}"})

    def do_GET(self):
        self._handle(self._get)

    def do_POST(self):
        self._handle(self._post)

    def _get(self):
        u = urlparse(self.path)
        q = {k: v[0] for k, v in parse_qs(u.query).items()}

        if u.path in ("/", "/index.html"):
            self._send(200, INDEX_HTML.read_bytes(), "text/html; charset=utf-8")
        elif u.path == "/api/init":
            info = query("SELECT current_database() AS db, current_user AS usuario")[0]
            salas = query(
                "SELECT DISTINCT sala_id, sala_nome, tipo FROM mv_ocupacao_mensal ORDER BY sala_nome"
            )
            usuarios = query(
                "SELECT DISTINCT usuario_id, usuario_nome, perfil FROM v_reservas_usuario ORDER BY usuario_id"
            )
            self._json(200, {**info, "salas": salas, "usuarios": usuarios})
        elif u.path == "/api/agenda":
            rows = query(
                """SELECT reserva_id, inicio, fim, usuario_nome, num_participantes, finalidade
                   FROM v_agenda_dia
                   WHERE sala_id = %s AND dia = %s AND status = 'ATIVA'
                   ORDER BY inicio""",
                (int(q["sala_id"]), date.fromisoformat(q["dia"])),
            )
            self._json(200, {"reservas": rows})
        elif u.path == "/api/reservas":
            status = q.get("status", "").upper()
            sql = """SELECT reserva_id, sala_nome, usuario_id, usuario_nome, inicio, fim, status
                     FROM v_reservas_usuario WHERE reserva_id IS NOT NULL"""
            params = []
            if status in ("ATIVA", "CANCELADA"):
                sql += " AND status = %s"
                params.append(status)
            sql += " ORDER BY inicio DESC LIMIT 50"
            self._json(200, {"reservas": query(sql, params)})
        elif u.path == "/api/ocupacao":
            mes = q["mes"]
            mes_date = date.fromisoformat(mes + "-01" if len(mes) == 7 else mes)
            rows = query(
                """SELECT sala_nome, tipo, taxa_pct, total_reservas
                   FROM mv_ocupacao_mensal
                   WHERE mes = %s
                   ORDER BY taxa_pct DESC NULLS LAST, sala_nome""",
                (mes_date,),
            )
            self._json(200, {"salas": rows})
        else:
            self._json(404, {"error": "Rota não encontrada."})

    def _post(self):
        path = urlparse(self.path).path
        data = self._body()

        if path == "/api/reservas":
            row = query(
                "SELECT criar_reserva(%s, %s, %s, %s, %s, %s) AS id",
                (
                    int(data["usuario_id"]),
                    int(data["sala_id"]),
                    parse_dt(data["inicio"]),
                    parse_dt(data["fim"]),
                    int(data["participantes"]),
                    (data.get("finalidade") or "").strip() or None,
                ),
            )[0]
            self._json(201, {"reserva_id": row["id"]})
        elif path == "/api/cancelar":
            query(
                "SELECT cancelar_reserva(%s, %s)",
                (int(data["reserva_id"]), int(data["usuario_id"])),
            )
            self._json(200, {"ok": True})
        else:
            self._json(404, {"error": "Rota não encontrada."})


if __name__ == "__main__":
    print(f"Servidor em http://{HOST}:{PORT} (Ctrl+C para sair)")
    try:
        ThreadingHTTPServer((HOST, PORT), Handler).serve_forever()
    except KeyboardInterrupt:
        pass
