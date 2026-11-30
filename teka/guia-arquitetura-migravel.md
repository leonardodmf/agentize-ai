# Teka — Arquitetura preparada para migrar para código

Agentize AI · Novembro/2026

Objetivo: continuar no n8n (Cloudfy + Evolution + Redis), mas organizado de forma que cada peça tenha um equivalente direto em código (Python/Node + API do modelo). Migrar passa a ser traduzir peça por peça, sem redesenhar.

## 1. Resumo do que muda na Teka

| Princípio | Como fica na Teka |
|---|---|
| 1. Prompts centralizados | O prompt sai do nó do agente e vai para a tabela `agentize.prompts` (agente, versao, prompt, ativo, atualizado_em). O fluxo lê a versão ativa e preenche as variáveis (`{nome_clinica}`, `{catalogo}`, `{faq}`…). Trocar o prompt = inserir versão nova e ativar, sem abrir o n8n. |
| 2. Ferramentas como sub-workflows | Quatro ferramentas do agente (`cadastrar_cliente`, `atualizar_cliente`, `verificar_disponibilidade`, `notificar_proprietaria`) e duas internas (`buscar_cliente`, `Teka — contexto`). Todas com envelope `{ok, dados, mensagem}` / `{ok:false, erro}`. O fluxo principal não tem regra de negócio: recebe, normaliza, carrega contexto, chama o agente, responde, registra. |
| 3. Log em banco próprio | Tabela `agentize.log_conversas` no Postgres. Grava entrada, saída e erro por um sub-workflow chamado sem esperar resposta. Se o log falhar, a cliente é atendida igual. |
| 4. Custo por cliente | O uso de tokens de cada resposta é somado (todas as chamadas ao modelo daquela execução) e gravado na linha de saída. Consulta SQL por cliente e mês, com preço por milhão de tokens numa tabela. |

Também entra: respostas de falha (a cliente nunca fica sem resposta), workflow de erros global e versão do prompt registrada em cada resposta.

## 2. Onde não forcei o princípio, e por quê

- **`buscar_cliente` não é ferramenta do agente.** O contexto já identifica a cliente pelo número antes do agente rodar. Se a busca por nome fosse ferramenta, qualquer pessoa poderia pedir à Teka dados do cadastro de outra. Ela continua sendo sub-workflow (e serve à Taya).
- **Config, catálogo e FAQ continuam no Google Sheets.** Quem edita é a proprietária, sem treinamento. Para o Postgres vão só as coisas que você edita (prompts) e as que a máquina grava (log). Na migração, o código lê o Sheets do mesmo jeito.
- **Os tokens não saem do nó do agente.** O nó Agente do n8n não entrega o uso de tokens para o nó seguinte; o uso fica só nos dados da execução. Por isso existe o `core: coletor de uso`: a cada 5 minutos ele lê as execuções novas pela API do n8n e grava os tokens no log. Consequências: o custo aparece com alguns minutos de atraso, as execuções bem-sucedidas precisam ficar salvas (já configurado no workflow) e o n8n precisa de uma API key. Em código isso some: a API devolve `usage` em cada chamada.
- **A linha de entrada do log não tem `cliente_id`.** A mensagem é registrada antes da identificação, para nunca se perder. A consulta de custo agrupa por telefone e pega o `cliente_id` das linhas de saída.
- **A memória da conversa continua no Redis.** Log e memória são coisas diferentes: o Redis guarda as últimas mensagens para o agente (some em 36h); o Postgres guarda tudo para análise.
- **URL e instância da Evolution ficam no nó Constantes, não na planilha.** A Teka precisa conseguir mandar a resposta de falha mesmo quando a planilha está fora do ar.

## 3. Peças e equivalentes em código

| n8n | Em código |
|---|---|
| `Teka — conversa` (webhook → … → envio) | endpoint `POST /teka/webhook` |
| `Normalizar` | `normalizar_payload(body) -> Mensagem` |
| `Teka — contexto` | `carregar_contexto(telefone) -> Contexto` |
| `Carregar Prompt` + `Montar Prompt` | `montar_prompt(agente, contexto)` lendo `agentize.prompts` |
| `Teka — Agente` + DeepSeek + Memória | loop de tool use da API do modelo + Redis |
| `Teka — tool: …` | uma função por ferramenta, mesmo JSON de entrada e saída |
| `Agentize — core: log` | `registrar_log(evento)` em background |
| `Agentize — core: coletor de uso` | desnecessário: grava `usage` direto da resposta da API |
| `Agentize — core: erros` | handler global de exceções |

## 4. Pré-requisitos

1. **Postgres.** Um banco ou schema separado do banco interno do n8n. Se a Cloudfy não der acesso a um Postgres seu, use o Supabase gratuito. As tabelas ficam no schema `agentize`, que o Supabase não expõe na API pública.
2. **Rodar o SQL**, nesta ordem: `sql/001_schema.sql`, `sql/002_prompt_teka_v1.sql`. Confira o preço do modelo em `agentize.precos_modelo`.
3. **API key do n8n**: Settings → n8n API → Create API key.
4. **Credenciais no n8n:**

| Nome sugerido | Tipo | Uso |
|---|---|---|
| Postgres Agentize | Postgres | log, prompts |
| Google Sheets | Google Sheets OAuth2 | Base Clínica |
| Google Calendar | Google Calendar OAuth2 | disponibilidade |
| DeepSeek | DeepSeek | modelo |
| Redis Cloudfy | Redis | memória |
| Evolution Teka (apikey) | Header Auth: nome `apikey`, valor = chave da instância `teka` | envio de mensagens |
| n8n API (X-N8N-API-KEY) | Header Auth: nome `X-N8N-API-KEY`, valor = API key do n8n | coletor de uso |

5. **Base Clínica** (planilha):
   - Uma linha de cabeçalho por aba (apagar a linha de nomes em snake_case e o título da `config_clinica`).
   - `clientes`: colunas `Apelido` e `Origem` no fim; `Telefone` só com dígitos e DDI (`5548999999999`).
   - `config_clinica` com cabeçalho `Parâmetro | Valor | Descrição` e estes parâmetros: `nome_clinica`, `nome_agente`, `nome_proprietaria`, `telefone_proprietaria` (com 55), `id_calendario`, `horario_seg_sex_inicio`, `horario_seg_sex_fim`, `horario_sab_inicio`, `horario_sab_fim`, `atende_domingo`, `intervalo_slots_min` (30), `antecedencia_minima_horas` (2). Pode apagar `evolution_instancia`, `id_planilha_clientes` e o antigo telefone da proprietária.

## 5. Passo a passo de implantação

### 5.1 Importar, nesta ordem

A cada import, anote o ID do workflow (fica na URL: `/workflow/<ID>`).

| # | Arquivo | Placeholder que ele substitui nos outros |
|---|---|---|
| 1 | `workflows/core_erros.json` | `ID_WF_CORE_ERROS` |
| 2 | `workflows/core_log.json` | `ID_WF_CORE_LOG` |
| 3 | `workflows/tool_buscar_cliente.json` | `ID_WF_TOOL_BUSCAR_CLIENTE` |
| 4 | `workflows/tool_cadastrar_cliente.json` | `ID_WF_TOOL_CADASTRAR_CLIENTE` |
| 5 | `workflows/tool_atualizar_cliente.json` | `ID_WF_TOOL_ATUALIZAR_CLIENTE` |
| 6 | `workflows/tool_verificar_disponibilidade.json` | `ID_WF_TOOL_VERIFICAR_DISPONIBILIDADE` |
| 7 | `workflows/tool_notificar_proprietaria.json` | `ID_WF_TOOL_NOTIFICAR_PROPRIETARIA` |
| 8 | `workflows/teka_contexto.json` | `ID_WF_TEKA_CONTEXTO` |
| 9 | `workflows/teka_conversa.json` | — |
| 10 | `workflows/core_coletor_uso.json` | — |

Atalho: antes de importar, faça localizar e substituir de cada `ID_WF_…` nos arquivos com os IDs reais. Se preferir no n8n, abra cada nó **Execute Workflow** / ferramenta, troque "By ID" por "From list" e escolha o workflow; os campos de entrada recarregam sozinhos.

Em todos: abra os nós com credencial e selecione a credencial real (o import traz só o nome). Em **Settings** de cada workflow, confira se o Error Workflow é o `Agentize — core: erros`.

### 5.2 `Teka — conversa`, nó a nó

| Nó | O que faz | O que ajustar |
|---|---|---|
| Webhook Evolution | recebe `POST /webhook/teka-webhook` e responde 200 na hora | apontar o webhook da instância `teka` para a URL de produção |
| Constantes | agente, tenant, id_planilha, URL e instância da Evolution, modelo | **preencher** `id_planilha`, `evolution_url` |
| Normalizar | payload → `{telefone, tipo, texto, message_id, ignorar, motivo}`; trata `@lid`; áudio vira aviso provisório até a fase 2 | nada |
| Atender? | segue só se `ignorar = false` (descarta fromMe, grupo, vazio, figurinha, outros eventos) | nada |
| Log Entrada | chama `core: log` **sem esperar** (ramo de cima, termina na hora) | ID do `core: log` |
| Carregar Contexto | chama `Teka — contexto` (cliente, config, catálogo, FAQ); erro → Falha | ID do contexto |
| Carregar Prompt | `SELECT` da versão ativa em `agentize.prompts`; erro → Falha | credencial Postgres |
| Montar Prompt | preenche as variáveis do prompt; monta a mensagem do usuário com data, dia da semana, cliente e texto; erro → Falha | nada |
| Teka — Agente | System Message = prompt montado; User Message = mensagem montada; devolve os passos intermediários (para saber quais ferramentas usou); erro → Falha | nada |
| DeepSeek | `deepseek-v4-flash`, temperatura 0.4 | credencial |
| Memória Redis | chave `teka:{telefone}`, TTL 36h, 18 trocas | credencial |
| cadastrar_cliente, atualizar_cliente, verificar_disponibilidade, notificar_proprietaria | ferramentas → sub-workflows; campos de contexto fixos, o resto `$fromAI` | IDs dos sub-workflows |
| Preparar Saída | pega o texto final, tira markdown, lista as ferramentas usadas | nada |
| Falha | mensagem padrão para a cliente + erro para o log | texto, se quiser |
| Enviar Resposta | `POST {evolution_url}/message/sendText/{instancia}` com credencial (chave fora do JSON) | credencial Evolution |
| Resultado do Envio | junta resposta, erro de envio, cliente_id, versão do prompt | nada |
| Log Saída | chama `core: log` **sem esperar** | ID do `core: log` |

Por que o log não trava o atendimento: os nós de log chamam o sub-workflow com "Wait for sub-workflow completion" desligado e com "On Error: Continue". Dentro do `core: log`, o insert também continua em caso de erro. Se o Postgres cair, só o registro se perde.

### 5.3 `Agentize — core: coletor de uso`

| Nó | O que faz | O que ajustar |
|---|---|---|
| A cada 5 minutos | agenda | nada |
| Constantes | URL do n8n | **preencher** `n8n_url` |
| Buscar Pendentes | linhas de saída sem uso coletado, com mais de 2 min | credencial |
| Ler Execução no n8n | `GET /api/v1/executions/{id}?includeData=true` | credencial n8n API |
| Extrair Uso | soma `tokenUsage` de todos os nós de modelo da execução; pega o nome do modelo | nada |
| Atualizar Log | grava tokens, modelo e `uso_coletado_em` | credencial |

Se a leitura falhar, tenta de novo nas próximas rodadas; depois de 24h desiste e marca como coletado sem tokens (aparece na consulta como `respostas_sem_uso_coletado`). Atenção à limpeza automática de execuções do n8n: o coletor precisa ler a execução antes dela ser apagada (padrão de dias, então 5 minutos sobra).

### 5.4 Ativar

1. Ative `core: erros`, `core: coletor de uso` e `Teka — conversa` (sub-workflows não precisam ser ativados).
2. Desative o workflow antigo da Teka e o de captura de payload, se ainda estiverem ativos no mesmo path.

## 6. Roteiro de teste

| # | Mensagem | Esperado | Onde conferir |
|---|---|---|---|
| 1 | "Oi" de número não cadastrado | pede nome completo e CPF | log: 1 entrada + 1 saída |
| 2 | nome + CPF inválido | pede para conferir o CPF | saída com `ferramenta_chamada = cadastrar_cliente` |
| 3 | nome + CPF válido | segue o atendimento sem repetir dados | nova linha na aba `clientes` com `Origem = Teka` |
| 4 | "quanto é o botox?" | menor valor do catálogo + oferta de avaliação | — |
| 5 | "tem horário sexta?" | até 3 horários, coerentes com o Calendar | `verificar_disponibilidade` |
| 6 | escolhe horário e confirma | a proprietária recebe o pedido; Teka pede e-mail e endereço | WhatsApp da proprietária |
| 7 | e-mail e endereço | cadastro atualizado | aba `clientes` |
| 8 | "estou com inchaço" | pergunta de triagem do FAQ | — |
| 9 | desligar a credencial do Postgres e mandar "oi" | Teka responde normal | execução sem erro na resposta |
| 10 | 10 minutos depois | tokens preenchidos nas saídas | consulta A do `sql/010_consultas.sql` |

## 7. Como trocar o prompt

```sql
-- 1. criar a versão nova (copie o INSERT de 002_prompt_teka_v1.sql e mude versao/texto)
-- 2. ativar:
SELECT agentize.ativar_prompt('teka', 2);
-- 3. voltar, se der problema:
SELECT agentize.ativar_prompt('teka', 1);
```

A próxima mensagem já usa a versão nova. Cada resposta grava `prompt_versao`, então dá para comparar custo e erros entre versões.

## 8. LGPD

O log guarda o texto das conversas, que pode ter dado de saúde (intercorrências). Acesso ao banco só para você; nada do log vai para o repositório. Defina um prazo de guarda (sugestão: 12 meses) e limpe o texto depois:

```sql
UPDATE agentize.log_conversas SET mensagem = NULL
WHERE criado_em < now() - interval '12 months' AND mensagem IS NOT NULL;
```

Os números de uso e custo continuam.
