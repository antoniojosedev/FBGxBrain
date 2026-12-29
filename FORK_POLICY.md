# Política local do fork (`FBGxBrain`)

Este arquivo reúne as regras operacionais e os overrides deliberados mantidos
exclusivamente por este fork (`antoniojosedev/FBGxBrain`). `AGENTS.md` mantém
um resumo curto e aponta para cá. Revise este arquivo após cada sync com
`upstream/main`.

## Arquivos mantidos exclusivamente pelo fork

- `AGENTS.md`
- `FORK_POLICY.md`
- `FORK_CHANGELOG.md`
- `Plugins/Invoke-PrePushMechanicalChecks.ps1`

`CHANGELOG.md` permanece um espelho fiel do upstream (`ramunozp/GxBrain`).
Não adicione entradas exclusivas do fork em `CHANGELOG.md`; registre-as em
`FORK_CHANGELOG.md`.

## Política de correção: reportar no upstream, não corrigir localmente

- Achados mecânicos ou semânticos em código mantido pelo upstream devem ser
  reportados como Issue em `ramunozp/GxBrain` (em espanhol, idioma do
  repositório de origem), deixando o código local intacto.
- Antes de editar qualquer arquivo espelhado do upstream, atribua a origem:
  - `git log upstream/main..HEAD -- <arquivo>` mostra commits exclusivos do fork;
  - `git show upstream/main:<arquivo>` mostra o conteúdo no upstream.
- Rascunhos locais de Issue ficam na subpasta `Temp/` (não versionada).
- Alterações locais são permitidas apenas para o que o fork possui por
  construção ou para overrides deliberados registrados na seção `LOCAL POLICY`
  abaixo.

## LOCAL POLICY — overrides deliberados deste fork

> Preferências permanentes para este checkout (`FBGxBrain`). Após cada merge ou
> sync com `upstream/main`, confirme que estes overrides sobreviveram.

### 1. Sem gate obrigatório de login GitHub

- **Arquivo:** `Plugins/src/shared/GxBrain.Core/Validation/LoginGuard.cs`
- **Comportamento no fork:** `LoginGuard.IsAllowed(ILoginService login)` retorna
  `true` incondicionalmente.
- **Motivo:** manter 100% das funcionalidades do plugin (painel, agentes, fases,
  MCP e `opencode serve`) acessíveis sem exigir autenticação GitHub.
- **Efeito conhecido em testes:** os testes do upstream que validam falha
  fechada sem sessão (`LoginClosedTests` e parte de `LoginToolsAndGateTests`)
  passam a divergir por decisão explícita do fork.

### 2. Sem registro no worker público "Usado por" do upstream

- **Arquivo:** `Plugins/src/nexus/GxBrain.Nexus.Tools/Login/UsadoPorConfig.cs`
- **Comportamento no fork:** `ServiceUrl` permanece `""` (string vazia).
- **Motivo:** desativar o envio do token/identidade GitHub para o Cloudflare
  Worker do repositório oficial (`gxbrain-usado-por.gxbrain.workers.dev`),
  mesmo se o usuário acionar `gxbrain_login` manualmente.

## Publicação, build e pré-push

- Não execute `git commit`, `git push`, `git merge`, build `-Config Release`,
  `genexus.exe /Install` ou fechamento de Issue sem pedido explícito do usuário.
- Use `Plugins/Build-GxBrain.ps1` para compilar quando solicitado.
- Para revisão pré-push local, execute na raiz do repositório com `pwsh` 7.4+:
  `pwsh -NoProfile -File Plugins/Invoke-PrePushMechanicalChecks.ps1 -AsJson`.
- `pushReadiness=readyLocal` confirma apenas os controles mecânicos locais —
  não autoriza `push` nem substitui revisão semântica ou testes reais com GeneXus.
- Avisos de *whitespace* em código vindo do upstream são informativos: reporte,
  não corrija localmente. Achados puramente cosméticos (ex.: `new blank line at
  EOF` ou `trailing whitespace` em arquivos espelhados do upstream) são
  tolerados e **não** justificam abrir Issue no upstream.

## Instalação, atualização, desinstalação e `d2.exe` (manual)

- **`d2.exe` (opcional, diagramas D2):** não é versionado no Git (ignorado por
  `.gitignore`). Baixe da release oficial em `https://github.com/d2lang/d2/releases`
  (versão local atual: `v0.12.1`) e salve em
  `Plugins\knowledge\d2-validator\d2.exe`. Ao rodar `Plugins\Build-GxBrain.ps1`,
  ele é copiado automaticamente para
  `Plugins\DEPLOY\GxBrain\d2-validator\d2.exe`.
- **Instalação no GeneXus 18:**
  1. Feche o GeneXus 18.
  2. Como Administrador, copie todo o conteúdo de `Plugins\DEPLOY\` para
     `C:\Program Files (x86)\GeneXus\GeneXus18\Packages\`.
  3. Execute como Administrador:
     `& "C:\Program Files (x86)\GeneXus\GeneXus18\genexus.exe" /Install`.
- **Atualização:** rode `Plugins\Build-GxBrain.ps1`, copie novamente o conteúdo
  de `Plugins\DEPLOY\` para `Packages\` e execute `genexus.exe /Install` para
  garantir registro limpo.
- **Desinstalação:** remova `GxBrain.dll`, `GxBrain.package` e a pasta
  `GxBrain\` de `Packages\` e execute `genexus.exe /Install` novamente.
