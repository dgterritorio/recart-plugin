# -*- coding: utf-8 -*-
"""layer_styles table maintenance and SQL export from PostGIS."""

from .export_layer_styles import CREATE_TABLE, fetch_rows_psycopg2, render_sql, write_output

_LIST_LAYER_STYLES_SQL = """
SELECT f_table_schema, f_table_name, f_geometry_column, stylename
FROM public.layer_styles
ORDER BY f_table_schema, f_table_name, f_geometry_column, stylename
"""


_LAYER_STYLES_PRIVILEGES_SQL = """
SELECT
  to_regclass('public.layer_styles') IS NOT NULL AS table_exists,
  has_schema_privilege(current_user, 'public', 'CREATE') AS create_in_public,
  COALESCE(
    has_table_privilege(current_user, 'public.layer_styles', 'SELECT'), false
  ) AS can_select,
  COALESCE(
    has_table_privilege(current_user, 'public.layer_styles', 'INSERT'), false
  ) AS can_insert,
  COALESCE(
    has_table_privilege(current_user, 'public.layer_styles', 'UPDATE'), false
  ) AS can_update,
  COALESCE(
    has_table_privilege(current_user, 'public.layer_styles', 'DELETE'), false
  ) AS can_delete
"""


def check_layer_styles_export_permissions(postgis_utils):
    """Return (allowed, privilege_flags, missing_descriptions)."""
    conn = postgis_utils.get_or_create_connection()
    cur = conn.cursor()
    try:
        cur.execute(_LAYER_STYLES_PRIVILEGES_SQL)
        row = cur.fetchone()
    finally:
        cur.close()

    (
        table_exists,
        create_in_public,
        can_select,
        can_insert,
        can_update,
        can_delete,
    ) = row
    privileges = {
        "tabela_existe": table_exists,
        "CREATE em public": create_in_public,
        "SELECT em public.layer_styles": can_select,
        "INSERT em public.layer_styles": can_insert,
        "UPDATE em public.layer_styles": can_update,
        "DELETE em public.layer_styles": can_delete,
    }

    missing = []
    if not table_exists:
        if not create_in_public:
            missing.append(
                "CREATE no esquema public (para criar public.layer_styles)"
            )
    else:
        if not can_delete:
            missing.append("DELETE em public.layer_styles")
        if not can_insert:
            missing.append("INSERT em public.layer_styles")
        if not can_update:
            missing.append("UPDATE em public.layer_styles")
        if not can_select:
            missing.append("SELECT em public.layer_styles")

    return len(missing) == 0, privileges, missing


def list_layer_styles_in_database(postgis_utils):
    """Return style rows as (schema, table, geometry_column, stylename)."""
    conn = postgis_utils.get_or_create_connection()
    cur = conn.cursor()
    try:
        cur.execute(
            """
            SELECT 1 FROM information_schema.tables
            WHERE table_schema = 'public' AND table_name = 'layer_styles'
            """
        )
        if cur.fetchone() is None:
            return []
        cur.execute(_LIST_LAYER_STYLES_SQL)
        rows = cur.fetchall()
    finally:
        cur.close()

    out = []
    for row in rows:
        out.append((row[0], row[1], row[2], row[3]))
    return out


def ensure_layer_styles_table(postgis_utils):
    """Create public.layer_styles when missing."""
    conn = postgis_utils.get_or_create_connection()
    cur = conn.cursor()
    try:
        cur.execute(
            """
            SELECT 1 FROM information_schema.tables
            WHERE table_schema = 'public' AND table_name = 'layer_styles'
            """
        )
        if cur.fetchone() is None:
            cur.execute(CREATE_TABLE)
    finally:
        cur.close()


def clear_layer_styles(postgis_utils):
    """Remove all rows from public.layer_styles."""
    conn = postgis_utils.get_or_create_connection()
    postgis_utils.run_query_with_conn(
        conn, "DELETE FROM public.layer_styles;", ignore_result=True
    )


def export_layer_styles_from_connection(postgis_utils, output_path):
    """Read layer_styles and write portable SQL. Returns row count."""
    conn = postgis_utils.get_or_create_connection()
    rows = fetch_rows_psycopg2(conn)
    write_output(output_path, render_sql(rows))
    return len(rows)