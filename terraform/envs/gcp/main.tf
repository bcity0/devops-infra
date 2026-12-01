locals {
  # Chave publica do Ansible (a privada fica no segredo ANSIBLE_SSH_KEY do GitHub)
  ssh_public_key = trimspace(file("${path.module}/ansible_gcp.pub"))

  nodes = {
    for name, n in var.nodes : name => {
      zone       = "${var.region}-${n.zone_suffix}"
      private_ip = n.private_ip
    }
  }

  # Faixa de origem dos tuneis do Identity-Aware Proxy (SSH e API sem IP publico aberto)
  iap_range = "35.235.240.0/20"
}

# ---------------------------------------------------------------- rede
resource "google_compute_network" "k3s" {
  name                    = "k3s-net"
  auto_create_subnetworks = false
}

resource "google_compute_subnetwork" "k3s" {
  name                     = "k3s-subnet"
  region                   = var.region
  network                  = google_compute_network.k3s.id
  ip_cidr_range            = var.subnet_cidr
  private_ip_google_access = true
}

# Trafego livre entre os nos (etcd 2379-2380, API 6443, kubelet 10250, flannel 8472/udp...)
resource "google_compute_firewall" "internal" {
  name      = "k3s-allow-internal"
  network   = google_compute_network.k3s.name
  direction = "INGRESS"
  priority  = 1000

  source_ranges = [var.subnet_cidr]
  target_tags   = ["k3s"]

  allow { protocol = "tcp" }
  allow { protocol = "udp" }
  allow { protocol = "icmp" }
}

# SSH e API do Kubernetes apenas via tunel IAP (autenticado por IAM). Sem porta 22 publica.
resource "google_compute_firewall" "iap" {
  name      = "k3s-allow-iap"
  network   = google_compute_network.k3s.name
  direction = "INGRESS"
  priority  = 1000

  source_ranges = [local.iap_range]
  target_tags   = ["k3s"]

  allow {
    protocol = "tcp"
    ports    = ["22", "6443"]
  }
}

# Unica coisa aberta para a internet: HTTP/HTTPS do ingress
resource "google_compute_firewall" "web" {
  name      = "k3s-allow-web"
  network   = google_compute_network.k3s.name
  direction = "INGRESS"
  priority  = 1000

  source_ranges = ["0.0.0.0/0"]
  target_tags   = ["k3s"]

  allow {
    protocol = "tcp"
    ports    = ["80", "443"]
  }
}

# ---------------------------------------------------------------- nos
resource "google_compute_address" "node" {
  for_each = local.nodes

  name         = "${each.key}-ip"
  region       = var.region
  address_type = "EXTERNAL"
}

resource "google_compute_instance" "node" {
  for_each = local.nodes

  name         = each.key
  zone         = each.value.zone
  machine_type = var.machine_type
  tags         = ["k3s"]

  labels = {
    role    = "k3s-server"
    managed = "terraform"
  }

  boot_disk {
    initialize_params {
      image = "ubuntu-os-cloud/ubuntu-2404-lts-amd64"
      size  = var.disk_size_gb
      type  = "pd-balanced"
    }
  }

  network_interface {
    subnetwork = google_compute_subnetwork.k3s.id
    network_ip = each.value.private_ip

    access_config {
      nat_ip = google_compute_address.node[each.key].address
    }
  }

  metadata = {
    ssh-keys               = "${var.ssh_user}:${local.ssh_public_key}"
    block-project-ssh-keys = "true"
    enable-oslogin         = "FALSE"
  }

  shielded_instance_config {
    enable_secure_boot          = true
    enable_vtpm                 = true
    enable_integrity_monitoring = true
  }

  # Sem service_account: a VM nao recebe nenhuma credencial do GCP.
  allow_stopping_for_update = true
}
