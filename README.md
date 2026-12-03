# devops-infra – ambiente local

Cluster Kubernetes de alta disponibilidade (k3s, 3 servidores com etcd) rodando em 3 VMs no seu computador, com GitOps (Flux), HTTPS (Let's Encrypt), monitoramento, logs, Vault e políticas de segurança.

Este guia cobre **somente a execução local**. Os arquivos de nuvem (`terraform/`, `clusters/gcp/` e os workflows em `.github/workflows/`) podem ser ignorados.

## Visão geral

```
Windows ── VirtualBox + Vagrant ── 3 VMs Ubuntu 24.04 (192.168.56.11 a .13)
   │
   └── WSL2 Ubuntu ── Ansible (hardening + k3s HA) ── kubectl ── Flux (plataforma)
```

| Camada | Ferramenta | Pasta |
|---|---|---|
| Máquinas | Vagrant + VirtualBox | `local/` |
| Base do cluster | Ansible | `ansible/` |
| Plataforma e aplicação | Flux (GitOps) | `clusters/lab/`, `infrastructure/`, `apps/` |
| Código da aplicação | Go | `app/` |

O que a plataforma instala: Traefik com Gateway API, cert-manager, Prometheus, Alertmanager, Grafana, Loki, Alloy, Vault (HA com Raft), External Secrets Operator e Kyverno.

## Requisitos

**Computador (Windows)**
- Windows 10/11 com virtualização habilitada na BIOS.
- Cerca de **20 GB de RAM livres** (3 VMs de 6 GB) e **6 vCPUs** disponíveis. Foi testado com Ryzen 5 5600X e 32 GB.
- Cerca de 40 GB de disco.
- [VirtualBox](https://www.virtualbox.org/) e [Vagrant](https://developer.hashicorp.com/vagrant), em versões recentes.

**WSL2 com Ubuntu 24.04** (a máquina de controle). Instale:
```bash
sudo apt update
sudo apt install -y git jq curl ansible openssh-client
```
Instale também, seguindo a documentação oficial de cada um: [`kubectl`](https://kubernetes.io/docs/tasks/tools/), [`flux`](https://fluxcd.io/flux/installation/) e [`helm`](https://helm.sh/docs/intro/install/).

**Contas e itens externos** (a plataforma usa HTTPS real, então precisa de um domínio seu)
- Um **domínio** gerenciado no **Cloudflare**.
- Um **token de API do Cloudflare** restrito à zona do domínio, com as permissões `Zone:DNS:Edit` e `Zone:Zone:Read`.
- Uma conta no **GitHub** e um **fork** (ou cópia) deste repositório. O Flux precisa de um repositório onde ele consiga ler e escrever.
- Um **token pessoal do GitHub (PAT)** com permissão de escrita no repositório, para o `flux bootstrap`.

## Passo a passo

> O repositório fica em `C:\dev\devops-infra` no Windows, que o WSL enxerga como `/mnt/c/dev/devops-infra`. Os comandos de Vagrant rodam no **PowerShell**, e os demais no **WSL**.

### 1. Clonar e ajustar o domínio

```bash
cd /mnt/c/dev
git clone https://github.com/<seu-usuario>/devops-infra.git
cd devops-infra
```

Edite `clusters/lab/cluster-vars.yaml` com o seu domínio e e-mail:

```yaml
data:
  CLUSTER_DOMAIN: lab.seudominio.com   # os apps ficam em whoami.lab.seudominio.com, grafana.lab..., etc.
  DNS_ZONE: seudominio.com
  ACME_EMAIL: voce@exemplo.com
```

Faça o commit e o push dessa mudança, porque o Flux lê o Git:
```bash
git add clusters/lab/cluster-vars.yaml
git commit -m "lab: dominio proprio"
git push
```

### 2. DNS no Cloudflare

Crie um registro `A` com nome `*.lab` apontando para `192.168.56.11`, **sem proxy** (nuvem cinza). Esse IP só existe na rede interna do seu computador, então ele só funciona de dentro da máquina que roda as VMs.

### 3. Chave SSH do laboratório

No WSL:
```bash
ssh-keygen -t ed25519 -f ~/.ssh/desafio_lab -N ""
cp ~/.ssh/desafio_lab.pub local/lab_key.pub
```
A chave pública vai para o `local/`, de onde o Vagrant a instala nas VMs. A privada fica no `~/.ssh` e nunca vai ao Git.

### 4. Criar as 3 VMs

No **PowerShell**, em `C:\dev\devops-infra\local`:
```powershell
vagrant up k3s-1
vagrant up k3s-2
vagrant up k3s-3
```
Suba **uma de cada vez**. Em Windows com Hyper-V ativo, o VirtualBox é lento e pode estourar o tempo de espera do SSH. O `Vagrantfile` já usa `boot_timeout = 900`. Se alguma VM travar no boot, rode `vagrant destroy -f <nome>` e `vagrant up <nome>` só nela.

Confira no WSL que as três respondem:
```bash
cd /mnt/c/dev/devops-infra/ansible
ansible all -i inventory/local.ini -m ping     # deve dar "pong" nas 3
```

### 5. Instalar o k3s em alta disponibilidade (Ansible)

O token do cluster é um segredo: ele vem de uma variável de ambiente e **não** fica no repositório.
```bash
export K3S_TOKEN=$(openssl rand -hex 24)
ansible-playbook -i inventory/local.ini site.yml
```
O playbook endurece o SSH, desliga o swap e instala o k3s (o primeiro servidor inicia o cluster e os outros dois entram, um por vez). Ao final ele grava o arquivo `kubeconfig` na raiz do repositório (ignorado pelo Git).

Rodar o playbook uma segunda vez deve terminar com `changed=0` nos nós, o que confirma que a configuração é idempotente.

Use o cluster:
```bash
cd /mnt/c/dev/devops-infra
export KUBECONFIG=$PWD/kubeconfig
kubectl get nodes -o wide        # 3 nós Ready, com roles control-plane,etcd
```

### 6. Instalar a plataforma com o Flux

```bash
read -rs GITHUB_TOKEN && export GITHUB_TOKEN     # cole o PAT; não fica no histórico
flux check --pre
flux bootstrap github \
  --owner=<seu-usuario> --repository=devops-infra \
  --branch=main --path=clusters/lab --personal
git pull        # traz o que o bootstrap gravou em clusters/lab/flux-system
```
Acompanhe:
```bash
flux get kustomizations -w
kubectl get pods -A
```
Leva alguns minutos. É normal o **Vault ficar `0/1`** (nasce selado) e o External Secrets e o cert-manager ficarem aguardando o segredo do Cloudflare até o passo seguinte.

### 7. Inicializar o Vault e carregar os segredos

O Vault nasce vazio de propósito: os segredos não vão para o Git. Os arquivos de chaves ficam **fora** do repositório, em `~/vault-init.json`. Guarde uma cópia em local seguro, pois sem essas chaves não dá para destravar o Vault.

**7.1. Inicializar e destravar** (espere `vault-0/1/2` ficarem `Running`):
```bash
(umask 077; kubectl -n vault exec vault-0 -- vault operator init \
  -key-shares=3 -key-threshold=2 -format=json > ~/vault-init.json)

KEYS=~/vault-init.json
for i in 0 1; do
  kubectl -n vault exec vault-0 -- vault operator unseal "$(jq -r ".unseal_keys_b64[$i]" $KEYS)"
done
```

**7.2. Juntar as réplicas 1 e 2 ao cluster Raft e destravá-las**

O `retry_join` do Raft pode não completar sozinho no primeiro boot. O `join` manual é seguro:
```bash
for p in 1 2; do
  kubectl -n vault exec vault-$p -- vault operator raft join http://vault-0.vault-internal:8200
done
for p in 1 2; do for i in 0 1; do
  kubectl -n vault exec vault-$p -- vault operator unseal "$(jq -r ".unseal_keys_b64[$i]" $KEYS)"
done; done

ROOT=$(jq -r .root_token $KEYS)
kubectl -n vault exec vault-0 -- env VAULT_TOKEN=$ROOT vault operator raft list-peers   # 3 nós
```

**7.3. Configurar KV, autenticação do Kubernetes e a role do External Secrets**
```bash
V="kubectl -n vault exec -i vault-0 -- env VAULT_TOKEN=$ROOT vault"

$V secrets enable -path=secret kv-v2
$V auth enable kubernetes
kubectl -n vault exec vault-0 -- env VAULT_TOKEN=$ROOT sh -c \
  'vault write auth/kubernetes/config kubernetes_host="https://$KUBERNETES_SERVICE_HOST:$KUBERNETES_SERVICE_PORT"'

printf 'path "secret/data/*" { capabilities = ["read"] }\npath "secret/metadata/*" { capabilities = ["read","list"] }\n' \
  | $V policy write external-secrets -
$V write auth/kubernetes/role/external-secrets \
  bound_service_account_names=external-secrets \
  bound_service_account_namespaces=external-secrets \
  policies=external-secrets ttl=1h
```

**7.4. Gravar os dois segredos** (os valores são digitados e não aparecem no histórico):
```bash
read -rsp "Token do Cloudflare: " CF; echo
printf %s "$CF" | $V kv put secret/cloudflare api-token=-
unset CF

read -rsp "Senha do Grafana: " GP; echo
printf %s "$GP" | $V kv put secret/grafana admin-user=admin admin-password=-
unset GP
```

Force a sincronização, em vez de esperar o intervalo de 1 hora:
```bash
kubectl -n cert-manager annotate externalsecret cloudflare-api-token force-sync=$(date +%s) --overwrite
kubectl -n monitoring annotate externalsecret grafana-admin force-sync=$(date +%s) --overwrite
```

### 8. Validar

```bash
kubectl get clustersecretstore,externalsecret -A     # Valid / SecretSynced
kubectl get certificate -A -w                        # wildcard-lab-tls em READY True (1 a 3 min)
flux get kustomizations                              # todas True
kubectl get pods -A | grep -v -E 'Running|Completed' # só o cabeçalho
```

Abra no navegador do Windows:
- `https://whoami.lab.seudominio.com`: mostra o pod que atendeu. Recarregue para ver o nome mudar.
- `https://grafana.lab.seudominio.com`: usuário `admin` e a senha que você gravou no Vault.

O certificado é do Let's Encrypt de produção (cadeado válido, sem aviso).

## Operação do dia a dia

**Desligar** (PowerShell, em `local/`):
```powershell
vagrant halt
```

**Ligar** (uma de cada vez):
```powershell
vagrant up k3s-1 ; vagrant up k3s-2 ; vagrant up k3s-3
```

**Destravar o Vault.** Ele sela a cada reinício e é preciso destravar as 3 réplicas depois que os nós ficarem `Ready`:
```bash
export KUBECONFIG=/mnt/c/dev/devops-infra/kubeconfig
./scripts/vault-unseal.sh        # lê as chaves de ~/vault-init.json
```

**Interfaces que não são publicadas** (sem autenticação, só por `port-forward`):
```bash
kubectl -n monitoring port-forward svc/kube-prometheus-stack-prometheus 9090:9090      # http://localhost:9090
kubectl -n monitoring port-forward svc/kube-prometheus-stack-alertmanager 9093:9093    # http://localhost:9093
```

**Destruir tudo** e recomeçar: `vagrant destroy -f` (PowerShell, em `local/`). Para recriar, repita a partir do passo 4. Se o Flux ficar com o estado antigo, refaça o `flux bootstrap`.

## Problemas comuns

| Sintoma | Causa provável | O que fazer |
|---|---|---|
| `vagrant up` estoura o tempo de SSH | VirtualBox sobre Hyper-V é lento | Subir uma VM por vez; se travar, `vagrant destroy -f <vm>` e `up` só nela |
| `ansible` dá `UNREACHABLE` em uma VM | A placa host-only não recebeu o IP | Recriar só essa VM |
| `vault-0/1/2` em `0/1` após ligar | O Vault sela a cada reinício | Rodar `scripts/vault-unseal.sh` |
| `SecretSyncedError` e certificado `False` | Os segredos ainda não estão no Vault | Fazer o passo 7.4 e forçar a sincronização |
| Certificado não emite | Token do Cloudflare sem permissão na zona, ou valor errado | Conferir `Zone:DNS:Edit`; regravar o segredo e forçar a sincronização |
| Kustomization `monitoring` demora ou trava | Instalação do Loki ou do Prometheus em andamento | Esperar; ver `flux get helmreleases -A` |
| Avisos de CRLF no `git add` | Arquivos criados no Windows | O `.gitattributes` do repositório já força LF |
| Pods de `apps/whoami` em `ImagePullBackOff` | A imagem `ghcr.io/bcity0/devops-infra/demo-app` precisa ser pública, ou o seu fork usa outro repositório | Tornar o pacote público, ou ajustar a imagem para a do seu GHCR |

## Estrutura do repositório

```
devops-infra/
├── local/                 Vagrantfile e chave pública do lab
├── ansible/               site.yml, inventário local e papéis (common, k3s)
├── clusters/lab/          ponto de entrada do Flux e cluster-vars.yaml (domínio)
├── infrastructure/        controllers, configs, monitoring, vault e policies
├── apps/whoami/           manifestos da aplicação de demonstração
├── app/                   código Go e Dockerfile da aplicação
└── scripts/               vault-unseal.sh
```

## Segurança

- Nenhum segredo está no repositório: o token do cluster vem da variável `K3S_TOKEN`, e o token do Cloudflare e a senha do Grafana vivem no Vault.
- Ficam **fora do Git**: `~/.ssh/desafio_lab`, `~/vault-init.json` (chaves de unseal e root token) e o arquivo `kubeconfig`.
- O Vault do laboratório não tem TLS interno e usa o root token. É aceitável numa bancada local, mas não em produção.
