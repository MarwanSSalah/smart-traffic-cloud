# ============================ GCP: BigQuery analytics store
# Holds an analytics copy of the violations for city reports.
# Runs in the BigQuery sandbox, so the project needs no billing account.
# The sandbox deletes tables after 60 days, so the expiry is set here on purpose.
locals {
  gcp_vm      = var.enable_gcp && var.enable_gcp_vm
  sixty_days  = 60 * 24 * 60 * 60 * 1000
  gcp_dataset = replace("${var.name}_analytics", "-", "_")
}

resource "google_bigquery_dataset" "analytics" {
  count                           = var.enable_gcp ? 1 : 0
  dataset_id                      = local.gcp_dataset
  friendly_name                   = "Smart Traffic analytics"
  description                     = "Analytics copy of processed violations (no driver names or phone numbers)"
  location                        = "US"
  default_table_expiration_ms     = local.sixty_days
  default_partition_expiration_ms = local.sixty_days
  delete_contents_on_destroy      = true
  labels                          = { project = "smarttraffic", managed-by = "terraform" }
}

resource "google_bigquery_table" "violations" {
  count               = var.enable_gcp ? 1 : 0
  dataset_id          = google_bigquery_dataset.analytics[0].dataset_id
  table_id            = "violations"
  deletion_protection = false
  labels              = { project = "smarttraffic", managed-by = "terraform" }
  schema = jsonencode([
    { name = "violation_id", type = "STRING", mode = "REQUIRED" },
    { name = "vtype", type = "STRING", mode = "REQUIRED" },
    { name = "intersection", type = "STRING", mode = "NULLABLE" },
    { name = "fine_egp", type = "INTEGER", mode = "NULLABLE" },
    { name = "status", type = "STRING", mode = "NULLABLE" },
    { name = "created_at", type = "TIMESTAMP", mode = "NULLABLE" },
  ])
  lifecycle {
    ignore_changes = [expiration_time]
  }
}

# ---------- Optional: e2-micro VM + bucket. Needs a billing account (enable_gcp_vm = true)
resource "google_storage_bucket" "evidence" {
  count                       = local.gcp_vm ? 1 : 0
  name                        = "${var.name}-gcp-${random_id.suffix.hex}"
  location                    = upper(var.gcp_region)
  force_destroy               = true
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  labels                      = { project = "smarttraffic", managed-by = "terraform" }
}

resource "google_compute_firewall" "edge" {
  count         = local.gcp_vm ? 1 : 0
  name          = "${var.name}-allow-admin"
  network       = "default"
  source_ranges = [var.allowed_ip]
  target_tags   = ["tc-edge"]
  allow {
    protocol = "tcp"
    ports    = ["22", "80"]
  }
}

resource "google_compute_instance" "edge" {
  count        = local.gcp_vm ? 1 : 0
  name         = "${var.name}-gcp"
  machine_type = "e2-micro"
  zone         = var.gcp_zone
  tags         = ["tc-edge"]
  labels       = { project = "smarttraffic", managed-by = "terraform" }

  boot_disk {
    initialize_params {
      image = "debian-cloud/debian-12"
      size  = 10
    }
  }
  network_interface {
    network = "default"
    access_config {}
  }
  metadata = {
    ssh-keys = "gcpuser:${var.ssh_public_key}"
  }
  metadata_startup_script = templatefile("${path.module}/edge-node.sh.tftpl", {
    cloud = "Google Cloud", region = var.gcp_region, bucket = google_storage_bucket.evidence[0].name
  })
  shielded_instance_config {
    enable_secure_boot = true
  }
}
