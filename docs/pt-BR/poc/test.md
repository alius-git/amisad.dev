<a id="amisad-poc----test-automation"></a>

# AmisAd POC -- automação de testes

Automação completa a partir de uma **máquina limpa** (sem VMs pré-compiladas): monte a
topologia do projeto e execute, em ordem, cada cenário implementado nessa topologia. Para executar
a demonstração manualmente, veja [demo.md](../../../poc/demo.md).

<a id="native-service-contract-checks"></a>

## Verificações nativas dos contratos dos serviços

Na pasta `poc/`, execute `cargo build --workspace --locked`,
`cargo test --workspace --locked`, `python3 test/check_messages.py` e
`python3 test/service_contracts.py -v`. Defina `AMISAD_BIN_DIR` quando os binários
estiverem fora de `target/debug`. Os testes iniciam processos isolados em loopback e implementações de teste;
o caso de prazo limite leva cerca de 20 segundos. Eles não precisam de VM nem de commit temporário.

`cargo test` mantém o caso de aborto do ambiente armado sem acesso à rede, com um
emissor exclusivo desse teste. Execute `python3 test/slice_runtime_http_contracts.py -v`
para verificar os oito envios HTTP do ciclo de vida pelo binário de produção a
serviços isolados de ledger e telemetria, com respostas de sucesso e de falha.
As duas verificações exigem que o aborto mantenha o envelope lacrado e não gere
registros de correspondência nem de lista de candidatos. A mesma suíte verifica
que um runtime iniciado com `ADVERTISE_URL` se registra no resource-svc com um
lease de 30 segundos e se registra novamente para renová-lo, que os casos de
ciclo de vida, que não definem `ADVERTISE_URL`, recebem apenas envios de
telemetria, e que os acréscimos levam o token de gravação do ledger, enquanto a
telemetria não o leva.

Execute `python3 test/http_shutdown_contracts.py -v` para as
[verificações compartilhadas do ciclo de vida HTTP](../../../poc/test/http_shutdown_contracts.py).
Elas compilam uma implementação de teste que usa apenas a biblioteca padrão em uma
pasta temporária com `rustc` (`RUSTC` pode selecionar o compilador;
`AMISAD_LIFECYCLE_BINARY` pode selecionar uma implementação de teste já compilada).
As verificações HTTP comuns também são executadas no Windows: `/health` e
`/version` respondem enquanto um handler é executado, um cliente que para no meio
de uma solicitação não atrasa nenhuma outra, um pânico em um handler encerra o
processo com o status 101, toda resposta retorna um `X-Request-Id` que os corpos de
erro repetem como `correlation_id`, e uma chamada de saída feita dentro de um
handler o encaminha. As verificações Unix
exigem que SIGTERM interrompa a aceitação de novas solicitações, conclua a gravação
e a resposta ativas, responda 503 `service_stopping` a uma solicitação que ainda não
havia começado, descarte o estado do serviço e preserve o diário após uma
reinicialização. No Linux, também verificam o comportamento real do PID 1 em
namespaces privados de `unshare`; esses casos são ignorados quando namespaces sem
privilégios estão indisponíveis. Os serviços mantêm seus prazos para solicitações,
o período de encerramento do Kubernetes e a política de implantação `Recreate`
com um único gravador.

No Windows, uma cadeia de ferramentas Rust MSVC precisa do vinculador da Microsoft;
o `link.exe` do Git for Windows é outro programa e não consegue vincular a
implementação de teste. Se a cadeia de ferramentas Rust GNU já estiver instalada,
selecione-a para uma única execução sem alterar a cadeia de ferramentas padrão
nem o ambiente do chamador:

```powershell
rustup run stable-x86_64-pc-windows-gnu python test/http_shutdown_contracts.py -v
```

**CUIDADO**

Não use o banco de dados da demonstração nos testes de recuperação.
Os testes gravam ofertas, instruções, pedidos, reembolsos e uma política de alocação.
Também reiniciam os serviços.

1. Para cada execução, inicialize um banco de dados PostgreSQL vazio e descartável com `db/schema.sql`.
2. Defina `AMISAD_TEST_DATABASE_URL` com a URL de conexão desse banco.
3. Execute `python3 test/service_contracts.py DurableContracts -v`.

O caso de uma política armazenada cujas regiões não podem ser lidas grava essa
linha com `psql`, porque a API a recusa; sem `psql` no PATH, esse caso é pulado,
e a execução informa o pulo.
A suíte comum usa armazenamento em memória, independentemente de `DATABASE_URL` definido pelo chamador.

Essas verificações complementam os cenários de VM abaixo. Elas não qualificam Kubernetes,
os arquivos de execução do Bazel nem a cadeia de ferramentas das imagens de contêiner com versões fixadas.

<a id="one-time-setup"></a>

## Configuração inicial

1. **Obtenha o framework.** Use o comando de uma linha para seu sistema operacional no
   `install/README.md` do repositório Yuruna. O comando instala as dependências e
   clona o framework em `~/git/yuruna` (`%USERPROFILE%\git\yuruna` no
   Windows).

2. **Aponte o Yuruna para o AmisAd.** Se o instalador não tiver iniciado a
   configuração, execute este comando na pasta `yuruna`:

   ```powershell
   pwsh install/Invoke-YurunaSetup.ps1
   ```

   A configuração cria `host/config/current/test.config.yml` na pasta de dados a partir
   do modelo, com acesso restrito ao proprietário. Edite a cópia atual.

   - `repositories.project_url`: `https://github.com/alius-git/amisad.dev.git`
     (ou o caminho de um clone local) -- as sequências são descobertas em `poc/test/`.
   - Se um convidado precisar ler um repositório privado, use um PAT do GitHub com acesso
     de leitura. Execute estes comandos no hospedeiro. Depois, defina
     `repositories.git_hub_token` como `vault:github-token`.

     ```powershell
     Import-Module ./framework/runner/extension/authentication/default.psm1
     Write-Host 'Set the GitHub token for github-token'
     Set-Password -username github-token -new_password (Read-Host -MaskInput 'Password')
     ```

     O Git no hospedeiro não usa essa chave. Para um repositório privado, defina a variável
     de ambiente `GH_TOKEN` no hospedeiro ou execute `gh auth login`.
   - O ciclo executa as sequências listadas em `test/test.runner.yml` deste repositório
     (`amisad.end-to-end`); `guest_sequence` só é lido quando esse arquivo não resolve nenhum plano.

3. **Preencha o cofre.** Use apenas letras e dígitos nas senhas.
   Em um laboratório existente, mantenha somente as novas contas na lista.
   Os comandos substituem as senhas de todas as contas da lista.
   Na pasta `yuruna`, execute estes comandos em `pwsh`.

   ```powershell
   Import-Module ./framework/runner/extension/authentication/default.psm1
   $accounts = @(
       'amisad-build-admin', 'amisad-core-admin', 'amisad-edge-a-admin', 'amisad-edge-b-admin',
       'maya', 'elena', 'tom', 'priya', 'marcel', 'kai', 'pat', 'alex', 'sam', 'dana', 'ingrid'
   )
   foreach ($username in $accounts) {
       Write-Host "Set the vault password for $username"
       Set-Password -username $username -new_password (Read-Host -MaskInput 'Password')
   }
   ```

   Somente o clone de produção usa o token do convidado.
   Nessa configuração, execute também estes comandos.

   ```powershell
   Set-UserVaultKey -logical_user amisad-pat -vault_key amisad-pat
   Write-Host 'Set the GitHub token for amisad-pat'
   Set-Password -username amisad-pat -new_password (Read-Host -MaskInput 'Password')
   ```

   O cofre é um arquivo local ignorado pelo Git. Cadastre cada novo nome de usuário antes de sua
   primeira execução do zero ([usernames.md](usernames.md) explica o motivo).

4. **Disponibilize um stash service.** `amisad-build` envia seus binários para ele e
   `amisad-core` os baixa; sem esse serviço, a execução não tem nada para implantar.
   Este projeto não fornece **nenhum endereço de stash** -- o endereço do stash de um laboratório pertence
   a esse laboratório, e um endereço literal aqui ficaria desatualizado assim que o serviço fosse movido.
   Qualquer uma destas opções é suficiente:

   - execute um neste hospedeiro: `operate/service/Start-StashVM.ps1`, na pasta `yuruna`;
   - entre em um grupo que execute um -- o serviço se anuncia ao
     agregador do grupo e este hospedeiro obtém o endereço de volta (não há nada para
     configurar além do proxy de cache que este hospedeiro já usa);
   - no shell da suíte, defina `$env:YURUNA_STASH_SERVICE_HOST = '<address>'`.

   Não execute `test/Initialize-AmisAdLab.ps1` para definir o endereço para a suíte.
   Esse script inicia o provisionamento imediatamente.
   A suíte remove as VMs do laboratório e seleciona o serviço novamente.
   Para provisionar o laboratório separadamente, `test/Initialize-AmisAdLab.ps1` aceita `-stash_service_host '<address>'`.

   O preflight consulta `/healthz` em cada candidato antes de iniciar qualquer etapa demorada,
   publica o endereço que respondeu para o restante do ciclo e
   **interrompe a execução imediatamente** quando nenhum responde -- ele nunca adivinha um endereço.

5. **Valide.** Execute `operate/Test-RunnerConfig.ps1` na pasta `yuruna`.

<a id="the-automation-model"></a>

## O modelo de automação

O orquestrador monta a topologia do projeto
([plan/design/01-overview.md](../../../plan/design/01-overview.md)) e executa todos os
cenários no mesmo `amisad-core` -- a restauração do
snapshot `amisad-core` no início de cada cenário **é** a redefinição de seu estado, mantendo
os cenários independentes sem VMs por cenário. Os nomes dos hospedeiros são definidos pela variável
`hostname` do framework; o administrador de cada VM é `<hostname>-admin`
([usernames.md](usernames.md)).

```
[0] cleanup        remove every amisad lab VM (current and legacy names)
                      and any leftover test-* VMs with their storage dirs;
                      resolve the stash service (pinned or
                      discovered), verify /healthz,
                      and publish the address -- no stash, no run.
[1] amisad-build   start.guest -> build tools -> snapshot; compile run
                      uploads amisad-<arch>-binaries.tgz to the stash service
                      and records its SHA-256 for the deploy to verify;
                      VM stopped afterwards.
[2] amisad-edge-a  start.guest -> IP reporter -> snapshot.
    amisad-edge-b  (provisioned one at a time: first-login OCR is only
                      reliable with no other lab VM running)
[3] amisad-core    start.guest -> k8s + PostgreSQL + NATS (snapshot
                      amisad-core-k8s) -> binaries from the stash, deploy
                      10 services (ledger, seller and resource
                      on PostgreSQL), add
                      maya/elena/tom/priya/marcel/kai/pat/alex/sam/dana/ingrid
                      and generate the core->edge demo keypair INSIDE this
                      VM -> snapshot amisad-core.
[4] both edges started; each reports its IP to the host service.
[4b] the PUBLIC half of amisad-core's demo key is written into both edges'
                      authorized_keys over the harness SSH channel, and
                      amisad-core's login to each is proved.
[5] scenarios in order, each: restore amisad-core -> drive over SSH
    (ssh_wait_ready + ssh_fetch_and_execute; no OCR, so live edge VMs cannot
    disturb it) -> check every target verification point. slice-runtime runs on amisad-edge-a
    (s004 also on amisad-edge-b, with attested region identity).
```

Após o primeiro login de cada VM, conduzido uma única vez por OCR em `start.guest`, tudo é executado por
SSH com a chave do harness e sudo sem senha.

Os dois pontos de entrada no hospedeiro usam o mesmo auxiliar de admissão dos nós de borda: iniciam ambos antes
de aguardar e exigem um arquivo de endereço IP recente e válido de cada um. Um arquivo ausente ou uma falha
na inicialização interrompe a execução antes dos cenários. Veja as
[restrições de orquestração no hospedeiro](https://yuruna.link/42010605-0006) e a
[fronteira de confiança do download](https://yuruna.link/42010605-0008).

<a id="run"></a>

## Execução

Em um hospedeiro Hyper-V, inicie o `pwsh` com permissões de administrador.
O KVM e o UTM usam as permissões do usuário atual.
O script verifica as permissões antes de operar em uma VM.

**CUIDADO**

Se precisar manter uma VM com um destes prefixos, não execute este comando.
O script remove as VMs com nomes que começam com `amisad-`, `amisad.` ou `test-`.
Ele também remove os arquivos dessas VMs.

Na raiz do repositório, execute este comando.

```powershell
pwsh poc/build/Invoke-AmisAdScenarioSuite.ps1 -skip_pre_cycle_config_check
```

Após a remoção, `Invoke-AmisAdScenarioSuite.ps1` procura o serviço de armazenamento.
Se nenhum serviço estiver disponível, o script para (veja a etapa 4 da [configuração inicial](#one-time-setup)).
Ele prepara o laboratório e entrega a chave pública de amisad-core aos nós de borda.
Veja [usernames.md](usernames.md#core-edge-access).

O script executa cada cenário em sequência.
Após uma execução bem-sucedida, ele mostra `ALL SCENARIOS PASSED`.
A VM do cluster `amisad-core` e as duas VMs de borda continuam em execução para a demonstração.

Os logs das etapas ficam em `amisad-tests`, na pasta `work/tmp` da pasta de dados do Yuruna.
Para usar uma pasta diferente, use `-log_dir`. Para acompanhar o progresso, abra
`http://localhost:8080/status/`. Espere ~15 min para a compilação, ~15 min por
nó de borda, ~20 min para a VM do cluster e alguns minutos por cenário.

**Execuções sem interface gráfica.** Em um hospedeiro Hyper-V, uma tela ativa é necessária para as
teclas enviadas à interface gráfica no primeiro login. Para execuções sem supervisão, use a tela virtual
do framework. Defina sua variável uma vez:
`[Environment]::SetEnvironmentVariable('YURUNA_VIRTUAL_DISPLAY','1','User')`.
Se você não a usar, mantenha uma sessão de console ou RDP ativa no hospedeiro durante a
instalação.

**Entrega do repositório.** Os convidados baixam o arquivo de código-fonte do projeto
(`/yuruna-project-archive.tar.gz`) do serviço do hospedeiro. O arquivo contém o HEAD do clone do projeto, na pasta `work/project`
da pasta de dados do Yuruna. A raiz do arquivo contém `poc/`, `test/` e os outros arquivos do projeto. O
executor clona o projeto a partir de `repositories.project_url`. O arquivo não
inclui edições sem commit.

Tanto o [script de compilação](../../../poc/test/ubuntu.server.24/ubuntu.server.24.amisad-build.compile.sh)
quanto o [script de implantação](../../../poc/test/ubuntu.server.24/ubuntu.server.24.amisad-core.deploy.sh)
usam esse endpoint e verificam o conteúdo recebido antes de extraí-lo (veja
[Downloads internos verificados](#verified-nested-downloads)). O caminho de produção (mantido para uso futuro) faz um clone Git com o
PAT do cofre em uma etapa `sensitive: true`.

**Armazenamento persistente.** A etapa de banco de dados provisiona o banco `amisad` com o papel da aplicação no banco de dados
`amisad`, que ela cria sem senha, abre `listen_addresses`/pg_hba para as redes dos pods e dos nós
e concede SELECT e INSERT nas três tabelas de ledger que só permitem acréscimos,
sem conceder UPDATE ou DELETE. Também concede SELECT, INSERT e UPDATE em
`ledger.settlement_instructions`. O mesmo
papel da aplicação no banco de dados recebe SELECT, INSERT e UPDATE em `seller.offers`, `seller.orders`
e `seller.inventory`; o acesso ao inventário é necessário tanto na inicialização do serviço seller
quanto nas atualizações de estoque. Também recebe SELECT, INSERT e UPDATE em
`resource.allocation_policies`, que o resource-svc lê na inicialização e atualiza
quando uma política é definida.

`ubuntu.server.24.amisad-core.deploy.sh` dá ao papel uma nova senha a cada build (48 caracteres hexadecimais,
para caber em uma URL): o psql a lê pela entrada padrão com o registro de
instruções desativado, e somente o Secret `amisad-database` a guarda. `ubuntu.server.24.amisad-core.deploy.sh` passa
`DATABASE_URL` (IP do nó:5432) para ledger-svc, seller-svc e resource-svc pelo valor Helm
`database_url`, escrita com `$(AMISAD_DB_PASSWORD)` e `$(NODE_IP)`, e indica o
Secret no valor `database_password_secret`, de modo que cada pod monta a URL ao
iniciar e nem a release do Helm nem o Deployment guardam a senha; as gravações
vão primeiro para o PostgreSQL, e os pods recarregam o estado na inicialização. s001 verifica se as linhas
foram gravadas e se um `kubectl rollout restart` recarrega as cadeias verificáveis e o
pedido liquidado.

Outros cenários verificam estes resultados:

- s002: a linha do agendamento reservado.
- s003: as seis linhas da cadeia de consentimento (concessão, revogação e nova concessão) e
  um uso para cada correspondência. Nenhum uso está dentro da janela de revogação.
- s004: todas as doze linhas de atestação.
- s005: a liquidação ampliada com 5 partes.
- s006: as linhas de consentimento da concessão e da revogação do mandato e os dois usos do
  mandato (dentro do limite por item, depois por aprovação).
- s007: a oferta não está no catálogo depois que um delta zera seu estoque.
- s008: os lançamentos de ajuste compensatórios, a concessão de divulgação e seu único uso.
- s010: a certificação independente em quatro dimensões e a localização da adulteração.

Se `database_url` estiver vazio (o padrão do chart), um serviço mantém seus dados em memória.
`cargo test` e os serviços básicos usam esse modo.

**Token de gravação do ledger.** A função `amisad_publish_ledger_write_token` de `ubuntu.server.24.amisad-core.deploy.sh`,
executada logo após a senha do banco de dados, cria um token de 64 caracteres hexadecimais a cada build e
o publica somente como o Secret `amisad/amisad-ledger-write` (chave `token`; o
anterior é excluído, e o novo é criado a partir da entrada padrão). Os charts de ledger-svc,
fabric-coordinator, seller-svc e platform-svc o leem em
`LEDGER_WRITE_TOKEN` (`ledger_write_secret`). O ledger-svc responde a qualquer POST sem
`Authorization: Bearer <token>` com 401 `write_token_required`; os GETs continuam abertos.
`test/amisad-scenario.sh` lê o Secret em `amisad-core` e envia o token pela
entrada padrão do ssh da borda, onde o comando de inicialização o carrega no ambiente
do slice-runtime; o fallback de VM única faz o mesmo localmente. s008
e s010 fazem o reembolso pelo `POST /v1/support/cases/refund` do platform-svc. Os serviços
iniciados sem a variável, como fazem `cargo test` e a maioria dos casos de contrato, mantêm
os acréscimos abertos; os casos de contrato do token iniciam o ledger-svc com um token.

Os snapshots `amisad-core-k8s` e `amisad-core` existentes, criados antes das concessões de acesso ao inventário
e às políticas, precisam ser reconstruídos ou reparados antes de serem reutilizados. O ciclo completo normal
remove e recria essas VMs automaticamente. Para um laboratório mantido, aplique o
`db/schema.sql` atual como administrador do banco de dados e execute o comando abaixo no banco
`amisad`. Capture novamente o snapshot de infraestrutura reparado e reconstrua a partir dele
o snapshot `amisad-core` implantado; para uma VM implantada em execução, reinicie seller após
aplicar as concessões. O resource-svc lê a tabela de políticas assim que uma implantação lhe passa
`database_url`.

```sql
GRANT SELECT, INSERT, UPDATE ON seller.inventory TO amisad;
GRANT USAGE ON SCHEMA resource TO amisad;
GRANT SELECT, INSERT, UPDATE ON resource.allocation_policies TO amisad;
```

<a id="verified-nested-downloads"></a>

## Downloads internos verificados

O framework verifica o script iniciado por uma sequência contra um SHA-256 que o hospedeiro
insere no comando de inicialização, por SSH, nunca contra um valor trazido pelo próprio
download. Isso protege o script iniciado, mas não o que ele baixa
depois. Os scripts de convidado daqui também baixam estes arquivos do serviço do hospedeiro e
do stash service por HTTP sem criptografia:

- um arquivo de código-fonte do projeto, que eles extraem e compilam
- um arquivo SQL, que eles executam como o superusuário `postgres`
- um arquivo de binários para uma arquitetura, com o qual eles criam imagens executadas como root

O programa que envia um arquivo controla o conteúdo desse arquivo. Portanto, cada uma dessas entradas é verificada
contra um SHA-256 incluído no **mesmo comando de inicialização** (o `command:` da
etapa `ssh_fetch_and_execute`), calculado no hospedeiro durante a etapa e **antes** de a entrada
ser extraída, instalada ou executada.

| Entrada | Script | Variável no comando de inicialização | De onde o hospedeiro a obtém |
| --- | --- | --- | --- |
| Arquivo de código-fonte do projeto | compile, deploy | `AMISAD_PROJECT_ARCHIVE_SHA256` | `${ext:digest.GetArchiveSha256(project)}`: o arquivo tar é solicitado ao host service por loopback, e os bytes da resposta são submetidos ao hash. |
| `poc/db/schema.sql` | db | `AMISAD_SCHEMA_SHA256` | `${ext:digest.GetFileSha256(data/work/project/poc/db/schema.sql)}`: o arquivo servido pelo serviço. |
| Arquivo de binários específico da arquitetura | deploy | `AMISAD_BINARIES_SHA256` | `${ext:digest.GetPublishedSha256(amisad-binaries)}`: logo após a compilação enviar os binários, a etapa `call_extension` da sequência de compilação solicita à **VM de compilação** o SHA-256 do arquivo que ela criou, pelo canal SSH do harness. |

Cada script verifica o download, exclui-o quando há divergência e falha de forma segura com
código de saída 7 e uma mensagem que identifica a variável quando o digest está **ausente** -- um valor vazio
significa que o hospedeiro não conseguiu calculá-lo (o aviso está no log do hospedeiro) ou que o
script foi iniciado manualmente. Uma execução manual sem digest pode definir
`AMISAD_ALLOW_UNVERIFIED=1`: nesse caso, o download é usado como recebido e um banner
de aviso informa isso. Nenhuma sequência define essa variável; um digest incorreto continua sendo rejeitado, e um
digest malformado é rejeitado mesmo quando ela está definida. Os downloads ficam em um diretório privado
(modo 0700), não soltos em `/tmp`, e o esquema chega a `psql` pela entrada padrão, para que
outro usuário local não possa trocar um arquivo entre sua verificação e seu uso.

**O digest do arquivo é calculado sobre os bytes exatos que o serviço serve.** O arquivo tar é
criado sob demanda a partir do HEAD do clone do projeto, com dois arquivos auxiliares contendo a origem
e o commit. Gerar novamente o arquivo de um mesmo commit produz bytes idênticos -- as entradas tar contêm a
hora do commit e valores fixos de proprietário, e o cabeçalho gzip não contém timestamp, como verifica a
suíte de arquivos do framework -- e o serviço também guarda o arquivo criado por
commit, para que o download posterior ao hash receba os bytes sobre os quais o hash foi calculado.
Se o HEAD do clone do projeto mudar entre as 2 operações, o convidado rejeita o download.
Por exemplo, um `git pull` no clone do projeto durante a etapa muda o HEAD. Depois, execute a etapa novamente.

**O arquivo de binários específico da arquitetura é selecionado pelo digest, não pela data mais recente.** O stash é compartilhado
por todo o laboratório; outra execução ou outro hospedeiro pode enviar o mesmo rótulo após a compilação
desta execução. O script de implantação examina os dez envios mais recentes em busca daquele cujo
SHA-256 corresponde ao da compilação. Assim, um envio alterado ou substituído em seu caminho
pelo stash é rejeitado, e um laboratório movimentado não entrega a uma execução os binários de outra.

**As versões dos fornecedores são fixadas, não consideradas confiáveis pelo transporte.** `rustup-init` (uma versão
específica, em vez de encaminhar o instalador rustup.rs para `sh`), `bazelisk` (uma versão
específica, em vez do que `latest` representar naquele dia) e o arquivo tar do servidor NATS
são baixados de seus distribuidores e depois executados ou instalados como root. Cada um é
verificado contra o SHA-256 do próprio distribuidor, fixado no script que faz o download:
o `.sha256` ao lado de cada `rustup-init`, o digest exibido pelo GitHub em cada artefato de versão do bazelisk
e o `SHA256SUMS` da versão NATS. Os valores fixados ficam em um script que
o framework verificou contra o digest inserido pelo hospedeiro no comando de inicialização,
portanto têm exatamente o mesmo nível de confiança desse script. Para atualizar uma versão, altere-a e
seus digests juntos.

`test/download_contracts.py` e `test/nats_installer_contracts.py` verificam tudo
isso: as cópias dos auxiliares permanecem idênticas, cada script verifica antes de extrair, os
comandos de inicialização incluem cada variável lida pelo respectivo script, e um download que
não corresponde ao digest é rejeitado e removido.

`test/workload_contracts.py` exige um `--timeout` em cada exclusão de namespace nos
arquivos de workload do localhost, para que um namespace preso em `Terminating` não
possa bloquear a fila.

**Itens deliberadamente fora do escopo:**

- `apt-get install`, `cargo` (com o `Cargo.lock` versionado) e `npm` (com
  `package-lock.json`): os próprios gerenciadores de pacotes verificam índices assinados ou
  hashes dos arquivos de bloqueio.
- Os arquivos de módulos e de cadeias de ferramentas do Bazel: o Bazel os verifica contra os
  hashes de integridade do registro.
- As imagens base de contêiner baixadas durante `docker build` (`rust:*-slim` e a
  base de runtime distroless): referenciadas por tag, não por digest. As imagens que executam
  os dez serviços são compiladas localmente a partir dos binários verificados.

<a id="project-archive-helper"></a>

<a id="auxiliar-de-arquivamento-do-projeto"></a>

## Publicador do arquivo do projeto

[build/Publish-ProjectArchive.ps1](../../../poc/build/Publish-ProjectArchive.ps1) grava o HEAD com commit deste checkout
em `project-poc.tar.gz`, na pasta `work/transfer/archive` da pasta de dados do Yuruna.
A pasta de dados é `<yuruna-root>/data`, ou `<yuruna-root>/data.nosync` no macOS.
O serviço do host não fornece esse arquivo. Ele é um arquivo local para uma cópia manual.

Após um commit, execute o script novamente. O arquivo não contém alterações sem commit.
Os scripts de convidado usam o endpoint de arquivo do projeto descrito acima. As execuções normais de teste e demonstração não usam esse script.

<a id="snapshot-page-cache-flush"></a>

## Gravação do cache de páginas antes do snapshot

As etapas de convidado que terminam em um snapshot finalizam com `sync`. O hospedeiro congela o
disco da VM para o snapshot assim que a etapa termina, sem solicitar primeiro que o
convidado grave os dados pendentes; o que ainda estiver no cache de páginas naquele
instante não entra no snapshot. A falha é silenciosa e só aparece depois --
o arquivo continua legível pelo restante da sessão SSH e só desaparece
quando o snapshot é restaurado -- portanto ela surge longe de sua causa, na
primeira sequência posterior que precisar da gravação perdida: uma ferramenta perdida resulta em
"command not found"; um binário ou arquivo de unidade de serviço perdido deixa uma VM restaurada
cujos dependentes iniciam contando com um serviço inexistente; e uma gravação perdida de
`/etc/shadow` deixa usuários cujos logins aceitam apenas suas senhas
antigas. Arquivos grandes gravados recentemente são perdidos primeiro: um binário de 8 MB
instalado como última ação de um script ainda não ultrapassou o intervalo de
gravação pendente do sistema de arquivos, ao contrário dos arquivos pequenos gravados segundos antes.
Os scripts de convidado descarregam o cache no fim de suas próprias execuções; uma sequência cuja última gravação
é feita por um `ssh_exec` inline (que não tem essa etapa final) acrescenta uma etapa explícita de `sync`
antes do snapshot.

<a id="stash-artifact-naming"></a>

## Nomenclatura dos artefatos do stash

A etapa de compilação empacota os binários de lançamento como `amisad-<arch>-binaries.tgz`
(`<arch>` obtido de `uname -m`), e a etapa de implantação baixa apenas o rótulo
correspondente à sua própria arquitetura. O stash é um serviço compartilhado por todo o
laboratório, portanto o nome do artefato precisa indicar qual código de máquina contém: se todos os
hospedeiros enviassem para um único rótulo, o envio mais recente responderia a todas as solicitações,
e um convidado que recebesse a compilação de outra arquitetura teria binários que seu kernel
não pode executar -- todos os pods terminariam com "exec format error", e a implantação só
informaria um timeout de rollout, longe da causa.

A arquitetura fica no meio do nome de propósito. O stash faz a correspondência dos
nomes de arquivo por substring; um hospedeiro que ainda pedisse o rótulo simples `amisad-binaries`
continuaria encontrando a forma com sufixo `amisad-binaries-<arch>` e permaneceria
exposto; esse rótulo não corresponde a `amisad-<arch>-binaries`. Os hospedeiros adotam o
rótulo qualificado por arquitetura no seu próprio ritmo, sem nunca receber uma compilação
de outra arquitetura.

<a id="adding-a-scenario"></a>

## Adição de um cenário

1. Implemente o script de execução do convidado em `poc/test/ubuntu.server.24/`
   (`ubuntu.server.24.amisad-core.sNNN.<word>.sh`) e a sequência em
   `poc/test/`. Comece pelo conjunto s001-s004: encadeie para
   `workload.guest.ubuntu.server.24.amisad-core.deploy`, use `requires_snapshot`/`load_disk_snapshot`
   `amisad-core`, `username: amisad-core-admin` e `hostname: amisad-core`.
   `component:` é um único bloco `retry` -- `load_disk_snapshot`,
   `ssh_wait_ready` e depois `ssh_fetch_and_execute` de
   `ubuntu.server.24.amisad-core.ready.sh`, que reinicia os serviços implantados nos pods
   existentes agora e espera que todos os NodePorts respondam. `workload:` é
   `ssh_fetch_and_execute` do script do cenário mais `save_system_diagnostic`,
   deliberadamente fora do retry: preparar o cluster é
   idempotente e justifica uma segunda tentativa, enquanto um cenário que só passa
   ao ser repetido está apontando um defeito. Portanto, o script do cenário pressupõe um
   cluster ativo e começa em sua primeira chamada -- sem uma verificação de prontidão própria.
2. Acrescente o nome da sequência à lista `$scenarios` em
   `poc/build/Invoke-AmisAdScenarioSuite.ps1`. Acrescente uma etapa `InvokeTestSequence`
   com esse nome a `test/amisad.end-to-end.yml`.
3. Os dois nós de borda são iniciados pelo orquestrador e permanecem em execução; resolva o endereço de qualquer um
   pelo arquivo de endereço IP enviado ao serviço do hospedeiro (veja o script s004).
4. Atualize [usernames.md](usernames.md) e este arquivo se o padrão mudar.

<a id="focused-recovery-and-packaging-checks"></a>

## Verificações específicas de recuperação e empacotamento

Após `cargo build --workspace --locked`, execute `python3 test/service_contracts.py`
e `python3 test/check_messages.py`. Para verificar a recuperação persistente do inventário, das liquidações e das políticas,
aplique `db/schema.sql` a um banco de dados PostgreSQL descartável, defina
`AMISAD_TEST_DATABASE_URL` e execute `python3 test/service_contracts.py DurableContracts`.
Esses testes criam registros e reiniciam seus próprios processos locais de serviço.

`python3 test/build_contracts.py`, `python3 test/nats_installer_contracts.py` e
`pwsh test/Invoke-AmisAdHostContractTest.ps1` usam caminhos descartáveis e comandos nativos substituídos por implementações de teste;
eles não modificam o firewall do hospedeiro, não instalam serviços de sistema nem implantam VMs.
Execute `python3 test/bash_contracts.py -v`, `python3 test/cluster_ready_contracts.py -v`,
`python3 test/database_secret_contracts.py -v`, `python3 test/image_import_contracts.py -v`
e `python3 test/slice_runtime_stop_contracts.py -v`
para verificar a prontidão do cluster restaurado, as credenciais criadas a cada build,
a entrega das imagens leves e a parada e a inicialização do slice-runtime na borda.
Os testes cobrem requisições à API e
aos NodePorts com prazo limitado, evidências do Flannel na inicialização atual,
desvio de proxies, recuperação por novas tentativas, uma senha de papel que chega
ao psql e ao seu Secret somente pela entrada padrão, um token de gravação do ledger
que chega ao seu Secret e à borda somente pela entrada padrão, a ausência de senha
fixa de banco de dados em qualquer arquivo versionado e falhas antes que o Helm
implante uma imagem que não foi importada. A prontidão continua exigindo o rollout
de cada implantação e todos os dez NodePorts; cada verificação de inicialização
ou HTTP mantém seu limite de 300 segundos. O arquivo
`test/AmisAd.Regression.Tests.ps1` do repositório também executa as cinco suítes.
Elas exigem Python 3 e um Bash funcional; uma verificação com prazo limitado em
um sistema de arquivos privado ignora iniciadores ausentes ou incompatíveis.
A verificação cobre caminhos com espaços, comandos de teste sem extensão e as
ferramentas POSIX necessárias. Os casos HTTP reais também exigem curl e sockets
loopback isolados. Os casos com o cliente real da API usam kubectl, e seu ambiente
privado de autenticação usa OpenSSL. A ausência de ferramentas faz os casos
correspondentes serem ignorados.
Execute `flutter test` e `flutter analyze` em `components/apps/buyer-flutter` para
verificar prazos limite de requisição, navegação/liberação de recursos e respostas desatualizadas.

Os diagnósticos HTTP dos cenários, a resolução dos nós de borda e a inicialização do
slice-runtime (entrega à borda, o fallback condicionado de VM única e a espera pela
verificação de saúde) são compartilhados em `test/amisad-scenario.sh`,
carregado do arquivo extraído do projeto. `build/Publish-ProjectArchive.ps1`
é o publicador do arquivo do projeto.
Seller, ledger e resource compilam diretamente o módulo de banco de dados `amisad-common/src/database.rs`;
a biblioteca common em si continua usando apenas std. Erros SQL retornam
503 `store_unavailable` sem encerrar uma conexão ativa; uma conexão fechada provoca a saída para reinicialização.

**CUIDADO**

Não use um banco de dados de laboratório existente para `test/database_policy_contracts.py`.
A suíte completa altera nomes de tabelas e encerra conexões de serviços.

Defina `DATABASE_POLICY_URL` com uma conexão administrativa a um cluster PostgreSQL descartável.
Se `psql` não estiver no PATH, use `PSQL` para indicar o caminho.

O teste de permissões aplica `db/schema.sql` e as permissões do script de banco de dados do convidado.
Ao final do teste, ele reverte a transação.
Usa o papel `amisad` sem privilégios de superusuário para ler e gravar o estoque e atualizar uma política de alocação.
Também verifica se o papel não pode usar UPDATE nem DELETE nos ledgers.

Para executar apenas esta verificação, use este comando.

```bash
python3 test/database_policy_contracts.py DatabasePolicy.test_provisioned_inventory_permissions -v
```

Para executar a suíte completa, compile primeiro os serviços.
Os serviços leem as tabelas na inicialização.
Na pasta `poc/`, carregue o esquema no banco de dados temporário antes de executar os testes.

```bash
"${PSQL:-psql}" "$DATABASE_POLICY_URL" -v ON_ERROR_STOP=1 -f db/schema.sql
python3 test/database_policy_contracts.py -v
```

A SPA oferece recuperação de rotas desconhecidas em inglês, português, chinês e
hebraico. As traduções automáticas aguardam revisão e incluem hashes da fonte em
`messages.provenance.json`; `python3 test/check_messages.py` verifica a completude,
as chaves não usadas e a desatualização. `node test/low_browser_contracts.cjs` testa a SPA compilada
no Chrome pelo protocolo DevTools, apenas com módulos nativos do Node; `CHROME_PATH` seleciona o navegador.

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026-2027 by Alisson Sol et al.
