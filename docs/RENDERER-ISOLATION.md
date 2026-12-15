# Arquitetura e isolamento do renderer

## Experiência de instalação e uso

A distribuição tem um único instalador, que baixa três pacotes independentes — Waywallen runtime, pacote KDE integrado e Open Wallpaper Engine — e valida cada artefato por SHA-256.

O Waywallen fica restrito ao papel de serviço de fundo. O instalador não deixa a GUI \`waywallen-ui\`, não instala um atalho, não cria entrada de tray nem registra uma aplicação de autostart. O serviço systemd do usuário inicia o daemon com:

~~~sh
waywallen --no-ui --no-tray --ws-port=49273
~~~

O usuário interage apenas com **Wallpaper Engine for KDE** na página de configuração do wallpaper do Plasma. O pacote KDE inclui o controlador QML que conversa com a API local do daemon para listar bibliotecas, telas, wallpapers, propriedades e fontes remotas do Workshop.

## Caminho de renderização

~~~text
Wallpaper Engine Scene/Web
          |
          v
OWE renderer subprocess
          |
          v
Waywallen daemon
          |
          | display protocol, DMA-BUF frames e sync fences
          v
waywallen-display QML client (KDE Plasma)
          |
          v
plasmashell / desktop
~~~

OWE e os renderers Vulkan rodam fora do processo plasmashell. O módulo KDE integrado contém apenas o cliente de apresentação, o painel de controle e o protocolo local de gestão. O processo do daemon gerencia os renderers; não é carregado como biblioteca Vulkan dentro do shell.

## Fronteira de falha

Um crash do processo do renderer pode interromper ou remover o wallpaper, mas não compartilha o endereço de memória com o plasmashell. O cliente QML de apresentação e o painel de configuração ainda são carregados pelo Plasma. Um bug nesses componentes ou no próprio Plasma pode, portanto, ainda afetar o shell; o isolamento não promete proteger contra todo defeito do KDE.

A implementação clássica era diferente: o plugin QML registrava um \`SceneViewer\` que ligava diretamente o renderer Vulkan. Como esse componente era carregado dentro do plasmashell, falhas de driver, estado nativo inválido ou corrupção de memória podiam encerrar o shell. Essa implementação foi arquivada e não faz parte da distribuição integrada.

## Instalação e estado persistente

Os binários do runtime ficam em \`~/.local/share/wallpaper-engine-kde-plugin/waywallen.AppDir\`; a unidade systemd fica em \`~/.config/systemd/user/wallpaper-engine-kde.service\`. O plugin OWE fica no diretório de plugins do Waywallen e o pacote de wallpaper KDE é instalado com \`kpackagetool6\`.

A biblioteca e as configurações pessoais do Waywallen permanecem nos diretórios próprios do usuário. Atualizações trocam os três componentes fornecidos por esta distribuição, sem apagar wallpapers baixados ou configurações pessoais.

## Referências

- [Waywallen](https://github.com/waywallen/waywallen)
- [waywallen-display](https://github.com/waywallen/waywallen-display)
- [Open Wallpaper Engine](https://github.com/waywallen/open-wallpaper-engine)
- [Build integrado](../.github/workflows/build-integrated-bundle.yml)
