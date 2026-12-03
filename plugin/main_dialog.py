# -*- coding: utf-8 -*-
"""
/***************************************************************************
 RecartDGT
                                 A QGIS plugin
 Convert cartography datasets
                             -------------------
        begin                : 2020-07-02
        copyright            : (C) 2020 by Geomaster
        email                : geral@geomaster.pt
        git sha              : $Format:%H$
 ***************************************************************************/

/***************************************************************************
 *                                                                         *
 *   This program is free software; you can redistribute it and/or modify  *
 *   it under the terms of the GNU General Public License version 2 as     *
 *   published by the Free Software Foundation.                            *
 *                                                                         *
 ***************************************************************************/
"""
import os
import datetime
import math
import time
import json

from enum import Enum
from pathlib import Path

from qgis.PyQt import uic
from qgis.PyQt.QtWidgets import QDialog, QProgressDialog, QMessageBox, QAbstractItemView
from qgis.PyQt.QtCore import Qt, QThread, pyqtSlot, pyqtSignal, QVariant
from qgis.PyQt.QtGui import QIntValidator, QStandardItemModel, QStandardItem

from qgis.core import QgsProject, QgsVectorLayer, QgsDataSourceUri, QgsStyle, QgsEditorWidgetSetup, QgsLayerTreeGroup, QgsLayerTreeLayer, QgsCoordinateReferenceSystem, QgsVectorLayerJoinInfo
from qgis.utils import iface

from qgis.PyQt.QtTest import QSignalSpy

from osgeo import gdal
from osgeo import ogr
from osgeo import osr

import re

from . import qgis_configs
from .postgis_helper import PostgisUtils
from .aux_export import displayList, recartStructure, fieldNameMap, joins, form_nullable_fields
from .gpkg_qgis_project import (
    build_and_embed_recart_project,
    copy_layer_as_attributes,
    create_gpkg_spatial_indexes,
    label_views_for_export,
    write_gpkg_relationships,
)

FORM_CLASS, _ = uic.loadUiType(os.path.join(
    os.path.dirname(__file__), 'ui/main_dialog.ui'))


class MainDialog(QDialog, FORM_CLASS):
    def __init__(self, iface, parent=None):
        super(MainDialog, self).__init__(parent)
        self.initialized = False
        self.setupUi(self)

        self.iface = iface
        self.treeView.setSelectionMode(QAbstractItemView.SelectionMode.MultiSelection)
        self.exportFormat.addItems(['GeoPackage', 'Shapefile', 'GeoJSON'])
        self.exportEncoding.addItems(
            ['utf-8', 'iso-8859-1'])
        self.vrsCombo.addItems(['Desconhecida', 'v1.1.2', 'v2.0.1', 'v2.0.2'])

        self.displayLayerList = displayList
        # para se adivinhar o CRS da fonte de dados
        self.srs = ''
        self.postgisUtils = None
        self.conString = None
        self.dataSource = None
        self.vrs = 'Desconhecida'
        self.loadLayersProcess = None
        self.layerStylesExportProcess = None
        self._abandonedLoads = []
        self.schemaName.currentTextChanged.connect(self.changeSchema)

    def showEvent(self, event):
        super(MainDialog, self).showEvent(event)

        self.progressBar.setVisible(False)

        if not self.initialized:
            self.fillDataSources()
            self.initialized = True

    def closeEvent(self, event):
        super(MainDialog, self).closeEvent(event)

    @pyqtSlot('PyQt_PyObject', name='writeText')
    def writeText(self, text):
        self.plainTextEdit.appendPlainText(text)

    @pyqtSlot('PyQt_PyObject', 'PyQt_PyObject', 'PyQt_PyObject', 'PyQt_PyObject', 'PyQt_PyObject', name='addLayer')
    def addLayer(self, group, layerDef, layerName, layerStyle="default", pos=-1):
        root = QgsProject.instance().layerTreeRoot()
        layerGroup = root.findGroup("DGT Recart")
        if not layerGroup:
            layerGroup = root.insertGroup(0, "DGT Recart")

        treeGroup = layerGroup.findGroup(group)
        if not treeGroup:
            treeGroup = layerGroup.insertGroup(pos, group)

        qlayer = QgsVectorLayer(layerDef, layerName, "postgres")
        # qstyles = QgsStyle.defaultStyle()
        # style = qstyles.symbol(layerStyle)

        # if style is not None:
        #     qlayer.renderer().setSymbol(style)
        #     qlayer.triggerRepaint()

        QgsProject.instance().addMapLayer(qlayer, False)
        treeGroup.addLayer(qlayer)
        iface.layerTreeView().refreshLayerSymbology(qlayer.id())

    def fillDataSources(self):
        self.connCombo.clear()
        dblist = qgis_configs.listDataSources()
        firstRow = 'Escolher conexão...' if len(
            dblist) > 0 else 'Sem conexões disponíveis'
        secondRow = 'Atualizar conexões...'
        self.connCombo.addItems([firstRow, secondRow] + dblist)

    def clearLoadedState(self):
        process = self.loadLayersProcess
        self.loadLayersProcess = None
        if process is not None:
            try:
                process.finished.disconnect(self.finishedLoadLayers)
            except TypeError:
                pass
            try:
                process.signal.disconnect(self.writeText)
            except TypeError:
                pass
            if process.isRunning():
                self._abandonedLoads.append(process)
                process.finished.connect(self._releaseAbandonedLoad)
                if not process.isRunning():
                    self._releaseAbandonedLoad(process)

        self.treeView.setModel(None)
        self.selectACheckBox.blockSignals(True)
        self.selectACheckBox.setChecked(False)
        self.selectACheckBox.blockSignals(False)
        self.dataSource = None
        self.vrs = 'Desconhecida'
        self.vrsCombo.setCurrentText('Desconhecida')
        self.srs = ''

    def _releaseAbandonedLoad(self, process=None):
        if process is None:
            process = self.sender()
        try:
            self._abandonedLoads.remove(process)
        except ValueError:
            pass

    def changeSchema(self, newSchema):
        self.clearLoadedState()

    def changeConn(self, newConnName):
        self.clearLoadedState()
        if self.postgisUtils is not None:
            self.postgisUtils._invalidate_connection()
            self.postgisUtils = None
        self.conString = None

        schemaBlocked = self.schemaName.blockSignals(True)
        self.schemaName.clear()
        try:
            if newConnName == 'Atualizar conexões...':
                self.fillDataSources()
                self.plainTextEdit.appendPlainText("Conexões Postgis atualizadas")
                self.connCombo.setCurrentIndex(0)
            else:
                if newConnName != 'Escolher conexão...' and newConnName != 'Sem conexões disponíveis' and newConnName != "":
                    conString = qgis_configs.getConnString(self, newConnName)
                    # self.plainTextEdit.appendPlainText(
                    #     "New connection to: {0}\n".format(conString))
                    if conString is None:
                        self.plainTextEdit.appendPlainText(
                            "[Aviso] {0}\n".format("Conexão inválida"))
                        self.fillDataSources()
                        return

                    postgisUtils = PostgisUtils(self, conString)
                    try:
                        schemas = postgisUtils.read_db_schemas_keep_conn()
                        if not len(schemas) > 0:
                            postgisUtils._invalidate_connection()
                            self.plainTextEdit.appendPlainText(
                                "[Aviso] {0}\n".format("Conexão inválida"))
                            self.fillDataSources()
                            return

                        self.schemaName.addItems(schemas)
                        self.schemaName.setCurrentIndex(schemas.index('public') if 'public' in schemas else 0)
                        self.conString = conString
                        self.postgisUtils = postgisUtils

                    except ValueError as error:
                        postgisUtils._invalidate_connection()
                        self.plainTextEdit.appendPlainText(
                            "[Erro]: {0}\n".format(error))
        finally:
            self.schemaName.blockSignals(schemaBlocked)

    def selectAll(self, state):
        if Qt.CheckState(state) == Qt.CheckState.Checked:
            self.treeView.expandAll()
            self.treeView.selectAll()
        else:
            self.treeView.clearSelection()

    def onTreeSelectionChanged(self, selected=None, deselected=None):
        model = self.treeView.model()
        sel = self.treeView.selectionModel()
        if model is None or sel is None:
            return

        selectable = 0
        selected_count = 0
        for row in range(model.rowCount()):
            group = model.index(row, 0)
            for child_row in range(model.rowCount(group)):
                child = model.index(child_row, 0, group)
                selectable += 1
                if sel.isSelected(child):
                    selected_count += 1

        self.selectACheckBox.blockSignals(True)
        self.selectACheckBox.setChecked(
            selectable > 0 and selected_count == selectable)
        self.selectACheckBox.blockSignals(False)

    def onChangeFormat(self, fmt):
        if fmt == 'Shapefile':
            self.aliasCheckBox.setEnabled(True)
        else:
            self.aliasCheckBox.setEnabled(False)

        if fmt == 'GeoPackage':
            self.fileLbl.setHidden(False)
            self.fileName.setHidden(False)
        else:
            self.fileLbl.setHidden(True)
            self.fileName.setHidden(True)

        if fmt == 'Projeto QGIS':
            self.mQgsFileWidget.setEnabled(False)
            self.exportEncoding.setEnabled(False)
        else:
            self.mQgsFileWidget.setEnabled(True)
            self.exportEncoding.setEnabled(True)

    def doLoadLayers(self):
        if not self.conString:
            self.plainTextEdit.appendPlainText("[Aviso] Ligação inválida")
            return

        schema = str(self.schemaName.currentText())
        self.loadLayersProcess = LoadLayersProcess(self.conString, schema)

        self.loadLayersProcess.signal.connect(self.writeText)
        self.loadLayersProcess.finished.connect(self.finishedLoadLayers)

        self.iface.messageBar().pushMessage("Carregar camadas Recart.")
        self.loadLayersProcess.start()

    def finishedLoadLayers(self):
        if self.sender() is not self.loadLayersProcess:
            return

        try:
            self.dataSource = self.loadLayersProcess.dataSource
            self.vrs = self.loadLayersProcess.vrs
            self.vrsCombo.setCurrentText(self.vrs)
            self.fillLayerList(self.dataSource)

            self.crs = QgsCoordinateReferenceSystem("EPSG:" + self.srs)

        except AttributeError as e:
            print(e)
            self.plainTextEdit.appendPlainText(
                        "[Erro] {0}\n".format("Não foi possível carregar camadas"))

    def fillLayerList(self, dataSource):
        model = QStandardItemModel()
        model.setHorizontalHeaderItem(
            0, QStandardItem(re.sub(r"password=([^ ]*)", "", dataSource.GetDescription())))

        roots = {}
        for li in range(dataSource.GetLayerCount()):
            layer = dataSource.GetLayerByIndex(li)
            # feat = layer.GetNextFeature()

            if layer.GetName() in self.displayLayerList:
                item = QStandardItem(layer.GetName())

                # detetar o sistema de corrdenadas a partir de qualquer uma das camadas

                if layer.GetSpatialRef():
                    authid = layer.GetSpatialRef().GetAuthorityCode( 'PROJCS' )
                    if self.srs != authid:
                        self.srs = authid
                        self.writeText("Detetado o sistema de coordenadas {}".format( authid ) )

                if self.displayLayerList[layer.GetName()]['name'] in roots:
                    roots[self.displayLayerList[layer.GetName()]['name']
                          ]['model'].appendRow(item)
                else:
                    nbase = QStandardItem(
                        self.displayLayerList[layer.GetName()]['name'])
                    nbase.setSelectable(False)
                    nbase.appendRow(item)
                    roots[self.displayLayerList[layer.GetName()]['name']] = {
                        'model': nbase, 'index': self.displayLayerList[layer.GetName()]['index']}

        found = False
        for br in sorted(roots, key=lambda item: roots[item]['index']):
            found = True
            model.appendRow(roots[br]['model'])

        self.treeView.setModel(model)
        # self.treeView.expandAll()
        sel = self.treeView.selectionModel()
        sel.selectionChanged.connect(self.onTreeSelectionChanged)
        self.onTreeSelectionChanged()

        if not found:
            self.writeText("[Aviso] Não foram encontradas camadas válidas")

    def doExportLayers(self):
        self.iface.messageBar().pushMessage("Exportar camadas.")
        self.writeText("A exportar camadas ...")
        self.progressBar.setVisible(True)

        srsid = self.crs
        # self.writeText( 'Exportar no SRS {}'.format( srsid.authid() ) )
        self.writeText( 'Exportar no SRS {}'.format( srsid.postgisSrid() ) )

        outFormat = self.exportFormat.currentText()
        outEncoding = self.exportEncoding.currentText()
        layerList = []

        if self.treeView.selectionModel() is None:
            self.writeText( '[Aviso] Nenhuma camada selecionada para carregar' )
            self.progressBar.setVisible(False)
            return

        seli = self.treeView.selectionModel().selectedIndexes()
        for index in seli:
            name = index.data(Qt.ItemDataRole.DisplayRole)
            layerList.append(name)

        if len(layerList) == 0:
            self.writeText("[Aviso] Nenhuma camada selecionada para exportação")
            self.progressBar.setVisible(False)
            return

        self.exportLayersProcess = ExportLayersProcess(
            self.loadLayersProcess.conString, self.loadLayersProcess.schema,
            self.dataSource, layerList, outFormat, outEncoding, self.mQgsFileWidget.filePath(), self.aliasCheckBox.isChecked(), 
            srsid.postgisSrid(), self.vrs, self.postgisUtils, False, self.fileName.text())

        self.exportLayersProcess.signal.connect(self.writeText)
        self.exportLayersProcess.addLayer.connect(self.addLayer)
        self.exportLayersProcess.finished.connect(self.finishedExportLayers)

        self.exportLayersProcess.start()

    def doLoadLayersQGIS(self):
        self.iface.messageBar().pushMessage("Carregar camadas.")
        self.writeText("A carregar camadas ...")
        self.progressBar.setVisible(True)

        srsid = self.crs
        # self.writeText( 'Exportar no SRS {}'.format( srsid.authid() ) )
        self.writeText( 'Carregar no SRS {}'.format( srsid.postgisSrid() ) )

        outFormat = self.exportFormat.currentText()
        outEncoding = self.exportEncoding.currentText()
        layerList = []

        if self.treeView.selectionModel() is None:
            self.writeText( '[Aviso] Nenhuma camada selecionada para carregar' )
            self.progressBar.setVisible(False)
            return

        seli = self.treeView.selectionModel().selectedIndexes()
        for index in seli:
            name = index.data(Qt.ItemDataRole.DisplayRole)
            layerList.append(name)

        if len(layerList) == 0:
            self.writeText( '[Aviso] Nenhuma camada selecionada para carregar' )
            self.progressBar.setVisible(False)
            return

        self.exportLayersProcess = ExportLayersProcess(
            self.loadLayersProcess.conString, self.loadLayersProcess.schema,
            self.dataSource, layerList, outFormat, outEncoding, self.mQgsFileWidget.filePath(), self.aliasCheckBox.isChecked(), 
            srsid.postgisSrid(), self.vrs, self.postgisUtils, True)

        self.exportLayersProcess.signal.connect(self.writeText)
        self.exportLayersProcess.addLayer.connect(self.addLayer)
        self.exportLayersProcess.finished.connect(self.finishedExportLayers)

        self.exportLayersProcess.start()

    def get_group_layers(self, group):
        # print('- group: ' + group.name())
        for child in group.children():
            if isinstance(child, QgsLayerTreeGroup):
                # print('  - group: ' + child.name())
                self.get_group_layers(child)
            else:
                child.setCustomProperty("showFeatureCount", True)
                # print('  - layer: ' + child.name())

    def finishedExportLayers(self):
        self.progressBar.setVisible(False)

        if self.exportLayersProcess.loadQGIS:
            project = QgsProject.instance()
            manager = project.relationManager()
            relations = manager.relations()
            layers = QgsProject.instance().mapLayers()

            self.writeText('Aguarde a análise das relações, por favor...')
            rels = manager.discoverRelations( relations.values(), layers.values() )
            self.writeText( "Relações encontradas: {}".format( len(rels) ) )

            rel_names = {}
            for rel in rels:
                if rel.name() in rel_names:
                    rel_names[rel.name()] += 1
                    rel.setName(rel.name() + '_' + str(rel_names[rel.name()]))
                else:
                    rel_names[rel.name()] = 0
                # if rel.name().startswith('valor_zona'):
                manager.addRelation(rel)
                # print(rel.name(), rel.referencedLayer().name(), rel.referencingLayer().name())
                layer = rel.referencingLayer()
                fields = layer.fields()
                field = fields[ rel.referencingFields()[0] ]
                field_idx = fields.indexOf(field.name())
                config = {
                    'Relation': rel.id(),
                    'ShowOpenFormButton': False
                }
                if field.name() not in form_nullable_fields:
                    config['AllowNULL'] = False
                else:
                    r = False
                    for t in form_nullable_fields[field.name()]:
                        if t in rel.referencedLayer().name() or t in rel.referencingLayer().name() or t == '*':
                            r = True
                            break
                    config['AllowNULL'] = r
                widget_setup = QgsEditorWidgetSetup('RelationReference',config)
                layer.setEditorWidgetSetup(field_idx, widget_setup)
                # print( "Camada {} configurada com base na relação".format( layer.name() ) )

            for j in joins:
                slayers = QgsProject.instance().mapLayersByName(j)
                if slayers and len(slayers) > 0:
                    qlayer = slayers[0]
                    jls = QgsProject.instance().mapLayersByName(joins[j]['join_table'])
                    if jls and len(jls) > 0:
                        jl = jls[0]
                        jo = QgsVectorLayerJoinInfo()
                        jo.setJoinLayer(jl)
                        jo.setJoinFieldName(joins[j]['join_field'])
                        jo.setTargetFieldName(joins[j]['target_field'])
                        jo.setJoinFieldNamesSubset(joins[j]['joined_fields'])
                        jo.setUsingMemoryCache(joins[j]['memory_cache'])
                        jo.setPrefix(joins[j]['prefix'])

                        qlayer.addJoin(jo)

            self.writeText('Aguarde a contagem dos elementos em cada camada, por favor...')

            root = QgsProject.instance().layerTreeRoot()
            for child in root.children():
                if isinstance(child, QgsLayerTreeGroup):
                    # print ('- group: ' + child.name())
                    self.get_group_layers(child)
                elif isinstance(child, QgsLayerTreeLayer):
                    child.setCustomProperty("showFeatureCount", True)
                    # print ('- layer: ' + child.name())

            taGroupNode = root.findGroup( 'Tabelas Auxiliares' )
            if ( taGroupNode ):
                taGroupNode.setExpanded(False)

            self.writeText('Tarefas terminadas')
        elif (
            self.exportLayersProcess.outFormat == 'GeoPackage'
            and self.exportLayersProcess.gpkg_path
        ):
            self.writeText('A construir projeto QGIS no GeoPackage...')
            build_and_embed_recart_project(
                self.exportLayersProcess.gpkg_path,
                self.exportLayersProcess.layerList,
                self.exportLayersProcess.vrs,
                self.exportLayersProcess.exportSrsId,
                self.writeText,
                self.exportLayersProcess.exported_tables,
            )
            self.writeText('Tarefas terminadas')

    def layer_styles_output_path(self):
        """``layer_styles.sql`` directly in the selected temporary folder."""
        temp_dir = self.mQgsFileWidget.filePath()
        if not temp_dir:
            return None
        if self.vrsCombo.currentText() not in ('v1.1.2', 'v2.0.1', 'v2.0.2'):
            return None
        return os.path.join(temp_dir, 'layer_styles.sql')

    def doExportLayerStyles(self):
        if not self.conString or self.postgisUtils is None:
            self.writeText(
                '[Aviso] Ligação inválida — usar Carregar para ligar à base de dados.'
            )
            return

        vrs = self.vrsCombo.currentText()
        if vrs == 'Desconhecida':
            self.writeText('[Aviso] Versão da base de dados desconhecida.')
            return

        if not self.mQgsFileWidget.filePath():
            self.writeText('[Aviso] Indique a pasta temporária.')
            return

        output_path = self.layer_styles_output_path()
        if not output_path:
            self.writeText('[Aviso] Versão inválida para exportar estilos.')
            return

        schema = str(self.schemaName.currentText())
        from .layer_styles_maintenance import (
            check_layer_styles_export_permissions,
            list_layer_styles_in_database,
        )
        from .layer_styles_save import (
            layer_styles_not_in_project,
            layers_for_style_export,
        )

        to_save, _skipped_preview = layers_for_style_export(schema_filter=schema)
        if not to_save:
            self.writeText(
                "[Aviso] Não há camadas PostGIS no projeto QGIS. "
                'Use "Carregar camadas no QGIS" antes de exportar estilos.'.format(
                    schema
                )
            )
            return

        allowed, privileges, missing = check_layer_styles_export_permissions(
            self.postgisUtils
        )
        if not allowed:
            self.writeText(
                "[Aviso] Exportar estilos requer permissões em falta: {}.".format(
                    "; ".join(missing)
                )
            )
            return

        db_styles = list_layer_styles_in_database(self.postgisUtils)
        orphans = layer_styles_not_in_project(db_styles, to_save)
        if orphans:
            self.writeText(
                "[Aviso] {} estilo(s) em public.layer_styles não têm camada "
                "correspondente no projeto e serão perdidos:".format(len(orphans))
            )
            preview_limit = 40
            for item in orphans[:preview_limit]:
                self.writeText(
                    "  - {table} ({geom})".format(
                        table=item["table"],
                        geom=item["geom"]
                    )
                )
            if len(orphans) > preview_limit:
                self.writeText(
                    "  ... e mais {}.".format(len(orphans) - preview_limit)
                )

        conn_name = self.connCombo.currentText()
        orphan_note = ""
        if orphans:
            orphan_note = (
                "\n\n{0} estilo(s) na base não estão representados no projeto "
                "e desaparecem após o DELETE."
            ).format(len(orphans))
        msg = (
            "Esta operação apaga todos os registos em public.layer_styles na base de dados "
            "ligada, grava os estilos das camadas PostGIS "
            "do projeto nessa tabela ({1} camada(s)) e exporta para:\n\n{2}"
            "{3}\n\nLigação: {4}\n\nContinuar?"
        ).format(
            schema, len(to_save), output_path, orphan_note, conn_name
        )
        answer = QMessageBox.question(
            self,
            "Exportar estilos",
            msg,
            QMessageBox.StandardButton.Yes | QMessageBox.StandardButton.No,
            QMessageBox.StandardButton.No,
        )
        if answer != QMessageBox.StandardButton.Yes:
            return

        from .layer_styles_maintenance import (
            clear_layer_styles,
            ensure_layer_styles_table,
        )
        from .layer_styles_save import save_project_layer_styles

        self.exportStylesBtn.setEnabled(False)
        self.progressBar.setVisible(True)
        self.progressBar.setRange(0, 0)

        try:
            self.writeText("A preparar public.layer_styles...")
            ensure_layer_styles_table(self.postgisUtils)
            clear_layer_styles(self.postgisUtils)
            self.writeText("A gravar estilos das camadas no projeto...")
            saved, skipped, errors = save_project_layer_styles(schema_filter=schema)
            self.writeText("Gravadas {} camada(s).".format(saved))
            # if skipped:
            #     self.writeText("Ignoradas {} camada(s).".format(len(skipped)))
            #     for name in skipped[:20]:
            #         self.writeText("  - {}".format(name))
            #     if len(skipped) > 20:
            #         self.writeText("  ...")
            for err in errors:
                self.writeText("[Erro] {}".format(err))

            self.layerStylesExportProcess = UpdateLayerStylesExportProcess(
                self.postgisUtils, output_path
            )
            self.layerStylesExportProcess.signal.connect(self.writeText)
            self.layerStylesExportProcess.finished.connect(
                self.finishedExportLayerStyles
            )
            self.layerStylesExportProcess.start()
        except Exception as exc:
            self.writeText("[Erro] {}".format(exc))
            self.finishedExportLayerStyles()

    def finishedExportLayerStyles(self):
        self.progressBar.setVisible(False)
        self.exportStylesBtn.setEnabled(True)


class UpdateLayerStylesExportProcess(QThread):
    signal = pyqtSignal('PyQt_PyObject')

    def __init__(self, postgis_utils, output_path):
        QThread.__init__(self)
        self.postgis_utils = postgis_utils
        self.output_path = output_path

    def write(self, text):
        self.signal.emit(text)

    def run(self):
        from .layer_styles_maintenance import export_layer_styles_from_connection

        try:
            self.write("A exportar layer_styles.sql...")
            row_count = export_layer_styles_from_connection(
                self.postgis_utils, self.output_path
            )
            self.write(
                "Exportadas {} linha(s) para {}".format(
                    row_count, self.output_path
                )
            )
        except Exception as exc:
            self.write("[Erro] {}".format(exc))


class LoadLayersProcess(QThread):
    signal = pyqtSignal('PyQt_PyObject')

    def __init__(self, conString, schema):
        QThread.__init__(self)

        self.conString = conString
        self.schema = schema

    def write(self, text):
        self.signal.emit(text)

    def run(self):
        try:
            self.write("A carregar camadas da fonte de dados...")
            # self.write(self.conString)
            gdal.UseExceptions()
            self.dataSource = gdal.OpenEx('PG:'+self.conString, gdal.OF_VECTOR, open_options=[
                'SCHEMAS='+self.schema, 'LIST_ALL_TABLES=YES'])
            if self.dataSource is None:
                raise ValueError('Não foi possível carregar a fonte de dados')

            self.findVersion()

            self.write('[Sucesso] Camadas carregadas')
        except Exception as e:
            self.write("[Erro -1]")
            self.write(("\tException: {}".format(e)))

    def findVersion(self):
        self.vrs = ''

        if self.dataSource is None:
            raise ValueError('Erro a obter a versão da base de dados')
        else:
            mun = self.dataSource.GetLayerByName('concelho')
            if mun is not None:
                self.vrs = 'v1.1.2'
                self.write('Versão da base de dados: {}'.format(self.vrs))
            else:
                cl = self.dataSource.GetLayerByName('valor_construcao_linear')
                feat = cl.GetNextFeature()
                while feat:
                    if feat['identificador'] == '1':
                        self.vrs = 'v2.0.1'
                        self.write('Versão da base de dados: {}'.format(self.vrs))
                        break

                    feat = cl.GetNextFeature()

                if not self.vrs:
                    self.vrs = 'v2.0.2'
                    self.write('Versão da base de dados: {}'.format(self.vrs))

class ExportLayersProcess(QThread):
    signal = pyqtSignal('PyQt_PyObject')
    addLayer = pyqtSignal('PyQt_PyObject', 'PyQt_PyObject', 'PyQt_PyObject',
                          'PyQt_PyObject', 'PyQt_PyObject')

    def __init__(self, connection, schema, datasource, layerList, outFormat, outEncoding, outDir, exportAlias, srsid, vrs, postgisUtils, loadQGIS=False, fileName=None):
        QThread.__init__(self)

        self.conn = connection
        self.schema = schema
        self.datasource = datasource
        self.layerList = layerList
        self.outFormat = outFormat
        self.outEncoding = outEncoding
        self.outDir = outDir
        self.exportAlias = exportAlias
        self.exportSrsId = srsid
        self.vrs = vrs
        self.postgisUtils = postgisUtils
        self.loadQGIS = loadQGIS
        self.fileName = fileName

        if not self.outDir:
            self.outDir = str(Path.home())

        self.flatLayers = recartStructure[self.vrs]
        self.fieldMap = fieldNameMap
        self.gpkg_path = None
        self.exported_tables = []

    def write(self, text):
        self.signal.emit(text)

    def run(self):
        try:
            if self.loadQGIS:
                self.exportQGISProject()
            elif self.outFormat == 'GeoPackage':
                self.exportGeoPackage()
            elif self.outFormat == 'GeoJSON':
                self.exportGeoJSON()
            elif self.outFormat == 'Shapefile':
                self.exportShapefile()
            else:
                raise ValueError('Formato de exportação desconhecido')

            self.write('Processo exportação terminado')
        except Exception as e:
            self.write("[Erro -2]")
            self.write(("\tException: {}".format(str(e))))

    def ensure_aux_views(self):
        """Create aux label views in PostGIS when the user has CREATE on the schema."""
        bp = os.path.dirname(os.path.realpath(__file__))
        if (
            self.postgisUtils is None
            or self.schema not in self.postgisUtils.permissions
            or self.postgisUtils.permissions[self.schema].get('create') is not True
        ):
            self.write(
                'Aviso: o utilizador não tem permissões para criar views auxiliares na base de dados')
            return False

        try:
            self.actconn = self.postgisUtils.get_or_create_connection()
            with open(bp + '/convert/processing/aux_views.sql', encoding='utf-8') as av_file:
                av_src = av_file.read()
                views = re.sub(r"{schema}", self.schema, av_src)
                self.postgisUtils.run_query_with_conn(self.actconn, views, None, True)
            return True
        except Exception as e:
            self.write('Erro a criar views auxiliares: \'' + str(e) + '\'')
            return False

    def get_group_layers(self, group):
        # print('- group: ' + group.name())
        for child in group.children():
            if isinstance(child, QgsLayerTreeGroup):
                # print('  - group: ' + child.name())
                self.get_group_layers(child)
            else:
                child.setCustomProperty("showFeatureCount", True)
                # print('  - layer: ' + child.name())

    def exportQGISProject(self):
        exportedLayers = {}

        # qstyles = QgsStyle.defaultStyle()
        # before = qstyles.symbolNames()
        # qstyles.importXml('carttop.xml')
        # after = qstyles.symbolNames()
        # mystyles = list(set(after) - set(before))
        # for s in mystyles:
        #     qstyles.addFavorite(QgsStyle.StyleEntity.SymbolEntity, s)

        # Injetar layer_styles.sql na BD

        bp = os.path.dirname(os.path.realpath(__file__))
        if self.schema in self.postgisUtils.permissions and self.postgisUtils.permissions[self.schema]['create'] is True:
            try:
                self.actconn = self.postgisUtils.get_or_create_connection()
                with open(bp + '/convert/processing/{0}/layer_styles.sql'.format(self.vrs), encoding='utf-8') as pp_file:
                    pp_src = pp_file.read()
                    styles = re.sub(r"{schema}", self.schema, pp_src)
                    self.postgisUtils.run_query_with_conn(self.actconn, styles)
            except Exception as e:
                self.write(
                    'Erro a inserir os estilos em base de dados: \'' + str(e) + '\'')

            try:
                self.actconn = self.postgisUtils.get_or_create_connection()
                with open(bp + '/convert/processing/aux_views.sql', encoding='utf-8') as av_file:
                    av_src = av_file.read()
                    views = re.sub(r"{schema}", self.schema, av_src)
                    self.postgisUtils.run_query_with_conn(self.actconn, views, None, True)
            except Exception as e:
                self.write(
                    'Erro a criar views auxiliares: \'' + str(e) + '\'')
        else:
            self.write(
                'Aviso: o utilizador não tem permissões para criar estilos e views auxiliares na base de dados')


        layer_was_added_spy = QSignalSpy(QgsProject.instance().layerWasAdded)
        # layers_added_spy = QSignalSpy(QgsProject.instance().layersAdded)

        nlayers = 0
        
        for slayer in self.layerList:
            if slayer not in exportedLayers:
                if len(displayList[slayer]["geom"]) > 0:
                    for gt in displayList[slayer]["geom"]:
                        ln = displayList[slayer]["alias"] if len(
                            displayList[slayer]["geom"]) == 1 else displayList[slayer]["alias"] + " (" + gt + ")"
                        con = self.conn
                        con = con + " srid=" + str(self.exportSrsId) + " type=" + gt
                        con = con + " table='" + self.schema + \
                            "'.'" + slayer + "' (geometria) sql="
                        self.addLayer.emit(
                            displayList[slayer]["name"], con, ln, slayer, displayList[slayer]["index"])
                        nlayers = nlayers + 1
                else:
                    con = self.conn
                    con = con + " table='" + self.schema + "'.'" + slayer + "'"
                    self.addLayer.emit(
                        displayList[slayer]["name"], con, displayList[slayer]["alias"], slayer, displayList[slayer]["index"])
                    nlayers = nlayers + 1

                exportedLayers[slayer] = 1
                self.write('[Sucesso] Camada \'' + slayer + '\' exportada')

                rTables = self.getRefTables(slayer)
                for tb in rTables:
                    if tb not in exportedLayers:
                        qlayer = self.conn + " table='" + self.schema + "'.'" + tb + "'"
                        self.addLayer.emit("Tabelas Auxiliares", qlayer, tb, "default", 0)
                        nlayers = nlayers + 1

                        exportedLayers[tb] = 1
                        self.write('\tTabela \'' + tb + '\' exportada')

        self.addLayer.emit("Tabelas Auxiliares",
                           self.conn + " key='edificio_id' table='" + self.schema + "'.'ls_edificio_label_view'",
                           'ls_edificio_label_view', "default", 0)
        self.addLayer.emit("Tabelas Auxiliares",
                           self.conn + " key='areas_artificializadas_id' table='" + self.schema + "'.'ls_areas_artificializadas_label_view'",
                           'ls_areas_artificializadas_label_view', "default", 0)
        self.addLayer.emit("Tabelas Auxiliares",
                           self.conn + " key='seg_via_rodov_id' table='" + self.schema + "'.'ls_seg_via_rodov_label_view'",
                           'ls_seg_via_rodov_label_view', "default", 0)
        self.addLayer.emit("Tabelas Auxiliares",
                           self.conn + " key='seg_via_ferrea_id' table='" + self.schema + "'.'ls_seg_via_ferrea_label_view'",
                           'ls_seg_via_ferrea_label_view', "default", 0)

        # Wait for loading all layers... 30 seg. maximum
        # self.write('Aguarde o carregamento das camadas, por favor...')
        # timeout = 30
        # while len(layer_was_added_spy) < nlayers and timeout > 0:
        #     timeout = timeout - 1
        #     time.sleep(1)

        # project = QgsProject.instance()
        # manager = project.relationManager()
        # relations = manager.relations()
        # layers = QgsProject.instance().mapLayers()

        # self.write('Aguarde a análise das relações, por favor...')
        # rels = manager.discoverRelations( relations.values(), layers.values() )
        # self.write( "Relações encontradas: {}".format( len(rels) ) )

        # for rel in rels:
        #     # if rel.name().startswith('valor_zona'):
        #     manager.addRelation(rel)
        #     # print(rel.name(), rel.referencedLayer().name(), rel.referencingLayer().name())
        #     layer = rel.referencingLayer()
        #     fields = layer.fields()
        #     field = fields[ rel.referencingFields()[0] ]
        #     field_idx = fields.indexOf(field.name())
        #     config = {
        #         'Relation': rel.id(),
        #         'ShowOpenFormButton': False
        #     }
        #     widget_setup = QgsEditorWidgetSetup('RelationReference',config)
        #     layer.setEditorWidgetSetup(field_idx, widget_setup)
        #     # print( "Camada {} configurada com base na relação".format( layer.name() ) )

        # self.write('Aguarde a contagem dos elementos em cada camada, por favor...')

        # root = QgsProject.instance().layerTreeRoot()
        # for child in root.children():
        #     if isinstance(child, QgsLayerTreeGroup):
        #         # print ('- group: ' + child.name())
        #         self.get_group_layers(child)
        #     elif isinstance(child, QgsLayerTreeLayer):
        #         child.setCustomProperty("showFeatureCount", True)
        #         # print ('- layer: ' + child.name())

        # taGroupNode = root.findGroup( 'Tabelas Auxiliares' )
        # taGroupNode.setExpanded(False)

    def exportGeoPackage(self):
        exportedLayers = {}
        filename = f'{self.fileName}.gpkg' if self.fileName else 'export.gpkg'
        self.gpkg_path = os.path.join(self.outDir, filename)
        driver = gdal.GetDriverByName('GPKG')
        if os.path.isfile(self.gpkg_path):
            driver.Delete(self.gpkg_path)
        outdata = driver.Create(self.gpkg_path, 0, 0, 0, gdal.GDT_Unknown)
        # Defer spatial indexes until after FK rebuild (avoids rtree housekeeping)
        copy_opts = ['SPATIAL_INDEX=NO']

        self.write('A exportar para {}'.format(self.gpkg_path))

        for slayer in self.layerList:
            if slayer not in exportedLayers:
                self.write('A exportar a camada {}'.format(slayer))
                layertogo = self.datasource.GetLayerByName(slayer)
                if layertogo:
                    outdata.CopyLayer(layertogo, slayer, copy_opts)
                    exportedLayers[slayer] = 1
                    rTables = self.getRefTables(slayer)
                    for tb in rTables:
                        if tb not in exportedLayers:
                            self.write('A exportar a tabela {}'.format(tb))
                            tabletogo = self.datasource.GetLayerByName(tb)
                            if tabletogo:
                                outdata.CopyLayer(tabletogo, tb, copy_opts)
                                exportedLayers[tb] = 1

        # Label views exist only to join names onto edificio, areas
        # artificializadas and via segments. Copying them for any other
        # selection reads one row per feature in those tables.
        views_needed = [
            view for view in label_views_for_export(exportedLayers)
            if view not in exportedLayers
        ]
        pg_ds = None
        try:
            if views_needed:
                self.ensure_aux_views()
                gdal.UseExceptions()
                pg_ds = gdal.OpenEx(
                    'PG:' + self.conn, gdal.OF_VECTOR,
                    open_options=['SCHEMAS=' + self.schema, 'LIST_ALL_TABLES=YES'])
                for view in views_needed:
                    self.write('A exportar a view de etiquetas {}'.format(view))
                    view_layer = None
                    if pg_ds is not None:
                        view_layer = pg_ds.GetLayerByName(view)
                    if view_layer is None:
                        view_layer = self.datasource.GetLayerByName(view)
                    if view_layer:
                        if copy_layer_as_attributes(
                                view_layer, outdata, view, self.write):
                            exportedLayers[view] = 1
                        else:
                            self.write(
                                "[Aviso] View de etiquetas '{}' não foi exportada".format(view))
                    else:
                        self.write(
                            "[Aviso] View de etiquetas '{}' não disponível para exportação".format(view))
        except Exception as e:
            self.write("[Aviso] Não foi possível exportar views de etiquetas: {}".format(e))
        finally:
            pg_ds = None
            outdata = None

        self.exported_tables = list(exportedLayers.keys())

        # Persist PostgreSQL FKs into the GPKG (SQLite FKs) for QGIS discoverRelations
        exported_set = set(self.exported_tables)
        try:
            if self.postgisUtils is None:
                self.write('[Aviso] Sem ligação PostGIS para ler foreign keys')
            else:
                fks = self.postgisUtils.list_foreign_keys(self.schema)
                fks = [
                    fk for fk in fks
                    if fk['src_table'] in exported_set and fk['dst_table'] in exported_set
                ]
                self.write('Foreign keys PostgreSQL aplicáveis ao GPKG: {}'.format(len(fks)))
                write_gpkg_relationships(self.gpkg_path, fks, self.write)
        except Exception as e:
            self.write(
                "[Aviso] Não foi possível gravar foreign keys no GeoPackage: {}".format(e))

        create_gpkg_spatial_indexes(self.gpkg_path, self.write)

    def getRefTables(self, layer):
        aux = []
        if layer in self.flatLayers:
            for l in self.flatLayers[layer]['ligs']:
                if l[0] is not None:
                    aux.append(l[0])
                    # if l[1] is not None:
                    if l[1] is not None and l[1] not in self.flatLayers:
                        aux.append(l[1])
                    for ll in l[3]:
                        if ll[0] is not None:
                            aux.append(ll[0])
                            # if ll[1] is not None and '.' not in ll[1]:
                            if ll[1] is not None and ll[1] not in self.flatLayers and '.' not in ll[1]:
                                aux.append(ll[1])
                else:
                    aux.append(l[1][:-3])

                for rf in l[3]:
                    aux.append(rf[0])
            for r in self.flatLayers[layer]['refs']:
                aux.append(r)

        return aux

    def getLayerSQL(self, layer):
        sql = ''
        if layer in self.flatLayers:
            sql = 'select ' + \
                ', '.join(
                    [str(layer + '.')+f for f in self.flatLayers[layer]['fields']])

            for ref in self.flatLayers[layer]['refs']:
                sql += ', string_agg(distinct ' + ref + \
                    '.descricao, \'|\') as "' + ref + '"'

            for lig in self.flatLayers[layer]['ligs']:
                if lig[1] in self.layerList or lig[2] is True:
                    lk = lig[1] if lig[0] is not None else lig[1][:-3]
                    if lk in self.fieldMap:
                        for fm in self.fieldMap[lk].keys():
                            if fm.startswith(lk):
                                sql += ', string_agg(' + fm + '::varchar, \'|\') as "' + \
                                    self.fieldMap[lk][fm] + '"'
                        for rf in lig[3]:
                            if rf[0].startswith("lig_"):
                                sql += ', string_agg(distinct ' + rf[1] + \
                                    '.descricao, \'|\') as "' + rf[2] + '"'
                            else:
                                sql += ', string_agg(distinct ' + rf[0] + \
                                    '.descricao, \'|\') as "' + rf[1] + '"'
                    elif lig[1] is None and lig[0] in self.fieldMap:
                        for fm in self.fieldMap[lig[0]].keys():
                            sql += ', string_agg(distinct ' + fm + '::varchar, \'|\') as "' + \
                                self.fieldMap[lig[0]][fm] + '"'

            sql += ' from ' + layer

            for ref in self.flatLayers[layer]['refs']:
                sql += ' left join ' + \
                    ref + ' on ' + layer + '.'+ref+'=' + \
                    ref + '.identificador'

            for lig in self.flatLayers[layer]['ligs']:
                if lig[1] in self.layerList or lig[2] is True:
                    if lig[0] is not None:
                        sql += ' left join ' + \
                            lig[0] + ' on ' + layer + '.identificador=' + \
                            lig[0] + '.' + layer + '_id'
                        if lig[1] is not None:
                            sql += ' left join ' + \
                                lig[1] + ' on ' + lig[0] + '.' + lig[1] + \
                                '_id=' + lig[1] + '.identificador'
                    else:
                        sql += ' left join ' + \
                            lig[1][:-3] + ' on ' + layer + '.' + lig[1] + '=' + \
                            lig[1][:-3] + '.identificador'

                    for rf in lig[3]:
                        if rf[0].startswith("lig_"):
                            lk = lig[1] if not lig[1].endswith(
                                '_id') else lig[1][:-3]
                            sql += ' left join ' + \
                                rf[0] + ' on ' + lk + '.identificador=' + \
                                rf[0] + '.' + lk + '_id'
                            sql += ' left join ' + \
                                rf[1] + ' on ' + rf[0] + '.' + rf[1] + \
                                '_id=' + rf[1] + '.identificador'
                        else:
                            lk = lig[1] if lig[0] is not None else lig[1][:-3]
                            sql += ' left join ' + \
                                rf[0] + ' on ' + lk + '.'+rf[0]+'=' + \
                                rf[0] + '.identificador'

            sql += ' group by ' + layer + '.identificador'

        return sql

    def exportGeoJSON(self):
        driver = gdal.GetDriverByName('GeoJson')
        dest_srs = osr.SpatialReference()
        dest_srs.ImportFromEPSG(3763)

        for slayer in self.layerList:
            sql = self.getLayerSQL(slayer)

            try:
                datas = self.datasource.ExecuteSQL(sql)
            except Exception as e:
                self.write(
                    '[Erro]: Estrutura de dados inesperada ao exportar camada \'' + slayer + '\'')
                self.write(str(e))
                continue

            if datas is None:
                continue

            if not isinstance(datas, ogr.Layer):
                self.write(
                    '[Erro]: Estrutura de dados inesperada ao exportar camada \'' + slayer + '\'')
                continue

            outdata = driver.Create(
                self.outDir+'/'+slayer+'.geojson', 0, 0, 0, gdal.GDT_Unknown)
            outdata.CopyLayer(datas, slayer)

    def copy_layer_fields(self, datas, srslayer, outLayer):
        ofeat_defn = datas.GetLayerDefn()
        for ofi in range(ofeat_defn.GetFieldCount()):
            ofd = ofeat_defn.GetFieldDefn(ofi)
            name = ofd.GetNameRef()
            if name in self.fieldMap[srslayer]:
                name = self.fieldMap[srslayer][name]

            ofield_defn = ogr.FieldDefn(name, ofd.GetType())
            err = outLayer.CreateField(ofield_defn)
            # print('err' + str(err))

    # check
    def copy_feature_fields(self, datasrs, srsLayer, outLayer, feat):
        ofeat_defn = datasrs.GetLayerDefn()
        outFeature = ogr.Feature(outLayer.GetLayerDefn())
        outFeature.SetGeometry(feat.GetGeometryRef())
        for ofi in range(ofeat_defn.GetFieldCount()):
            ofd = ofeat_defn.GetFieldDefn(ofi)
            name = ofd.GetNameRef()
            if name in self.fieldMap[srsLayer]:
                name = self.fieldMap[srsLayer][name]
            outFeature.SetField(name, feat[ofd.GetNameRef()])
        outLayer.CreateFeature(outFeature)

    def exportShapefile(self):
        driver = gdal.GetDriverByName('ESRI Shapefile')

        oLayer = False
        for slayer in self.layerList:
            cLayer = False
            if slayer in self.flatLayers:
                dest_srs = osr.SpatialReference()
                dest_srs.ImportFromEPSG(3763)
                outLayers = {
                    'name': self.outDir+'/'+slayer,
                    'srs': dest_srs,
                    'pt_features': [],
                    'pl_features': [],
                    'ln_features': [],
                    'ng_features': []
                }

                sql = 'select ' + \
                    ', '.join(
                        [str(slayer + '.')+f for f in self.flatLayers[slayer]['fields']])

                for ref in self.flatLayers[slayer]['refs']:
                    sql += ', string_agg(distinct ' + ref + \
                        '.descricao, \'|\') as "' + ref + '"'

                for lig in self.flatLayers[slayer]['ligs']:
                    if lig[1] in self.layerList or lig[2] is True:
                        lk = lig[1] if lig[0] is not None else lig[1][:-3]
                        if lk in self.fieldMap:
                            for fm in self.fieldMap[lk].keys():
                                if fm.startswith(lk):
                                    sql += ', string_agg(' + fm + '::varchar, \'|\') as "' + \
                                        self.fieldMap[lk][fm] + '"'
                            for rf in lig[3]:
                                if rf[0].startswith("lig_"):
                                    sql += ', string_agg(distinct ' + rf[1] + \
                                        '.descricao, \'|\') as "' + rf[2] + '"'
                                else:
                                    sql += ', string_agg(distinct ' + rf[0] + \
                                        '.descricao, \'|\') as "' + rf[1] + '"'
                        elif lig[1] is None and lig[0] in self.fieldMap:
                            for fm in self.fieldMap[lig[0]].keys():
                                sql += ', string_agg(distinct ' + fm + '::varchar, \'|\') as "' + \
                                    self.fieldMap[lig[0]][fm] + '"'

                sql += ' from ' + slayer

                for ref in self.flatLayers[slayer]['refs']:
                    sql += ' left join ' + \
                        ref + ' on ' + slayer + '.'+ref+'=' + \
                        ref + '.identificador'

                for lig in self.flatLayers[slayer]['ligs']:
                    if lig[1] in self.layerList or lig[2] is True:
                        if lig[0] is not None:
                            sql += ' left join ' + \
                                lig[0] + ' on ' + slayer + '.identificador=' + \
                                lig[0] + '.' + slayer + '_id'
                            if lig[1] is not None:
                                sql += ' left join ' + \
                                    lig[1] + ' on ' + lig[0] + '.' + lig[1] + \
                                    '_id=' + lig[1] + '.identificador'
                        else:
                            sql += ' left join ' + \
                                lig[1][:-3] + ' on ' + slayer + '.' + lig[1] + '=' + \
                                lig[1][:-3] + '.identificador'

                        for rf in lig[3]:
                            if rf[0].startswith("lig_"):
                                lk = lig[1] if not lig[1].endswith(
                                    '_id') else lig[1][:-3]
                                sql += ' left join ' + \
                                    rf[0] + ' on ' + lk + '.identificador=' + \
                                    rf[0] + '.' + lk + '_id'
                                sql += ' left join ' + \
                                    rf[1] + ' on ' + rf[0] + '.' + rf[1] + \
                                    '_id=' + rf[1] + '.identificador'
                            else:
                                lk = lig[1] if lig[0] is not None else lig[1][:-3]
                                sql += ' left join ' + \
                                    rf[0] + ' on ' + lk + '.'+rf[0]+'=' + \
                                    rf[0] + '.identificador'

                sql += ' group by ' + slayer + '.identificador'
                # self.write(sql)

                try:
                    datas = self.datasource.ExecuteSQL(sql)
                except Exception as e:
                    self.write(
                        '[Erro]: Estrutura de dados inesperada ao exportar camada \'' + slayer + '\'')
                    self.write(str(e))
                    continue

                if not isinstance(datas, ogr.Layer):
                    self.write(
                        '[Erro]: Estrutura de dados inesperada ao exportar camada \'' + slayer + '\'')
                    continue

                feat = datas.GetNextFeature()
                while feat is not None:
                    # print(feat.ExportToJson())
                    if feat.GetGeometryRef() is None:
                        outLayers['ng_features'].append(feat)
                    elif feat.GetGeometryRef().GetGeometryType() == 1 or feat.GetGeometryRef().GetGeometryType() == -2147483647:  # POINT or Point25D
                        outLayers['pt_features'].append(feat)
                    elif feat.GetGeometryRef().GetGeometryType() == 3 or feat.GetGeometryRef().GetGeometryType() == 6 or feat.GetGeometryRef().GetGeometryType() == -2147483645:  # POLIGON or MULTIPOLYGON or Polygon25D
                        outLayers['pl_features'].append(feat)
                    elif feat.GetGeometryRef().GetGeometryType() == 2 or feat.GetGeometryRef().GetGeometryType() == -2147483646:  # LINE or LineString25D
                        outLayers['ln_features'].append(feat)
                    else:
                        print('unsupported geometry type:')
                        print(feat.GetGeometryRef().GetGeometryType())
                    feat = datas.GetNextFeature()
                feat = None

                if len(outLayers['pt_features']) > 0:
                    oLayer = True
                    cLayer = True
                    outdata = driver.Create(
                        self.outDir+'/'+slayer+'_point.shp', 0, 0, 0, gdal.GDT_Unknown)
                    outLayer = outdata.CreateLayer(
                        slayer+'_point', dest_srs, 1, options=['ENCODING='+self.outEncoding])
                    self.copy_layer_fields(datas, slayer, outLayer)
                    for feat in outLayers['pt_features']:
                        self.copy_feature_fields(datas, slayer, outLayer, feat)

                if len(outLayers['pl_features']) > 0:
                    oLayer = True
                    cLayer = True
                    outdata = driver.Create(
                        self.outDir+'/'+slayer+'_polygon.shp', 0, 0, 0, gdal.GDT_Unknown)
                    outLayer = outdata.CreateLayer(
                        slayer+'_polygon', dest_srs, 3, options=['ENCODING='+self.outEncoding])
                    self.copy_layer_fields(datas, slayer, outLayer)
                    for feat in outLayers['pl_features']:
                        self.copy_feature_fields(datas, slayer, outLayer, feat)

                if len(outLayers['ln_features']) > 0:
                    oLayer = True
                    cLayer = True
                    outdata = driver.Create(
                        self.outDir+'/'+slayer+'_line.shp', 0, 0, 0, gdal.GDT_Unknown)
                    outLayer = outdata.CreateLayer(
                        slayer+'_line', dest_srs, 2, options=['ENCODING='+self.outEncoding])
                    self.copy_layer_fields(datas, slayer, outLayer)
                    for feat in outLayers['ln_features']:
                        self.copy_feature_fields(datas, slayer, outLayer, feat)

                if len(outLayers['ng_features']) > 0:
                    oLayer = True
                    cLayer = True
                    outdata = driver.Create(
                        self.outDir+'/'+slayer+'_noGeom.shp', 0, 0, 0, gdal.GDT_Unknown)
                    outLayer = outdata.CreateLayer(
                        slayer+'_noGeom', dest_srs, 0, options=['ENCODING='+self.outEncoding])
                    self.copy_layer_fields(datas, slayer, outLayer)
                    for feat in outLayers['ng_features']:
                        self.copy_feature_fields(datas, slayer, outLayer, feat)

            if cLayer is not True:
                self.write(
                    '[Aviso] Não foram encontrados elementos para a camada \'' + slayer + '\'')
            else:
                self.write('[Sucesso] Camada \'' + slayer + '\' exportada')

        if self.exportAlias is True:
            with open(self.outDir+'/alias.json', "w") as alias_file:
                alias_file.write(json.dumps(
                    self.fieldMap, indent=4, ensure_ascii=False))

        if oLayer is not True:
            self.write('[Aviso] Não foram encontradas camadas válidas')
