# Alibaba Token Plan para OpenCode

## O que é

Exemplo no rodapé

<img width="821" height="153" alt="rodape" src="https://github.com/user-attachments/assets/18606a2c-32e3-4fc5-adb5-84b377a3cb87" />

Exemplo na barra lateral

<img width="337" height="333" alt="lateral" src="https://github.com/user-attachments/assets/f5114773-059e-455a-bd26-62aac933dae2" />

Plugin do OpenCode v2 para acompanhar o consumo do **Alibaba Cloud Token
Plan**: na sidebar, saúde preditiva do mês, barras de consumo diário,
semanal e mensal (D/S/M), data de renovação e a janela de desconto
noturno (Off Nights). Na tela inicial e em terminal estreito, um compacto
de 1 linha no rodapé substitui o painel. O servidor do plugin também
anota a free quota dos modelos e mantém snapshots locais do consumo. Um
script de relatório em linha de comando resume o consumo das últimas
24 h, dos últimos 7 dias e a projeção do mês.

## Origem e contexto

Este pacote foi criado para o Token Plan **internacional** (site
`international` do comando `bl`), cuja janela de desconto noturno é
definida em **Singapura (UTC+8)**. É esse o sentido dos defaults:
`CONSOLE_SITE=international` e janela de 22:00 às 08:00 em
`Asia/Singapore`. Outros planos ou regiões de cobrança podem ajustar
essas variáveis (ver "Configuração" e "Fuso horário: Singapura ×
servidor"), sem editar código.

## Pré-requisitos

- **OpenCode v2** no `PATH` (o plugin é descoberto automaticamente no
  diretório global de plugins; nenhuma configuração manual é necessária).
- **bash** e **python3** (exigidos pelo instalador e pelos scripts).
- **`bl` (Bailian CLI)**: o instalador resolve e verifica. Em sistemas
  glibc usa o instalador binário oficial; em sistemas musl (onde o
  binário oficial não executa) usa a rota oficial npm do pacote
  `bailian-cli`, que exige node 18.17 ou mais recente.
- Conta do **Token Plan** com autenticação OAuth concluída pelo
  instalador em terminal interativo.

## Instalação

Mantenha a estrutura de pastas do pacote (em especial a subpasta
`plugin/`), defina a quota do seu plano (ver "Configuração") e rode:

```bash
chmod +x instalar.sh alibaba-token-stats.sh
export TOKEN_PLAN_MONTHLY_CREDITS=<total do seu plano>
./instalar.sh
```

O passo `chmod +x` é necessário quando os arquivos chegam por upload
manual ou clonagem sem o bit de execução. O instalador é idempotente:
rodá-lo de novo atualiza/repara a instalação.

Flags:

| Flag | Efeito |
|---|---|
| `--sem-auth` | Instala tudo sem o passo OAuth interativo (autentique depois rodando `./instalar.sh` num terminal). |
| `--diagnostico` | Só verifica e imprime o estado (não instala nada): `bl`, OpenCode, plugin, autenticação, quota configurada e fuso local do servidor. |
| `--abrir` | Ao final, abre o OpenCode (argumentos após `--` são repassados). |

Depois, confira a descoberta automática e, se o OpenCode já estiver
aberto, recarregue:

```bash
opencode plugin list
```

`/reload` no TUI força o recarregamento do plugin.

## Funcionalidades

### Painel (sidebar em sessão larga)

```
Token Plan · <usado>/<quota> cr
<símbolo> <pct>% · <saúde>
D <barra> <pct ou ··>
S <barra> <pct ou ··>
M <barra> <pct>
↻ <data> · <dias restantes>d
☾ ON até <hora local>        (ou ☾ OFF · em <horas>h · <hora local>)
<modelo> ·<entrada>–<saída> US$   (modelos com desconto noturno)
```

- **Saúde mensal**: forma e cor juntas — `●` confortável, `▲` atenção,
  `■` crítico, `○` início do ciclo — calculadas do ritmo observado e da
  projeção até a renovação, que preserva uma reserva do mês.
- **D (diário)**: consumo das últimas 24 h dividido pela meta por dia.
- **S (semanal)**: ritmo de consumo dividido pela meta.
- **M (mensal)**: percentual usado no ciclo (usado ÷ quota).
- **Renovação**: data e dias restantes, lidos da própria conta.

Com a sidebar visível, a leitura é somente o painel (nada é duplicado no
rodapé). As três barras usam a cor da saúde; o preenchimento carrega a
magnitude.

### Compacto de 1 linha (home e sessão estreita)

Na tela inicial (sem sidebar) e em sessão com o terminal mais estreito
que o limiar configurado (ver `TOKEN_PLAN_SIDEBAR_MIN_COLUMNS`), o
rodapé exibe uma única linha colorida:

```
<símbolo> <pct>% | ☾ ON <hora>     (ou ☾ OFF <horas>h <hora>)
```

### Off Nights e desconto noturno

A janela de tarifa reduzida é definida em Singapura e **exibida no
horário local do servidor** (ver seção própria). A lista de modelos com
desconto é lida da página oficial do Token Plan por um parser
estrito e **fail-closed**: qualquer falha de rede ou divergência de
formato resulta em "desconto noite: indisponível" — nunca em lista velha
ou parcial. Os preços ao lado de cada modelo são de catálogo,
convertidos para dólar com a taxa de câmbio configurada; são referência
comparativa, não custo em créditos do plano. A tentativa respeita um
intervalo mínimo de 6 h, mesmo em caso de falha.

### Free quota nos modelos e snapshots

O servidor anexa a free quota ao nome de exibição dos modelos do
provider configurado (restante e estado do Auto-Stop). Ele também grava
snapshots locais do consumo no mesmo arquivo usado pelo relatório em
linha de comando (`${XDG_STATE_HOME:-~/.local/state}/alibaba-token-plan/usage-history.json`),
que sustentam as barras D/S e o relatório. Todas as consultas externas
só ocorrem enquanto a TUI sinaliza atividade recente (gate de
atividade); sem atividade, o último estado publicado é mantido e nada
é consultado.

## Configuração

Tudo é configurável por variável de ambiente; nada de usuário fica
embutido no código. A quota precisa ser **a mesma** nos três processos
que leem essas variáveis: o shell do instalador (via `--abrir` ela já é
exportada ao OpenCode), o OpenCode (serviço e TUI) e os scripts. Caminhos
como `XDG_CONFIG_HOME` e `XDG_STATE_HOME` são infraestrutura de
localização de arquivos, não configuração do plugin.

| Variável | Default | Significado |
|---|---|---|
| `TOKEN_PLAN_MONTHLY_CREDITS` | — (sem default) | Quota mensal em créditos (inteiro > 0). A API não fornece o total, então defina o valor do seu plano. |
| `CONSOLE_SITE` | `international` | Site consultado no `bl`. |
| `OFF_NIGHTS_START_HOUR` / `OFF_NIGHTS_END_HOUR` | `22` / `8` | Início/fim da janela de desconto noturno, no fuso de `OFF_NIGHTS_TZ`. |
| `OFF_NIGHTS_TZ` | `Asia/Singapore` | Fuso que define a janela. |
| `FREE_QUOTA_PROVIDER` | `alibaba-token-plan` | Provider cujos modelos recebem a anotação de free quota. |
| `TOKEN_PLAN_NIGHT_DISCOUNT_URL` | página oficial do Token Plan | Fonte da lista de desconto noturno. |
| `TOKEN_PLAN_FX_URL` | https://api.frankfurter.app/latest?from=CNY&to=USD | Taxa CNY→USD para os preços do painel. |
| `TOKEN_PLAN_ACTIVITY_TTL_S` | `300` | Segundos sem sinal da TUI após os quais o servidor para de consultar. |
| `TOKEN_PLAN_SIDEBAR_MIN_COLUMNS` | `121` | Abaixo desta largura de terminal, a sessão exibe o compacto no rodapé em vez do painel. |
| `BAILIAN_CLI_VERSION` | (vazia = última) | Versão do `bailian-cli` na rota npm de instalação do `bl`. |

**Sobre a quota:** a API do `bl` entrega percentual e data de renovação,
mas **não fornece o total de créditos** do plano. Sem
`TOKEN_PLAN_MONTHLY_CREDITS` válida, percentual, renovação e saúde
seguem funcionando, mas créditos absolutos, snapshots e as barras D/S
ficam indisponíveis (`··`). Definida e inválida (não inteira ou não
positiva), o instalador e o relatório em linha de comando falham
nomeando a variável; o plugin apenas degrada como se ela estivesse
ausente. Nenhum valor é inventado em nenhum processo.

Duas variáveis internas do script de relatório
(`TOKEN_PLAN_USAGE_JSON` e `TOKEN_PLAN_STATE_FILE`) são encanamento
entre o shell e a fase interna do próprio script — não são configuração
de usuário e não devem ser definidas à mão.

## Fuso horário: Singapura × servidor

> A janela é **definida em Singapura**; a **exibição é no horário local
> do servidor** onde o OpenCode roda.

A oferta define a janela de 22:00 às 08:00 em Singapura (UTC+8). O
plugin mostra essa mesma janela convertida para o horário local: por
exemplo, 08:00 em Singapura corresponde a 21:00 em São Paulo do dia
anterior. Ver o horário local "andar" conforme o fuso do servidor é o
comportamento esperado, não um erro.

O instalador usa e preserva o relógio e o `TZ` do servidor e imprime o
fuso local no resumo e no `--diagnostico`, sem redefinir
`OFF_NIGHTS_TZ`. Para outro plano ou região de cobrança, ajuste
`OFF_NIGHTS_START_HOUR`, `OFF_NIGHTS_END_HOUR` e `OFF_NIGHTS_TZ` — ciente
de que, se a janela configurada não coincidir com a da página oficial,
a lista de descontos some (fail-closed) em vez de exibir dados
incompatíveis.

## Estrutura de arquivos

| Arquivo | Destino após instalar | Função |
|---|---|---|
| `instalar.sh` | — | Instalador unificado (`bl` + autenticação + plugin global). |
| `alibaba-token-stats.sh` | — (roda do pacote) | Relatório em linha de comando (ver abaixo). |
| `plugin/alibaba-token-plan/index.js` | `<config>/opencode/plugins/alibaba-token-plan/` | Servidor: consultas sob gate de atividade, snapshots, desconto noturno e preços. |
| `plugin/alibaba-token-plan/rpc.js` | idem | Contrato de comunicação servidor↔TUI. |
| `plugin/alibaba-token-plan/tui.tsx` | idem | TUI: painel, compacto e sinal de atividade. Só renderiza; não executa o `bl`. |
| `README.md` | — | Este documento. |

`<config>` é `${XDG_CONFIG_HOME:-~/.config}`. A descoberta do plugin pelo
OpenCode v2 é automática nesse diretório — não é preciso editar nenhum
arquivo de configuração do OpenCode.

## Relatório CLI

```bash
export TOKEN_PLAN_MONTHLY_CREDITS=<total do seu plano>
./alibaba-token-stats.sh
```

Imprime consumo, seção de 24 h, ritmo dos últimos 7 dias e projeção do
ciclo, com saúde textual (ritmo, meta diária, dias até esgotar/renovar).
Exige `TOKEN_PLAN_MONTHLY_CREDITS` válida: ausente ou inválida, ele
falha nomeando a variável, antes de qualquer consulta ou escrita de
snapshot. O histórico é o mesmo arquivo de snapshots do servidor do
plugin.

## Problemas comuns

Primeiro diagnóstico:

```bash
./instalar.sh --diagnostico
bl --version
```

- **"sem autenticação" / pendente de login**: rode `./instalar.sh` num
  terminal interativo e conclua o OAuth (colar a URL de retorno). Com
  `--sem-auth` o passo é apenas adiado — ele não autentica.
- **`bl` indisponível ou não encontrado**: `bl --version` precisa
  responder no terminal. Rode `./instalar.sh` para (re)instalar e garanta
  `~/.local/bin` no `PATH` de um terminal novo; o serviço do OpenCode
  precisa enxergar o `bl` para o painel sair do estado indisponível —
  reabra o OpenCode a partir desse terminal ou use `/reload`.
- **Barras D/S em `··`**: falta histórico de snapshots ao redor do
  corte (D precisa de snapshots do ciclo cercanho o instante de 24 h
  atrás). Com o OpenCode em uso, o servidor grava snapshots
  periodicamente; confira o arquivo em
  `${XDG_STATE_HOME:-~/.local/state}/alibaba-token-plan/usage-history.json`.
- **"desconto noite: indisponível"**: o servidor não conseguiu ler a
  página oficial (rede ou mudança de formato) — o comportamento é
  fail-closed de propósito. A próxima tentativa só ocorre após o
  intervalo mínimo e com atividade; verifique o acesso de rede à página
  oficial a partir do processo do OpenCode.
- **Sem créditos absolutos no painel**: a quota não está definida (ou é
  inválida) em algum dos processos. Exporte o mesmo valor no shell do
  OpenCode e recarregue.

## Limitações conhecidas

- O total de créditos do plano **não vem da API**: sem
  `TOKEN_PLAN_MONTHLY_CREDITS`, não há créditos absolutos, snapshots nem
  barras D/S (ver "Configuração").
- O host não expõe ao plugin o toggle manual da sidebar nem o
  `parentID` das sessões; nesses casos vale a regra por largura:
  esconder a sidebar manualmente num terminal largo deixa a sessão sem
  leitura, e forçar a sidebar num terminal depois estreitado pode exibir
  painel e compacto juntos (o ajuste manual do host prevalece).
- No início do ciclo ainda não há ritmo confiável: saúde e barras
  degradam até existir histórico suficiente.
- A lista de desconto noturno é fail-closed: diante de qualquer
  divergência, ela fica indisponível em vez de parcial.
- Os símbolos `☾` e `↻` dependem da fonte do terminal.
