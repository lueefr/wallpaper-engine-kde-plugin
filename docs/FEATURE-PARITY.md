# Compatibilidade de recursos: plugin clássico e painel KDE integrado

Esta distribuição instala três artefatos separados através de um só instalador: Waywallen runtime, pacote Wallpaper Engine for KDE e Open Wallpaper Engine. O Waywallen é serviço de fundo, sem GUI/tray. A interface de gestão fica na página de configuração do provedor de wallpaper do Plasma.

## Recursos preservados

| Recurso do plugin clássico | Implementação integrada |
|---|---|
| Keep Aspect Ratio | Propriedade por cena: Display mode = \`fit\` |
| Scale and Crop | Propriedade por cena: Display mode = \`crop\` |
| Scale to Fill | Propriedade por cena: Display mode = \`stretch\` |
| Velocidade | Propriedade por cena: 0,1×–16× |
| Volume por wallpaper | Propriedade Volume (0–100%) |
| Mute por wallpaper | Propriedade Enable audio |
| Parallax de mouse | Propriedade Mouse parallax e encaminhamento de ponteiro do display |
| FPS da cena | Propriedade Frame rate do renderer OWE |
| Biblioteca e seleção | Aba Biblioteca da página de configuração no Plasma |
| Propriedades da cena | Formulário dinâmico baseado no schema do wallpaper, dentro do Plasma |
| Workshop | Aba Workshop no Plasma: pesquisa, login QR e assinatura |
| Escolha de tela | Seletor de display na aba Biblioteca |
| Crop/rotação/posição/flip do canvas | Layout de destino do Waywallen |

O patch Open Wallpaper Engine em \`patches/open-wallpaper-engine/0001-preserve-legacy-scene-controls.patch\` aplica-se a:

~~~text
waywallen/open-wallpaper-engine@07621bc70b497b362753063d4afe518139806cc4
~~~

O modo \`fit/crop/stretch\` e o volume individual são lidos pelo renderer tanto ao iniciar quanto ao alterar propriedades em execução. Para que o modo por cena seja a transformação única, deixe o layout de saída do Waywallen em Stretch; o layout de display do Waywallen pode continuar sendo usado para enquadramento uniforme de uma tela.

## Workshop e Steam

A aba Workshop é um cliente do protocolo de controle do Waywallen. OWE fornece a fonte remota, o login QR e a operação de assinatura.

A assinatura não baixa o arquivo. O cliente Steam desktop deve permanecer aberto para que o Steam baixe o item assinado. Quando o conteúdo estiver na biblioteca local, o evento de sincronização do daemon atualiza a lista ou o usuário pode pressionar Atualizar. O instalador não solicita instalação manual do OWE.

## Diferenças conhecidas

- Limite configurável de porcentagem de bateria: Waywallen oferece condição On Battery, sem o mesmo threshold percentual.
- A opção antiga “não randomizar enquanto pausado” não possui equivalente direto.
- Toggle de favoritos e ordenação por Workshop ID não possuem equivalentes nativos idênticos.
- O seletor antigo QtMultimedia/MPV e o overlay de estatísticas MPV não foram portados como os mesmos controles.
- Rotação, posição e flip no Waywallen são ajustes do display/canvas; não são propriedades individuais quando o escopo é diferente.

## Build e versões

O workflow consulta o commit mais recente do Waywallen \`main\`, obtém a última release publicada do waywallen-display e verifica que o OWE ainda está no commit compatível com o patch. Em seguida:

1. Compila o runtime Waywallen.
2. Compila o OWE com a compatibilidade deste fork contra o mesmo commit do bridge.
3. Compila waywallen-display com um cliente QML de controle e a página de configurações integrada ao Plasma.
4. Publica os três artefatos separadamente, por arquitetura, com SHA-256 em um manifesto.

O instalador faz download de cada artefato individualmente, valida o manifesto/hashes, instala os pacotes e configura o Waywallen como serviço systemd de usuário, com \`--no-ui --no-tray\`.

## Correção temporária do upstream

Waywallen 0.7.0 pede \`liimage 0.1.0\` com \`features = ["libjxl"]\`, mas o pacote disponível não declara esse recurso. \`scripts/apply-waywallen-build-compat.sh\` verifica que a linha ainda é exatamente a esperada e aplica o patch que remove essa solicitação opcional. Se a linha mudar, o build para em vez de modificar o upstream às cegas. JPEG, PNG e WebP ficam disponíveis; JPEG XL permanece pendente.

## Validação

Os workflows verificam aplicação dos patches, sintaxe dos instaladores, compilação dos componentes e conteúdo dos pacotes. Uma compilação bem-sucedida ainda não substitui um teste de uso real: é necessário testar cenas Steam/locais no Plasma, propriedades dinâmicas, QR login, assinatura e isolamento do renderer sob uma falha controlada.
