variable "name" {
  description = "Prefix for every resource"
  type        = string
  default     = "tc-edge"
}

variable "allowed_ip" {
  description = "Your public IP in CIDR form (e.g. 41.33.10.5/32). Only this IP can reach the edge nodes."
  type        = string
}

variable "ssh_public_key" {
  description = "Public SSH key for the VMs (contents of ~/.ssh/id_ed25519.pub)"
  type        = string
}

# ---------- switch each cloud on/off
variable "enable_aws" {
  type    = bool
  default = true
}
variable "enable_azure" {
  type    = bool
  default = true
}
variable "enable_gcp" {
  type    = bool
  default = true
}
variable "enable_gcp_vm" {
  description = "Also create the GCP VM and bucket (needs a billing account)"
  type        = bool
  default     = false
}

# ---------- AWS
variable "aws_region" {
  type    = string
  default = "us-east-1"
}

# ---------- Azure
variable "azure_subscription_id" {
  description = "az account show --query id -o tsv"
  type        = string
  default     = null
}
variable "azure_location" {
  description = "Azure for Students only allows some regions (Policy > Assignments)"
  type        = string
  default     = "eastus"
}
variable "azure_vm_size" {
  type    = string
  default = "Standard_B1s"
}

# ---------- GCP
variable "gcp_project_id" {
  description = "gcloud config get-value project"
  type        = string
  default     = null
}
variable "gcp_region" {
  type    = string
  default = "us-central1"
}
variable "gcp_zone" {
  type    = string
  default = "us-central1-a"
}

locals {
  tags = { Project = "SmartTraffic", ManagedBy = "Terraform", Component = "edge-ingestion" }
}
