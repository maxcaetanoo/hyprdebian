# Ecossistema Quickshell + Hyprland (x86_64)

Ambiente de desktop modular construído com **Quickshell (Qt6 / QML)**, **Hyprland (configuração em Lua)** e **backends nativos em C/C++** compilados com otimizações de hardware (`-O2 -march=native`).

Projetado para rodar em **qualquer computador Linux x86_64** (notebooks ou desktops, GPUs Intel, AMD ou NVIDIA, Debian/Ubuntu, Arch Linux ou Fedora) e com **qualquer nome de usuário**, sem caminhos fixos no código.

---

## 🗺️ Arquitetura de Diretórios

| Diretório | Função |
| :--- | :--- |
| `~/.config/quickshell` | **Frontend QML**: `shell.qml`, barra dinâmica (`DynamicBar.qml`), Central de Controle, telas modulares, widgets, i18n (`en-US` / `pt-BR`), paleta Pywal reativa (`Theme.qml`) e `install.sh`. |
| `~/.config/hypr` | **Compositor Hyprland**: `hyprland.lua` com atalhos, janelas, workspaces, monitores e autostart do Quickshell. |
| `~/.local/bin` | **Backends Nativos em C** (`qs-*`), wrappers (`dolphin`, `wal-theme`) e código-fonte em `~/.local/bin/src/`. |
| `~/.local/lib` | Biblioteca `libmacfinder.so` (customizações Sonoma Finder no Dolphin) e plugins Qt6 locais quando instalados sem root. |
| `~/.cache/quickshell` | **Cache Centralizado**: idioma ativo, tema/accent, estado de widgets, notas adesivas, timers, layout de monitores e logs de sessão. |

---

## 💻 Requisitos (x86_64)

- Linux **x86_64** com **Wayland** e **systemd** (para sessão do usuário e `qs-tray.service`).
- **Hyprland** (v0.56+ com suporte a `hyprland.lua`).
- **Quickshell** (v0.3+).
- Compilador C (`gcc`/`cc`), `make`, `pkg-config` e headers de desenvolvimento (`wayland`, `libsystemd`, `libpng`, `zlib`, `pam`).
- Aplicativos integrados: `kitty`, `dolphin`, `kvantum` (Qt6), `pywal`/`pywal16`, `grim`, `slurp`, `wl-clipboard`, `fzf`, `fuzzel`, `playerctl`, `ffmpeg` e `JetBrainsMono Nerd Font`.

> O script [`install.sh`](install.sh) detecta automaticamente a distribuição (`apt-get`, `pacman` ou `dnf`) e instala todas as dependências disponíveis, além de baixar a fonte **JetBrainsMono Nerd Font** se ela ainda não estiver instalada.

---

## 🚀 Instalação Rápida

### 1. Posicionar os repositórios

Garanta que os três diretórios do ecossistema estejam nos seus respectivos caminhos de usuário:

```bash
# Frontend Quickshell (contém shell.qml, telas, assets e install.sh)
~/.config/quickshell

# Configuração do Hyprland (hyprland.lua)
~/.config/hypr

# Backends C + Makefile + wrappers (dolphin, wal-theme)
~/.local/bin
```

> Se você clonou o repositório do Quickshell em outro diretório temporário (por exemplo, `~/quickshell`), ao rodar `./install.sh` de lá ele sincronizará automaticamente os arquivos para `~/.config/quickshell`.

### 2. Executar o instalador

**Instalação completa (recomendada — instala dependências do sistema, compila todos os binários C e provisiona temas/Dolphin/serviços):**

```bash
chmod +x ~/.config/quickshell/install.sh
~/.config/quickshell/install.sh
```

**Instalação sem privilégios `sudo` (compila com o toolchain já instalado e usa fallback local quando possível):**

```bash
~/.config/quickshell/install.sh --no-sudo
```

**Apenas reaplicar/reparar configurações de usuário (rápido e idempotente, executado automaticamente pelo `shell.qml` e pelo wrapper `dolphin`):**

```bash
~/.config/quickshell/install.sh --ensure-user-config
```

### 3. Instalar Hyprland e Quickshell (se ainda não estiverem no sistema)

Caso `hyprland` ou `quickshell` não venham nos repositórios padrão da sua distribuição:

- **Arch Linux**:
  ```bash
  sudo pacman -S hyprland
  yay -S quickshell-git
  ```
- **Fedora**:
  ```bash
  sudo dnf install hyprland
  # Quickshell via COPR ou compilação a partir do código-fonte oficial
  ```
- **Debian / Ubuntu**:
  Instale os pacotes do **Hyprland** e do **Quickshell** compatíveis com a sua versão (repositórios oficiais do Debian testing/sid ou compilação a partir do código-fonte).

---

## ✨ O que o `install.sh` Configura Automaticamente

1. **Portabilidade Total de Caminhos e Hardware**:
   - Detecção dinâmica do diretório `$HOME` em tempo de execução no QML (`Theme.homeDir`, `Theme.binDir`, `Theme.cacheDir`), no Lua (`hyprland.lua`) e em C (`qs-paths.h`).
   - Detecção automática do dispositivo de brilho em `/sys/class/backlight/` (`intel_backlight`, `amdgpu_bl0`, `nvidia_0`, `acpi_video0`, etc.) e de baterias `BAT*` (ou operação limpa em desktops sem bateria/eDP).
   - Fallback automático de monitores quando não há tela interna `eDP-1`.
2. **Compilação Nativa Otimizada em C**:
   - Compila todos os microserviços `~/.local/bin/qs-*` e `~/.local/lib/libmacfinder.so` com `-O2 -march=native -s -Wall -Wextra` via `~/.local/bin/src/Makefile`.
3. **Dolphin Estilo Sonoma Finder + Kitty + Pywal**:
   - Provisiona `~/.config/dolphinrc` com **barra de status em largura total (`ShowStatusBar=FullWidth`)**, `HomeUrl` dinâmico e sem painel Konsole.
   - Instala layout minimalista da barra de ferramentas (`dolphinui.rc`), override D-Bus (`org.kde.dolphin.FileManager1.service`) apontando para `~/.local/bin/dolphin` e biblioteca `libmacfinder.so`.
   - Configura **Kitty** como terminal padrão do Dolphin (`kdeglobals` via template do Pywal) e garante **texto e ícones selecionados em branco (`#ffffff`)** tanto no modo Claro quanto no modo Escuro (na barra lateral Places, modos de visualização e toolbar).
4. **Temas Pywal + Kvantum com Hot Reload**:
   - Provisiona templates do Pywal (`kdeglobals`, `colors-hyprland.lua`) e bases `WhiteSur` / `WhiteSurDark` do Kvantum, gerando `KvMacFinderPywal` automaticamente.
   - A troca de temas (`wal-theme`) atualiza o Quickshell em tempo real via IPC sem reiniciar o processo.
5. **Serviços e Ambiente**:
   - Configura `~/.config/systemd/user/qs-tray.service` usando `%h/.local/bin/qs-tray daemon` e ativa o serviço no `systemd --user`.
   - Garante `~/.local/bin` no `PATH` (`~/.profile` / `~/.bashrc`) e o idioma padrão `en-US` em `~/.cache/quickshell/locale`.

---

## ⌨️ Atalhos Essenciais (Hyprland)

| Atalho | Ação |
| :--- | :--- |
| `Super + R` | Recarrega o Hyprland e reinicia o Quickshell de forma limpa (`qs-session reload`), preservando o `qs-timer`. |
| `Super + Ctrl + R` | Encerra apenas o Quickshell e processos órfãos (`qs-session kill-quickshell`). |
| `Super + Tab` | Abre o **OverviewScreen** (visão geral interativa de janelas e workspaces). |
| `Esc` | Fecha qualquer tela modular, menu ou painel aberto. |

### Comandos IPC Úteis

```bash
# Alternar idioma em tempo de execução (salvo em ~/.cache/quickshell/locale)
quickshell ipc call locale toggle
quickshell ipc call locale set pt-BR
quickshell ipc call locale set en-US

# Recarregar paleta de cores Pywal em tempo real (hot reload sem reiniciar)
quickshell ipc call theme reload

# Alternar tema claro / escuro
wal-theme toggle
```

---

## 🛠️ Solução de Problemas e Logs

- **Verificar erros na configuração do Hyprland**:
  ```bash
  hyprctl configerrors
  ```
- **Inspecionar logs em tempo real do Quickshell**:
  ```bash
  ls -lt "/run/user/$(id -u)/quickshell/by-id/"*/log.log | head -n 1
  tail -f ~/.cache/quickshell/session.log
  ```
- **Recompilar manualmente todos os backends C**:
  ```bash
  make -B -C ~/.local/bin/src
  ```
- **Reiniciar o ecossistema com segurança (preservando timers ativos)**:
  ```bash
  ~/.local/bin/qs-session reload
  ```
