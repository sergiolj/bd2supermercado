# Comparação de desempenho: OLTP × estrela × floco de neve

> Ref. §4.3 item 3; base para as questões 9 e 12 · Responsável: Sérgio
> Consultas: seção 7 de `src/main/resources/db/dw/03_consultas_olap.sql`. Medição automatizada:
> `src/main/resources/db/dw/04_benchmark.sql`.
> **Status:** método e roteiro de reprodução prontos. Os resultados (seções 5 e 6) ficam em aberto, para serem
> medidos no ambiente oficial do grupo (Docker do projeto, PostgreSQL 17) com os dados finais do seed.

## 1. A pergunta

A mesma pergunta de negócio, **faturamento por loja, categoria, ano e mês**, é respondida nos três modelos. As
três consultas devem devolver as mesmas linhas e o mesmo total; o benchmark confere isso a cada medição.

| Modelo | Tabelas | Junções | Trabalho por linha |
|---|---|---|---|
| OLTP (`public`) | `sale_items`, `sale`, `product`, `category`, `store` | 4 | Filtra `status = 'COMPLETED'`, converte o fuso de `created_at` e extrai ano e mês, calcula `quantidade × preço` |
| Estrela (`dw_estrela`) | `fato_venda`, `dim_loja`, `dim_produto`, `dim_tempo` | 3 | Nenhum: ano, mês e valor já estão gravados |
| Floco (`dw_floco`) | `fato_venda`, `dim_loja`, `dim_produto`, `dim_categoria`, `dim_tempo` | 4 | Nenhum, mas a categoria exige uma junção a mais (`dim_produto → dim_categoria`) |

O floco tem o mesmo número de junções do OLTP. Por isso a comparação permite separar dois efeitos: o **número de
junções** e o **trabalho feito em cada linha**.

## 2. Como o PostgreSQL executa uma consulta

Entre receber o SQL e devolver as linhas, o PostgreSQL passa por (POSTGRESQL GLOBAL DEVELOPMENT GROUP, 2024):

1. **análise sintática** (*parser*) e **reescrita** (*rewriter*, que expande visões e regras);
2. **planejamento** (*planner*): gera planos alternativos e escolhe o de **menor custo estimado**, com base nas
   estatísticas das tabelas, coletadas pelo `ANALYZE`;
3. **execução** (*executor*): percorre a árvore do plano escolhido.

`EXPLAIN` mostra só o plano e as estimativas. `EXPLAIN ANALYZE` **executa** a consulta e mostra os valores reais
de tempo e linhas de cada nó. `BUFFERS` acrescenta quantas páginas vieram da memória (*shared hit*) e quantas do
disco (*read*).

Como ler um plano:
- **A árvore é lida de dentro para fora.** As leituras (`Seq Scan`) alimentam as junções (`Hash Join`), que
  alimentam a agregação e a ordenação.
- **`cost`** é uma estimativa em unidades arbitrárias, não em milissegundos. **`actual time`** é o tempo real em
  ms, por repetição: multiplique por `loops`.
- **`Execution Time`** é o total da execução, usado na comparação.

## 3. Método

1. **Mesmos dados:** carga completa do ETL. O benchmark mostra, para cada modelo, o número de itens, de linhas do
   resultado e o total. Os três têm de ser iguais; se não forem, a medição não vale.
2. **Estatísticas atualizadas:** o benchmark roda `ANALYZE` nas tabelas envolvidas antes de medir. Sem isso, logo
   depois de uma carga o planejador escolhe planos piores e os modelos parecem empatados.
3. **Repetição:** 16 execuções de cada consulta. A 1ª (cache frio) é registrada à parte e descartada; o número do
   relatório é a **mediana das outras 15**.
4. **Paralelismo:** medir com o padrão do PostgreSQL e, para comparar só o efeito do modelo, também sem
   paralelismo.
5. **Escala:** o volume do seed é pequeno. Para ver a tendência, o benchmark é repetido em cópias do banco com os
   itens de venda multiplicados por 20 e por 80. A cópia é recarregada pelo próprio ETL, então os três modelos
   continuam com os mesmos dados.
6. **Ambiente:** registrar a versão do PostgreSQL (o benchmark a devolve), a máquina e o `work_mem` (padrão de
   4 MB).

## 4. Como reproduzir

Os comandos abaixo usam o Docker do projeto (container `grocery-pg`), a partir da raiz do repositório. No
Windows, rode-os no PowerShell, trocando `./mvnw` por `.\mvnw`. As instruções SQL (o que está entre aspas depois
de `-c`) também podem ser coladas no Adminer (http://localhost:8082).

**Passo 1. Subir o banco, popular e carregar o DW** (pule o que já estiver feito):

```bash
docker compose up -d
./mvnw -Pseed
docker exec grocery-pg psql -U postgres -d grocery -c "CALL etl.executar_carga(true);"
```

Se o `CALL` falhar com `schema "etl" does not exist`, suba a aplicação uma vez (`./mvnw spring-boot:run`,
espere o log "grocerystore no ar" e encerre com Ctrl+C) e repita o `CALL`. Na `main`, o perfil `seed` ainda não
cria a estrutura do DW; a correção está na branch `feat/seed-padroes-mineracao`.

**Passo 2. Instalar as funções do benchmark** (uma vez; cria o schema `bench`):

```bash
docker cp src/main/resources/db/dw/04_benchmark.sql grocery-pg:/tmp/04_benchmark.sql
docker exec grocery-pg psql -U postgres -d grocery -f /tmp/04_benchmark.sql
```

**Passo 3. Medir no volume do seed:**

```bash
docker exec grocery-pg psql -U postgres -d grocery -c "SELECT * FROM bench.comparar_modelos();"
docker exec grocery-pg psql -U postgres -d grocery -c "SELECT * FROM bench.comparar_modelos(16, false);"
```

A primeira linha mede com o paralelismo padrão; a segunda, sem paralelismo. Cada uma devolve uma linha por modelo
com `itens_no_fato`, `linhas_resultado`, `total_resultado`, `primeira_ms`, `mediana_ms`, `minimo_ms`,
`maximo_ms`, `planning_ms`, `paginas_disco`, `paginas_memoria` e `versao_postgres`. Copie para a seção 5.

**Passo 4. Guardar os planos** (para a análise da seção 6):

```bash
docker exec grocery-pg psql -U postgres -d grocery -c "SELECT * FROM bench.plano('OLTP');"
docker exec grocery-pg psql -U postgres -d grocery -c "SELECT * FROM bench.plano('Estrela');"
docker exec grocery-pg psql -U postgres -d grocery -c "SELECT * FROM bench.plano('Floco');"
```

**Passo 5. Teste de escala ×20 e ×80.** O PostgreSQL só copia um banco sem conexões abertas: pare a aplicação e
feche o Adminer e o DBeaver antes. O `bench.escalar` recusa rodar no banco `grocery`.

```bash
docker exec grocery-pg psql -U postgres -c "CREATE DATABASE grocery_x20 TEMPLATE grocery"
docker exec grocery-pg psql -U postgres -d grocery_x20 -c "CALL bench.escalar(20);"
docker exec grocery-pg psql -U postgres -d grocery_x20 -c "SELECT * FROM bench.comparar_modelos();"
docker exec grocery-pg psql -U postgres -d grocery_x20 -c "SELECT * FROM bench.plano('OLTP');"
```

Repita com `grocery_x80` e `CALL bench.escalar(80);`. A recarga do DW leva cerca de 20 s no ×20 e alguns minutos
no ×80. No fim, apague as cópias:

```bash
docker exec grocery-pg psql -U postgres -c "DROP DATABASE grocery_x20"
docker exec grocery-pg psql -U postgres -c "DROP DATABASE grocery_x80"
```

## 5. Resultados (a preencher)

**Ambiente:** PostgreSQL [versão] · [máquina: processador, memória, sistema] · `work_mem` [valor] · data [dd/mm/aaaa]

### 5.1 Volume do seed

| Modelo | Junções | Itens no fato | Linhas / total do resultado | Planning (ms) | 1ª execução (ms) | Mediana (ms) | Sem paralelismo, mediana (ms) |
|---|---|---|---|---|---|---|---|
| OLTP | 4 | | | | | | |
| Estrela | 3 | | | | | | |
| Floco | 4 | | | | | | |

### 5.2 Escala (paralelismo padrão, mediana em ms)

| Itens no fato | OLTP | Estrela | Floco | OLTP ÷ estrela | Floco ÷ estrela |
|---|---|---|---|---|---|
| [seed] | | | | | |
| [×20] | | | | | |
| [×80] | | | | | |

### 5.3 Efeito das estatísticas (opcional)

Para mostrar o efeito do `ANALYZE`, meça logo depois de `CALL etl.executar_carga(true)`, antes de qualquer
`ANALYZE`. Use `EXPLAIN (ANALYZE, BUFFERS)` direto, porque o `bench.comparar_modelos()` já atualiza as
estatísticas antes de medir.

| Situação | OLTP (ms) | Estrela (ms) | Floco (ms) |
|---|---|---|---|
| Logo depois da carga, sem `ANALYZE` | | | |
| Com `ANALYZE` | | | |

## 6. Análise (a preencher com os resultados)

O que procurar nos planos, para explicar os números:

- **Trabalho por linha (OLTP × estrela).** No plano do OLTP, o cálculo de `EXTRACT(... AT TIME ZONE ...)` e de
  `quantidade × preço` aparece nas expressões de agrupamento. Na estrela, ano, mês e valor vêm prontos de
  `dim_tempo` e do fato. É a tese de Kimball e Ross (2013): o modelo dimensional **transfere trabalho da consulta
  para a carga**. Diferença medida: [a preencher].
- **Tipo de agregação.** Verificar se cada plano usa `HashAggregate` (em memória) ou `GroupAggregate` sobre um
  `Sort`. Verificar também se o `Sort` aparece com `Sort Method: external merge  Disk: ...`, ou seja, ordenação em
  disco porque os dados não couberam no `work_mem`. Isso tende a acontecer primeiro no OLTP, cujas chaves de
  agrupamento são mais largas. O que foi observado em cada volume: [a preencher].
- **Paralelismo.** Verificar se aparecem `Gather` / `Gather Merge` e `Workers Launched`, e em que volume cada
  modelo passa a usar processos paralelos. Comparar com a medição sem paralelismo: [a preencher].
- **Junção extra do floco (floco × estrela).** O floco tem um `Hash Join` a mais (`dim_produto → dim_categoria`)
  sobre todas as linhas do fato. Como `dim_categoria` é pequena, espera-se um custo pequeno e proporcional ao
  volume. Diferença medida: [a preencher].
- **Número de junções × desempenho (questão 9).** Se o floco, com as mesmas 4 junções do OLTP, for bem mais
  rápido, o número de junções não explica sozinho o desempenho: pesam também o tamanho das tabelas juntadas, o
  trabalho por linha e a estratégia de agregação. Conclusão: [a preencher].
- **Tendência com o volume.** Se a vantagem da estrela crescer de forma não linear, a explicação deve estar numa
  mudança de estratégia do planejador entre os volumes (agregação, disco, paralelismo). Por isso não se deve
  extrapolar a partir de amostras pequenas. Conclusão: [a preencher].
- **Comparação com o PR #17.** O `docs/dw/README.md` registra uma medição feita pelo Pedro sem repetição e sem
  `ANALYZE` prévio. Comparar a proporção entre os modelos, não os tempos absolutos: [a preencher].

## 7. Ameaças à validade

- **Volume pequeno.** No seed, tudo roda em milissegundos e o ruído pesa. O teste de escala compensa isso.
- **Dados replicados.** As cópias ×20 e ×80 repetem os itens das mesmas vendas, então o número de grupos do
  resultado não muda. Num volume real, com mais lojas, produtos e anos, a agregação pesaria ainda mais.
- **Dados sintéticos**, gerados com IA, podem ter uma distribuição diferente da real.
- **Máquina de desenvolvimento**, não um servidor dedicado; o cache do sistema operacional fica fora do controle
  do PostgreSQL.
- **Índices diferentes.** O fato da estrela tem índices nas chaves estrangeiras e o do floco não. Nesta consulta,
  que lê o fato inteiro, os planos devem mostrar `Seq Scan` e os índices não são usados. Em consultas com filtros
  seletivos (slice e dice), eles fariam diferença.
