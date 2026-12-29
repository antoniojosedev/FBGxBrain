# AGENTS.md — política local do fork FBGxBrain

Estas instruções são mantidas pelo fork. Preserve este arquivo, `FORK_POLICY.md`, `FORK_CHANGELOG.md` e as ferramentas locais ao sincronizar com o upstream; não os misture ao changelog mantido pelo upstream.

A política completa de manutenção do fork (regra "reportar no upstream, não corrigir localmente" e overrides deliberados em `LOCAL POLICY`) está em [`FORK_POLICY.md`](FORK_POLICY.md).

## Escopo e preservação

- O projeto é um plugin para GeneXus 18, .NET Framework 4.8, x86. Confira o código e a documentação atuais antes de concluir como algo funciona.
- Antes de editar código ou documentação espelhados do upstream, confira o histórico e o diff local para identificar a origem das mudanças. Mantenha alterações operacionais exclusivas do fork em arquivos próprios.
- Faça alterações pequenas e localizadas, preservando comentários, estrutura e conteúdo não solicitado.
- Não introduza estado global ou estático; passe SessionContext como parâmetro.
- Todo catch deve registrar o erro com Log.Error() ou Log.Warn().

## Build e instalação

- Use Plugins/Build-GxBrain.ps1 para compilar. Ele incrementa o número do build e atualiza Plugins/DEPLOY/.
- -Config Release só pode ser usado quando o usuário pedir explicitamente. -DoBackup em Debug solicita o backup sem compilar Release.
- Ao completar cada décimo build compilado na sessão, execute Plugins/Backup-Plugins.ps1 conforme o procedimento do projeto.
- Não execute genexus.exe /Install nem copie DLLs para a instalação do GeneXus automaticamente.
- Não faça build ou testes como parte da revisão pré-push abaixo: o build altera o número em Plugins/GxBrain.props, e os testes podem depender do SDK GeneXus instalado.

## Revisão pré-push

Esta rotina é uma análise local e não publica alterações:

1. Quando a comparação precisar refletir o remoto atual, atualize a referência com git fetch origin.
2. Na raiz do repositório, usando pwsh 7.4+, execute pwsh -NoProfile -File Plugins/Invoke-PrePushMechanicalChecks.ps1 -AsJson.
3. Revise semanticamente o intervalo informado e os arquivos relacionados antes de qualquer decisão de publicação.

O verificador não faz fetch, build, testes, reparos, commit ou push. Ele compara por padrão com origin/main, exige a branch main, uma árvore de trabalho limpa, pelo menos um commit à frente e nenhum commit atrás, executa git diff --check e analisa a sintaxe dos scripts PowerShell versionados.

pushReadiness=readyLocal significa somente que esses controles mecânicos locais passaram. Não confirma que a referência remota foi atualizada, que a KB/IDE GeneXus funciona, que build ou testes passaram, que CI remoto está verde, nem autoriza push. A ausência da referência-base ou qualquer bloqueio mecânico exige resolver a causa e repetir a revisão.
