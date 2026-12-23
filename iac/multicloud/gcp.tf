# ============================ GCP: e2-micro VM + Cloud Storage bucket
resource "google_storage_bucket" "evidence" {
  count                       = var.enable_gcp ? 1 : 0
  name                        = "${var.name}-gcp-${random_id.suffix.hex}"
  location                    = upper(var.gcp_region)
  force_destroy               = true
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  labels                      = { project = "smarttraffic", managed-by = "terraform" }
}

resource "google_compute_firewall" "edge" {
  count         = var.enable_gcp ? 1 : 0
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
  count        = var.enable_gcp ? 1 : 0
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
