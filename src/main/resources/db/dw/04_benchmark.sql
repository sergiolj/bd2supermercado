-- ============================================================================
-- BENCHMARK: OLTP x ESTRELA x FLOCO DE NEVE (Ref. §4.3 item 3; questoes 9 e 12)
--
-- Cria, no schema "bench", as funcoes que medem a mesma consulta nos tres modelos. Nao faz parte do
-- spring.sql.init: roda a mao, uma vez, e depois e so chamar as funcoes. Passo a passo completo e resultados em
-- docs/relatorio/sergio/comparacao-desempenho.md, secao "Como reproduzir".
--
--   1) instalar as funcoes (uma vez por banco):
--        docker cp src/main/resources/db/dw/04_benchmark.sql grocery-pg:/tmp/04_benchmark.sql
--        docker exec grocery-pg psql -U postgres -d grocery -f /tmp/04_benchmark.sql
--      (ou colar este arquivo no Adminer / DBeaver e executar)
--
--   2) medir (DW ja carregado com CALL etl.executar_carga(true)):
--        SELECT * FROM bench.comparar_modelos();          -- 16 execucoes por modelo, paralelismo padrao
--        SELECT * FROM bench.comparar_modelos(16, false); -- idem, sem paralelismo
--
--   3) teste de escala, numa COPIA do banco (nunca no grocery):
--        CREATE DATABASE grocery_x20 TEMPLATE grocery;    -- com a aplicacao parada (sem conexoes no grocery)
--        -- conectado no grocery_x20:
--        CALL bench.escalar(20);
--        SELECT * FROM bench.comparar_modelos();
--
-- As consultas medidas sao as mesmas da secao 7 de 03_consultas_olap.sql (faturamento por loja, categoria, ano e
-- mes). Se mudar uma la, mude aqui em bench.consulta().
-- Os comandos sao separados por duas barras de ponto e virgula, como os demais scripts do projeto.
-- ============================================================================

CREATE SCHEMA IF NOT EXISTS bench;;

-- A consulta de referencia de cada modelo, sem o EXPLAIN. As tres devolvem as mesmas linhas e o mesmo total.
CREATE OR REPLACE FUNCTION bench.consulta(p_modelo text) RETURNS text
LANGUAGE sql IMMUTABLE AS $fn$
SELECT CASE p_modelo
    WHEN 'OLTP' THEN $q$
SELECT
    st.name AS loja,
    c.name  AS categoria,
    EXTRACT(YEAR FROM (s.created_at AT TIME ZONE 'America/Bahia')) AS ano,
    EXTRACT(MONTH FROM (s.created_at AT TIME ZONE 'America/Bahia')) AS mes,
    SUM(ROUND(si.quantity * si.unit_price_in_cents) / 100.0) AS faturamento
FROM public.sale_items si
         JOIN public.sale s     ON s.id = si.sale_id
         JOIN public.product p  ON p.id = si.product_id
         JOIN public.category c ON c.id = p.category_id
         JOIN public.store st   ON st.id = s.store_id
WHERE s.status = 'COMPLETED'
GROUP BY st.name, c.name, ano, mes
ORDER BY ano, mes, faturamento DESC
$q$
    WHEN 'Estrela' THEN $q$
SELECT
    l.nome_loja AS loja,
    p.categoria AS categoria,
    t.ano,
    t.mes,
    SUM(f.valor_liquido) AS faturamento
FROM dw_estrela.fato_venda f
         JOIN dw_estrela.dim_loja l    ON l.sk_loja = f.sk_loja
         JOIN dw_estrela.dim_produto p ON p.sk_produto = f.sk_produto
         JOIN dw_estrela.dim_tempo t   ON t.sk_tempo = f.sk_tempo
GROUP BY l.nome_loja, p.categoria, t.ano, t.mes
ORDER BY t.ano, t.mes, faturamento DESC
$q$
    WHEN 'Floco' THEN $q$
SELECT
    l.nome_loja      AS loja,
    c.nome_categoria AS categoria,
    t.ano,
    t.mes,
    SUM(f.valor_liquido) AS faturamento
FROM dw_floco.fato_venda f
         JOIN dw_floco.dim_loja l      ON l.sk_loja = f.sk_loja
         JOIN dw_floco.dim_produto p   ON p.sk_produto = f.sk_produto
         JOIN dw_floco.dim_categoria c ON c.sk_categoria = p.sk_categoria
         JOIN dw_floco.dim_tempo t     ON t.sk_tempo = f.sk_tempo
GROUP BY l.nome_loja, c.nome_categoria, t.ano, t.mes
ORDER BY t.ano, t.mes, faturamento DESC
$q$
END;
$fn$;;

-- Executa uma consulta varias vezes com EXPLAIN (ANALYZE, BUFFERS) e resume os tempos.
--   primeira_ms     tempo da 1a execucao (cache frio: paginas ainda podem vir do disco)
--   mediana_ms      mediana das demais execucoes (a 1a fica de fora) -> o numero usado no relatorio
--   planning_ms     mediana do tempo de planejamento
--   paginas_disco   paginas lidas do disco na 1a execucao (shared read)
--   paginas_memoria paginas lidas da memoria na ultima execucao (shared hit)
-- Com p_paralelo = false, desliga o paralelismo so durante a medicao (max_parallel_workers_per_gather = 0).
CREATE OR REPLACE FUNCTION bench.medir(p_sql text, p_execucoes int DEFAULT 16, p_paralelo boolean DEFAULT true)
RETURNS TABLE (primeira_ms numeric, mediana_ms numeric, minimo_ms numeric, maximo_ms numeric,
               planning_ms numeric, paginas_disco bigint, paginas_memoria bigint)
LANGUAGE plpgsql AS $fn$
DECLARE
    v_plano     json;
    v_execucao  numeric[] := '{}';
    v_planning  numeric[] := '{}';
    v_disco     bigint;
    v_memoria   bigint;
    v_antigo    text := current_setting('max_parallel_workers_per_gather');
BEGIN
    IF p_execucoes < 2 THEN
        RAISE EXCEPTION 'Use pelo menos 2 execucoes: a primeira e descartada da mediana.';
    END IF;
    IF NOT p_paralelo THEN
        PERFORM set_config('max_parallel_workers_per_gather', '0', true);
    END IF;

    FOR i IN 1 .. p_execucoes LOOP
        EXECUTE 'EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) ' || p_sql INTO v_plano;
        v_execucao := v_execucao || (v_plano -> 0 ->> 'Execution Time')::numeric;
        v_planning := v_planning || (v_plano -> 0 ->> 'Planning Time')::numeric;
        IF i = 1 THEN
            v_disco := (v_plano -> 0 -> 'Plan' ->> 'Shared Read Blocks')::bigint;
        END IF;
        v_memoria := (v_plano -> 0 -> 'Plan' ->> 'Shared Hit Blocks')::bigint;
    END LOOP;

    PERFORM set_config('max_parallel_workers_per_gather', v_antigo, true);

    RETURN QUERY
    SELECT round(v_execucao[1], 3),
           round((SELECT percentile_cont(0.5) WITHIN GROUP (ORDER BY x) FROM unnest(v_execucao[2:]) x)::numeric, 3),
           round((SELECT min(x) FROM unnest(v_execucao[2:]) x), 3),
           round((SELECT max(x) FROM unnest(v_execucao[2:]) x), 3),
           round((SELECT percentile_cont(0.5) WITHIN GROUP (ORDER BY x) FROM unnest(v_planning) x)::numeric, 3),
           v_disco,
           v_memoria;
END;
$fn$;;

-- Mede os tres modelos e devolve uma linha por modelo, pronta para a tabela do relatorio.
-- Antes de medir, atualiza as estatisticas (ANALYZE) das tabelas envolvidas: sem isso, logo depois de uma carga o
-- planejador escolhe planos piores e os tres modelos parecem empatados.
-- linhas_resultado e total_resultado servem de conferencia: tem de ser iguais nos tres modelos.
CREATE OR REPLACE FUNCTION bench.comparar_modelos(p_execucoes int DEFAULT 16, p_paralelo boolean DEFAULT true)
RETURNS TABLE (modelo text, juncoes int, itens_no_fato bigint, linhas_resultado bigint, total_resultado numeric,
               primeira_ms numeric, mediana_ms numeric, minimo_ms numeric, maximo_ms numeric,
               planning_ms numeric, paginas_disco bigint, paginas_memoria bigint, versao_postgres text)
LANGUAGE plpgsql AS $fn$
DECLARE
    v_modelo text;
BEGIN
    ANALYZE public.sale, public.sale_items, public.product, public.category, public.store;
    ANALYZE dw_estrela.fato_venda, dw_estrela.dim_loja, dw_estrela.dim_produto, dw_estrela.dim_tempo;
    ANALYZE dw_floco.fato_venda, dw_floco.dim_loja, dw_floco.dim_produto, dw_floco.dim_categoria, dw_floco.dim_tempo;

    FOREACH v_modelo IN ARRAY ARRAY['OLTP', 'Estrela', 'Floco'] LOOP
        modelo := v_modelo;
        juncoes := CASE v_modelo WHEN 'Estrela' THEN 3 ELSE 4 END;
        itens_no_fato := CASE v_modelo
            WHEN 'OLTP' THEN (SELECT count(*) FROM public.sale_items si JOIN public.sale s ON s.id = si.sale_id
                               WHERE s.status = 'COMPLETED')
            WHEN 'Estrela' THEN (SELECT count(*) FROM dw_estrela.fato_venda)
            ELSE (SELECT count(*) FROM dw_floco.fato_venda)
        END;
        EXECUTE 'SELECT count(*), round(sum(faturamento), 2) FROM (' || bench.consulta(v_modelo) || ') r'
            INTO linhas_resultado, total_resultado;

        SELECT m.primeira_ms, m.mediana_ms, m.minimo_ms, m.maximo_ms, m.planning_ms, m.paginas_disco,
               m.paginas_memoria
          INTO primeira_ms, mediana_ms, minimo_ms, maximo_ms, planning_ms, paginas_disco, paginas_memoria
          FROM bench.medir(bench.consulta(v_modelo), p_execucoes, p_paralelo) m;

        versao_postgres := current_setting('server_version');
        RETURN NEXT;
    END LOOP;
END;
$fn$;;

-- Mostra o plano completo de um modelo (para ler os nos: Hash Join, HashAggregate, Sort em disco etc.).
--   SELECT * FROM bench.plano('OLTP');
CREATE OR REPLACE FUNCTION bench.plano(p_modelo text) RETURNS SETOF text
LANGUAGE plpgsql AS $fn$
BEGIN
    RETURN QUERY EXECUTE 'EXPLAIN (ANALYZE, BUFFERS) ' || bench.consulta(p_modelo);
END;
$fn$;;

-- Teste de escala: multiplica os itens de venda do OLTP por p_fator e recarrega o DW pelo proprio ETL, para os
-- tres modelos continuarem com os mesmos dados. As copias repetem os itens das mesmas vendas (mesmos produtos,
-- lojas e datas), entao o numero de grupos do resultado nao muda; so o volume de linhas.
-- So roda numa copia do banco: CREATE DATABASE grocery_x20 TEMPLATE grocery; e, conectado nela, CALL bench.escalar(20);
CREATE OR REPLACE PROCEDURE bench.escalar(p_fator int)
LANGUAGE plpgsql AS $fn$
DECLARE
    v_max_id bigint;
BEGIN
    IF current_database() = 'grocery' THEN
        RAISE EXCEPTION 'bench.escalar altera os dados: rode numa copia (CREATE DATABASE grocery_x% TEMPLATE grocery).',
            p_fator;
    END IF;
    IF p_fator < 2 THEN
        RAISE EXCEPTION 'O fator precisa ser 2 ou mais.';
    END IF;

    CREATE TABLE IF NOT EXISTS bench.escala (fator int NOT NULL, aplicado_em timestamptz NOT NULL DEFAULT now());
    IF EXISTS (SELECT 1 FROM bench.escala) THEN
        RAISE EXCEPTION 'Este banco ja foi escalado (fator %). Crie outra copia a partir do grocery.',
            (SELECT fator FROM bench.escala LIMIT 1);
    END IF;

    SELECT max(id) INTO v_max_id FROM public.sale_items;
    INSERT INTO public.sale_items (quantity, unit_price_in_cents, product_id, sale_id)
    SELECT si.quantity, si.unit_price_in_cents, si.product_id, si.sale_id
      FROM public.sale_items si
     CROSS JOIN generate_series(2, p_fator)
     WHERE si.id <= v_max_id;

    CALL etl.executar_carga(true);

    INSERT INTO bench.escala (fator) VALUES (p_fator);
    RAISE NOTICE 'Itens de venda multiplicados por %. Agora: SELECT * FROM bench.comparar_modelos();', p_fator;
END;
$fn$;;
