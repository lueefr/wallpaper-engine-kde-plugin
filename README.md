# Wallpaper Engine para KDE Plasma 6

Uma distribuição integrada para usar papéis de parede do Wallpaper Engine no KDE Plasma 6, baseada no Waywallen e com o renderer executado fora do processo do Plasma.

**A instalação é única:** o instalador baixa um pacote integrado que já contém o Waywallen, a integração visual do KDE e o plugin Open Wallpaper Engine com os controles de cena preservados. Não é necessário baixar ou instalar os três projetos separadamente.

## Instalação

Requisitos: KDE Plasma 6, Linux x86_64 ou aarch64, Python 3.11+, curl, tar, sha256sum e kpackagetool6. O driver Vulkan do sistema também precisa estar instalado e funcionando.

~~~sh
curl -fL https://raw.githubusercontent.com/lueefr/wallpaper-engine-kde-plugin/maintenance/plasma-6.8-waywallen-isolation/install.sh | bash
~~~

O comando acima instala a versão de prévia deste PR. Depois que a alteração for integrada em main, o endereço permanente será:

~~~sh
curl -fL https://raw.githubusercontent.com/lueefr/wallpaper-engine-kde-plugin/main/install.sh | bash
~~~

O instalador:
1. Baixa um único arquivo de distribuição para a arquitetura detectada e valida seu SHA-256.
2. Instala o runtime Waywallen em uma pasta persistente do usuário.
3. Instala o pacote de wallpaper do KDE Plasma.
4. Instala o plugin Open Wallpaper Engine já compilado e com as alterações de compatibilidade deste fork.
5. Cria um atalho no menu de aplicativos e uma entrada de inicialização automática.

A instalação é local e não usa sudo. O instalador não apaga a biblioteca, os wallpapers nem as configurações já existentes do Waywallen. Atualizações substituem somente os componentes fornecidos por esta distribuição.

Após instalar, reinicie a sessão do Plasma ou reinicie o plasmashell para carregar o pacote atualizado. Em seguida, abra **Configurar área de trabalho e papel de parede** e selecione **Waywallen**. O serviço também é iniciado na sessão atual quando há uma sessão D-Bus disponível.

## O que vem no pacote

Cada pacote integrado inclui:

| Componente | Função |
|---|---|
| Waywallen | Aplicativo, daemon, gerenciador de wallpapers e renderers base |
| waywallen-display | Integração de wallpaper do KDE Plasma 6 e cliente de frames |
| Open Wallpaper Engine | Suporte a cenas e wallpapers Web do Wallpaper Engine, com este fork aplicando os controles preservados |

O workflow consulta as versões upstream antes de montar o pacote. O Waywallen é compilado a partir do commit mais recente de main, em vez de reutilizar um AppImage antigo quando o código-fonte upstream já avançou. A integração KDE usa o pacote da última release publicada do waywallen-display. O Open Wallpaper Engine é compilado a partir do commit upstream verificado contra o patch de compatibilidade.

Versões upstream verificadas em 13 de dezembro de 2026:
- Waywallen: código-fonte main versão 0.7.0; a última AppImage publicada pelo upstream ainda era 0.6.3.
- waywallen-display: release v0.4.10.
- Open Wallpaper Engine: commit 07621bc70b497b362753063d4afe518139806cc4, que recebe o patch deste fork.

O workflow gera o AppImage do Waywallen a partir do código-fonte mais novo, compila o OWE contra o mesmo commit do bridge e só publica o pacote integrado depois que as duas compilações e as verificações terminam com sucesso. Se a API do OWE mudar e o patch deixar de corresponder ao código atual, a publicação é interrompida até a compatibilidade ser atualizada.

## Controles preservados

O plugin OWE incluído restaura configurações por wallpaper que existiam no plugin clássico:

| Controle | Opções |
|---|---|
| Modo de exibição | Keep Aspect Ratio, Scale and Crop, Scale to Fill |
| Velocidade | 0,1× a 16× |
| Volume individual | 0% a 100% |
| Áudio individual | Ativar/desativar áudio |
| Parallax de mouse | Configuração por cena |

Os controles de rotação, espelhamento e posicionamento adicionais do Waywallen atuam no canvas/display. Eles não são apresentados como controles por wallpaper quando o escopo é diferente.

Algumas opções antigas não têm equivalente direto no Waywallen atual: limite de bateria em porcentagem, bloqueio de randomização enquanto pausado, alternância de favoritos, ordenação por Workshop ID e seletor antigo de backend QtMultimedia/MPV. Os detalhes estão em [FEATURE-PARITY.md](docs/FEATURE-PARITY.md).

## Isolamento do renderer

O renderer Vulkan do Wallpaper Engine é executado em um processo separado controlado pelo Waywallen. O Plasma carrega somente a integração de exibição do Waywallen e recebe frames pelo protocolo de display/DMA-BUF. O renderer de cenas não é carregado dentro do plasmashell.

Isso reduz o risco de um crash do renderer derrubar o desktop. Não significa que toda falha possível no próprio Plasma ou no cliente QML do wallpaper seja isolada. Veja [RENDERER-ISOLATION.md](docs/RENDERER-ISOLATION.md).

## Steam Workshop

Para navegar, assinar e baixar wallpapers do Steam Workshop, ainda é necessário ter o Wallpaper Engine instalado no Steam e manter os itens assinados disponíveis localmente. Essa exigência vem do próprio fluxo do Workshop; wallpapers locais de cena e Web podem ser usados sem baixar conteúdo do Workshop.

## Desenvolvimento e manutenção

O pacote integrado é montado por [.github/workflows/build-integrated-bundle.yml](.github/workflows/build-integrated-bundle.yml). O workflow suporta x86_64 e aarch64, consulta upstream, compila Waywallen e OWE, verifica o pacote KDE e publica os dois pacotes de arquitetura na release móvel integrated-nightly.

O instalador está em [install.sh](install.sh). A distribuição mantém o patch em [0001-preserve-legacy-scene-controls.patch](patches/open-wallpaper-engine/0001-preserve-legacy-scene-controls.patch); seu alvo é fixado para que uma alteração incompatível no upstream não seja empacotada silenciosamente.

Projetos upstream:
- [Waywallen](https://github.com/waywallen/waywallen)
- [waywallen-display](https://github.com/waywallen/waywallen-display)
- [Open Wallpaper Engine](https://github.com/waywallen/open-wallpaper-engine)

A implementação antiga deste repositório continua arquivada para consulta em [OLD-README.md](OLD-README.md). Ela não é usada pela distribuição integrada.
