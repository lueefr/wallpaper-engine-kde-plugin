# Compatibilidade de recursos: plugin clássico e distribuição Waywallen

A distribuição deste fork instala os três componentes em conjunto: Waywallen, o pacote KDE waywallen-display e o plugin Open Wallpaper Engine (OWE) compilado com a compatibilidade deste repositório. O usuário instala tudo com um único script e baixa um único pacote integrado.

## Componentes e isolamento

- Waywallen fornece daemon, gerenciamento de wallpapers e processos de renderização.
- waywallen-display fornece o cliente de exibição para KDE Plasma 6.
- OWE fornece o renderer de Wallpaper Engine para cenas e wallpapers Web.
- O renderer de cenas fica fora do processo plasmashell. A integração QML do KDE recebe os frames através do protocolo de display e DMA-BUF.

O pacote é compilado para x86_64 e aarch64. A versão do Waywallen é resolvida a partir do commit mais recente de main; o pacote de display vem da última release publicada e o bridge de OWE é compilado contra exatamente o mesmo commit de Waywallen usado no pacote.

## Controles preservados

O patch em patches/open-wallpaper-engine/0001-preserve-legacy-scene-controls.patch aplica-se exatamente a:

~~~text
waywallen/open-wallpaper-engine@07621bc70b497b362753063d4afe518139806cc4
~~~

Ele adiciona controles por wallpaper/cena e atualiza as propriedades iniciais e as mudanças durante a execução:

| Recurso do plugin clássico | Implementação integrada |
|---|---|
| Keep Aspect Ratio | Display mode → Keep Aspect Ratio (fit) |
| Scale and Crop | Display mode → Scale and Crop (crop) |
| Scale to Fill | Display mode → Scale to Fill (stretch) |
| Velocidade 0,1×–16× | Propriedade Playback speed com limite ampliado até 1600% |
| Volume por wallpaper | Propriedade Volume (0–100%) aplicada em conjunto com o volume global |
| Mute por wallpaper | Propriedade Enable audio já existente no OWE |
| Entrada/parallax do mouse | Propriedade Mouse parallax e encaminhamento de ponteiro do Waywallen |
| FPS da cena | Configuração do renderer OWE, 1–240 FPS |
| Volume global | Configurações de áudio do Waywallen |
| Crop, rotação, posição e flip no canvas | Layout de destino do Waywallen |

**Regra de layout:** o modo de cena OWE controla o preenchimento da própria cena. Para que fit/crop/stretch do wallpaper seja a única transformação, defina o layout de saída do Waywallen como Stretch. O layout de destino do Waywallen pode continuar sendo usado para enquadrar todos os wallpapers de uma tela de maneira uniforme.

## Diferenças conhecidas

- **Pausa por energia:** Waywallen oferece condição On Battery, mas não um limite configurável de porcentagem de bateria igual ao do plugin clássico.
- **Playlists e aleatorização:** Waywallen oferece playlists sequenciais, shuffle, aleatórias, intervalos e filtros inteligentes. A opção antiga para não randomizar enquanto pausado não tem equivalente direto.
- **Favoritos e ordenação:** há filtros por tipo, tags, classificação de conteúdo, orientação, proporção, nome, tamanho e data de modificação. O toggle de favoritos e a ordenação específica por Workshop ID não são equivalentes nativos.
- **Vídeo:** Waywallen usa renderer de vídeo separado e opções de aceleração. O seletor antigo QtMultimedia/MPV e o overlay de estatísticas MPV não foram portados como controles idênticos.
- **Escopo do layout:** os modos adicionais de posicionamento, rotação e flip do Waywallen são configurações de display/canvas, não propriedades individuais do wallpaper.

## Como o pacote integrado é montado

O instalador não manda o usuário clonar ou compilar esses projetos. O workflow:

1. Consulta o commit mais recente de Waywallen main.
2. Consulta a última release publicada do waywallen-display e escolhe o artefato KDE para a arquitetura.
3. Confere se a branch principal do OWE ainda está no commit suportado pelo patch.
4. Compila o AppImage Waywallen a partir do código-fonte resolvido.
5. Compila OWE, aplica o patch, e constrói o bridge contra o mesmo commit do Waywallen.
6. Junta runtime, integração KDE, plugin OWE e manifest em um único arquivo por arquitetura.
7. Calcula SHA-256 e publica a release integrated-nightly somente quando tudo passa.

O patch tem um alvo fixo intencional: se o upstream mudar e o patch não corresponder mais, a automação falha em vez de distribuir um binário parcialmente compatível.

## Validação

O workflow verify-owe-patch.yml verifica sintaxe do helper, aplicação do patch, ausência de erros de whitespace e presença das novas propriedades. O workflow build-integrated-bundle.yml adiciona os testes de compilação e empacotamento para x86_64 e aarch64.

Não se deve marcar suporte de runtime como validado apenas porque o patch aplica ou compila. As cenas Steam Workshop ainda precisam ser testadas em uma sessão Plasma real, incluindo alteração de fit/crop/stretch, velocidade, volume e áudio enquanto o wallpaper está em execução.
