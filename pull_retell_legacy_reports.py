#!/usr/bin/env python3
"""Pull Retell / legacy voice usage reports from prod read replica (dbproxy port 54321).

Requires cloud-sql-proxy on localhost:54321 — start with ~/.scripts/dbproxy.sh (prod RO).
Requires: pip install 'psycopg[binary]'

CSV output goes to ~/Downloads by default; override with --output-dir / -o.
"""

from __future__ import annotations

import argparse
import csv
import os
import socket
import sys
from datetime import date, datetime, timezone
from pathlib import Path
from typing import Any

import psycopg

PROXY_HOST = "127.0.0.1"
PROXY_PORT = 54321
DATABASE = "channel-manager"

TILT_MCP_ENV = Path.home() / "dev" / "tilt" / "mcp" / ".env"
DOWNLOADS = Path.home() / "Downloads"

# (report_name, sql, filter_by_created_timestamp)
REPORTS: list[tuple[str, str, bool]] = [
    (
        "cloud_employees_on_retell",
        """
        SELECT tenant_id AS "Tenant ID",
               id AS "Cloud Employee ID",
               created_timestamp AS "Created Timestamp"
        FROM comm_agents
        WHERE voice_provider <> 3
          AND deleted_timestamp IS NULL
        ORDER BY 1, 2
        """,
        False,
    ),
    (
        "voice_cloud_agents_connected_to_phone_numbers",
        """
        SELECT pn.tenant_id AS "Tenant ID",
               vca.id AS "Legacy Agent ID",
               vca.name AS "Legacy Agent Name",
               pn.number AS "Phone Number",
               pn.name AS "Phone Number Name"
        FROM phone_numbers pn
        INNER JOIN voice_cloud_agents vca
            ON vca.id = pn.inbound_agent_id OR vca.id = pn.outbound_agent_id
        WHERE pn.deleted_timestamp IS NULL
          AND vca.deleted_timestamp IS NULL
        """,
        False,
    ),
    (
        "emails_from_legacy_agents",
        """
        SELECT ems.tenant_id AS "Tenant ID",
               origin_id AS "Legacy Agent ID",
               count(*) AS "Total Emails Sent",
               max(ems.created_timestamp) AS "Last Sent Timestamp",
               max(ca.deleted_timestamp) AS "Legacy Agent Deleted Timestamp"
        FROM email_message_sends ems
        INNER JOIN cloud_agents ca ON ca.id::TEXT = ems.origin_id
        WHERE ems.created_timestamp > %(start)s
          AND ems.created_timestamp < %(end)s
          AND origin_type = 'cloud_agent'
        GROUP BY 1, 2
        ORDER BY 4 DESC
        """,
        True,
    ),
    (
        "web_chats_from_legacy_agents",
        """
        SELECT c.tenant_id AS "Tenant ID",
               cloud_agent_id AS "Legacy Agent ID",
               start_url AS "Start URL",
               c.created_timestamp AS "Created Timestamp",
               ca.deleted_timestamp AS "Legacy Agent Deleted Timestamp"
        FROM conversations c
        INNER JOIN cloud_agents ca ON c.cloud_agent_id = ca.id
        WHERE c.created_timestamp > %(start)s
          AND c.created_timestamp < %(end)s
          AND cloud_agent_id IS NOT NULL
          AND cloud_agent_id <> 0
        ORDER BY c.created_timestamp DESC
        """,
        True,
    ),
    (
        "calls_from_legacy_agents",
        """
        SELECT cd.tenant_id AS "Tenant ID",
               voice_agent_id AS "Legacy Agent ID",
               CASE
                   WHEN direction = 'inbound' THEN to_number
                   ELSE from_number
               END AS "Agent Phone Number",
               count(*) AS "Total Calls",
               max(cd.created_timestamp) AS "Last Call Timestamp",
               max(vca.deleted_timestamp) AS "Legacy Agent Deleted Timestamp"
        FROM call_data cd
        INNER JOIN voice_cloud_agents vca ON cd.voice_agent_id = vca.id
        WHERE cd.created_timestamp > %(start)s
          AND cd.created_timestamp < %(end)s
          AND voice_agent_id IS NOT NULL
        GROUP BY 1, 2, 3
        ORDER BY 1, 5 DESC
        """,
        True,
    ),
    (
        "cloud_employee_calls_on_retell",
        """
        SELECT cd.tenant_id AS "Tenant ID",
               comm_agent_id AS "Cloud Employee ID",
               CASE
                   WHEN direction = 'inbound' THEN to_number
                   ELSE from_number
               END AS "Agent Phone Number",
               count(*) AS "Total Calls",
               max(cd.created_timestamp) AS "Last Call Timestamp",
               max(ca.deleted_timestamp) AS "Cloud Employee Deleted Timestamp"
        FROM call_data cd
        INNER JOIN comm_agents ca ON cd.comm_agent_id = ca.id
        WHERE cd.created_timestamp > %(start)s
          AND cd.created_timestamp < %(end)s
          AND comm_agent_id IS NOT NULL
          AND cd.voice_provider <> 3
        GROUP BY 1, 2, 3
        ORDER BY 1, 5 DESC
        """,
        True,
    ),
]


def parse_datetime(value: str) -> datetime:
    dt = datetime.fromisoformat(value)
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    return dt


def resolve_pg_user() -> str:
    if user := os.environ.get("PGUSER", "").strip():
        return user
    if TILT_MCP_ENV.is_file():
        for line in TILT_MCP_ENV.read_text(encoding="utf-8").splitlines():
            line = line.strip()
            if line.startswith("PG_USER="):
                return line.split("=", 1)[1].strip()
    print(
        "Set PGUSER to your Cloud SQL IAM email, or define PG_USER in ~/dev/tilt/mcp/.env",
        file=sys.stderr,
    )
    sys.exit(1)


def proxy_listening() -> bool:
    try:
        with socket.create_connection((PROXY_HOST, PROXY_PORT), timeout=0.5):
            return True
    except OSError:
        return False


def write_csv(path: Path, headers: list[str], rows: list[tuple]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", newline="", encoding="utf-8") as f:
        writer = csv.writer(f)
        writer.writerow(headers)
        writer.writerows(rows)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--start",
        required=True,
        type=parse_datetime,
        metavar="DATETIME",
        help=(
            "Exclusive lower bound for activity reports (ISO-8601), "
            "e.g. 2026-12-15T09:00:00-07:00"
        ),
    )
    parser.add_argument(
        "--end",
        type=parse_datetime,
        default=None,
        metavar="DATETIME",
        help="Exclusive upper bound (ISO-8601); default: now (UTC)",
    )
    parser.add_argument(
        "--date",
        type=date.fromisoformat,
        default=date.today(),
        help="Report date suffix for filenames (default: today, YYYY-MM-DD)",
    )
    parser.add_argument(
        "-o",
        "--output-dir",
        type=Path,
        default=DOWNLOADS,
        metavar="DIR",
        help=f"Directory for CSV files (default: ~/Downloads)",
    )
    args = parser.parse_args()
    args.output_dir = args.output_dir.expanduser().resolve()

    end: datetime = args.end if args.end is not None else datetime.now(timezone.utc)
    if end <= args.start:
        print("--end must be after --start", file=sys.stderr)
        sys.exit(1)

    time_params: dict[str, Any] = {"start": args.start, "end": end}
    date_suffix = args.date.strftime("%Y_%m_%d")

    if not proxy_listening():
        print(
            f"No listener on {PROXY_HOST}:{PROXY_PORT}. "
            "Start ~/.scripts/dbproxy.sh (production-v2-ro-1 on port 54321).",
            file=sys.stderr,
        )
        sys.exit(1)

    pg_user = resolve_pg_user()
    conninfo = f"host={PROXY_HOST} port={PROXY_PORT} user={pg_user} dbname={DATABASE}"

    print(f"Activity window: {args.start.isoformat()} .. {end.isoformat()} (exclusive)")

    with psycopg.connect(conninfo) as conn:
        conn.execute("BEGIN READ ONLY")
        conn.execute("SET LOCAL statement_timeout = '300s'")

        for report_name, sql, time_filtered in REPORTS:
            out_path = args.output_dir / f"{report_name}_{date_suffix}.csv"
            if time_filtered:
                cur = conn.execute(sql.strip(), time_params)
            else:
                cur = conn.execute(sql.strip())
            assert cur.description is not None
            headers = [col.name for col in cur.description]
            rows = cur.fetchall()
            write_csv(out_path, headers, rows)
            print(f"Wrote {len(rows)} rows -> {out_path}")


if __name__ == "__main__":
    main()
