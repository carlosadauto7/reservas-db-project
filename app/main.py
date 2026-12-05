#!/usr/bin/env python3
"""Aplicação-casca CLI do Sistema de Reserva de Salas e Laboratórios (sem ORM).

Regra de ouro:
    Esta aplicação NÃO valida conflito de horário, limite de reservas nem
    capacidade da sala. Ela apenas lê dados do terminal, executa views e
    functions no PostgreSQL via psycopg 3 e traduz o SQLSTATE retornado.
"""

from collections.abc import Callable
from datetime import date, datetime, time
import os
import sys
from typing import TypeVar
from zoneinfo import ZoneInfo

import psycopg

# =====================================================================
# Configuração e mapeamento de erros (SQLSTATE -> mensagem amigável)
# =====================================================================

DB_URL = os.environ.get(
    "DATABASE_URL",
    "postgresql://app_reservas:app_reservas_dev@localhost:5440/reservas",
)
FUSO_LOCAL = ZoneInfo("America/Fortaleza")

MENSAGENS_SQLSTATE: dict[str, str] = {
    "RN001": "Limite de 3 reservas ativas futuras atingido.",
    "RN002": "Usuário inexistente.",
    "RN003": "Usuário inativo.",
    "RN004": "Sala inexistente.",
    "RN005": "Sala inativa.",
    "RN006": "Período inválido: o fim deve ser depois do início.",
    "RN007": "O início da reserva deve estar no futuro.",
    "RN008": "Número de participantes inválido.",
    "RN009": "Participantes acima da capacidade da sala.",
    "RN010": "A sala já está reservada nesse horário.",
    "RN011": "Reserva inexistente.",
    "RN012": "Sem permissão para cancelar esta reserva.",
    "RN013": "A reserva já está cancelada.",
    "RN014": "A reserva já foi iniciada e não pode ser cancelada.",
    "42501": "Sem permissão de acesso. Verifique a role app_reservas.",
}

# =====================================================================
# Consultas SQL (somente views, materialized view e functions do banco)
# =====================================================================

SQL_AGENDA_DIA = """
SELECT inicio, fim, usuario_nome, finalidade
FROM v_agenda_dia
WHERE sala_id = %s
  AND dia     = %s
  AND status  = 'ATIVA'
ORDER BY inicio
"""

SQL_CRIAR_RESERVA = "SELECT criar_reserva(%s, %s, %s, %s, %s, %s)"

SQL_CANCELAR_RESERVA = "SELECT cancelar_reserva(%s, %s)"

SQL_OCUPACAO_MENSAL = """
SELECT sala_nome, tipo, taxa_pct, total_reservas
FROM mv_ocupacao_mensal
WHERE mes = %s
ORDER BY taxa_pct DESC NULLS LAST, sala_nome
"""

MENU = """
1 - Agenda de uma sala em um dia
2 - Criar reserva
3 - Cancelar reserva
4 - Relatório de ocupação por sala/mês
0 - Sair
"""

T = TypeVar("T")


# =====================================================================
# Funções auxiliares de entrada e tratamento de erro
# =====================================================================


def ler_valor(prompt: str, conversor: Callable[[str], T]) -> T:
    """Lê um valor do terminal e aplica apenas conversão sintática de tipo."""
    while True:
        try:
            return conversor(input(prompt).strip())
        except ValueError:
            print("Valor inválido. Tente de novo.")


def ler_mes(prompt: str) -> date:
    """Lê um mês no formato AAAA-MM (normalizado para o dia 01) ou AAAA-MM-DD."""
    while True:
        texto = input(prompt).strip()
        if len(texto) == 7:  # AAAA-MM -> AAAA-MM-01
            texto += "-01"
        try:
            return date.fromisoformat(texto)
        except ValueError:
            print("Use AAAA-MM ou AAAA-MM-DD.")


def formatar_erro_banco(erro: psycopg.Error) -> str:
    """Traduz o SQLSTATE do PostgreSQL; se desconhecido, devolve a mensagem original."""
    return MENSAGENS_SQLSTATE.get(erro.sqlstate or "", str(erro))


# =====================================================================
# Operações da aplicação (4 funcionalidades obrigatórias)
# =====================================================================


def listar_agenda(conn: psycopg.Connection) -> None:
    """Opção 1: consulta a view v_agenda_dia para uma sala e um dia."""
    sala_id = ler_valor("ID da sala: ", int)
    dia = ler_valor("Dia (AAAA-MM-DD): ", date.fromisoformat)

    with conn.cursor() as cur:
        cur.execute(SQL_AGENDA_DIA, (sala_id, dia))
        reservas = cur.fetchall()

    if not reservas:
        print("Nenhuma reserva ativa nesse dia.")
        return

    print(f"\nAgenda da sala {sala_id} em {dia:%d/%m/%Y}:")
    for inicio, fim, usuario_nome, finalidade in reservas:
        inicio_local = inicio.astimezone(FUSO_LOCAL)
        fim_local = fim.astimezone(FUSO_LOCAL)
        detalhe = finalidade or ""
        print(f"  {inicio_local:%H:%M}–{fim_local:%H:%M}  {usuario_nome}  {detalhe}")


def criar_reserva(conn: psycopg.Connection) -> None:
    """Opção 2: chama a function criar_reserva(...) sem validar regras na app."""
    usuario_id = ler_valor("ID do usuário: ", int)
    sala_id = ler_valor("ID da sala: ", int)
    dia = ler_valor("Dia (AAAA-MM-DD): ", date.fromisoformat)
    hora_inicio = ler_valor("Início (HH:MM): ", time.fromisoformat)
    hora_fim = ler_valor("Fim (HH:MM): ", time.fromisoformat)
    participantes = ler_valor("Participantes: ", int)
    finalidade = input("Finalidade: ").strip() or None

    inicio = datetime.combine(dia, hora_inicio, tzinfo=FUSO_LOCAL)
    fim = datetime.combine(dia, hora_fim, tzinfo=FUSO_LOCAL)

    try:
        with conn.cursor() as cur:
            cur.execute(
                SQL_CRIAR_RESERVA,
                (usuario_id, sala_id, inicio, fim, participantes, finalidade),
            )
            reserva_id = cur.fetchone()[0]
        conn.commit()
        print(f"Reserva {reserva_id} criada.")
    except psycopg.Error as erro:
        conn.rollback()
        print("ERRO:", formatar_erro_banco(erro))


def cancelar_reserva(conn: psycopg.Connection) -> None:
    """Opção 3: chama a function cancelar_reserva(reserva_id, usuario_id)."""
    reserva_id = ler_valor("ID da reserva: ", int)
    usuario_id = ler_valor("ID do usuário que está cancelando: ", int)

    try:
        with conn.cursor() as cur:
            cur.execute(SQL_CANCELAR_RESERVA, (reserva_id, usuario_id))
        conn.commit()
        print("Reserva cancelada.")
    except psycopg.Error as erro:
        conn.rollback()
        print("ERRO:", formatar_erro_banco(erro))


def exibir_ocupacao(conn: psycopg.Connection) -> None:
    """Opção 4: consulta a materialized view mv_ocupacao_mensal para um mês."""
    mes = ler_mes("Mês (AAAA-MM): ")

    with conn.cursor() as cur:
        cur.execute(SQL_OCUPACAO_MENSAL, (mes,))
        linhas = cur.fetchall()

    if not linhas:
        print("Sem dados para esse mês.")
        return

    print(f"\nOcupação em {mes:%m/%Y}:")
    print(f"{'Sala':<20} {'Tipo':<13} {'Taxa':>7} {'Reservas':>9}")
    for sala_nome, tipo, taxa_pct, total_reservas in linhas:
        taxa_formatada = "   -  " if taxa_pct is None else f"{taxa_pct:6.2f}%"
        print(f"{sala_nome:<20} {tipo:<13} {taxa_formatada:>7} {total_reservas:>9}")


# =====================================================================
# Ponto de entrada
# =====================================================================


def main() -> None:
    """Abre conexão como app_reservas e executa o loop principal do menu."""
    acoes = {
        "1": listar_agenda,
        "2": criar_reserva,
        "3": cancelar_reserva,
        "4": exibir_ocupacao,
    }

    try:
        conn = psycopg.connect(DB_URL)
    except psycopg.Error as erro:
        sys.exit(f"Não foi possível conectar: {erro}")

    try:
        while True:
            print(MENU)
            opcao = input("Opção: ").strip()
            if opcao == "0":
                break
            acao = acoes.get(opcao)
            if acao is not None:
                acao(conn)
            else:
                print("Opção inválida.")
    finally:
        conn.close()


if __name__ == "__main__":
    main()
