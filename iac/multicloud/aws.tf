# ============================ AWS: EC2 t3.micro + S3 bucket
resource "random_id" "suffix" {
  byte_length = 3
}

data "aws_vpc" "default" {
  count   = var.enable_aws ? 1 : 0
  default = true
}

data "aws_ssm_parameter" "al2023" {
  count = var.enable_aws ? 1 : 0
  name  = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

resource "aws_s3_bucket" "evidence" {
  count         = var.enable_aws ? 1 : 0
  bucket        = "${var.name}-aws-${random_id.suffix.hex}"
  force_destroy = true
}

resource "aws_s3_bucket_public_access_block" "evidence" {
  count                   = var.enable_aws ? 1 : 0
  bucket                  = aws_s3_bucket.evidence[0].id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_security_group" "edge" {
  count       = var.enable_aws ? 1 : 0
  name        = "${var.name}-sg"
  description = "Edge node: HTTP and SSH from admin IP only"
  vpc_id      = data.aws_vpc.default[0].id

  ingress {
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = [var.allowed_ip]
  }
  ingress {
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.allowed_ip]
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_key_pair" "edge" {
  count      = var.enable_aws ? 1 : 0
  key_name   = "${var.name}-key"
  public_key = var.ssh_public_key
}

resource "aws_instance" "edge" {
  count                       = var.enable_aws ? 1 : 0
  ami                         = data.aws_ssm_parameter.al2023[0].value
  instance_type               = "t3.micro"
  key_name                    = aws_key_pair.edge[0].key_name
  vpc_security_group_ids      = [aws_security_group.edge[0].id]
  associate_public_ip_address = true
  user_data = templatefile("${path.module}/edge-node.sh.tftpl", {
    cloud = "AWS", region = var.aws_region, bucket = aws_s3_bucket.evidence[0].bucket
  })
  metadata_options {
    http_tokens = "required"
  }
  root_block_device {
    encrypted   = true
    volume_size = 8
  }
  tags = { Name = "${var.name}-aws" }
}
