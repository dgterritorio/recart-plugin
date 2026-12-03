# -*- coding: utf-8 -*-
"""Save QGIS project layer styles to PostGIS public.layer_styles."""

import re

from qgis.core import QgsDataSourceUri, QgsMapLayer, QgsProject, QgsVectorLayer

_MAP_GEOMETRY_TYPE = {
    0: "Point",
    1: "Line",
    2: "Polygon",
    3: "UnknownGeometry",
    4: "NullGeometry",
}

_EXPORT_CATEGORIES = (
    QgsMapLayer.StyleCategory.LayerConfiguration
    | QgsMapLayer.StyleCategory.Symbology
    | QgsMapLayer.StyleCategory.Labeling
    | QgsMapLayer.StyleCategory.Fields
    | QgsMapLayer.StyleCategory.Rendering
    | QgsMapLayer.StyleCategory.Relations
)


def postgres_layer_table_identity(layer):
    """Table identity QGIS uses in layer_styles (schema, table, geometry column)."""
    uri = QgsDataSourceUri(layer.source())
    schema = uri.schema() or _postgres_layer_schema(layer) or "public"
    table = uri.table()
    if not table:
        match = re.search(r"table='[^']+'\.'([^']+)'", layer.source())
        if match:
            table = match.group(1)
        else:
            match = re.search(r"table='([^']+)'", layer.source())
            if match:
                part = match.group(1)
                if ".'" in part:
                    table = part.split(".'", 1)[1]
                elif "." in part:
                    table = part.split(".", 1)[1]
                else:
                    table = part
    geom = uri.geometryColumn()
    return schema, table, geom


def _postgres_layer_schema(layer):
    """Return schema from a PostGIS layer source, or None if not postgres."""
    if layer.providerType() != "postgres":
        return None
    uri = QgsDataSourceUri(layer.source())
    schema = uri.schema()
    if schema:
        return schema
    match = re.search(r"table='([^']+)'", layer.source())
    if match:
        table_part = match.group(1)
        if ".'" in table_part:
            return table_part.split(".'")[0]
        if "." in table_part:
            return table_part.split(".", 1)[0]
    return "public"


def layers_for_style_export(schema_filter=None, project=None):
    """PostGIS vector layers in the project that would be saved.

    Returns (layers, skipped_descriptions).
    """
    if project is None:
        project = QgsProject.instance()

    to_save = []
    skipped = []

    for layer in project.mapLayers().values():
        if not isinstance(layer, QgsVectorLayer):
            skipped.append("{} (não vetorial)".format(layer.name()))
            continue
        geom_type = _MAP_GEOMETRY_TYPE.get(layer.geometryType(), "UnknownGeometry")
        if geom_type == "NullGeometry":
            skipped.append("{} (geometria nula)".format(layer.name()))
            continue

        layer_schema = _postgres_layer_schema(layer)
        if layer_schema is None:
            skipped.append("{} (não PostGIS)".format(layer.name()))
            continue
        if schema_filter is not None and layer_schema != schema_filter:
            skipped.append(
                "{} (esquema {})".format(layer.name(), layer_schema)
            )
            continue

        to_save.append(layer)

    return to_save, skipped


def layer_styles_not_in_project(db_rows, layers):
    """Rows in public.layer_styles with no matching project layer.

    ``db_rows`` is a list of (schema, table, geometry_column, stylename).
    Matching is by (schema, table, geometry_column); stylename is for display.
    """
    covered = set()
    for layer in layers:
        schema, table, geom = postgres_layer_table_identity(layer)
        if table:
            covered.add((schema, table, geom))

    orphan = []
    for schema, table, geom, stylename in db_rows:
        key = (schema, table, geom)
        if key not in covered:
            orphan.append(
                {
                    "schema": schema,
                    "table": table,
                    "geom": geom,
                    "stylename": stylename,
                }
            )
    return orphan


def _interpret_save_style_result(result):
    """Normalize ``saveStyleToDatabase`` return across QGIS versions."""
    if isinstance(result, str):
        err = result.strip()
        return (not err, err or None)
    if isinstance(result, tuple):
        if len(result) >= 2:
            return (bool(result[0]), result[1] or None)
        if len(result) == 1:
            only = result[0]
            if isinstance(only, str):
                err = only.strip()
                return (not err, err or None)
            return (bool(only), None)
        return True, None
    if result is None or result is False:
        return True, None
    if result is True:
        return False, "falha"
    return True, None


def _save_layer_style_to_database(layer):
    """Save one layer style. Returns (success, error_message)."""
    result = layer.saveStyleToDatabase(
        name=layer.name(),
        description="Default style for {}".format(layer.name()),
        useAsDefault=True,
        uiFileContent="",
        categories=_EXPORT_CATEGORIES,
    )
    return _interpret_save_style_result(result)


def save_project_layer_styles(schema_filter=None, project=None):
    """Save default styles for eligible vector layers in the project.

    Returns (saved_count, skipped_names, errors).
    """
    to_save, skipped = layers_for_style_export(schema_filter, project)

    saved = 0
    errors = []

    for layer in to_save:
        try:
            ok, reason = _save_layer_style_to_database(layer)
            if ok:
                saved += 1
            else:
                errors.append("{}: {}".format(layer.name(), reason or "falha"))
        except Exception as exc:
            errors.append("{}: {}".format(layer.name(), exc))

    return saved, skipped, errors