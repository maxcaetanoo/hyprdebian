# HyprDebian — Hyprland + Quickshell + Native C/C++ Ecosystem

Repositório unificado contendo as configurações do compositor **Hyprland**, a interface em QML do **Quickshell** e todos os backends nativos em **C/C++** em `~/.local/bin`.

## Estrutura do Repositório

| Diretório | Destino na instalação | Descrição |
| :--- | :--- | :--- |
| `hypr/` | `~/.config/hypr/` | Configuração Lua do Hyprland (`hyprland.lua`), atalhos e regras de janela/monitor. |
| `quickshell/` | `~/.config/quickshell/` | Interface modular em QML, temas Pywal/Kvantum, i18n, widgets, SDDM e lockscreen. |
| `bin/` | `~/.local/bin/` | Fontes C/C++ (`src/`), `Makefile`, plugin `libhyprbars.so`, `libmacfinder.so`, `wal-theme` e wrapper `dolphin`. |
| `docs/` | — | Documentação técnica ([SYSTEM_AUDIT.md](docs/SYSTEM_AUDIT.md)) e mini site tutorial interativo ([index.html](docs/index.html)). |
| `install.sh` | — | Instalador raiz universal que distribui cada diretório para o `$HOME` do usuário atual, compila os binários e provisiona o ambiente. |

## Tutorial Interativo & Documentação

- **Mini Sistema Dinâmico (GitHub Pages)**: [https://maxcaetanoo.github.io/hyprdebian/](https://maxcaetanoo.github.io/hyprdebian/) *(ou abra `docs/index.html` localmente no navegador)*
- **Auditoria Técnica & Design System**: [docs/SYSTEM_AUDIT.md](docs/SYSTEM_AUDIT.md)

## Instalação Rápida

```bash
git clone https://github.com/maxcaetanoo/hyprdebian.git
cd hyprdebian
./install.sh
```

O script `install.sh` detecta automaticamente `${HOME}` do usuário logado (sem nenhum caminho fixo), separa `hypr/`, `quickshell/` e `bin/` para suas localizações exatas (`~/.config/hypr`, `~/.config/quickshell` e `~/.local/bin`), compila todos os binários nativos em `~/.local/bin/` e configura Pywal, Kvantum, Dolphin, fontes e serviços de usuário.

### Opções do Instalador

- `./install.sh --deploy-only`: apenas separa e copia `hypr/`, `quickshell/` e `bin/` para as pastas de destino em `$HOME` sem instalar pacotes ou compilar.
- `./install.sh --no-sudo`: instala configs de usuário e compila os backends sem usar `sudo`.
- `./install.sh --build-only`: separa os arquivos e compila os backends nativos em C/C++.
- `./install.sh --portable`: compila com `-march=x86-64` genérico em vez de `-march=native`.

## Licença

Este projeto é distribuído sob a licença **GNU General Public License v3.0 (GPL-3.0)** — consulte [LICENSE](LICENSE).

As atribuições e licenças compatíveis de componentes de terceiros incluídos no repositório (`Hyprland`/`hyprbars`, protocolos Wayland, headers do ONNX Runtime, tema Kvantum `WhiteSur` e `JetBrainsMono Nerd Font`) estão documentadas em [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
