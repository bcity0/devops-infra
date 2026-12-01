variable "project" {
  description = "ID do projeto GCP"
  type        = string
  default     = "devops-lab-516417"
}

variable "region" {
  description = "Regiao dos recursos"
  type        = string
  default     = "southamerica-east1"
}

variable "machine_type" {
  description = "Tipo de maquina dos nos k3s (2 vCPU / 8 GB)"
  type        = string
  default     = "e2-standard-2"
}

variable "disk_size_gb" {
  description = "Tamanho do disco de cada no (GB)"
  type        = number
  default     = 40
}

variable "subnet_cidr" {
  description = "CIDR da sub-rede dos nos"
  type        = string
  default     = "10.10.0.0/24"
}

# Um no por zona: a falha de uma zona inteira derruba so 1 de 3 (quorum 2/3 mantido).
variable "nodes" {
  description = "Nos do cluster: sufixo da zona e IP privado fixo"
  type = map(object({
    zone_suffix = string
    private_ip  = string
  }))
  default = {
    "k3s-1" = { zone_suffix = "a", private_ip = "10.10.0.11" }
    "k3s-2" = { zone_suffix = "b", private_ip = "10.10.0.12" }
    "k3s-3" = { zone_suffix = "c", private_ip = "10.10.0.13" }
  }
}

variable "ssh_user" {
  description = "Usuario SSH que o Ansible usa nos nos"
  type        = string
  default     = "ansible"
}
