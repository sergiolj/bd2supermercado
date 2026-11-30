-- Verificacao das associacoes de compra no DW (rodar depois de CALL etl.executar_carga(true)).
-- Nao substitui o Apriori do Weka: serve para conferir, antes da mineracao, que os dados tem padroes e para
-- comparar o resultado do Weka com uma conta feita a mao.
--   suporte    fracao das vendas que tem os dois itens
--   confianca  das vendas com X, quantas tambem tem Y  (P(Y | X))
--   lift       confianca / suporte de Y: quanto o par aparece acima do acaso (1 = independentes)
-- Os comandos terminam em ;; como os demais scripts do projeto (o psql aceita o ; extra).

-- 1) Por PRODUTO: os 15 pares com maior lift entre os que aparecem em pelo menos 1% das vendas
WITH cesta AS (
    SELECT DISTINCT f.venda_uuid, p.nome_produto AS item
      FROM dw_estrela.fato_venda f
      JOIN dw_estrela.dim_produto p ON p.sk_produto = f.sk_produto
),
total AS (SELECT count(DISTINCT venda_uuid)::numeric AS n FROM cesta),
item AS (SELECT item, count(*) / (SELECT n FROM total) AS sup FROM cesta GROUP BY item),
par AS (
    SELECT a.item AS x, b.item AS y, count(*) / (SELECT n FROM total) AS sup
      FROM cesta a
      JOIN cesta b ON a.venda_uuid = b.venda_uuid AND a.item <> b.item
     GROUP BY a.item, b.item
)
SELECT par.x AS se_compra, par.y AS tambem_compra,
       round(100 * par.sup, 1)                  AS suporte_pct,
       round(100 * par.sup / ix.sup, 1)         AS confianca_pct,
       round(par.sup / (ix.sup * iy.sup), 2)    AS lift
  FROM par
  JOIN item ix ON ix.item = par.x
  JOIN item iy ON iy.item = par.y
 WHERE par.sup >= 0.01
 ORDER BY lift DESC, confianca_pct DESC
 LIMIT 15;;

-- 2) Por CATEGORIA: os 15 pares com maior lift entre os que aparecem em pelo menos 5% das vendas
WITH cesta AS (
    SELECT DISTINCT f.venda_uuid, p.categoria AS item
      FROM dw_estrela.fato_venda f
      JOIN dw_estrela.dim_produto p ON p.sk_produto = f.sk_produto
),
total AS (SELECT count(DISTINCT venda_uuid)::numeric AS n FROM cesta),
item AS (SELECT item, count(*) / (SELECT n FROM total) AS sup FROM cesta GROUP BY item),
par AS (
    SELECT a.item AS x, b.item AS y, count(*) / (SELECT n FROM total) AS sup
      FROM cesta a
      JOIN cesta b ON a.venda_uuid = b.venda_uuid AND a.item <> b.item
     GROUP BY a.item, b.item
)
SELECT par.x AS se_compra, par.y AS tambem_compra,
       round(100 * par.sup, 1)                  AS suporte_pct,
       round(100 * par.sup / ix.sup, 1)         AS confianca_pct,
       round(par.sup / (ix.sup * iy.sup), 2)    AS lift
  FROM par
  JOIN item ix ON ix.item = par.x
  JOIN item iy ON iy.item = par.y
 WHERE par.sup >= 0.05
 ORDER BY lift DESC, confianca_pct DESC
 LIMIT 15;;

-- Para gerar a base do Weka (formato ARFF), use exportar_arff.sql.
