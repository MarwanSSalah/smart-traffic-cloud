output "edge_nodes" {
  description = "Open each URL in the browser (screenshot all three)"
  value = {
    aws   = var.enable_aws ? "http://${aws_instance.edge[0].public_ip}" : "disabled"
    azure = var.enable_azure ? "http://${azurerm_public_ip.edge[0].ip_address}" : "disabled"
    gcp   = var.enable_gcp ? "http://${google_compute_instance.edge[0].network_interface[0].access_config[0].nat_ip}" : "disabled"
  }
}

output "evidence_buckets" {
  value = {
    aws   = var.enable_aws ? aws_s3_bucket.evidence[0].bucket : "disabled"
    azure = var.enable_azure ? azurerm_storage_account.evidence[0].name : "disabled"
    gcp   = var.enable_gcp ? google_storage_bucket.evidence[0].name : "disabled"
  }
}
