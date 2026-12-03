# Editar estilos do plugin

Os estilos das camadas Recart estão em `plugin/convert/processing/<versão>/layer_styles.sql`. O plugin injeta este SQL na base de dados PostGIS e usa o QML no projeto GeoPackage.

Há um ficheiro por versão CartTop (`v1.1.2`, `v2.0.1`, `v2.0.2`). Apenas se deve editar estilos a partir de um projeto da **mesma** versão.

## 1. Abrir o projeto

Com o RecartDGT, abrir **CartTop para QGIS**, ligar à base de dados PostGIS desejada e clicar no botão **Carregar**. De seguida, carregar no QGIS todas as camadas (botão **Carregar camadas no QGIS**).

## 2. Alterar no QGIS

Editar simbologia, etiquetas e o resto do estilo nas camadas.

## 3. Exportar estilos

Na secção **Operações**, indicar a **Pasta temporária** e clicar **Exportar estilos**. É obrigatório ter as camadas CartTop já carregadas no projeto QGIS (**Carregar camadas no QGIS**).

O ficheiro é gravado como `{pasta temporária}/layer_styles.sql`.

Requer permissões em `public.layer_styles` (`DELETE`, `INSERT`, `UPDATE`, `SELECT`); se a tabela não existir, `CREATE` no esquema `public`.

Esta operação executa na base de dados ligada:

- apaga **todos** os registos em `public.layer_styles`;
- grava os estilos das camadas **PostGIS do projeto QGIS** que pertencem ao esquema seleccionado;
- exporta o ficheiro SQL.

## 4. Integrar no repositório

Copiar `layer_styles.sql` da pasta temporária para `plugin/convert/processing/<versão>/layer_styles.sql`, incluir também qualquer novo ficheiro svg em `plugin/svg/simbolos`. Num novo branch Git, rever o diff, fazer commit, push e publicar o plugin conforme o processo habitual.
