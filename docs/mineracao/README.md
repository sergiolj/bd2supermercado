# Padrões de compra no seed para a mineração (Apriori)

> Proposta para a parte de mineração (Ref. §4.3 item 4a; plano da equipe, seções 4 e 6 — Bruna).
> Branch: `feat/seed-padroes-mineracao`. Muda os dados de exemplo: ler a seção 5 antes de mesclar.

## 1. Por que mudar o seed

O plano da equipe (seção 4, "Seed") previa *"alguns padrões de compra combinados (ex.: pão + manteiga, carvão +
cerveja, macarrão + molho de tomate)"*, porque **dados aleatórios não geram regras de associação com sentido**.

O seed da `main` não tem esses padrões. Ele sorteia os itens de cada venda **um a um, de forma independente**, com
pesos de popularidade e de sazonalidade (mais bebidas no verão, pipoca e amendoim em junho). Nenhum produto puxa
outro. Medido no DW carregado com o seed da `main`:

| Nível | Maiores lifts encontrados | Diagnóstico |
|---|---|---|
| Categoria | Doces e Salgadinhos ↔ Molhos (1,47), Cereais ↔ Doces (1,46), Bebê ↔ Limpeza (1,38). Nos 166 pares com suporte ≥ 2%: lift de 0,98 a 1,58, média 1,21 | Associações fracas e sem sentido de negócio |
| Produto | Guardanapo → Café (2,82), Peito de Frango → Creme Dental (2,35), Esponja → Banana (2,33), com suporte de ~1% | Pares aleatórios: ruído de amostras pequenas |

O lift fica um pouco acima de 1 em quase todos os pares de categoria por um **efeito de tamanho da cesta**:
compras grandes têm muitas categorias, então qualquer par aparece junto um pouco mais do que o acaso. Isso não é
um padrão de compra. Com esses dados, o Apriori produziria regras difíceis de defender na arguição, e as 3
conclusões de negócio exigidas ficariam fracas.

## 2. O que muda

Tudo está em `src/main/resources/db/seed.sql`:

1. **Tabela `tmp_rule` com 23 padrões de compra** (antecedente → consequente, com probabilidade), agrupados por
   tema. Os nomes são de produtos que já existem: o catálogo continua com 20 categorias e 200 produtos.
2. **Depois de sortear a cesta**, cada regra é testada em ordem. Se a cesta tem o antecedente e ainda não tem o
   consequente, o consequente entra com a probabilidade da regra. A ordem permite encadear: o queijo coalho puxa a
   linguiça, que puxa a cerveja e a farofa.
3. **A quantidade comprada** passou para uma função (`pg_temp.fn_qty`), usada tanto nos itens sorteados quanto nos
   puxados pelas regras. A regra de quantidade é a mesma de antes.
4. **O seed continua reproduzível:** o sorteio de cada regra acontece sempre na mesma ordem, com o mesmo
   `setseed()`.
5. **Estoque coerente:** a reposição do seed olha as cestas planejadas (seção 10 do seed), então compra também os
   itens puxados pelas regras. Nada muda nas garantias (estoque nunca negativo, tudo-ou-nada).

| Tema | Regras (antecedente → consequente, probabilidade) | Associação entre categorias |
|---|---|---|
| Café da manhã | Pão Francês → Manteiga (0,70) e → Leite Integral (0,55); Pão de Forma → Margarina (0,70) e → Requeijão (0,50); Café → Leite Integral (0,55) | Padaria → Laticínios; Mercearia → Laticínios |
| Macarronada | Macarrão Espaguete → Molho de Tomate (0,80) e → Carne Moída (0,45); Macarrão Parafuso → Molho de Tomate (0,75) | Massas → Molhos; Massas → Carnes |
| Churrasco | Queijo Coalho → Linguiça (0,70); Linguiça → Cerveja Lata (0,75) e → Farofa (0,55); Costela → Cerveja Lata (0,70); Contra-Filé → Cerveja 600ml (0,65); Alcatra → Cerveja Long Neck (0,60) | Laticínios → Carnes; Carnes → Bebidas Alcoólicas; Carnes → Massas e Biscoitos (farofa) |
| Lanche | Refrigerante Cola → Salgadinho (0,65); Refrigerante Guaraná → Chocolate (0,55); Refrigerante Lata → Salgadinho (0,55) | Bebidas → Doces e Salgadinhos |
| Mesma categoria | Arroz → Feijão (0,55); Fralda M e Fralda G → Lenço Umedecido (0,55); Sabão em Pó → Amaciante (0,50); Shampoo → Condicionador (0,60); Ração para Gatos → Areia Higiênica (0,50) | Só aparecem no Apriori **por produto** |

**Correção junto:** o perfil `seed` (`application-seed.properties`) define a própria lista de scripts e não
incluía os scripts do DW (`db/dw/01_dw_schema.sql` e `02_dw_etl.sql`), que o PR #17 registrou só no
`application.properties`. Com `./mvnw -Pseed` num banco vazio, o DW não era criado e
`CALL etl.executar_carga(...)` falhava até alguém subir a aplicação normalmente. Agora o perfil `seed` cria também
o DW.

## 3. Resultado esperado

Medido com o seed desta branch, num banco vazio, com `./mvnw -Pseed` e `CALL etl.executar_carga(true)`
(PostgreSQL 16; no Docker do projeto, com PostgreSQL 17, os números exatos mudam um pouco).

### 3.1 Volume

| | Seed da `main` | Seed desta branch |
|---|---|---|
| Vendas (concluídas) | 2.000 (1.895) | 2.000 (1.907) |
| Itens no fato | 12.467 | 14.033 |
| Itens por venda (média) | 6,58 | 7,36 |
| Faturamento no DW | R$ 164.751,70 | R$ 186.012,77 |

### 3.2 Apriori por produto (Weka 3.8.6, confiança mínima 0,5)

| Regra | Suporte (vendas) | Confiança | Lift |
|---|---|---|---|
| Leite Integral + Manteiga ⇒ Pão Francês | 90 | 0,87 | 8,13 |
| Linguiça Toscana ⇒ Cerveja Pilsen Lata | 119 | 0,85 | 4,63 |
| Macarrão Espaguete ⇒ Molho de Tomate | 127 | 0,79 | 5,37 |
| Pão de Forma ⇒ Margarina | 90 | 0,72 | 7,50 |
| Pão Francês ⇒ Manteiga | 138 | 0,68 | 6,42 |
| Refrigerante Cola ⇒ Salgadinho de Milho | 146 | 0,65 | 4,89 |
| Café Torrado ⇒ Leite Integral | 144 | 0,64 | 3,00 |
| Refrigerante Guaraná ⇒ Chocolate | 112 | 0,63 | 5,27 |

Com suporte menor aparecem também Shampoo ⇒ Condicionador (lift 15), Queijo Coalho ⇒ Linguiça (lift 12), Fralda ⇒
Lenço Umedecido (lift 8 a 9) e Queijo Coalho ⇒ Farofa (lift 9), esta última pelo encadeamento queijo → linguiça →
farofa.

### 3.3 Apriori por categoria (Weka 3.8.6, suporte mínimo 10%)

| Regra | Suporte (vendas) | Confiança | Lift |
|---|---|---|---|
| Padaria e Confeitaria ⇒ Laticínios e Ovos | 328 | 0,82 | 1,70 |
| Carnes + Molhos ⇒ Massas e Biscoitos | 212 | 0,68 | 1,87 |
| Bebidas Alcoólicas + Massas e Biscoitos ⇒ Carnes, Aves e Peixes | 196 | 0,70 | 1,82 |
| Doces e Salgadinhos + Carnes ⇒ Bebidas | 203 | 0,75 | 1,81 |

Pelo `verificar_associacoes.sql`, os 5 pares de categoria com maior lift são todos temas planejados: Padaria ↔
Laticínios (1,70), Doces ↔ Bebidas (1,66), Molhos ↔ Massas (1,48), Bebidas Alcoólicas ↔ Carnes (1,47) e Massas ↔
Carnes (1,40). Os pares sem padrão planejado ficam em até 1,33.

**Por que o lift por categoria é bem menor que por produto.** O lift máximo possível de X ⇒ Y é 1 ÷ suporte(Y).
Categorias como Laticínios e Bebidas aparecem em 40% a 50% das cestas, então o lift delas não passa de 2 a 2,5.
Além disso, o efeito de tamanho da cesta põe quase todos os pares em torno de 1,2 a 1,3. Por isso, no relatório,
o lift por categoria deve ser lido **em comparação com essa linha de base**, e as regras por produto
(lift de 3 a 15) são o complemento que mostra os padrões com clareza. O plano já prevê as duas análises.

## 4. Como testar

```bash
# banco limpo (apaga os dados do Docker) e seed novo
docker compose down -v
docker compose up -d
./mvnw -Pseed
docker exec grocery-pg psql -U postgres -d grocery -c "CALL etl.executar_carga(true);"

# conferir as associações direto no DW (lift, suporte e confiança por produto e por categoria)
docker cp docs/mineracao/verificar_associacoes.sql grocery-pg:/tmp/verificar_associacoes.sql
docker exec grocery-pg psql -U postgres -d grocery -f /tmp/verificar_associacoes.sql

# gerar as bases do Weka
docker cp docs/mineracao/exportar_arff.sql grocery-pg:/tmp/exportar_arff.sql
docker exec grocery-pg psql -U postgres -d grocery -At -v nivel=categoria -f /tmp/exportar_arff.sql > cestas_categoria.arff
docker exec grocery-pg psql -U postgres -d grocery -At -v nivel=produto -f /tmp/exportar_arff.sql > cestas_produto.arff
```

No Windows, troque `./mvnw` por `.\mvnw` (PowerShell).

O seed é idempotente: num banco que já tem vendas, ele não faz nada. Por isso o `docker compose down -v` antes;
ele apaga os dados do container. Sem Docker, use o `TRUNCATE` do topo do `seed.sql`.

## 5. Impacto no projeto (ler antes de mesclar)

- **Todos os números mudam:** vendas concluídas, itens, faturamento, resultados das consultas OLAP e do
  benchmark. Os documentos do relatório já deixam esses números em aberto (`docs/relatorio/README.md`, pendências).
  Depois de mesclar, cada integrante recria o banco (seção 4) e recarrega o DW. Os números finais devem ser medidos
  no Docker do projeto.
- **`docs/dw/README.md`** (Pedro) registra contagens do seed atual (12.511 itens) e precisa ser atualizado.
- **Testes automatizados:** não dependem do seed (cada teste cria os próprios dados). O caminho completo
  (`./mvnw -Pseed` num banco vazio → `CALL etl.executar_carga(true)`) foi testado nesta branch.
- **Declaração de uso de IA:** os dados continuam sintéticos, agora com padrões planejados. O relatório deve dizer
  isso: as regras encontradas confirmam padrões que o próprio grupo colocou nos dados. O objetivo é demonstrar o
  algoritmo, não descobrir hábitos reais de consumo.

## 6. Sugestões para a mineração com o Weka

- **Bases:** `cestas_categoria.arff` (20 atributos, uma linha por venda concluída) e `cestas_produto.arff` (199
  atributos). Cada atributo vale `t` (a venda tem o item) ou `?` (não tem), o formato de cesta que o Apriori espera.
- **No Weka Explorer:** Open file → aba *Associate* → *Apriori*. Os parâmetros usados na seção 3:

| Parâmetro (Weka) | Por categoria | Por produto | Significado |
|---|---|---|---|
| `lowerBoundMinSupport` | 0,10 | 0,01 | Suporte mínimo (o Weka desce do `upperBound` até achar `numRules` regras) |
| `metricType` | Confidence ou Lift | Confidence | Métrica de ordenação |
| `minMetric` | 0,7 (confiança) ou 1,4 (lift) | 0,5 | Valor mínimo da métrica |
| `numRules` | 10 | 15 | Quantas regras mostrar |

- **Em Java (como prevê o plano):** a dependência é `nz.ac.waikato.cms.weka:weka-stable:3.8.6`, a mesma testada
  aqui. A classe `weka.associations.Apriori` recebe as mesmas opções (`-N`, `-T`, `-C`, `-M`).
- **Ideias de conclusões de negócio** (a confirmar com os resultados finais):
  1. *Café da manhã:* quem leva pão leva manteiga e leite. Expor os laticínios perto da padaria ou montar um "kit
     café da manhã".
  2. *Churrasco:* linguiça e cortes bovinos puxam cerveja e farofa. Promoção casada no fim de semana e ponto extra
     de cerveja no açougue.
  3. *Macarronada:* macarrão puxa molho de tomate e carne moída. Gôndolas próximas e oferta combinada.
  4. *Recompra por complemento* (fralda → lenço, shampoo → condicionador): sugestão no caixa ou no app.
