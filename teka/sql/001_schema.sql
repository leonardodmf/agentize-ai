-- Agentize AI — tabelas de prompts, log de conversas e preços de modelo
-- Postgres 14+ (funciona igual no Supabase).
-- Use um banco/schema próprio. NÃO crie estas tabelas dentro do banco interno do n8n.

CREATE SCHEMA IF NOT EXISTS agentize;

-- ---------------------------------------------------------------------------
-- 1. PROMPTS CENTRALIZADOS
-- Cada agente tem várias versões; só uma fica ativa por vez.
-- O texto aceita variáveis no formato {nome_variavel}, preenchidas pelo n8n.
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS agentize.prompts (
    id             bigserial   PRIMARY KEY,
    agente         text        NOT NULL,
    versao         integer     NOT NULL,
    prompt         text        NOT NULL,
    ativo          boolean     NOT NULL DEFAULT false,
    notas          text,
    criado_em      timestamptz NOT NULL DEFAULT now(),
    atualizado_em  timestamptz NOT NULL DEFAULT now(),
    UNIQUE (agente, versao)
);

-- Garante no máximo uma versão ativa por agente
CREATE UNIQUE INDEX IF NOT EXISTS prompts_um_ativo_por_agente
    ON agentize.prompts (agente) WHERE ativo;

CREATE OR REPLACE FUNCTION agentize.tocar_atualizado_em()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    NEW.atualizado_em := now();
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS prompts_atualizado_em ON agentize.prompts;
CREATE TRIGGER prompts_atualizado_em
    BEFORE UPDATE ON agentize.prompts
    FOR EACH ROW EXECUTE FUNCTION agentize.tocar_atualizado_em();

-- Troca a versão ativa numa única transação.
-- Uso: SELECT agentize.ativar_prompt('teka', 2);
CREATE OR REPLACE FUNCTION agentize.ativar_prompt(p_agente text, p_versao integer)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM agentize.prompts WHERE agente = p_agente AND versao = p_versao) THEN
        RAISE EXCEPTION 'Prompt % versão % não existe', p_agente, p_versao;
    END IF;
    UPDATE agentize.prompts SET ativo = false WHERE agente = p_agente AND ativo;
    UPDATE agentize.prompts SET ativo = true  WHERE agente = p_agente AND versao = p_versao;
END;
$$;

-- ---------------------------------------------------------------------------
-- 2. LOG DAS CONVERSAS
-- Uma linha por mensagem recebida (entrada), por resposta enviada (saida)
-- e por erro de sistema (erro). Os tokens ficam na linha de saída.
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS agentize.log_conversas (
    id                  bigserial   PRIMARY KEY,
    agente              text        NOT NULL,            -- 'teka'
    tenant              text,                            -- empresa atendida, ex.: 'clinica-piloto'
    cliente_id          text,                            -- ID da planilha (CLI001); nulo se não cadastrada
    telefone            text,                            -- só dígitos, com DDI
    direcao             text        NOT NULL CHECK (direcao IN ('entrada', 'saida', 'erro')),
    tipo                text,                            -- texto | audio
    mensagem            text,
    ferramenta_chamada  text,                            -- ferramentas usadas na resposta, separadas por vírgula
    tokens_entrada      integer,
    tokens_saida        integer,
    tokens_estimados    boolean,                         -- true quando o n8n só tinha estimativa
    modelo              text,
    prompt_versao       integer,
    erro                text,
    execution_id        text,                            -- ID da execução no n8n (usado pelo coletor de uso)
    workflow            text,
    message_id          text,                            -- ID da mensagem no WhatsApp
    uso_coletado_em     timestamptz,                     -- preenchido pelo coletor de uso
    criado_em           timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS log_tenant_data   ON agentize.log_conversas (tenant, criado_em);
CREATE INDEX IF NOT EXISTS log_telefone_data ON agentize.log_conversas (telefone, criado_em);
CREATE INDEX IF NOT EXISTS log_erros         ON agentize.log_conversas (criado_em) WHERE erro IS NOT NULL;
CREATE INDEX IF NOT EXISTS log_uso_pendente  ON agentize.log_conversas (id)
    WHERE direcao = 'saida' AND uso_coletado_em IS NULL AND execution_id IS NOT NULL;

-- ---------------------------------------------------------------------------
-- 3. PREÇO POR MILHÃO DE TOKENS (parâmetro fácil de mudar)
-- Para mudar o preço, insira uma linha nova com a data de vigência;
-- o histórico antigo continua calculado com o preço da época.
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS agentize.precos_modelo (
    modelo                  text          NOT NULL,
    vigente_desde           date          NOT NULL,
    preco_entrada_usd_mtok  numeric(10,4) NOT NULL,   -- US$ por 1 milhão de tokens de entrada
    preco_saida_usd_mtok    numeric(10,4) NOT NULL,   -- US$ por 1 milhão de tokens de saída
    observacao              text,
    PRIMARY KEY (modelo, vigente_desde)
);

-- CONFERIR na página oficial antes de usar: https://api-docs.deepseek.com/quick_start/pricing
-- Os valores abaixo são o preço de lista do V4 Flash sem cache. Se a DeepSeek estiver
-- cobrando por horário (pico / fora de pico), use o valor de pico para não subestimar.
INSERT INTO agentize.precos_modelo (modelo, vigente_desde, preco_entrada_usd_mtok, preco_saida_usd_mtok, observacao)
VALUES ('deepseek-v4-flash', DATE '2026-01-01', 0.14, 0.28, 'valor inicial — conferir')
ON CONFLICT DO NOTHING;
