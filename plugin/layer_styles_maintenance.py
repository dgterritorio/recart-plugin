# -*- coding: utf-8 -*-
"""layer_styles table maintenance and SQL export from PostGIS."""

from .export_layer_styles import CREATE_TABLE, fetch_rows_psycopg2, render_sql, write_output

_LIST_LAYER_STYLES_SQL = """
SELECT f_table_schema, f_table_name, f_geometry_column, stylename
FROM public.layer_styles
ORDER BY f_table_schema, f_table_name, f_geometry_column, stylename
"""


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