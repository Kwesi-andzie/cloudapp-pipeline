terraform {
  required_version = ">= 1.5.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

# WHY: Keep region explicit and predictable in us-east-1
provider "aws" {
  region = "us-east-1"
}

data "aws_ami" "al2023" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-2023.*-x86_64"]
  }
}

# WHY: Isolate lab resources in a dedicated VPC rather than using the default VPC
resource "aws_vpc" "main" {
  cidr_block           = "10.20.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = { Name = "cloudapp-vpc" }
}

resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = "10.20.1.0/24"
  map_public_ip_on_launch = true

  tags = { Name = "cloudapp-public-subnet" }
}

resource "aws_internet_gateway" "igw" {
  vpc_id = aws_vpc.main.id

  tags = { Name = "cloudapp-igw" }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.igw.id
  }

  tags = { Name = "cloudapp-public-rt" }
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

# WHY: Only expose port 8080 for health/app checks; avoid opening SSH 0.0.0.0/0
resource "aws_security_group" "app_sg" {
  name        = "cloudapp-sg"
  description = "Allow HTTP on 8080 for CloudApp health checks"
  vpc_id      = aws_vpc.main.id

  ingress {
    description = "CloudApp port 8080"
    from_port   = 8080
    to_port     = 8080
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description = "Allow outbound updates and package installs"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "cloudapp-sg" }
}

# WHY: Attach an IAM role via instance profile for SSM/instance identity without static keys
resource "aws_iam_role" "ec2_role" {
  name = "cloudapp-ec2-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ssm_core" {
  role       = aws_iam_role.ec2_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "ec2_profile" {
  name = "cloudapp-ec2-profile"
  role = aws_iam_role.ec2_role.name
}

resource "aws_instance" "app_server" {
  ami                    = data.aws_ami.al2023.id
  instance_type          = "t3.micro"
  subnet_id              = aws_subnet.public.id
  vpc_security_group_ids = [aws_security_group.app_sg.id]
  iam_instance_profile   = aws_iam_instance_profile.ec2_profile.name

  user_data = <<-EOF
    #!/bin/bash
    set -euxo pipefail

    useradd --system --no-create-home --shell /usr/sbin/nologin cloudapp || true
    mkdir -p /opt/cloudapp

    cat <<'PYEOF' > /opt/cloudapp/app.py
    from http.server import BaseHTTPRequestHandler, HTTPServer
    import json
    import os

    PORT = int(os.getenv("APP_PORT", "8080"))

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            if self.path == "/health":
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(json.dumps({"status": "healthy"}).encode())
            else:
                self.send_response(200)
                self.send_header("Content-Type", "text/plain")
                self.end_headers()
                self.wfile.write(b"CloudApp is running\n")

        def log_message(self, format, *args):
            print(f"{self.address_string()} - {format % args}", flush=True)

    if __name__ == "__main__":
        server = HTTPServer(("0.0.0.0", PORT), Handler)
        print(f"Starting server on port {PORT}...", flush=True)
        server.serve_forever()
    PYEOF

    cat <<'SVCEOF' > /etc/systemd/system/cloudapp.service
    [Unit]
    Description=CloudApp Python Health Service
    After=network.target

    [Service]
    Type=simple
    User=cloudapp
    Group=cloudapp
    WorkingDirectory=/opt/cloudapp
    Environment=APP_PORT=8080
    ExecStart=/usr/bin/python3 /opt/cloudapp/app.py
    Restart=on-failure
    RestartSec=3

    [Install]
    WantedBy=multi-user.target
    SVCEOF

    chown -R cloudapp:cloudapp /opt/cloudapp
    systemctl daemon-reload
    systemctl enable --now cloudapp.service
  EOF

  tags = { Name = "cloudapp-ec2" }
}

output "instance_public_ip" {
  value = aws_instance.app_server.public_ip
}

output "health_url" {
  value = "http://${aws_instance.app_server.public_ip}:8080/health"
}