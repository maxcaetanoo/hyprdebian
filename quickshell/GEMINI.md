# Diretrizes e Arquitetura do Ecossistema Quickshell + Hyprland

Este documento define as regras operacionais, arquiteturais, convenções de código, especificações de hardware e diretrizes de desenvolvimento para o ambiente de desktop composto por **Quickshell**, **Hyprland** e backends em **C/C++**.

Todas as sessões de desenvolvimento e agentes trabalhando neste repositório devem seguir estritamente estas diretrizes.

---

## 🗺️ 1. Mapeamento dos Diretórios Centrais

O ecossistema é distribuído em três diretórios fundamentais e independentes:

| Identificador | Caminho Absoluto | Descrição e Responsabilidade |
| :--- | :--- | :--- |
| `@[quickshell]` | `/home/suel/.config/quickshell` | **Interface do Usuário (Frontend QML)**: Componentes visuais, janelas dinâmicas, telas modulares, paletas de cores, internacionalização e gerenciamento de estado da UI. |
| `@[hypr]` | `/home/suel/.config/hypr` | **Compositor Wayland (Hyprland)**: Configurações em Lua (`hyprland.lua`), atalhos globais, regras de janela, workspaces e disparo da inicialização do Quickshell. |
| `@[bin]` | `/home/suel/.local/bin` | **Backend de Baixo Nível (C / C++)**: Binários compilados nativamente, microserviços de telemetria, scripts e ferramentas de apoio para alimentação de dados da UI. |
| `@[cache]` | `/home/suel/.cache/quickshell` | **Diretório Centralizado de Cache do Sistema**: Armazenamento exclusivo de dados transitórios, preferências persistentes (ex.: idioma ativo, estado de inicialização) e buffers de telemetria. Todo e qualquer cache do ecossistema deve residir estritamente dentro desta árvore em `~/.cache/`. |

---

## 📐 2. Diretrizes Arquiteturais e Regras de Desenvolvimento

### Regra 1: Responsabilidade Única por Arquivo QML (Telas Modulares)
1. **Um Arquivo = Uma Visão Exclusiva**: Cada janela, menu, tela ou painel deve residir em seu próprio arquivo `.qml` isolado.
2. **Carregamento sob Demanda (`Loader`)**: Componentes secundários ou expansíveis não devem ser instanciados de forma permanente. Devem ser carregados sob demanda via `Loader`, sendo descarregados (`active: false`) quando recolhidos para poupar memória RAM.

### Regra 2: Dimensionamento Dinâmico Intrínseco e Estabilidade no Wayland
1. **Cálculo Baseado em Conteúdo (`implicitWidth` / `implicitHeight`)**:
   - É terminantemente proibido utilizar tamanhos estáticos (*hardcoded*) arbitrários para janelas, caixas de diálogo ou painéis.
   - Cada tela deve calcular matematicamente sua largura e altura intrínsecas a partir do somatório de seus elementos internos visíveis, seus espaçamentos e suas margens de respiro (ex.: espaçamentos laterais mínimos para afastar elementos dos cantos).
   - O container visual externo deve vincular dinamicamente suas dimensões aos valores `implicitWidth` e `implicitHeight` do componente ativo, recalculando-os reativamente a cada mudança de estado.
2. **Prevenção de Colisão e Sobreposição**:
   - Nenhum elemento visual pode, sob qualquer circunstância, colidir, sobrepor ou ultrapassar os limites de outro componente durante expansões, retrações ou transições de estado.
3. **Estabilidade de Superfície Wayland (Anti-Jitter / Anti-Tremor)**:
   - Para evitar que o compositor Wayland (Hyprland) recalcule e desloque a posição da janela a cada frame da animação (causando tremidos ou saltos horizontais/verticais):
     - A janela raiz (`PanelWindow`) deve utilizar ancoragens estáveis e fundo transparente (`color: "transparent"`).
     - Usar máscara de entrada (`mask: Region { item: container }`) para que somente a área do elemento visual útil receba eventos de mouse (hover/clique), repassando os cliques do restante da tela transparente livremente para as janelas em segundo plano.
     - As transições de tamanho da interface devem ocorrer de forma fluida e simétrica internamente, mantendo o ponto de ancoragem estático e centralizado.

### Regra 3: Internacionalização (i18n) Obrigatória (en-US Padrão e pt-BR)
1. **Idioma Padrão do Sistema**: O idioma padrão (*default*) do ecossistema é estritamente o Inglês Americano (`en-US`).
2. **Proibido Texto Estático (*Hardcoded*)**: Nenhum texto visível ao usuário deve ser inserido diretamente nos arquivos de layout.
3. **Dicionário Centralizado de Idiomas**:
   - Manter um singleton centralizado (ex.: `i18n/I18n.qml`) contendo as chaves reativas para Inglês Americano (`en-US`) e Português do Brasil (`pt-BR`).
   - Todo rótulo, título, mensagem de erro, status ou data deve ser obtido via funções de tradução e formatação localizadas (ex.: `I18n.t("chave")` ou `I18n.formatShortDate(data)`).
   - Suporte nativo à alternância do idioma em tempo de execução via IPC (`quickshell ipc call locale set <lang>` ou `toggle`).
4. **Persistência Obrigatória de Idioma em Cache**:
   - Qualquer mudança de idioma feita pelo usuário (pela Central de Controle ou comando) deve ser salva automaticamente em `/home/suel/.cache/quickshell/locale`.
   - Na inicialização do Quickshell, o idioma salvo é restaurado imediatamente. Se não houver arquivo salvo, o padrão restaurado é sempre `en-US`.

### Regra 4: Sistema de Cores Pywal e Hot Reload Reativo (Sem Reiniciar o Quickshell)
1. **Integração Reativa com Pywal e Hot Reload**:
   - Consumir as cores geradas dinamicamente em `~/.cache/wal/colors.json`.
   - Suporte total aos modos Claro (*Light Mode*) e Escuro (*Dark Mode*).
   - **Proibido Reiniciar o Quickshell para Troca de Cores**: Ao alternar o tema (via `wal-theme`), as cores devem ser atualizadas exclusivamente via *hot reload* reativo em memória (sinal IPC `quickshell ipc call theme reload`), alterando as propriedades reativas do singleton `Theme.qml` em tempo real sem recarregar o processo ou recriar as janelas.
2. **Aplicação Proporcional 60-30-10**:
   - **60% - Fundo Dominante**: Base das superfícies primárias e painéis (derivada de `background` / `color0`).
   - **30% - Estrutura e Texto**: Textos primários/secundários, divisórias sutis, cartões internos e ícones neutros (derivada de `foreground`, `color7`, `color8`, `color15`).
   - **10% - Destaque (Accent)**: Ações primárias, estados ativos, seletores e foco (derivada da cor de maior contraste, ex.: `color4`, `color1` ou `color2`).
3. **Fallback Resiliente**: Se a paleta do Pywal não estiver presente, a interface deve possuir uma paleta padrão para impedir qualquer falha visual.

### Regra 5: Backend Exclusivo em C e C++ no `~/.local/bin/`
1. **Tecnologias do Backend**: Toda a lógica pesada, telemetria de hardware, sondagem de sistema e integração com APIs devem ser desenvolvidas exclusivamente em **C** ou **C++**.
2. **Localização e Otimização**:
   - Todos os binários devem residir em `/home/suel/.local/bin/` (presente no `PATH`).
   - O código-fonte correspondente e Makefiles devem residir em `~/.local/bin/src/`.
   - Compilação obrigatória com flags de alta performance: `-O2 -march=native -s -Wall -Wextra`.
3. **Comunicação com a UI e Autonomia Operacional**:
   - O Quickshell consome as saídas dos binários nativos via JSON através de `Quickshell.Io.Process` ou IPC/sockets UNIX, evitando loops de scripts interpretados pesados (Node.js/Python desnecessários em segundo plano).
   - Regras de sistema e hardware (como disposição de monitores, escalas, frequências, tela principal e atribuição exclusiva de espaços de trabalho) devem ser **editáveis pela UI do Quickshell**, porém **executadas e mantidas de forma 100% autônoma pelo Hyprland + binário C** (`qs-display`), garantindo funcionamento integral mesmo quando o Quickshell estiver inativo.
4. **Segurança de Memória e Programação Defensiva Obrigatória em C/C++**:
   - Como C não realiza checagens automáticas em tempo de execução, todo código-fonte em `~/.local/bin/src/` deve aplicar estritamente as mitigações abaixo (com **zero warnings** sob `-Wall -Wextra`):
     - **Prevenção de *Buffer Overflow***: Proibido usar funções sem limite de tamanho (`gets()`, `strcpy()`, `strcat()`, `sprintf()`, `scanf("%s", ...)`). Utilizar exclusivamente equivalentes limitados (`fgets()`, `snprintf()` com precisões explícitas como `%.63s`, `memcpy()` com checagem prévia de limites) e garantir terminação nula (`'\0'`) em toda string/buffer.
     - **Ponteiros Seguros (*Null Checks* e Zero *Dangling Pointers*)**: Inicializar todo ponteiro sem destino válido com `NULL`, validar (`if (!ptr) return;`) antes de desreferenciar e reatribuir `ptr = NULL` após `free(ptr)` quando o ponteiro permanecer no escopo, evitando lixo de memória, *use-after-free* e *double-free*.
     - **Zero Vazamentos de Memória e Recursos (*Memory / FD Leaks*)**: Toda alocação dinâmica (`malloc()`, `calloc()`, `realloc()`) e todo descritor/handle (`fopen()`, `open()`, `opendir()`, `popen()`, `socket()`) deve possuir liberação garantida (`free()`, `fclose()`, `close()`, `closedir()`, `pclose()`) em todos os caminhos de execução, incluindo saídas antecipadas de erro. Ao usar `realloc()`, armazenar o retorno em ponteiro temporário antes de sobrescrever o original.
     - **Zero Comportamento Indefinido (*Undefined Behavior - UB*)**: Inicializar todas as variáveis locais e `struct`s (`= {0}` ou `memset`) antes de qualquer leitura; validar sempre limites de arrays (`idx >= 0 && idx < len`), divisores não nulos e deslocamentos de bits válidos (nunca negativos nem `>=` largura do tipo).
     - **Prevenção de Estouro de Inteiro (*Integer Overflow*)**: Utilizar tipos adequados e de largura fixa (`<stdint.h>`: `int32_t`, `uint32_t`, `int64_t`, `uint64_t`, além de `size_t`/`ssize_t` para tamanhos e retornos de I/O); validar faixas de entrada (preferindo `strtol()`/`strtoul()` com validação de limites/erros) e checar overflows antes de cálculos de alocação ou índices.
     - **Rigidez em Entrada/Saída e Especificadores de Tipo (`printf`/`scanf`)**: Garantir correspondência exata entre argumentos e especificadores (`%d`, `%ld`, `%zu`, `%zd`, `%f`/`%lf`, macros `PRId64`/`PRIu64` de `<inttypes.h>`), sempre passar `&var` para variáveis simples em `scanf()`/`fscanf()` e validar o número de itens lidos retornado pela função.
     - **Portabilidade e Sinal de `char`**: Não presumir se `char` é `signed` ou `unsigned`; declarar explicitamente `signed char`, `unsigned char`, `int8_t` ou `uint8_t` quando o sinal importar. Ao passar caracteres para funções de `<ctype.h>` (`isdigit`, `isspace`, `isalnum`, `tolower`, etc.), aplicar obrigatoriamente cast para `(unsigned char)` para evitar UB com caracteres acentuados/UTF-8.
5. **Padrões de Solução Recomendados em C (Baseados em SEI CERT C / GCC)**:
   - **Buffer limitado (`STR31-C`) — `fgets` + `snprintf` com checagem de truncamento**:
     ```c
     char dst[128] = {0};
     int n = snprintf(dst, sizeof(dst), "%.110s", src);
     if (n < 0 || (size_t)n >= sizeof(dst)) { /* erro ou truncamento */ }
     ```
   - **Limpeza centralizada e `realloc` seguro (`MEM30-C`, `MEM31-C`, `EXP33-C`) — idioma `goto cleanup`**:
     ```c
     char *buf = NULL;
     FILE *f = NULL;
     int rc = -1;

     buf = calloc(1, 64);
     if (!buf) goto cleanup;
     char *tmp = realloc(buf, 128); // nunca sobrescrever buf diretamente antes de validar
     if (!tmp) goto cleanup;
     buf = tmp;

     f = fopen(path, "r");
     if (!f) goto cleanup;
     rc = 0;

     cleanup:
     if (f) { fclose(f); f = NULL; }
     if (buf) { free(buf); buf = NULL; }
     return rc;
     ```
   - **Inteiros sem overflow e `char` seguro (`INT32-C`, `STR34-C`, `STR37-C`) — `strtol` + `__builtin_mul_overflow` + `(unsigned char)`**:
     ```c
     // 1. Parse seguro de inteiro (INT32-C + STR37-C)
     errno = 0;
     char *end = NULL;
     long v = strtol(input, &end, 10);
     if (end == input || errno == ERANGE || v < INT32_MIN || v > INT32_MAX) return false;
     while (*end && isspace((unsigned char)*end)) end++;
     if (*end != '\0') return false;

     // 2. Multiplicação segura antes de alocar (GCC built-in / C23 <stdckdint.h>)
     size_t total = 0;
     if (__builtin_mul_overflow(count, elem_size, &total)) return NULL;
     void *arr = malloc(total);
     ```
   - **E/S tipada (`FIO47-C`) e Sanitizers em Debug**:
     - Usar `int64_t val = 0; if (fscanf(f, "%" SCNd64, &val) == 1) printf("%" PRId64 "\n", val);` (`<inttypes.h>`).
     - Ao depurar crashes ou suspeita de corrupção de memória em binários C, compilar temporariamente com `-g -O1 -fsanitize=address,undefined` (ASan + UBSan) para detectar *buffer overflow*, *use-after-free*, *memory leaks* e *UB* em tempo de execução (restaurando as flags `-O2 -march=native -s -Wall -Wextra` no build final).

### Regra 6: Diretório de Cache Centralizado (`~/.cache/quickshell/`)
1. **Isolamento e Localização Estrita**:
   - Todo e qualquer dado de cache, preferências transitórias (ex.: último idioma selecionado), estados da UI ou buffers devem residir exclusivamente dentro do diretório `/home/suel/.cache/quickshell/`.
   - É terminantemente proibido gravar caches temporários soltos na raiz de `$HOME` ou na raiz de `~/.cache/`.
2. **Resiliência na Ausência de Cache**:
   - Toda rotina que lê arquivos de cache deve tratar a ausência do arquivo como um evento normal e aplicar os valores padrão predefinidos do sistema (ex.: idioma `en-US`).
   - A criação de subdiretórios de cache deve ocorrer de forma automática e idempotente.

### Regra 7: Proibição de Botão "X" de Fechamento (Fechamento via Teclado e Desfoque)
1. **Zero Botões "X" de Fechar**:
   - É terminantemente proibido incluir botões visuais de fechar (ícones como "x", "✕", "󰅖", etc.) no canto superior direito ou em qualquer outra área de qualquer tela ou painel (atual ou futuro), incluindo `ControlCenterScreen`, `SearchScreen`, menus, submenus ou caixas de diálogo.
2. **Padrão Estrito de Fechamento**:
   - O encerramento de qualquer tela modular ou submenu deve ser realizado exclusivamente através de:
     - **Tecla `Escape` (`Esc`)**: Captura via teclado (`Keys.onEscapePressed`) emitindo `closeRequested()`.
     - **Afastamento do Cursor (Hover-Out / Desfoque)**: Ao afastar o mouse da área da janela (com tolerância configurada via timer, ex.: `closeGraceTimer` de 800ms) ou ao perder o foco para outra janela.
     - **Execução Conclusiva**: Ao disparar uma ação final direta (ex.: abrir um aplicativo pesquisado, selecionar uma ação de energia).
3. **Exceção Explícita — Fechamento de Janelas no `OverviewScreen` (`Super + Tab`)**:
   - Como exceção única e explícita à proibição acima, os cartões/miniaturas individuais de janelas abertas dentro do `OverviewWorkspacesScreen.qml` (`Super + Tab`) podem exibir um pequeno círculo vermelho (`Theme.dangerRed` / `#ff5f56`) com um `"✕"` (`Theme.dangerRedInk` / `#4d0000`) no canto superior direito para encerrar diretamente aquela janela específica do Hyprland (atualizando a visão geral em tempo real). A própria janela do `OverviewScreen` continua sem botão "X" e segue o padrão de fechamento via `Esc`, clique de foco ou desfoque.

### Regra 8: Padrão Visual de Navegação de Menus e Submenus (Carets Sem Contorno)
1. **Entrada e Aprofundamento (Caret Right)**:
   - Todo card, botão ou seletor que abre um submenu ou tela secundária de configuração deve exibir estritamente o glifo `nf-fa-caret_right` (`` / `U+F0DA`) no canto direito.
   - Revelação dinâmica ao posicionar o cursor no canto direito da opção (`isRightEdgeHovered`).
2. **Retorno e Saída (Caret Left)**:
   - Todo botão de retorno/voltar em telas de configuração ou submenus deve utilizar estritamente o glifo `nf-fa-caret_left` (`` / `U+F0D9`).
3. **Efeito Visual Sem Contorno (Apenas o Ícone Acendendo)**:
   - É terminantemente proibido utilizar contornos, bordas, caixas de fundo (`surfaceHover`) ou pílulas ao redor das setas de navegação de entrada ou retorno (`color: "transparent"`, `border.width: 0`).
   - O feedback interativo sob hover deve ser exclusivamente o acendimento direto da cor do próprio ícone Nerd Font (`Theme.muted` ➔ `Theme.accent`), com transição suave (`ColorAnimation { duration: 150 }`).

### Regra 9: Padrão Visual de Botões Liga/Desliga e Alternâncias (Atenuação de Opacidade)
1. **Preservação Contínua do Ícone Primário**:
   - É terminantemente proibido trocar bruscamente o glifo do ícone por símbolos cortados, diagonais ou caracteres desconexos ao desligar ou desativar uma função (ex.: manter sempre o ícone original de Wi-Fi `󰤨`, Bluetooth `󰂯`, DND `󰂛`, Headset `󰋍`, Alto-Falante `󰕾`, Microfone `󰍬`).
2. **Indicação de Estado Inativo / Desligado via Opacidade Suave**:
   - A indicação de estado inativo, desligado ou mudo deve ser realizada exclusivamente através da atenuação suave da opacidade do ícone para `0.35` (ou `0.40`), mantendo a forma, posição e proporção do símbolo intactas.
   - Animação de transição suave obrigatória em todos os botões: `Behavior on opacity { NumberAnimation { duration: 150 } }`.
3. **Harmonia de Cores e Proibição de Alertas Vermelhos em Inatividade Comum**:
   - No estado **Ligado (ON)**: O ícone exibe opacidade total (`1.0`) e alto contraste (`Theme.bg` sobre fundo ativo `Theme.accent` ou cor `Theme.accent`).
   - No estado **Desligado (OFF / Mudo)**: O ícone e os rótulos de estado adotam cor neutra atenuada (`Theme.fg` atenuado ou `Theme.muted`).
   - É terminantemente proibido tingir ícones ou textos de estados inativos comuns de vermelho (`Theme.powerOff` / erro), reservando cores de alerta exclusivamente para desligamento do sistema ou avisos críticos de hardware (ex.: bateria criticamente fraca).

### Regra 10: Princípios de Clean Code, Legibilidade e Padronização Estrutural
1. **Nomenclatura Clara, Expressiva e Intencional**:
   - Propriedades, funções e variáveis devem expressar claramente seu propósito e contexto, sem abreviações crípticas.
   - Propriedades booleanas devem usar prefixos descritivos (`is`, `has`, `should`, `can`). Ex.: `isDragging`, `hasCollision`, `isPointerOverWidget`.
   - Funções devem iniciar com verbos de ação no imperativo ou infinitivo (`resolveDragPosition`, `calculateSafeBounds`, `refreshGaps`).
2. **Funções Pequenas e Responsabilidade Única (SRP)**:
   - Funções devem ser curtas, atômicas e com escopo único e previsível.
   - Se uma função realiza cálculo de layout, detecção de colisão e escrita em disco, separe-a em funções auxiliares coordenadas.
3. **Cláusulas de Guarda (*Early Returns*) e Prevenção do Aninhamento Excessivo**:
   - Sempre utilize cláusulas de guarda (`if (!condition) return;`) no início de funções e manipuladores de eventos para validar pré-condições.
   - Evitar estruturas de decisão aninhadas em árvore (*Pyramid of Doom*).
4. **Eliminação Total de Código Morto (*Zero Dead Code*)**:
   - É expressamente proibido versionar comentários contendo blocos desativados de código (*commented-out code*), propriedades não utilizadas ou funções órfãs.
   - Sem poluição de logs: remover mensagens de depuração pontuais (`console.log`), mantendo apenas alertas estruturados defensivos (`console.warn`) onde houver tratamento de exceções.
5. **Formatação e Estruturação Consistente de Arquivos QML**:
   - Indentação estrita com **4 espaços** (sem caracteres de tabulação `\t`).
   - Remoção mandatória de espaços em branco residuais no final das linhas (*trailing whitespace*).
   - Sequenciamento lógico e canônico de membros dentro dos componentes:
     1. Identificador (`id`)
     2. Propriedades personalizadas (`property`, `readonly property`, `alias`)
     3. Sinais (`signal`)
     4. Dimensões, posições e ancoragens (`x`, `y`, `width`, `height`, `anchors`, `implicitWidth`, `implicitHeight`)
     5. Estilização e cores (`color`, `radius`, `border`, `opacity`)
     6. Animações e comportamentos reativos (`Behavior on ...`)
     7. Funções utilitárias e regras de negócio (`function`)
     8. Manipuladores de eventos e sinais (`onClicked`, `onPressed`, etc.)
     9. Elementos e componentes filhos visuais

### Regra 11: Vermelho Canônico Padrão para Ações de Fechar e Excluir (`hyprbar`)
1. **Referência Única de Cor Destrutiva (`Theme.dangerRed` / `#ff5f56`)**:
   - Toda ação visual de **fechar** ou **excluir** no ecossistema Quickshell (incluindo botões de lixeira, fundos de confirmação de exclusão em abas/itens, botões de fechar janelas no overview e botões de fechar/descartar em notificações) deve utilizar obrigatoriamente o vermelho canônico do botão de fechar da barra de título nativa (`hyprbars` em `/home/suel/.config/hypr/hyprland.lua`): `Theme.dangerRed` (`#ff5f56`).
2. **Contraste de Texto e Ícone sobre Fundo Vermelho (`Theme.dangerRedInk` / `#4d0000`)**:
   - Quando o fundo sólido estiver em `Theme.dangerRed` (`#ff5f56`), o glifo ou texto sobreposto deve utilizar `Theme.dangerRedInk` (`#4d0000`), mantendo consistência visual 1:1 com o botão de fechar da `hyprbar` e garantindo contraste legível.
3. **Proibição de Tons Rosados ou Genéricos em Fechar/Excluir**:
   - É expressamente proibido utilizar `Theme.powerOff` (`#f38ba8`, tom rosado), `Theme.color1` ou cores arbitrárias do Pywal para representar estados ou botões de **fechar** e **excluir**. `Theme.powerOff` permanece isolado para alertas de sistema/energia.

### Regra 12: Sincronismo Obrigatório com o Mini-Site de Tutorial (`docs/index.html`)
1. **Paridade Contínua entre Sistema e Tutorial**:
   - Sempre que qualquer funcionalidade, comportamento, atalho ou estética visual for adicionada, alterada ou removida no ecossistema (`@[quickshell]`, `@[hypr]` ou `@[bin]`), é obrigatório atualizar na mesma entrega o mini-site interativo de tutorial em `/home/suel/Projects/hyprdebian/docs/index.html`.
2. **Fidelidade Visual e Funcional 1:1**:
   - Tanto as simulações visuais e interativas (CSS/HTML/JS: cores, degradês, bordas, transparências, dimensões, animações e atalhos) quanto os textos explicativos em `en-US` e `pt-BR` do `docs/index.html` devem refletir exatamente o estado atual do sistema em produção, mantendo sistema e tutorial sempre idênticos.

---

## 💻 3. Especificações do Hardware e Otimização de Recursos

As configurações devem ser obrigatoriamente leves e calibradas para o hardware específico desta máquina:

### Perfil do Sistema
- **Dispositivo**: Lenovo ThinkPad
- **Sistema Operacional**: Debian GNU/Linux (forky/sid - x86_64)
- **Kernel Linux**: `7.2.12+deb14-amd64` (PREEMPT_DYNAMIC)
- **Processador (CPU)**: Intel(R) Core(TM) i5-8350U CPU @ 1.70GHz (4 núcleos / 8 threads)
- **Memória RAM**: 7.6 GiB total (~4.0 GiB disponível em uso padrão)
- **Swap**: 7.5 GiB
- **Placa Gráfica (GPU)**: Intel UHD Graphics 620 (rev 07, GT2 Integrada)
- **Armazenamento**: NVMe SSD Lite-On CA3
- **Compositor Wayland**: Hyprland v0.56.2 (Lua ABI)
- **Framework de Shell**: Quickshell v0.3.2

### Diretrizes de Economia de Recursos
1. **GPU Integrada (Intel UHD 620)**:
   - Evitar shaders pesados de desfoque (*blur*) excessivo e efeitos de partículas custosos.
   - Proibido manter animações em loop infinito sem elemento visível.
   - Pausar temporizadores e renderizadores quando os painéis estiverem ocultos (`visible: false`).
2. **Gerenciamento de RAM**:
   - Telas e módulos secundários devem usar `Loader` com descarregamento (`active: false`) ao recolher.
3. **Gerenciamento de Processos**:
   - Evitar *polling* agressivo de timers com intervalos muito curtos; priorizar notificações baseadas em eventos (`inotify`, sinais Wayland).

---

## 🛡️ 4. Tolerância a Falhas e Tratamento de Erros por Tela (Error Boundary)

1. **Princípio do Isolamento Total**:
   - A falha de um arquivo `.qml` nunca deve derrubar o restante da interface ou travar o Quickshell.
2. **Contenção Individual**:
   - Cada carregamento modular via `Loader` deve ser encapsulado em um componente `ErrorBoundary`.
   - Se o arquivo falhar (`status === Loader.Error`), apenas aquela área específica deve exibir um painel com:
     - Identificação do componente com erro.
     - Detalhes da falha (`errorString`).
     - Botão de tentativa de recarregamento (*Retry*).
   - O restante das telas e da interface continua funcionando normalmente.

---

## ⌨️ 5. Integração com Hyprland (`~/.config/hypr/hyprland.lua`)

1. **Arquivo Central**: Todos os atalhos e comportamentos globais são gerenciados estritamente em `/home/suel/.config/hypr/hyprland.lua`.
2. **Sintaxe Lua do Hyprland 0.56.2**:
   ```lua
   hl.bind("MODIFICADOR + TECLA", hl.dsp.exec_cmd("comando"))
   ```
3. **Atalhos Mandatórios do Quickshell**:
   - `SUPER + R`: Recarregar o Hyprland e reiniciar o Quickshell juntos de forma limpa via `qs-session reload` (elimina instâncias duplicadas/watchers órfãos e diretórios mortos preservando sempre o `qs-timer`).
   - `SUPER + CTRL + R`: Encerrar o Quickshell e seus watchers órfãos com segurança via `qs-session kill-quickshell` (sem tocar no `qs-timer`).

---

## 🚀 6. Fluxo de Inicialização do Sistema (Sequenciamento de Autostart)

```mermaid
flowchart TD
    A["1. Inicialização do Hyprland (hyprland.lua)"] --> B["2. Executa o Quickshell (quickshell -d)"]
    B --> C["3. Quickshell inicializa Bar, SystemTray e Notificações"]
    C --> D["4. Quickshell dispara o Autostart dos Aplicativos do Usuário"]
    D --> E["nm-applet, blueman-applet garantidos na Tray"]
```

---

## 🏆 7. A Regra de Ouro do Desenvolvimento

> [!IMPORTANT]
> **A Regra de Ouro**:
> **Geração de Código ➔ Reset/Recarga ➔ Debug nos Logs ➔ Correção ➔ Teste**.
>
> 1. Escrevemos ou alteramos o código.
> 2. Recarregamos/reiniciamos o componente afetado e inspecionamos obrigatoriamente os logs de erro em tempo real.
> 3. Se houver erro ou alerta: corrigimos imediatamente, recarregamos e inspecionamos os logs novamente.
> 4. Se surgir novo erro: repetimos o ciclo completo até zerar todas as falhas.
> 5. Finalizamos **apenas** quando o ecossistema subir limpo, com zero erros nos logs e atendendo integralmente à especificação.

### Regra 7.1: Debug Obrigatório via Logs Após Todo Reset/Recarga
Sempre que qualquer arquivo de `@[quickshell]`, `@[hypr]` ou `@[bin]` for alterado, é mandatório executar a recarga limpa e auditar os logs antes de concluir a tarefa:
1. **Recarga Segura**:
   - Utilizar sempre `qs-session reload` para recarregar Hyprland e Quickshell juntos sem deixar processos duplicados ou watchers órfãos (ou `hyprctl reload` para ajustes exclusivos de `hyprland.lua`).
2. **Inspeção Obrigatória de Logs Pós-Reset**:
   - **Hyprland**: validar `hyprctl configerrors` (obrigatoriamente vazio) e verificar ausências de erros de Lua/execução no log da sessão (`/run/user/<uid>/hypr/*/hyprland.log` ou `hyprctl rollinglog`).
   - **Quickshell**: ler o log mais recente em `/run/user/<uid>/quickshell/by-id/*/log.log` e `/home/suel/.cache/quickshell/session.log`, garantindo zero erros de QML, bindings quebrados ou falhas de `Loader`/`ErrorBoundary`.
   - **Backend C/C++**: compilar com `-O2 -march=native -s -Wall -Wextra` exigindo **zero warnings** e validar o comportamento real do binário.

### Regra 7.2: Exceção Absoluta — Preservação Inviolável do Timer em Andamento (`qs-timer`)
> [!CAUTION]
> **NUNCA interromper, matar ou reiniciar o timer em andamento do usuário!**

1. **Intocabilidade do `qs-timer`**:
   - O daemon `qs-timer daemon-loop` controla sessões reais de trabalho em andamento; encerrá-lo ou resetá-lo causa prejuízo direto ao usuário.
   - Em qualquer ciclo de debug, reset, limpeza de processos ou recarga, é **terminantemente proibido** encerrar (`kill`/`pkill`) o `qs-timer` ou sobrescrever/limpar os arquivos de estado ativo (`~/.cache/quickshell/timer_state.json` e `timer_recovery.json`).
2. **Verificação Pós-Recarga**:
   - Utilizar exclusivamente `qs-session reload` / `qs-session kill-quickshell` (que possuem proteção explícita para o `qs-timer`) e confirmar via lista de processos (`ps`) que o mesmo PID do `qs-timer daemon-loop` permaneceu ativo e intacto após o procedimento.

---

## 📦 8. Regras de Controle de Versão (Git)

Cada um dos três diretórios centrais (`@[quickshell]`, `@[hypr]`, `@[bin]`) possui repositório Git independente.

### Diretrizes Operacionais do Git:
1. **Regra 10.1 - Proibido Commit Sem Autorização Expressa**:
   - **NUNCA** efetuar commits de alterações a menos que o usuário dê uma ordem expressa e direta para tal.
2. **Regra 10.2 - Criação de Branch por Funcionalidade**:
   - Toda nova funcionalidade deve ser desenvolvida em uma branch dedicada (ex.: `feature/<nome-da-funcionalidade>`).
3. **Regra 10.3 - Atalhos de Emergência Ativos**:
   - Garantir a persistência dos atalhos `SUPER + R` e `SUPER + CTRL + R`.
4. **Regra 10.4 - Padrões de Commit em Inglês (Conventional Commits)**:
   - Formato obrigatório: `:emoji: type(scope): short description in english`.
5. **Regra 10.5 - Commits Atômicos e Separados por Funcionalidade**:
   - Cada funcionalidade, módulo, correção ou ajuste de infraestrutura deve ser commitado separadamente em um commit dedicado e atômico.
   - É terminantemente proibido criar commits monolíticos aglomerando múltiplos recursos ou arquivos não correlatos. Cada commit deve representar uma única unidade lógica e independente de trabalho.
6. **Regra 10.6 - Recarga Obrigatória do Hyprland e Quickshell ao Efetuar Commits**:
   - Sempre que efetuar commits no ecossistema (`@[quickshell]`, `@[hypr]` ou `@[bin]`), recarregar obrigatoriamente o Hyprland e reiniciar o Quickshell juntos via `qs-session reload` (eliminando instâncias duplicadas/órfãs e preservando integralmente o `qs-timer`) e validar que ambos subiram limpos sem erros.
7. **Regra 10.7 - Push Obrigatório Pós-Commit e Alerta de Merge / Conflitos**:
   - Sempre que efetuar commits após autorização do usuário (Regra 10.1), executar obrigatoriamente o `git push` para o remoto configurado — sincronizando também o monorepo unificado (`~/Projects/hyprdebian` ➔ `git@github.com:maxcaetanoo/hyprdebian.git`) quando as alterações pertencerem a `@[quickshell]`, `@[hypr]` ou `@[bin]`.
   - Caso o `push` ou a integração exija **merge**, `pull`/rebase por histórico divergente no remoto, resolução de conflitos ou merge entre branches com pendências, **nunca** sobrescrever histórico com `--force`: parar e **alertar imediatamente o usuário** explicando exatamente o que precisa ser mesclado/resolvido.

---

## 📜 9. Cache dos Padrões de Commits

### Tipos de Commit (`type`):
| Tipo | Descrição em Português | Uso Recomendado |
| :--- | :--- | :--- |
| `feat` | Novo recurso / funcionalidade | Inclusão de novas telas, widgets ou microserviços. |
| `fix` | Correção de problemas (bug fix) | Correção de falhas em layouts, QML ou binários C/C++. |
| `docs` | Mudanças na documentação | Alterações no `GEMINI.md`, READMEs ou comentários explicativos. |
| `test` | Alterações e criação de testes | Testes de unidade, testes de regressão ou scripts de validação. |
| `build` | Modificações em arquivos de build | Ajustes em Makefiles, CMakeLists, dependências do compilador. |
| `perf` | Melhorias de performance | Otimizações de renderização QML ou execução em C/C++. |
| `style` | Formatação de código | Indentação, espaços, ponto e vírgula (sem mudança funcional). |
| `refactor` | Refatoração de código | Reestruturação de código que não altera o comportamento final. |
| `chore` | Tarefas rotineiras de manutenção | Atualizações de `.gitignore`, ferramentas auxiliares. |
| `cleanup` | Limpeza de código-fonte | Remoção de trechos obsoletos, comentários desnecessários. |
| `remove` | Exclusão de arquivos ou módulos | Remoção de telas ou utilitários descontinuados. |
| `init` | Commit inicial do projeto | Primeiro commit de um repositório ou módulo base. |
| `revert` | Reversão de commit | Desfaz alterações introduzidas por commit anterior. |
| `security` | Segurança | Correção de vulnerabilidades ou problemas de privilégio. |

### Emojis Recomendados:
| Código do Emoji | Emoji | Descrição / Tipo Associado |
| :--- | :---: | :--- |
| `:sparkles:` | ✨ | `feat` (Novas funcionalidades) |
| `:bug:` | 🐛 | `fix` (Correção de bugs) |
| `:books:` | 📚 | `docs` (Documentação) |
| `:test_tube:` | 🧪 | `test` (Testes automatizados) |
| `:package:` | 📦 | `build` (Dependências e empacotamento) |
| `:zap:` | ⚡ | `perf` (Desempenho e velocidade) |
| `:art:` | 🎨 | `style` (Design visual e estilo de código) |
| `:recycle:` | ♻️ | `refactor` (Refatoração de código) |
| `:wrench:` | 🔧 | `chore` (Tarefas de manutenção e configurações) |
| `:fire:` | 🔥 | `remove` (Remoção de código ou arquivos obsoletos) |
| `:tada:` | 🎉 | `init` (Início do repositório/projeto) |
| `:rewind:` | ⏪ | `revert` (Reversão de alterações) |
| `:lock:` | 🔒 | `security` (Correções e melhorias de segurança) |

---

## 🕊️ 10. Filosofia GNU, Modularidade e Independência de Software Livre

1. **Princípio do Software Livre (GNU)**:
   - Preservar a liberdade de inspecionar, modificar, aprimorar e reutilizar cada componente de forma aberta e auditável.
2. **Independência Estrita e Não-Regressão**:
   - **NUNCA** remover ou alterar uma função ou componente que possa quebrar ou comprometer outra funcionalidade existente no sistema.
   - Cada tela, utilitário em C/C++ ou bind do Hyprland deve operar de maneira desacoplada.
   - Se um módulo for removido ou refatorado, nenhum outro módulo dependente pode ficar órfão ou gerar falhas em cascata.
