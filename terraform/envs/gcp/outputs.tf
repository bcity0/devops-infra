output "nodes" {
  description = "Resumo dos nos"
  value = {
    for name, n in local.nodes : name => {
      zone       = n.zone
      private_ip = n.private_ip
      public_ip  = google_compute_address.node[name].address
    }
  }
}

# Registros DNS que devem existir no Cloudflare (round-robin entre os 3 nos)
output "dns_a_records" {
  description = "IPs publicos para os registros A do wildcard"
  value       = [for name in sort(keys(local.nodes)) : google_compute_address.node[name].address]
}

# Inventario do Ansible (YAML) gerado a partir do estado: terraform output -raw ansible_inventory
output "ansible_inventory" {
  description = "Inventario Ansible acessando os nos por tunel IAP"
  value = yamlencode({
    all = {
      children = {
        k3s_servers = {
          hosts = {
            for name, n in local.nodes : name => {
              ansible_host = name
              gce_zone     = n.zone
              k3s_node_ip  = n.private_ip
            }
          }
        }
      }
      vars = {
        ansible_user                 = var.ssh_user
        ansible_ssh_private_key_file = "~/.ssh/desafio_gcp"
        ansible_python_interpreter   = "/usr/bin/python3"
        kubeconfig_server            = "127.0.0.1"
        kubeconfig_file              = "kubeconfig-gcp"
        ansible_ssh_common_args      = "-o StrictHostKeyChecking=accept-new -o ProxyCommand=\"gcloud compute start-iap-tunnel {{ inventory_hostname }} 22 --listen-on-stdin --zone={{ gce_zone }} --project=${var.project}\""
      }
    }
  })
}
