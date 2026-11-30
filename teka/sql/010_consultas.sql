-- Agentize AI — consultas de uso e custo da Teka
-- Os parâmetros ficam no bloco "parametros" no topo de cada consulta.
-- Preço por milhão de tokens: tabela agentize.precos_modelo (ver 001_schema.sql).

-- ---------------------------------------------------------------------------
-- A) CUSTO POR CLIENTE E POR MÊS
-- Cliente = número de WhatsApp. cliente_id aparece quando a pessoa já tem cadastro.
-- ---------------------------------------------------------------------------
WITH parametros AS (
    SELECT
        'teka'::text      AS agente,
        5.40::numeric     AS cambio_brl,   -- US$ 1 = R$ x  (ajuste)
        6                 AS meses          -- quantos meses para trás
),
base AS (
    SELECT
        l.*,
        date_trunc('month', l.criado_em AT TIME ZONE 'America/Sao_Paulo')::date AS mes
    FROM agentize.log_conversas l
    CROSS JOIN parametros p
    WHERE l.agente = p.agente
      AND l.direcao IN ('entrada', 'saida')
      AND l.criado_em >= date_trunc('month', now()) - make_interval(months => p.meses - 1)
),
precificado AS (
    SELECT b.*, pr.preco_entrada_usd_mtok, pr.preco_saida_usd_mtok
    FROM base b
    LEFT JOIN LATERAL (
        SELECT pm.preco_entrada_usd_mtok, pm.preco_saida_usd_mtok
        FROM agentize.precos_modelo pm
        WHERE pm.modelo = b.modelo
          AND pm.vigente_desde <= (b.criado_em AT TIME ZONE 'America/Sao_Paulo')::date
        ORDER BY pm.vigente_desde DESC
        LIMIT 1
    ) pr ON true
)
SELECT
    tenant,
    to_char(mes, 'YYYY-MM')                                          AS mes,
    telefone,
    max(cliente_id)                                                  AS cliente_id,
    count(*) FILTER (WHERE direcao = 'entrada')                      AS mensagens_recebidas,
    count(*) FILTER (WHERE direcao = 'saida')                        AS respostas_enviadas,
    coalesce(sum(tokens_entrada), 0)                                 AS tokens_entrada,
    coalesce(sum(tokens_saida), 0)                                   AS tokens_saida,
    coalesce(sum(tokens_entrada), 0) + coalesce(sum(tokens_saida), 0) AS tokens_totais,
    round(sum(coalesce(tokens_entrada, 0) * coalesce(preco_entrada_usd_mtok, 0)
            + coalesce(tokens_saida, 0)   * coalesce(preco_saida_usd_mtok, 0)) / 1e6, 4) AS custo_usd,
    round(sum(coalesce(tokens_entrada, 0) * coalesce(preco_entrada_usd_mtok, 0)
            + coalesce(tokens_saida, 0)   * coalesce(preco_saida_usd_mtok, 0)) / 1e6
          * max(p.cambio_brl), 2)                                    AS custo_brl,
    count(*) FILTER (WHERE direcao = 'saida' AND tokens_entrada IS NULL) AS respostas_sem_uso_coletado,
    count(*) FILTER (WHERE direcao = 'saida' AND tokens_entrada IS NOT NULL
                       AND preco_entrada_usd_mtok IS NULL)           AS respostas_sem_preco_cadastrado
FROM precificado
CROSS JOIN parametros p
GROUP BY tenant, mes, telefone
ORDER BY mes DESC, custo_usd DESC;


-- ---------------------------------------------------------------------------
-- B) CUSTO TOTAL POR EMPRESA (TENANT) E POR MÊS
-- É o número que importa para precificar a Teka como produto.
-- ---------------------------------------------------------------------------
WITH parametros AS (
    SELECT 'teka'::text AS agente, 5.40::numeric AS cambio_brl
),
precificado AS (
    SELECT
        l.tenant,
        date_trunc('month', l.criado_em AT TIME ZONE 'America/Sao_Paulo')::date AS mes,
        l.direcao, l.telefone, l.tokens_entrada, l.tokens_saida,
        pr.preco_entrada_usd_mtok, pr.preco_saida_usd_mtok
    FROM agentize.log_conversas l
    CROSS JOIN parametros p
    LEFT JOIN LATERAL (
        SELECT pm.preco_entrada_usd_mtok, pm.preco_saida_usd_mtok
        FROM agentize.precos_modelo pm
        WHERE pm.modelo = l.modelo
          AND pm.vigente_desde <= (l.criado_em AT TIME ZONE 'America/Sao_Paulo')::date
        ORDER BY pm.vigente_desde DESC
        LIMIT 1
    ) pr ON true
    WHERE l.agente = p.agente AND l.direcao IN ('entrada', 'saida')
)
SELECT
    tenant,
    to_char(mes, 'YYYY-MM')                              AS mes,
    count(DISTINCT telefone)                             AS clientes_atendidas,
    count(*) FILTER (WHERE direcao = 'entrada')          AS mensagens_recebidas,
    coalesce(sum(tokens_entrada), 0) + coalesce(sum(tokens_saida), 0) AS tokens_totais,
    round(sum(coalesce(tokens_entrada, 0) * coalesce(preco_entrada_usd_mtok, 0)
            + coalesce(tokens_saida, 0)   * coalesce(preco_saida_usd_mtok, 0)) / 1e6, 4) AS custo_usd,
    round(sum(coalesce(tokens_entrada, 0) * coalesce(preco_entrada_usd_mtok, 0)
            + coalesce(tokens_saida, 0)   * coalesce(preco_saida_usd_mtok, 0)) / 1e6
          * max(p.cambio_brl), 2)                        AS custo_brl,
    round(sum(coalesce(tokens_entrada, 0) * coalesce(preco_entrada_usd_mtok, 0)
            + coalesce(tokens_saida, 0)   * coalesce(preco_saida_usd_mtok, 0)) / 1e6
          * max(p.cambio_brl)
          / nullif(count(DISTINCT telefone), 0), 4)      AS custo_brl_por_cliente
FROM precificado
CROSS JOIN parametros p
GROUP BY tenant, mes
ORDER BY mes DESC, tenant;


-- ---------------------------------------------------------------------------
-- C) ERROS DOS ÚLTIMOS 7 DIAS
-- ---------------------------------------------------------------------------
SELECT criado_em AT TIME ZONE 'America/Sao_Paulo' AS quando,
       direcao, telefone, workflow, erro, execution_id
FROM agentize.log_conversas
WHERE agente IN ('teka', 'sistema')
  AND erro IS NOT NULL
  AND criado_em > now() - interval '7 days'
ORDER BY criado_em DESC;


-- ---------------------------------------------------------------------------
-- D) CONVERSA DE UM NÚMERO (para revisar atendimento)
-- ---------------------------------------------------------------------------
SELECT criado_em AT TIME ZONE 'America/Sao_Paulo' AS quando,
       direcao, tipo, mensagem, ferramenta_chamada, erro
FROM agentize.log_conversas
WHERE agente = 'teka'
  AND telefone = '5548999999999'          -- troque pelo número
ORDER BY criado_em;
