#!/usr/bin/env python3
"""Administer Diet Tracker user accounts from the command line.

For bootstrapping and operations without the HTTP API. Talks to the same
database as the server (DATABASE_URL / DB_SCHEMA from the environment or
server/.env), applies pending migrations first (same startup code path), and
REUSES the app's users domain module and security.hash_password — no
duplicated hashing, SQL, or state machine.

Passwords are prompted for on the terminal with hidden input and are never
accepted as command-line arguments, so they cannot land in shell history or
`ps` output. Every account-changing command writes an admin_audit_log row
with a NULL actor (a CLI operation has no API admin session).

Usage:
    python3 scripts/manage_users.py list
    python3 scripts/manage_users.py create alice --email alice@example.com
    python3 scripts/manage_users.py create bob --role admin
    python3 scripts/manage_users.py approve penny
    python3 scripts/manage_users.py suspend sue --reason "spam"
    python3 scripts/manage_users.py reactivate sue
    python3 scripts/manage_users.py set-role alice admin
    python3 scripts/manage_users.py set-quota alice 25
    python3 scripts/manage_users.py set-quota alice --default   # instance default
    python3 scripts/manage_users.py reset-password alice
    python3 scripts/manage_users.py delete ghost --dry-run
    python3 scripts/manage_users.py delete ghost --yes
      # hard delete; refuses the last active admin and foreign shared-template
      # lines unless --force-detach (audit trail survives)

Options:
    --database-url DSN   override DATABASE_URL for this invocation
    --schema NAME        override DB_SCHEMA for this invocation
"""
import argparse
import asyncio
import getpass
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "server"))

import psycopg  # noqa: E402
from psycopg import sql as pg_sql  # noqa: E402
from psycopg.rows import dict_row  # noqa: E402
from pydantic import ValidationError  # noqa: E402

from app import users  # noqa: E402
from app.config import Settings, get_settings  # noqa: E402
from app.db import run_migrations  # noqa: E402


class CliError(Exception):
    """A user-presentable failure. Message goes to stderr; nothing else does."""


def _prompt_password(confirm: bool = True) -> str:
    password = getpass.getpass("Password: ")
    if not password:
        raise CliError("password must not be empty")
    if confirm:
        again = getpass.getpass("Confirm password: ")
        if password != again:
            raise CliError("passwords do not match")
    return password


async def _resolve(conn, username: str) -> dict:
    row = await users.get_by_username(conn, username)
    if row is None:
        raise CliError(f"no user named {username!r}")
    return row


async def cmd_create(conn, username: str, role: str, email: str | None) -> str:
    password = _prompt_password()
    try:
        row = await users.create_user(
            conn, username=username, password=password, email=email, role=role
        )
        # create_user only audits admin-actor creates (the no-actor path is
        # public self-registration, which is not an admin action). A CLI
        # create IS an operator action, so record it explicitly — NULL actor.
        await users.record_audit(
            conn, None, "user.create", row["id"],
            f"username={username} role={role} via manage_users.py",
        )
    except users.UserError as exc:
        raise CliError(str(exc)) from exc
    return (
        f"created user {row['username']} (id={row['id']}, role={row['role']},"
        f" status={row['status']})"
    )


async def cmd_list(conn) -> str:
    page, lines = 1, []
    while True:
        body = await users.list_users(conn, page=page, limit=100)
        for item in body["items"]:
            lines.append(
                f"{item['id']:>5}  {item['username']:<24} {item['role']:<6}"
                f" {item['status']:<10} meals={item['meal_count']:<5}"
                f" created={item['created_at']}"
                + (f"  email={item['email']}" if item["email"] else "")
            )
        if not body["pagination"]["has_next"]:
            return "\n".join(lines) or "(no users)"
        page += 1


async def cmd_approve(conn, username: str) -> str:
    row = await _resolve(conn, username)
    try:
        await users.approve_user(conn, None, row["id"])
    except users.UserError as exc:
        raise CliError(str(exc)) from exc
    return f"approved {username}"


async def cmd_suspend(conn, username: str, reason: str) -> str:
    row = await _resolve(conn, username)
    try:
        await users.suspend_user(conn, None, row["id"], reason)
    except users.UserError as exc:
        raise CliError(str(exc)) from exc
    return f"suspended {username} ({reason})"


async def cmd_reactivate(conn, username: str) -> str:
    row = await _resolve(conn, username)
    try:
        await users.reactivate_user(conn, None, row["id"])
    except users.UserError as exc:
        raise CliError(str(exc)) from exc
    return f"reactivated {username}"


async def cmd_set_role(conn, username: str, role: str) -> str:
    row = await _resolve(conn, username)
    try:
        await users.set_role(conn, None, row["id"], role)
    except users.UserError as exc:
        raise CliError(str(exc)) from exc
    return f"{username} role is now {role}"


async def cmd_set_quota(conn, username: str, value: int | None) -> str:
    row = await _resolve(conn, username)
    try:
        await users.set_quota(conn, None, row["id"], value)
    except users.UserError as exc:
        raise CliError(str(exc)) from exc
    shown = "instance default" if value is None else str(value)
    return f"{username} max_private_recipes is now {shown}"


async def cmd_delete(conn, username: str, *, confirmed: bool, dry_run: bool,
                     force_detach: bool) -> str:
    row = await _resolve(conn, username)
    preview = dry_run or not confirmed
    try:
        summary = await users.delete_user(
            conn, None, row["id"], dry_run=preview,
            force_detach=force_detach,
        )
    except users.UserError as exc:
        raise CliError(str(exc)) from exc
    lines = [
        f"{'would delete' if preview else 'deleted'} account"
        f" {username} (id={summary['user_id']})",
        f"  cascades: meals={summary['meals']} templates={summary['templates']}"
        f" tokens={summary['tokens']} custom_foods={summary['custom_foods']}",
        # BL-1 surface: approvals NULL the delete clears (timestamps stay)
        f"  approval refs cleared: {summary['approval_refs']}",
    ]
    blocking = summary["blocking_templates"]
    if blocking:
        listed = ", ".join(f"#{t} “{n}”" for t, n in blocking)
        if preview:
            lines.append(
                f"  NOTE: foreign shared-template lines reference this"
                f" account's custom products — {listed}; a real delete needs"
                " --force-detach (or removing those lines first)"
            )
        else:
            lines.append(
                f"  detached {summary['detached_lines']} foreign shared-template"
                f" line(s) from: {listed}"
            )
    if preview:
        lines.append(
            "  NO CHANGES MADE — re-run with --yes to destroy this account"
            " (irreversible: the account's diary, settings, tokens, templates"
            " and custom products go; admin audit history and OTHER users'"
            " logged snapshots survive)"
        )
    else:
        lines.append(
            "  audit row written (user.delete); the target's meals were"
            " deleted with the account, while any other user's logged lines"
            " keep their frozen item snapshots (meal_items.food_id SET NULL)"
        )
    return "\n".join(lines)


async def cmd_reset_password(conn, username: str) -> str:
    row = await _resolve(conn, username)
    password = _prompt_password()
    try:
        await users.reset_password(conn, None, row["id"], password)
    except users.UserError as exc:
        raise CliError(str(exc)) from exc
    return f"password reset for {username}"


def build_parser() -> argparse.ArgumentParser:
    ap = argparse.ArgumentParser(
        prog="manage_users.py",
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    ap.add_argument("--database-url", help="override DATABASE_URL for this run")
    ap.add_argument("--schema", help="override DB_SCHEMA for this run")
    sub = ap.add_subparsers(dest="command", required=True)

    p = sub.add_parser("create", help="create a new account (password prompted)")
    p.add_argument("username")
    p.add_argument("--email", default=None)
    p.add_argument("--role", choices=users.ROLES, default="user")

    sub.add_parser("list", help="list accounts (metadata + meal counts)")

    p = sub.add_parser("approve", help="approve a pending account")
    p.add_argument("username")

    p = sub.add_parser("suspend", help="suspend an account (kills live tokens)")
    p.add_argument("username")
    p.add_argument("--reason", required=True)

    p = sub.add_parser("reactivate", help="reactivate a suspended account")
    p.add_argument("username")

    p = sub.add_parser("set-role", help="change an account's role")
    p.add_argument("username")
    p.add_argument("role", choices=users.ROLES)

    p = sub.add_parser("set-quota", help="set the max_private_recipes override")
    p.add_argument("username")
    group = p.add_mutually_exclusive_group(required=True)
    group.add_argument("value", nargs="?", type=int, help="non-negative integer")
    group.add_argument(
        "--default", action="store_true", help="clear the override (NULL)"
    )

    p = sub.add_parser(
        "delete",
        help="HARD-delete an account (FK cascades; refuses the last admin)",
    )
    p.add_argument("username")
    p.add_argument(
        "--yes", action="store_true", help="confirm the destruction"
    )
    p.add_argument(
        "--dry-run", action="store_true",
        help="show the cascade counts, change nothing",
    )
    p.add_argument(
        "--force-detach", action="store_true",
        help="also drop FOREIGN/global template lines that reference this"
             " account's custom products (without it such a delete refuses)",
    )

    p = sub.add_parser("reset-password", help="set a new password (prompted)")
    p.add_argument("username")

    return ap


def _settings(args) -> Settings:
    overrides = {}
    if args.database_url:
        overrides["database_url"] = args.database_url
    if args.schema:
        overrides["db_schema"] = args.schema
    if not overrides:
        return get_settings()
    # Construct a real Settings rather than model_copy(update=...): copying
    # skips validation, which would let a hostile/invalid --schema reach
    # alembic/env.py's UNQUOTED libpq `options` interpolation and defeat the
    # SQL_IDENTIFIER_RE guard that protects it.
    try:
        return Settings(**overrides)
    except ValidationError as exc:
        first = exc.errors()[0]
        field = ".".join(str(p) for p in first["loc"]) or "settings"
        raise CliError(f"invalid {field}: {first['msg']}") from exc


async def run_async(args) -> str:
    settings = _settings(args)
    # Same startup path the server uses: idempotent, advisory-locked.
    await asyncio.to_thread(run_migrations, settings)
    conn = await psycopg.AsyncConnection.connect(
        settings.database_url, autocommit=True, row_factory=dict_row
    )
    try:
        # Mirror the pool's per-connection init: pin the app schema.
        await conn.execute(
            pg_sql.SQL("SET search_path TO {}, public").format(
                pg_sql.Identifier(settings.db_schema)
            )
        )
        match args.command:
            case "create":
                return await cmd_create(conn, args.username, args.role, args.email)
            case "list":
                return await cmd_list(conn)
            case "approve":
                return await cmd_approve(conn, args.username)
            case "suspend":
                return await cmd_suspend(conn, args.username, args.reason)
            case "reactivate":
                return await cmd_reactivate(conn, args.username)
            case "set-role":
                return await cmd_set_role(conn, args.username, args.role)
            case "set-quota":
                if args.default:
                    value = None
                elif args.value is None:
                    raise CliError("provide a non-negative integer value or --default")
                else:
                    if args.value < 0:
                        raise CliError("value must be >= 0")
                    value = args.value
                return await cmd_set_quota(conn, args.username, value)
            case "reset-password":
                return await cmd_reset_password(conn, args.username)
            case "delete":
                return await cmd_delete(
                    conn, args.username,
                    confirmed=args.yes, dry_run=args.dry_run,
                    force_detach=args.force_detach,
                )
        raise CliError(f"unknown command {args.command!r}")  # pragma: no cover
    finally:
        await conn.close()


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    try:
        print(asyncio.run(run_async(args)))
    except CliError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1
    except psycopg.OperationalError as exc:
        # Connection failures: report the class of problem, not credentials
        # that may be embedded in a DSN.
        print(f"error: cannot reach the database ({type(exc).__name__})", file=sys.stderr)
        return 1
    except psycopg.Error as exc:
        # BL-3: any OTHER database failure (FK NO ACTION surfacing, lock,
        # syntax) must also be a worded one-liner — never a traceback, never
        # the DSN. The sqlstate keeps it diagnosable without the query text.
        state = getattr(exc, "sqlstate", None)
        detail = f" ({type(exc).__name__}: {state})" if state else f" ({type(exc).__name__})"
        print(f"error: database failure{detail}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:  # pragma: no cover
        return 130
    return 0


if __name__ == "__main__":
    sys.exit(main())
