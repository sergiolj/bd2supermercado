-- Exporta as cestas de compra do DW no formato ARFF do Weka (uma linha por venda concluida, um atributo por item).
-- Cada atributo e nominal com um unico valor {t}: "t" = a venda tem o item, "?" = nao tem. E o formato de cesta
-- de compras que o Apriori do Weka espera (ele ignora os "?" e minera so os itens presentes).
--
-- Gerar os arquivos (DW carregado com CALL etl.executar_carga(true)):
--   docker cp docs/mineracao/exportar_arff.sql grocery-pg:/tmp/exportar_arff.sql
--   docker exec grocery-pg psql -U postgres -d grocery -At -v nivel=categoria -f /tmp/exportar_arff.sql > cestas_categoria.arff
--   docker exec grocery-pg psql -U postgres -d grocery -At -v nivel=produto   -f /tmp/exportar_arff.sql > cestas_produto.arff
-- (no psql local: psql -U postgres -d grocery -At -v nivel=categoria -f docs/mineracao/exportar_arff.sql > cestas_categoria.arff)
--
-- No Weka: Explorer > Open file (o .arff) > aba Associate > Apriori. Sugestao de parametros em docs/mineracao/README.md.

WITH cesta AS (
    SELECT DISTINCT f.venda_uuid,
           CASE WHEN :'nivel' = 'produto' THEN p.nome_produto ELSE p.categoria END AS item
      FROM dw_estrela.fato_venda f
      JOIN dw_estrela.dim_produto p ON p.sk_produto = f.sk_produto
),
itens AS (
    SELECT item, row_number() OVER (ORDER BY item) AS ordem FROM (SELECT DISTINCT item FROM cesta) i
),
vendas AS (
    SELECT venda_uuid, row_number() OVER (ORDER BY venda_uuid) AS ordem FROM (SELECT DISTINCT venda_uuid FROM cesta) v
),
linhas AS (
    SELECT 0 AS bloco, 0::bigint AS ordem, '@relation cestas_' || :'nivel' AS linha
    UNION ALL
    -- nomes entre aspas simples: alguns tem virgula ("Sabão em Pó 1,6kg")
    SELECT 1, i.ordem, '@attribute ''' || replace(i.item, '''', '\''') || ''' {t}' FROM itens i
    UNION ALL
    SELECT 2, 0, '@data'
    UNION ALL
    SELECT 3, v.ordem,
           string_agg(CASE WHEN c.item IS NULL THEN '?' ELSE 't' END, ',' ORDER BY i.ordem)
      FROM vendas v
     CROSS JOIN itens i
      LEFT JOIN cesta c ON c.venda_uuid = v.venda_uuid AND c.item = i.item
     GROUP BY v.ordem
)
SELECT linha FROM linhas ORDER BY bloco, ordem;
