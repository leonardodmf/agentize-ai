# Teka — Contratos das ferramentas

Cada ferramenta é um sub-workflow do n8n com entrada e saída em JSON fixas. Na migração para código, cada uma vira uma função com a mesma assinatura (e o mesmo JSON Schema no `tools` da API do modelo).

## Envelope padrão de saída

Sucesso:

```json
{ "ok": true, "dados": { }, "mensagem": "texto curto para o agente" }
```

Erro:

```json
{ "ok": false, "erro": { "codigo": "CODIGO_EM_MAIUSCULAS", "mensagem": "explicação curta", "recuperavel": true } }
```

- `recuperavel: true` → o agente pode corrigir a entrada e tentar de novo (CPF digitado errado, data em formato errado).
- `recuperavel: false` → problema de sistema ou de permissão; o agente não insiste e avisa a proprietária.
- Nenhuma ferramenta lança exceção para erro esperado. Exceção só para falha inesperada, que cai no workflow de erros e no log.

## Quem preenche cada campo

- **IA**: o modelo preenche (`$fromAI` no nó da ferramenta).
- **Fixo**: o fluxo principal preenche com dados da conversa. O modelo não vê nem altera. É isso que impede o agente de, por exemplo, atualizar o cadastro de outro número.

---

## cadastrar_cliente — `Teka — tool: cadastrar_cliente`

| Entrada | Tipo | Quem | Regra |
|---|---|---|---|
| nome | string | IA | nome e sobrenome |
| cpf | string | IA | 11 dígitos, dígitos verificadores válidos |
| telefone | string | Fixo | número da conversa |
| id_planilha | string | Fixo | Base Clínica |

Saída `dados`: `id` (CLI088), `ja_existia` (bool), `telefone_vinculado` (bool, opcional), `telefone_diferente` (bool, opcional).

Comportamento: confere o CPF antes de criar. CPF já cadastrado sem telefone → vincula o número atual. CPF já cadastrado com outro número → não altera e devolve `telefone_diferente: true`. Grava `Origem = Teka`.

Erros: `NOME_INCOMPLETO`, `CPF_INVALIDO` (recuperáveis); `ERRO_PLANILHA` (não recuperável).

## atualizar_cliente — `Teka — tool: atualizar_cliente`

| Entrada | Tipo | Quem | Regra |
|---|---|---|---|
| id_cliente | string | IA | ID do cadastro (CLI042) |
| telefone | string | Fixo | número da conversa |
| email, endereco, bairro, municipio, uf, cep | string | IA | só os informados; vazios são ignorados |
| id_planilha | string | Fixo | Base Clínica |

Saída `dados`: `id`, `campos_atualizados` (lista).

Comportamento: só atualiza se o telefone do cadastro bater com o número da conversa. Atualiza a linha pelo ID; não cria linha nova.

Erros: `CLIENTE_NAO_ENCONTRADA`, `EMAIL_INVALIDO`, `CEP_INVALIDO`, `NADA_PARA_ATUALIZAR` (recuperáveis); `TELEFONE_NAO_CONFERE`, `ERRO_PLANILHA` (não recuperáveis).

## verificar_disponibilidade — `Teka — tool: verificar_disponibilidade`

| Entrada | Tipo | Quem | Regra |
|---|---|---|---|
| data | string | IA | AAAA-MM-DD, hoje ou futura |
| id_procedimento | string | IA | ID do catálogo (PR003) |
| id_planilha | string | Fixo | Base Clínica |

Saída `dados`: `data`, `dia_semana`, `procedimento {id, nome}`, `duracao_min`, `horarios` (até 8, "HH:MM").

Comportamento: horário de atendimento, intervalo entre horários e antecedência mínima vêm da `config_clinica`; duração e buffer vêm de `procedimentos`. Evento de dia inteiro no Calendar bloqueia o dia. Fuso fixo de Brasília, sem depender do servidor.

Erros: `DATA_INVALIDA`, `DATA_PASSADA`, `PROCEDIMENTO_NAO_ENCONTRADO` (recuperáveis); `CONFIG_INCOMPLETA`, `ERRO_AGENDA` (não recuperáveis). Domingo sem atendimento → `ok: true` com lista vazia.

## notificar_proprietaria — `Teka — tool: notificar_proprietaria`

| Entrada | Tipo | Quem | Regra |
|---|---|---|---|
| motivo | string | IA | pedido de agendamento, intercorrência, urgência, desconto, reclamação, falha no atendimento |
| resumo | string | IA | uma ou duas frases |
| nome_cliente | string | Fixo | do cadastro ou do WhatsApp |
| telefone_cliente | string | Fixo | número da conversa |
| evolution_url, evolution_instancia | string | Fixo | nó Constantes |
| id_planilha | string | Fixo | Base Clínica |

Saída `dados`: `notificada` (bool), `urgente` (bool).

Comportamento: número da proprietária vem de `telefone_proprietaria` na `config_clinica`. Motivo com "urg" sai marcado como URGENTE.

Erros: `ENTRADA_INVALIDA` (recuperável); `CONFIG_INCOMPLETA`, `ERRO_ENVIO` (não recuperáveis).

## buscar_cliente — `Teka — tool: buscar_cliente` (uso interno)

Não é ferramenta do agente da Teka: é chamada pelo `Teka — contexto` para identificar quem está escrevendo. Se fosse ferramenta, qualquer pessoa poderia pedir à Teka dados do cadastro de outra pelo nome. Fica disponível para a Taya, que é uso interno.

| Entrada | Tipo | Regra |
|---|---|---|
| telefone | string | compara DDD + 8 últimos dígitos (resolve 55 e nono dígito) |
| nome | string | opcional; busca parcial sem acento em Nome Completo e Apelido |
| id_planilha | string | Base Clínica |

Saída `dados`: `encontrado`, `total`, `criterio`, `clientes` (até 5: `id, nome, apelido, telefone, tem_cpf, tem_email, tem_endereco`). CPF e endereço completos nunca saem.

Erros: `ENTRADA_INVALIDA` (recuperável); `ERRO_PLANILHA` (não recuperável).

---

## Próximas ferramentas (fase 3 e 4), mesmo padrão

| Ferramenta | Entrada (IA) | Entrada (fixo) | Saída `dados` |
|---|---|---|---|
| criar_agendamento | id_procedimento, data_hora (AAAA-MM-DD HH:MM) | telefone, id_cliente | id (AG-…), inicio, fim |
| listar_agendamentos | — | telefone | agendamentos futuros não cancelados |
| alterar_agendamento | id_agendamento, nova_data_hora | telefone | id, inicio, fim |
| cancelar_agendamento | id_agendamento | telefone | id, status |
| confirmar_presenca | id_agendamento | telefone | id, status |
