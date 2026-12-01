terraform {
  required_version = ">= 1.6"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 6.0"
    }
  }

  # Estado remoto no bucket criado manualmente (versionado).
  # O backend nao aceita variaveis: o nome do bucket fica fixo aqui.
  backend "gcs" {
    bucket = "devops-lab-516417-tfstate"
    prefix = "envs/gcp"
  }
}

provider "google" {
  project = var.project
  region  = var.region
}
