# Changelog do fork

Este arquivo registra ferramentas, políticas e overrides exclusivos do fork. O changelog de produto mantido pelo upstream permanece separado.

## 2026-12-29

- Adicionada [`FORK_POLICY.md`](FORK_POLICY.md) formalizando a política local do fork (arquivos exclusivos, regra "reportar no upstream, não corrigir localmente", overrides deliberados em `LOCAL POLICY` e regras de publicação), com ponteiro curto em `AGENTS.md`.
- Documentado em `FORK_POLICY.md` o procedimento manual de instalação, atualização e desinstalação no GeneXus 18, além da origem e caminho local de `Plugins\knowledge\d2-validator\d2.exe` (`v0.12.1`).
- Versionado e enriquecido `Plugins/Invoke-PrePushMechanicalChecks.ps1` (schema `fbgxbrain-pre-push/2`) com ideias de `FBgx18MCP`: classificação de `git diff --check` em *advisories* (whitespace) vs *blocking* com `LC_ALL=C` e `core.whitespace` fixado, atribuição de origem contra `upstream/main` (`originAttribution` e `forkOnlyChangedPaths`), e logs redigidos em `%TEMP%\gxbrain-pre-push-<guid>` com retenção automática.
- Override local em `Plugins/src/shared/GxBrain.Core/Validation/LoginGuard.cs`: `IsAllowed` retorna `true` para manter 100% dos recursos do plugin acessíveis sem login obrigatório no GitHub. Testes do upstream que validam falha fechada sem sessão (`LoginClosedTests` e parte de `LoginToolsAndGateTests`) passam a divergir por decisão explícita do fork.
- Override local em `Plugins/src/nexus/GxBrain.Nexus.Tools/Login/UsadoPorConfig.cs`: `ServiceUrl` definida como `""` para desativar o registro no worker público "Usado por" do upstream.

## 2026-10-19

- Restaurada uma política local de trabalho em AGENTS.md, separada das mudanças de produto do upstream.
- Adicionado um verificador pré-push local, somente leitura, com saída JSON opcional. Ele não executa build, testes ou publicação.
