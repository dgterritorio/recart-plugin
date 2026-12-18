# Regras de validação

Quando se executa a validação no plugin a função `validation.do_validation` percorre os registos da tabela `validation.rules` (ou `validation.rules_area` no caso de se estar a executar por secções) e executa o código SQL associado. Este código pode estar completamente descrito nos atributos `query` desta tabela ou conter chamadas a funções definidas no schema `validation` (nesse caso as funções correspondentes seguem a nomenclatura `<ruleCode>_validation`, i.e.: `re4_10_validation`).

As regras definidas neste plugin são as seguintes:

Quando existem erros, estes são normalmente guardados no schema `errors`, numa tabela com o padrão `errors.{entidade}_{codigo}` (onde `entidade` corresponde ao atributo `entity` em `validation.rules` e `codigo` ao atributo `code`). A função `validation.do_validation` cria e preenche essa tabela quando o atributo `report` está definido. Algumas regras utilizam funções dedicadas com nomenclatura própria ou a tabela partilhada `errors.erros_3d` (com coluna `rule_code`).


| Código      | Descrição                                                                                           | Propósito                                                                                                                                                                                                                                                                                                                                                                                                                  | Tabela(s) de erros |
| ----------- | --------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------ |
| `rg_1`      | Dimensão mínima dos polígonos | Valida a área mínima dos registos em tabelas com geometria do tipo polígono utilizando a função `st_area` (NdD1: 4 m²; NdD2: 20 m²). | `errors.{tabela}_rg_1` (polígonos por entidade) |
| `rg_2`      | Dupla geometria ponto e polígono | Valida que em entidades que podem ser representadas com geometria ponto ou geometria polígono a área mínima calculada pela função `st_area` não é inferior aos seguintes valores (NdD1: 4 m²; NdD2: 20 m²). | `errors.{tabela}_rg_2` (ex.: `edificio`, `constru_polig`, …) |
| `rg_3`      | Tolerância de conetividade | A tolerância de conetividade é 0. Verifica a existência de extremos quase coincidentes (`0 < ST_3DDistance < 0.2 m` em NdD1; `0 < ST_3DDistance < 1 m` em NdD2) nas tabelas `seg_via_rodov`, `via_rodov_limite`, `seg_via_ferrea`, `curva_de_nivel` e `curso_de_agua_eixo`. | `errors.descontinuidades_rg_3` |
| `rg_4_1`    | Consistência tridimensional (Parte 1 - Altimetria) | Valida que a distância para cada ponto cotado em relação à curva de nível mais próxima é inferior aos valores limite (NdD1: 2 m; NdD2: 5 m) | `errors.ponto_cotado_rg_4_1` |
| `rg_4_1_2`  | Consistência tridimensional (Parte 1 - Linha de quebra) | Valida que a distância para cada ponto das linhas de quebra em relação à curva de nível mais próxima é inferior aos valores limite (NdD1: 2 m; NdD2: 5 m) | `errors.erros_3d` (`rule_code=rg_4_1_2`, `entidade=linha_de_quebra`) |
| `rg_4_2_1`  | Consistência tridimensional (Hidrografia) | Para cada extremo de `curso_de_agua_eixo` que coincide em XY com um `no_hidrografico` (`ST_DWithin` 0), compara o Z do vértice com o Z do nó. Um erro por extremo inconsistente; a geometria do erro é o vértice. | `errors.intersecoes_3d_rg_4_2_1` |
| `rg_4_2_2`  | Consistência tridimensional (Transportes Rodov.) | Igual a `rg_4_2_1` para extremos de `seg_via_rodov` vs `no_trans_rodov`. | `errors.intersecoes_3d_rg_4_2_2` |
| `rg_4_2_3`  | Consistência tridimensional (Transportes Ferrov.) | Igual a `rg_4_2_1` para extremos de `seg_via_ferrea` vs `no_trans_ferrov`. | `errors.intersecoes_3d_rg_4_2_3` |
| `rg_4_3_2`  | Consistência tridimensional entre Altimetria e Hidrografia (Nível do solo) | Utiliza a função `st_intersects` em 2D e depois vai comparar o valor de Z nesse ponto para a altimetria e hidrografia. Garante que todos os eixos de cursos de água ao nível do solo, com delimitação conhecida, e não fictícios, que "cruzam" uma curva de nível respeitam o respetivo valor Z (dentro dos limites estabelecidos). | `errors.intersecoes_3d_rg_4_3_2` |
| `rg_4_3_3`  | Consistência tridimensional entre Altimetria e Hidrografia (Outras) | Nos cruzamentos entre `curva_de_nivel` e `curso_de_agua_eixo` não ao nível do solo, com delimitação conhecida e não fictício, compara o Z interpolado. Um eixo suspenso (`valor_posicao_vertical` 1) é erro só quando está abaixo da curva mais do que `desvio_3D`; um eixo no subsolo (`-1`) é erro só quando está acima da curva mais do que `desvio_3D`. | `errors.intersecoes_3d_rg_4_3_3` |
| `rg_5`      | Polígonos "fechados artificialmente" | Utiliza a função `St_Contains` de maneira a garantir que todos os polígonos que extravasam a área de trabalho foram cortados nos limites da mesma. | `errors.{tabela}_rg_5` (`agua_lentica`, `curso_de_agua_area`, `margem`, `zona_humida`, `area_infra_trans_aereo`, `area_agricola_florestal_mato`, `areas_artificializadas`) |
| `rg_6`      | Utilização da letra maiúscula inicial | Verifica as regras estabelecidas para a utilização de letras maiúsculas em nomes e siglas. Utiliza a função `validation.validcap_pt`. | `errors.{tabela}_rg_6` (tabelas com atributo `nome`) |
| `rg_7`      | Utilização da letra maiúscula inicial | Verifica as regras estabelecidas para a utilização de letras maiúsculas e para a proibição de utilizar abreviaturas em nomes. Utiliza a função `validation.validcap_pt`. | `errors.{tabela}_rg_7` (tabelas com atributos `nome`, `nome_alternativo`, etc.) |
| `re3_1_1`   | Continuidade das curvas de nível (Parte 1) | Valida que curvas de nível que não se encontrem "fechadas" intersectam os limites da área de trabalho nas suas extremidades. Cada extremo em falha é um ponto em `errors.erros_3d`: `indice` 0 é o extremo inicial (`ST_StartPoint`) e `indice` -1 é o extremo final (`ST_EndPoint`). | `errors.erros_3d` (`rule_code=re3_1_1`) |
| `re3_1_2`   | Continuidade das curvas de nível (Parte 2) | Verifica que todos os vértices de uma curva de nível respeitam o mesmo valor para Z. | `errors.erros_3d` (`rule_code=re3_1_2`) |
| `re3_2`     | Equidistância natural | Verifica que as cotas respetivas para cada curva de nível em comparação com as mais próximas respeitam a distância vertical pré-estabelecida. | `errors.curva_de_nivel_re3_2` |
| `re3_3`     | Pontos cotados | Verifica que é recolhido pelo menos um "Ponto cotado" nas zonas planas onde a distância horizontal entre os objetos "Curva de nível" exceda os seguintes valores (NdD1: 100 m; NdD2: 500 m).  Ver [discussão desta regra](#regra-específica-33). | `errors.ponto_cotado_re3_3` |
| `re4_1_1`   | Representação de água lêntica (Parte 1) | Verifica que os registos relativos a água lêntica que estejam identificados como tendo `cota_plena_armazenamento=false` têm o atributo data a fonte de dados preenchido. | `errors.agua_lentica_re4_1_1` |
| `re4_1_2`   | Representação de água lêntica (Parte 2 - geometria) | Verifica que todos os vértices que representam uma água lêntica respeitam o mesmo valor para Z. | `errors.agua_lentica_re4_1_2` |
| `re4_2`     | Representação do dique, da comporta e da eclusa | Valida as seguintes condições: 1. A representação do "Dique" é sempre feita através de uma linha. 2. A representação da "Comporta" é sempre feita através de uma única linha (independentemente da área que ocupa, do número de comportas individuais e do nível de detalhe). 3. A representação da "Eclusa" é sempre feita através de um polígono. | `errors.barreira_re4_2` |
| `re4_3_1`   | Representação da barreira da barragem de betão ou terra e da barreira do açude ou represa (Parte 1) | Verifica que os elementos da tabela `barreira` com valor de barreira descrito como 'betão', 'terra', ou 'açude ou represa', são representados por geometria do tipo linha. | `errors.barreira_re4_3_1` |
| `re4_3_2`   | Representação da barreira da barragem de betão ou terra e da barreira do açude ou represa (Parte 2) | Verifica que para todos os elementos da tabela `barreira` com valor de barreira 'betão' ou 'terra' existe também um outro elemento `edificio` que envolve toda a barreira e o valor forma do edifício está preenchido com o valor 'barragem'. | `errors.barreira_re4_3_2` |
| `re4_4_1`   | Representação da área e do eixo do curso de água (Parte 1 - Área) | Valida que os polígonos de `curso_de_agua_area` têm largura máxima igual ou superior ao limiar (NdD1: 1 m; NdD2: 5 m). | `errors.curso_de_agua_area_re4_4_1` |
| `re4_4_2`   | Representação da área e do eixo do curso de água (Parte 2 - Eixo) | Valida os eixos com `largura` preenchida e ≥ limiar (NdD1: 1 m; NdD2: 5 m), não fictícios: têm de ter `id_curso_de_agua_area` ou estar contidos (`ST_Within`) num `curso_de_agua_area`. | `errors.curso_de_agua_eixo_re4_4_2` |
| `re4_5_1`   | Representação do eixo do curso de água (Parte 1) | Valida a existência de um eixo de curso de água correspondente a cada área do curso de água representada. | `errors.curso_de_agua_area_re4_5_1` |
| `re4_5_2`   | Representação do eixo do curso de água (Parte 2 - Vértices) | Valida a monotonia relativa aos vértices dos eixos de curso de água. Reporta os pontos de inflexão da monotonia. | `errors.erros_3d` (`rule_code=re4_5_2`) |
| `re4_6`     | Representação do curso de água quando atravessa uma massa de água | Valida que uma `agua_lentica` atravessada por um curso de água (≥2 eixos externos com extremo no anel) tem um eixo contido no polígono (`ST_Within`). | `errors.agua_lentica_re4_6` |
| `re4_7`     | Traçado do eixo do curso de água quando atravessa uma massa de água | Valida que um `curso_de_agua_eixo` que atravessa água (interseção com interior de `curso_de_agua_area` ou `agua_lentica`) fica coberto pela união desses polígonos (`ST_Crosses` contra a união). Se o eixo está `ST_Within` um polígono, `id_curso_de_agua_area` / `id_agua_lentica` tem de coincidir. A tabela de erros acrescenta `entidade` (`agua_lentica` ou `curso_de_agua_area`) e `motivo` (`não incluído` ou `uuid`); o mesmo eixo pode aparecer em várias linhas. | `errors.curso_de_agua_eixo_re4_7` |
| `re4_8_1`   | Interrupção do curso de água (topologia) | Utiliza as funções `ST_intersects` e `ST_Touches` de maneira a verificar que todas as interseções de eixos de curso de água com o mesmo `valor_posicao_vertical` se realizam nas suas extremidades. | `errors.curso_de_agua_eixo_re_4_8_1` |
| `re4_8_2`   | Interrupção do curso de água (atributos) | Verifica que os eixos dos cursos de água apenas são interrompidos nas seguintes condições: 1. Existe uma interceção com outro curso de água; 2. Existe uma alteração do valor de qualquer um dos atributos que caracteriza o "Curso de água - eixo"; 3. Existe uma variação ("Queda de água" ou "Zona húmida") ou regulação de fluxo ("Barreira"). | `errors.curso_de_agua_eixo_re4_8_2` |
| `re4_9_1`   | Conexão entre o eixo de curso de água e os nós hidrográficos (Parte 1 - Eixos) | Valida que os eixos de um curso de água possuem nós hidrográficos correspondentes nas suas extremidades. | `errors.curso_de_agua_eixo_re4_9_1` |
| `re4_9_2`   | Conexão entre o eixo de curso de água e os nós hidrográficos (Parte 2 - Nós) | Valida que os nós hidrográficos conectam com pelo menos um eixo de curso de água. | `errors.no_hidrografico_re4_9_2` |
| `re4_10_1`  | Nós de variação ou regulação de fluxo (Parte 1) | Verifica as seguintes condições: 1. quando existe uma "Queda de água" ou uma "Zona húmida" é colocado no correspondente "Curso de água - eixo" um "Nó hidrográfico" correspondente à "Variação de fluxo"; 2. quando existe uma "Barreira" é colocado no correspondente "Curso de água - eixo" um "Nó hidrográfico" correspondente à "Regulação de fluxo". | `errors.no_hidrografico_re4_10_1` |
| `re4_10_2`  | Nós de variação ou regulação de fluxo (Parte 2 - Nós) | Verifica as seguintes condições: 1. nós do tipo regulação de fluxo são colocados em conformidade com elementos das tabelas `queda_de_agua` ou `zona_humida`; 2. nós do tipo variação de fluxo são colocados em conformidade com elementos da tabela `barreira`. | `errors.no_hidrografico_re4_10_2` |
| `re4_11`    | Hierarquia dos nós hidrográficos | Verifica a seguinte condição: Quando um “Curso de água - eixo” interseta outro e, simultaneamente, observa-se uma alteração de atributos, o “Nó hidrográfico” assume o valor “Junção”. Apenas é inserido um nó que assume o valor “Junção” prevalecendo este sobre o valor “Pseudo-nó“. | `errors.no_hidrografico_re_4_11` |
| `re5_1_1`   | Caracterização das áreas da infraestrutura de transporte aéreo | Verifica a existência de um registo correspondente na tabela `infra_trans_aereo` para cada área de infraestrutura aérea representada. | `errors.area_infra_trans_aereo_re5_1_1` |
| `re5_1_2`   | Representação de um heliporto | Verifica a seguinte condição: Um heliporto é representado pela "Área da infraestrutura de transporte aéreo" que limita a respetiva "Área de pista". | `errors.infra_trans_aereo_re5_1_2` |
| `re5_2_2`   | Interrupção da via-férrea | Verifica que um segmento de via férrea apenas é interrompido segundo as condições pré-estabelecidas. | `errors.seg_via_ferrea_re5_2_2` |
| `re5_2_3_1` | Conexão entre segmentos e nós da via-férrea (Parte 1) | Valida que os segmentos de via férrea possuem nós de transporte ferroviário correspondentes nas suas extremidades. | `errors.seg_via_ferrea_re5_2_3_1` |
| `re5_2_3_2` | Conexão entre segmentos e nós da via-férrea (Parte 2) | Valida que os nós de transporte ferroviário conectam com pelo menos um segmento de via férrea. | `errors.no_trans_ferrov_re5_2_3_2` |
| `re5_2_4`   | Nós terminais da via-férrea | Verifica a seguinte condição: quando um “Segmento da via-férrea” tem o seu fim numa “Infraestrutura de transporte ferroviário” é colocado um “Nó de transporte ferroviário” correspondente ao fim da via e um outro “Nó de transporte ferroviário” correspondente à infraestrutura. Os nós são colocados nas mesmas coordenadas (mesma localização) no “Segmento da via-férrea” em conformidade com a topologia implícita. | `errors.infra_trans_ferrov_re5_2_4` |
| `re5_2_5`   | Hierarquia dos nós da via-férrea | Verifica a seguinte condição: quando um “Segmento da via-férrea” interseta outro e, simultaneamente, observa-se uma alteração de atributos, o “Nó de transporte ferroviário” assume o valor “Junção”. Apenas é inserido um nó que assume o valor “Junção” prevalecendo este sobre o valor “Pseudo-nó“. | `errors.no_trans_ferrov_re5_2_5` |
| `re5_2_6`   | Hierarquia dos nós da via-férrea | Verifica a existência de um registo correspondente na tabela `infra_trans_ferrov` para cada área de infraestrutura ferroviária representada. | `errors.area_infra_trans_ferrov_re5_2_6` |
| `re5_5_2`   | Interrupção da via rodoviária | Verifica que um segmento de via rodoviária apenas é interrompido segundo as condições pré-estabelecidas. | `errors.seg_via_rodov_re_5_5_2` |
| `re5_5_2`   | Interrupção da via rodoviária | Verifica que um segmento de via rodoviária apenas é interrompido segundo as condições pré-estabelecidas. | `errors.seg_via_rodov_re_5_5_2` |
| `re5_5_3_1` | Conexão entre segmentos e nós da via rodoviária (Parte 1) | Valida que os segmentos de via rodoviária possuem nós de transporte rodoviário correspondentes nas suas extremidades. | `errors.seg_via_rodov_re5_5_3_1` |
| `re5_5_3_2` | Conexão entre segmentos e nós da via rodoviária (Parte 2) | Valida que os nós de transporte rodoviário conectam com pelo menos um segmento de via rodoviária. | `errors.no_trans_rodov_re5_5_3_2` |
| `re5_5_4`   | Nós terminais da via rodoviária | Verifica a seguinte condição: quando um “Segmento da via rodoviária” tem o seu fim numa “Infraestrutura de transporte rodoviário” é colocado um “Nó de transporte rodoviário” correspondente ao fim da via e um outro “Nó de transporte rodoviário” correspondente à infraestrutura. Os nós são colocados nas mesmas coordenadas (mesma localização) no “Segmento da via rodoviária” em conformidade com a topologia implícita. | `errors.infra_trans_rodov_re5_5_4` |
| `re5_5_5`   | Hierarquia dos nós da via rodoviária | Verifica a seguinte condição: quando um “Segmento da via rodoviária” interseta outro e, simultaneamente, observa-se uma alteração de atributos, o “Nó de transporte rodoviário” assume o valor “Junção”. Apenas é inserido um nó que assume o valor “Junção” prevalecendo este sobre o valor  “Pseudo-nó ”. | `errors.no_trans_rodov_re5_5_5` |
| `re_5_5_7`  | Caracterização das áreas da infraestrutura de transporte rodoviário | Verifica a existência de um registo correspondente na tabela `infra_trans_rodov` para cada área de infraestrutura rodoviária representada. | `errors.area_infra_trans_rodov_re5_5_7` |
| `re5_5_8`   | Representação da infraestrutura de transporte rodoviário | Valida que cada polígono de `area_infra_trans_rodov` tem área ≥ limiar RG2 (NdD1: 4 m²; NdD2: 20 m²; `rg1_ndd1` / `rg1_ndd2`). Abaixo do limiar a área não deve ser representada; o ponto `infra_trans_rodov` é a representação correcta. | `errors.area_infra_trans_rodov_re5_5_8` |
| `re5_5_9`   | Nó da infraestrutura rodoviária | Verifica que cada "Infraestrutura de transporte rodoviário" tem obrigatoriamente associada um "Nó de transporte rodoviário" do tipo "Infraestrutura". | `errors.infra_trans_rodov_re5_5_9` |
| `re7_1`     | Representação da área agrícola, florestal ou mato | Valida que as área agrícola, florestal ou mato são recolhidas e representadas se possuírem uma área igual ou superior a: (NdD1: 2 000 m²; NdD2: 5 000 m²). | `errors.area_agricola_florestal_mato_re7_1` |
| `re7_8`     | Representação de parque, jardim e área verde (v1.1.2) / Representação de instalação desportiva e de lazer (v2) | Valida a área mínima (NdD1: 100 m²; NdD2: 1 000 m²) de polígonos `areas_artificializadas` com `valor_areas_artificializadas = 7` ligados a `equip_util_coletiva`: v1.1.2 tipos `7.1` e `7.2`; v2 tipos `7.1`–`7.4` (exclui parque infantil `7.5`). | `errors.areas_artificializadas_re7_8` |
| `re7_9`     | Representação da área artificializada | (1) `ST_Equals` com `edificio` ligado via `lig_equip_util_coletiva_edificio` ou `edificio.inst_*_id`. (2) Sem sobreposição entre áreas artificializadas. (3) Recorte: hidrografia (`nao_recortada_hidro`); `via_rodov_limite` com comprimento interior na AA — ligados a troço ≠ 4 ou sem ligação (`nao_recortada_via`). (4) Eixos `seg_via_rodov` **contidos** na AA (`ST_Contains`) com troço ≠ 4, não atravessamentos. | `errors.areas_artificializadas_re7_9` (`motivo`); `errors.seg_via_rodov_re7_9` |
| `pq1_1`     | Comissão de objetos | Verifica a existência de geometrias duplicadas. Respeitando as exceções estabelecidas para os nós de transporte rodoviário e ferroviário. | `errors.comissao_pq1_1` |
| `pq2_1_1`   | Conformidade dos dados | Valida a existência de valores correspondentes nas tabelas de relação (`lig_valor_tipo_circulacao_seg_via_rodov` e `lig_valor_tipo_equipamento_coletivo_equip_util_coletiva`) para as entidades "Segmento via rodoviária" e "Equipamento utilização coletiva", respetivamente. | `errors.conformidade_pq2_1_1` |
| `pq2_4_1`   | Consistência topológica dos objetos | Valida geometrias com `ST_IsSimple` (linhas) e `ST_IsValid` (polígonos 2D), e o comprimento mínimo das linhas (`st_3dlength`: NdD1 0,2 m; NdD2 1 m). | `errors.{tabela}_pq2_4_1` |
| `pq2_4_2`   | Conetividade entre nós e segmentos | Avalia a existência de erros topológicos nos dados (classificação dos nós hidrográficos; transportes). | `errors.no_hidrografico_pq2_4_2` (`motivo`) |

### Regra específica 3.2 - Equidistância natural

A partir da versão 1.8 do plugin, a verificação da equidistância das curvas de nível faz-se em dois passos.

No primeiro passo, mais rápido, traçam-se linhas horizontais e verticais, de 50 em 50 metros, que cruzam a maioria das curvas de nível. Da interseção dessas linhas com as curvas de nível, resultam pontos cujo valor de Z tem que ser sempre igual a zero ou à equidistância definida para o correspondente nível de detalhe (2 ou 5 metros).

![](../images/re3_2_ideia.png)

Na imagem acima, lendo os pontos da esquerda para a direita, sobre a linha assinalada a vermelho, temos os pontos com as cotas: 20, 25, 10, 5, 5, 10, 10, 5. Dois pontos sucessivos, só podem variar 0 ou o valor da equidistância.

Caso hajam problemas na continuidade das curvas de linha (testado na regra `re3_1_1`), podem resultar falsos positivos. Isto é, esta regra reportará problemas, mas provavelmente as curvas de nível reportadas são as que estão bem e não a que tem descontinuidade. Na imagem seguinte, estão representadas duas curvas de nível a vermelho (identificadas como erro), mas na verdade a curva que provoca o erro é uma outra entre ambas, de cota 25, que é descontinua.

![](../images/re3_2_erro1.png)

No segundo passo, mais lento, as curvas de nível que não foram cruzadas por nenhuma linha são analisadas uma a uma e, para cada ponto inicial da curva, é procurada a curva mais perto. A variação para a curva mais perto só pode ser 0 ou o valor da equidistância.


### Regra específica 3.3 - Pontos cotados

A validação desta regra desenvolve-se em duas fases. Na primeira fase, identificam-se aŕeas, dentro da área de trabalho, onde não há nem curvas de nível, nem pontos cotados a menos de 100m/500m, consoante o NDD. Polígonos de `agua_lentica` e `curso_de_agua_area` são excluídos dessas áreas.

Exemplo das áreas (a vermelho) onde não há pontos cotados e provavelmente devera haver:

![](../images/areas_re3_3.png)

Depois de calculadas essas áreas, é colocado um ponto cotado na superfície da área (`ST_PointOnSurface`), que serve para indicar a área onde constar um ponto cotado. É uma posição meramente indicativa. Estes ponto indicativas são gerados na tabela `errors.ponto_cotado_re3_3`.

No sumário, Elementos e Erros são o número desses pontos.

Exemplos dos pontos criados nas áreas anteriormente identificadas;

![](../images/pontos_re3_3.png)


### Contagens do sumário e de errors.erros_3d

`re3_1_1`, `re3_1_2` e `re4_5_2` gravam em `errors.erros_3d` um ponto por vértice em falha. O mesmo objeto pode originar várias linhas. A secção "Erros 3D" do relatório conta essas linhas, e o valor Erros do sumário coincide com essas linhas: `rule_code=re3_1_1`, `rule_code=re3_1_2` e `rule_code=re4_5_2`.

- `re3_1_1`: o sumário conta extremos. Elementos é o dobro das curvas de nível. Uma curva fechada contribui com dois Corretos. Uma curva aberta contribui com um Erro por extremo fora do limite da área de trabalho (`indice` 0 no início, `indice` -1 no fim) e com Corretos nos extremos que estão sobre esse limite.
- `re3_1_2`: o sumário conta vértices. Elementos é `ST_NPoints` sobre todas as curvas de nível. Corretos são os vértices cuja cota é a mediana da curva. Erros é o número de vértices cuja cota difere da mediana.
- `re4_5_2`: o sumário conta vértices. Elementos é `ST_NPoints` sobre todos os `curso_de_agua_eixo`. Corretos são os vértices que não são pontos de inflexão. Erros é o número de vértices que são pontos de inflexão.


### Área de trabalho única para validação

Havendo várias áreas de trabalho contíguas, as regras que usam a `area_trabalho` não vão funcionar corretamente (contra toda a área de trabalho). Por exemplo, não se consegue validar se as curvas de nível batem certo umas com as outras na junção das áreas de trabalho. Para resolver este problema, deverá ser criada uma nova tabela `validation.area_trabalho_multi` que contém um polígono ou multi-polígono resultante da união de todas as áreas de trabalho. Esta tabela serve para as validações que necessitam de uma área de trabalho unificada.

```sql
-- Criar area de trabalho multi-poligono para casos com multiplas areas de trabalho no mesmo projecto
-- Faz-se um teste, para adivinhar se as múltiplas áreas são contíguas ou não. Sendo contíguas, tenta-se gerar só um polígono, usando buffer positivo e negativo,
-- para tentar eliminar as linhas de divisão. Caso contrário, gera-se um multi-polígono.

do $$
declare
  all_touch boolean;
begin
  SELECT (COUNT(DISTINCT cluster_id) = 1) INTO all_touch
  FROM (SELECT ST_ClusterDBSCAN(geometria, eps := 0, minpoints := 1) OVER () AS cluster_id FROM area_trabalho) AS subquery;
  if all_touch then
    -- raise notice 'As areas são contíguas';
	CREATE TABLE IF NOT EXISTS validation.area_trabalho_multi AS
		(
			select ST_Buffer(ST_Union(ST_Buffer(geometria, 0.25)), -0.25) AS geometria
			FROM {schema}.area_trabalho
		);
  else
	CREATE TABLE IF NOT EXISTS validation.area_trabalho_multi AS
		(
			SELECT st_multi(st_union(geometria)) as geometria
			FROM {schema}.area_trabalho
		);
    -- raise notice 'As areas não são contíguas';
  end if;
  CREATE INDEX ON validation.area_trabalho_multi USING gist(geometria);
end $$;
```

### Índices sobre as geometrias

Para facilitar a criação de índices, existe uma função auxiliar `validation.create_missing_gist_indexes`. Executando a função, são criados índices para todas as tabelas com colunas do tipo `geometry`.

```sql
select validation.create_missing_gist_indexes();
```
