locals {
  vpc_name               = "${var.name_prefix}-vpc"
  internet_gateway_name  = "${var.name_prefix}-internet-gateway"
  subnet_name            = "${var.name_prefix}-subnet"
  route_table_name       = "${var.name_prefix}-route-table"
  security_group_name    = "${var.name_prefix}-security-group"
  network_interface_name = "${var.name_prefix}-network-interface"
  instance_name          = "${var.name_prefix}-instance"

  ssh_ipv4_cidrs = [for c in var.ssh_ingress_cidrs : c if !strcontains(c, ":")]
  ssh_ipv6_cidrs = [for c in var.ssh_ingress_cidrs : c if strcontains(c, ":")]

  # Bring your own network: the caller named a VPC and one subnet per node, so
  # the module creates no VPC, internet gateway, subnet or route table and
  # reads the network it was given. Both inputs null (the default) keeps the
  # module's own network, created below.
  byo_network = var.vpc_id != null

  vpc_id = local.byo_network ? one(data.aws_vpc.existing[*].id) : one(aws_vpc.this[*].id)
  # The data source lists the VPC's IPv6 associations as a set (its
  # ipv6_cidr_block attribute is deprecated in the 6.x provider). A VPC with
  # one block, the case this module is for, has one element; with several,
  # the first in list order is reported.
  vpc_ipv6_cidr_block = local.byo_network ? try(tolist(data.aws_vpc.existing[0].ipv6_cidr_block_associations)[0].ipv6_cidr_block, null) : one(aws_vpc.this[*].ipv6_cidr_block)
  subnet_ids          = local.byo_network ? data.aws_subnet.existing[*].id : aws_subnet.this[*].id
}

# The caller's network, when given. Each lookup checks the one property the
# nodes cannot do without, an IPv6 block: every ENI is delegated a /80 prefix
# from its subnet. A missing block fails the plan here, naming the input,
# instead of failing inside AWS at apply.
data "aws_vpc" "existing" {
  count = local.byo_network ? 1 : 0
  id    = var.vpc_id

  lifecycle {
    postcondition {
      condition     = length(self.ipv6_cidr_block_associations) > 0
      error_message = "vpc_id ${var.vpc_id} has no IPv6 CIDR block. Each node is delegated an IPv6 /80 prefix, so the VPC must carry an IPv6 block (an Amazon-provided one is enough)."
    }
  }
}

data "aws_subnet" "existing" {
  count = local.byo_network ? length(var.subnet_ids) : 0
  id    = var.subnet_ids[count.index]

  lifecycle {
    postcondition {
      condition     = self.ipv6_cidr_block != null && self.ipv6_cidr_block != ""
      error_message = "subnet_ids[${count.index}] (${var.subnet_ids[count.index]}) has no IPv6 CIDR block. Each node's ENI is delegated an IPv6 /80 prefix from its subnet, so every subnet must carry an IPv6 block."
    }
  }
}

# Networking: the module's own, unless the caller brought a network.
resource "aws_vpc" "this" {
  count                            = local.byo_network ? 0 : 1
  cidr_block                       = var.ipv4_cidr
  assign_generated_ipv6_cidr_block = true
  enable_dns_support               = true
  enable_dns_hostnames             = false

  tags = {
    Name = local.vpc_name
  }
}

resource "aws_internet_gateway" "this" {
  count  = local.byo_network ? 0 : 1
  vpc_id = aws_vpc.this[0].id

  tags = {
    Name = local.internet_gateway_name
  }
}

# Take over the VPC's default security group and deny all traffic (no rules).
# Only on a VPC the module made: a caller's default security group is theirs.
resource "aws_default_security_group" "this" {
  count  = local.byo_network ? 0 : 1
  vpc_id = aws_vpc.this[0].id

  tags = {
    Name = "${var.name_prefix}-default-security-group"
  }
}

resource "aws_subnet" "this" {
  count                           = local.byo_network ? 0 : var.instance_count
  vpc_id                          = aws_vpc.this[0].id
  cidr_block                      = cidrsubnet(var.ipv4_cidr, 8, count.index)
  ipv6_cidr_block                 = cidrsubnet(aws_vpc.this[0].ipv6_cidr_block, 8, count.index)
  assign_ipv6_address_on_creation = true
  map_public_ip_on_launch         = true

  enable_resource_name_dns_a_record_on_launch    = false
  enable_resource_name_dns_aaaa_record_on_launch = false
  private_dns_hostname_type_on_launch            = "ip-name"

  tags = {
    Name = "${local.subnet_name}-${count.index + 1}"
  }
}

resource "aws_route_table" "this" {
  count  = local.byo_network ? 0 : var.instance_count
  vpc_id = aws_vpc.this[0].id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.this[0].id
  }

  route {
    ipv6_cidr_block = "::/0"
    gateway_id      = aws_internet_gateway.this[0].id
  }

  tags = {
    Name = "${local.route_table_name}-${count.index + 1}"
  }
}

resource "aws_route_table_association" "this" {
  count          = local.byo_network ? 0 : var.instance_count
  subnet_id      = aws_subnet.this[count.index].id
  route_table_id = aws_route_table.this[count.index].id
}

# Up to v1.1.0 the VPC, the gateway and the default security group had no
# count. These keep an existing deployment's state in place across the
# upgrade, so a plan with the defaults changes nothing.
moved {
  from = aws_vpc.this
  to   = aws_vpc.this[0]
}

moved {
  from = aws_internet_gateway.this
  to   = aws_internet_gateway.this[0]
}

moved {
  from = aws_default_security_group.this
  to   = aws_default_security_group.this[0]
}

# Compute
resource "aws_security_group" "this" {
  count       = var.instance_count
  name        = "${local.security_group_name}-${count.index + 1}"
  description = "Security group for IPv6 proxy server"
  vpc_id      = local.vpc_id

  ingress {
    description = "proxy ports range v4"
    from_port   = var.proxy_port_range_v4.from
    to_port     = var.proxy_port_range_v4.to
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description      = "proxy ports range v6"
    from_port        = var.proxy_port_range_v6.from
    to_port          = var.proxy_port_range_v6.to
    protocol         = "tcp"
    ipv6_cidr_blocks = ["::/0"]
  }

  dynamic "ingress" {
    for_each = length(var.ssh_ingress_cidrs) > 0 ? [1] : []
    content {
      description      = "ssh"
      from_port        = 22
      to_port          = 22
      protocol         = "tcp"
      cidr_blocks      = local.ssh_ipv4_cidrs
      ipv6_cidr_blocks = local.ssh_ipv6_cidrs
    }
  }

  ingress {
    description      = "http"
    from_port        = 80
    to_port          = 80
    protocol         = "tcp"
    cidr_blocks      = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
  }

  ingress {
    description      = "https"
    from_port        = 443
    to_port          = 443
    protocol         = "tcp"
    cidr_blocks      = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
  }

  dynamic "ingress" {
    for_each = var.node_exporter_enabled ? [1] : []
    content {
      description      = "prometheus node_exporter"
      from_port        = var.node_exporter_port
      to_port          = var.node_exporter_port
      protocol         = "tcp"
      cidr_blocks      = ["0.0.0.0/0"]
      ipv6_cidr_blocks = ["::/0"]
    }
  }

  egress {
    description      = "all outbound"
    from_port        = 0
    to_port          = 0
    protocol         = "-1"
    cidr_blocks      = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
  }

  tags = {
    Name = "${local.security_group_name}-${count.index + 1}"
  }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_network_interface" "this" {
  count             = var.instance_count
  subnet_id         = local.subnet_ids[count.index]
  ipv6_prefix_count = 1
  source_dest_check = false

  security_groups = [
    aws_security_group.this[count.index].id
  ]

  tags = {
    Name = "${local.network_interface_name}-${count.index + 1}"
  }
}

resource "aws_instance" "this" {
  count         = var.instance_count
  ami           = data.aws_ami.ubuntu_22_04.id
  instance_type = var.ec2_instance_type
  key_name      = data.aws_key_pair.this.key_name

  network_interface {
    network_interface_id = aws_network_interface.this[count.index].id
    device_index         = 0
  }

  root_block_device {
    volume_type           = var.root_volume_type
    volume_size           = var.root_volume_size
    delete_on_termination = true
    encrypted             = true
  }

  metadata_options {
    http_tokens = "required"
  }

  user_data_base64            = data.cloudinit_config.this[count.index].rendered
  user_data_replace_on_change = true

  tags = {
    Name = "${local.instance_name}-${count.index + 1}"
  }
}
