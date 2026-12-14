# Wallpaper Engine for KDE Plasma 6

Um provedor de wallpaper animado integrado às configurações do KDE Plasma 6. Usa o runtime do Waywallen para renderização isolada e o Open Wallpaper Engine para cenas/Web, mas **toda a interface de uso fica dentro da página de configuração do wallpaper no Plasma**.

**Não existe uma GUI do Waywallen nesta distribuição.** O serviço inicia em segundo plano com \`--no-ui --no-tray\`; não há janela, tray, ícone próprio, atalho de aplicativo nem segunda tela de configurações. A biblioteca, as propriedades da cena, as opções de exibição e o Workshop ficam na configuração do provedor de wallpaper do KDE.

## Instalação — um único comando

Requisitos: KDE Plasma 6, systemd de usuário, sessão D-Bus do KDE, internet e Steam desktop instalado para o fluxo do Workshop.

Prévia deste PR:

~~~sh
curl -fL https://raw.githubusercontent.com/lueefr/wallpaper-engine-kde-plugin/maintenance/plasma-6.8-waywallen-isolation/install.sh | bash
~~~

Depois do merge para \`main\`, o endereço permanente será:

~~~sh
curl -fL https://raw.githubusercontent.com/lueefr/wallpaper-engine-kde-plugin/main/install.sh | bash
~~~

O usuário executa somente esse instalador. Ele detecta a arquitetura (\`x86_64\` ou \`aarch64\`), consulta a release integrada, lê o manifesto e baixa automaticamente **três pacotes separados**:

1. **Waywallen runtime** — AppImage do daemon/renderer, compilado do commit mais recente do projeto.
2. **Wallpaper Engine for KDE** — pacote Plasma construído do waywallen-display, com o painel de controle deste fork embutido.
3. **Open Wallpaper Engine** — plugin de cenas/Web já compilado e com os controles de compatibilidade deste fork.

Cada download é verificado com SHA-256 antes da instalação. Os pacotes são publicados separadamente; não há um arquivo monolítico que o usuário precise extrair e instalar componente por componente.

O instalador instala automaticamente a dependência Qt 6 WebSockets quando ela estiver ausente, usando o gerenciador de pacotes da distribuição (em Arch Linux, prefere \`yay\`). Essa etapa pode solicitar autenticação administrativa apenas para a dependência de sistema; o restante da instalação é local ao usuário.

O processo Waywallen é instalado como serviço systemd de usuário e executado com:

~~~sh
waywallen --no-ui --no-tray --ws-port=49273
~~~

O pacote Plasma reutiliza o ID `com.github.catsout.wallpaperEngineKde` do provedor clássico: a instalação atualiza a entrada existente em vez de adicionar um segundo provedor. O instalador não cria um atalho para Waywallen nem registra uma aplicação gráfica de inicialização. Para usar o plugin, abra **Configurações do sistema → Papel de parede** e escolha **Wallpaper Engine for KDE**. Reinicie a sessão do Plasma se a página ainda não aparecer após a instalação.

## Interface dentro do KDE Plasma

A página de configuração do próprio wallpaper tem três áreas:

- **Biblioteca:** wallpapers locais, pré-visualização, tipo/canvas, escolha da tela de destino, botão para aplicar e controles específicos do wallpaper selecionado.
- **Workshop:** pesquisa de itens, login Steam por QR code, saída da conta e assinatura de wallpapers.
- **Tela e serviço:** telas detectadas, nome/diagnóstico do display, encaminhamento do mouse e estado da conexão com o backend.

Não é necessário abrir a janela do Waywallen para selecionar um wallpaper ou alterar suas propriedades. A página usa o protocolo de controle local do daemon e o módulo QML integrado no próprio pacote Plasma.

## Controles de cena preservados

O plugin Open Wallpaper Engine incluído mantém:

| Controle | Opções |
|---|---|
| Modo de exibição | Keep Aspect Ratio (\`fit\`), Scale and Crop (\`crop\`), Scale to Fill (\`stretch\`) |
| Velocidade | 0,1× a 16× |
| Volume individual | 0% a 100% |
| Áudio individual | Ativar/desativar |
| Parallax de mouse | Propriedade por cena |
| FPS | Controle da taxa de quadros do renderer |

As propriedades expostas pelo próprio wallpaper são apresentadas dinamicamente na área Biblioteca. O volume individual é combinado com o volume global do Waywallen.

As opções antigas sem equivalente direto — limite de bateria em porcentagem, não aleatorizar enquanto pausado, toggle de favoritos, ordenação por Workshop ID e seletor legado QtMultimedia/MPV — continuam documentadas como diferenças, não como recursos falsamente preservados. Veja [FEATURE-PARITY.md](docs/FEATURE-PARITY.md).

## Steam Workshop: o que é automatizado

O instalador já instala o plugin OWE e o associa ao Waywallen. Dentro do Plasma, o usuário pode pesquisar o Workshop, iniciar o login QR, assinar itens e ver quais resultados já estão disponíveis localmente.

**A assinatura não é o download do arquivo.** O OWE/Waywallen gerencia a assinatura; o cliente Steam desktop é quem baixa o item para a biblioteca local. Mantenha o Steam aberto enquanto o download ocorre. Quando o arquivo chegar à biblioteca, use Atualizar na página do wallpaper para atualizar a lista local. Não é preciso instalar o plugin OWE nem configurar uma segunda GUI.

## Isolamento do renderer

O renderer Vulkan de cenas/Web executa fora do processo \`plasmashell\`, supervisionado pelo daemon Waywallen. O plugin de exibição Plasma só recebe os frames pelo protocolo de display/DMA-BUF e encaminha a entrada do mouse. Um crash do renderer não compartilha o endereço de memória do shell.

O cliente QML de exibição e a página de configuração ainda são carregados pelo Plasma; bugs nesses componentes ou no próprio Plasma continuam fora dessa fronteira de isolamento. Detalhes em [RENDERER-ISOLATION.md](docs/RENDERER-ISOLATION.md).

## Versões upstream e build

A distribuição integrada resolve e registra os commits usados em cada release:

- Waywallen: commit mais recente de \`main\`, compilado em AppImage.
- waywallen-display: última release publicada, reconstruída com o controlador e a página Plasma deste fork.
- Open Wallpaper Engine: commit explicitamente suportado pelo patch de compatibilidade; se o upstream mudar, o build para até que o patch seja revisto.

Há uma correção temporária para Waywallen 0.7.0: o manifesto upstream solicita \`liimage 0.1.0\` com o recurso \`libjxl\`, que ainda não é declarado por essa versão publicada. O build remove apenas essa solicitação opcional. JPEG, PNG e WebP permanecem disponíveis; suporte da UI a JPEG XL fica pendente até a dependência upstream compatível existir.

Os ambientes Conda do Waywallen e do OWE incluem `clangdev=22` para fornecer `ClangConfig.cmake`, além de `libcxxabi=20.1.8` e `libunwind=1.8.3` para os requisitos de exceção de `rstd-nostd`; o Waywallen também inclui `libjpeg-turbo=3.2.1` para fornecer `libjpeg.pc`. Ambos usam `/usr/bin/pkg-config` do runner com os metadados Conda e do bridge no caminho de busca, mantendo o compilador Clang 22 isolado.

O workflow [build-integrated-bundle.yml](.github/workflows/build-integrated-bundle.yml) compila os três pacotes para x86_64 e aarch64, integra o painel Plasma, cria um manifesto SHA-256 e só publica a release \`integrated-nightly\` quando todas as etapas passam.

O instalador está em [install.sh](install.sh). O código de cliente QML/Protobuf está em [integrations/waywallen-display](integrations/waywallen-display).

Projetos upstream:
- [Waywallen](https://github.com/waywallen/waywallen)
- [waywallen-display](https://github.com/waywallen/waywallen-display)
- [Open Wallpaper Engine](https://github.com/waywallen/open-wallpaper-engine)

A implementação clássica, que carregava o renderer no processo Plasma, permanece arquivada em [OLD-README.md](OLD-README.md) apenas para referência.
