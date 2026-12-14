# Arquitetura e isolamento do renderer

## Distribuição de instalação única

Este fork fornece uma distribuição integrada, não um conjunto de instruções para instalar três projetos manualmente. O instalador baixa um único arquivo por arquitetura que contém:

- O AppImage Waywallen, construído do commit mais recente do upstream.
- O pacote KDE Plasma de waywallen-display.
- O plugin Open Wallpaper Engine recompilado com os controles preservados por este fork.
- Um manifest com versões, commits e artefatos usados.

O instalador extrai o runtime para uma pasta persistente do usuário, instala o pacote KDE com kpackagetool6, coloca o plugin OWE no diretório de plugins do Waywallen, cria atalhos e configura a inicialização automática. A atualização troca os componentes distribuídos sem remover a biblioteca e as configurações pessoais do Waywallen.

O workflow resolve os commits upstream e gera os pacotes x86_64/aarch64. O runtime Waywallen e o bridge usado pelo OWE são compilados a partir do mesmo commit. O pacote de display usa a última release publicada do upstream. Se a versão upstream do OWE mudar e deixar de corresponder ao patch fixado, o workflow não publica um pacote novo até que a compatibilidade seja atualizada.

## Problema da implementação clássica

A implementação clássica usa um item QML SceneViewer respaldado pelo renderer Vulkan de cenas. Tanto o item quanto o renderer estão ligados ao plugin QML carregado pelo plasmashell.

A ligação aparece no código legado:

1. src/CMakeLists.txt inclui backend_scene no mesmo build do plugin Plasma.
2. O plugin liga diretamente wescene-renderer-qml.
3. src/plugin.cpp registra SceneObject como o tipo QML SceneViewer.
4. plugin/contents/ui/backend/Scene.qml instancia SceneViewer.

Assim, uma falha fatal do driver Vulkan, estado nativo inválido, corrupção de memória ou crash do renderer pode encerrar o processo que hospeda o plugin e derrubar o plasmashell. Capturar exceções C++ não recupera o processo após SIGSEGV ou SIGABRT.

## Arquitetura integrada

O caminho de renderização é separado:

~~~text
Wallpaper Engine Scene/Web
          |
          v
OWE renderer subprocess
          |
          v
Waywallen daemon / display protocol
          |
          | DMA-BUF frames + synchronization fences
          v
waywallen-display KDE client (QML)
          |
          v
plasmashell / desktop
~~~

O daemon Waywallen controla o runtime e os processos de renderer. O OWE Vulkan não é carregado como biblioteca nativa dentro do plasmashell. O cliente KDE recebe frames usando o protocolo de display e os buffers DMA-BUF, sem incorporar o renderer de cenas no shell.

Se o processo do renderer falhar, o wallpaper pode parar ou desaparecer, mas o processo do Plasma não depende do endereço de memória do renderer. O próprio pacote QML de exibição ainda é carregado pelo Plasma; bugs nessa integração ou no shell continuam podendo causar falhas do desktop. A fronteira de isolamento protege contra crashes no renderer, não contra todo defeito possível no KDE.

## Instalação e atualização

A instalação suportada é pelo script install.sh, que baixa apenas o pacote integrado da arquitetura detectada, valida SHA-256 e configura os três componentes. Não é necessário buscar AppImage, display ZIP e OWE ZIP individualmente.

O arquivo integrado inclui um manifest com os commits usados, permitindo reproduzir e auditar cada distribuição. O código antigo permanece no repositório apenas como referência histórica e não é carregado pela distribuição Waywallen.

## Referências de implementação

- [Waywallen](https://github.com/waywallen/waywallen)
- [waywallen-display](https://github.com/waywallen/waywallen-display)
- [Open Wallpaper Engine](https://github.com/waywallen/open-wallpaper-engine)
- [Protocolo e integração KDE](https://github.com/waywallen/waywallen-display/tree/main/extensions/kde)
