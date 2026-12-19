# Bring your own network: with vpc_id and subnet_ids set, the module reads the
# network it was given and creates none of its own, while the per-node core
# (security group, ENI, instance) is unchanged. Then the ways the inputs can be
# wrong, each refused at plan with a message that names the input.

mock_provider "aws" {
  # The runs that refuse an input still plan the module's own network, so its
  # mocked VPC needs a real IPv6 block for cidrsubnet to carve.
  mock_resource "aws_vpc" {
    defaults = {
      ipv6_cidr_block = "2600:1f28:3d:c000::/56"
    }
  }

  mock_data "aws_vpc" {
    defaults = {
      # A mocked set element must carry every attribute of the object type.
      ipv6_cidr_block_associations = [
        {
          association_id         = "vpc-cidr-assoc-0123456789abcdef0"
          ip_source              = "amazon"
          ipv6_address_attribute = "public"
          ipv6_cidr_block        = "2600:1f28:3d:c000::/56"
          ipv6_pool              = "Amazon"
          network_border_group   = "us-east-1"
          state                  = "associated"
        }
      ]
    }
  }

  mock_data "aws_subnet" {
    defaults = {
      ipv6_cidr_block = "2600:1f28:3d:c000::/64"
    }
  }

  mock_resource "aws_network_interface" {
    defaults = {
      ipv6_prefixes = ["2600:1f28:3d:c000:1000::/80"]
    }
  }

  mock_data "aws_ami" {
    defaults = {
      id = "ami-0123456789abcdef0"
    }
  }
}

mock_provider "cloudinit" {
  mock_data "cloudinit_config" {
    defaults = {
      # aws_instance validates user_data_base64, so the mock must be valid base64.
      rendered = "IyBtb2NrIGNsb3VkLWluaXQ="
    }
  }
}

variables {
  existing_key_pair_name = "test-key"
  instance_count         = 2
  vpc_id                 = "vpc-0123456789abcdef0"
  subnet_ids             = ["subnet-00000000000000001", "subnet-00000000000000002"]
}

run "creates_no_network_of_its_own" {
  command = apply

  assert {
    condition     = length(aws_vpc.this) == 0 && length(aws_internet_gateway.this) == 0 && length(aws_default_security_group.this) == 0
    error_message = "With vpc_id set, no VPC, internet gateway or default security group may be created."
  }

  assert {
    condition     = length(aws_subnet.this) == 0 && length(aws_route_table.this) == 0 && length(aws_route_table_association.this) == 0
    error_message = "With subnet_ids set, no subnet, route table or route table association may be created."
  }

  assert {
    condition     = length(data.aws_vpc.existing) == 1 && length(data.aws_subnet.existing) == 2
    error_message = "The caller's VPC and each of its subnets are looked up, once each."
  }

  assert {
    condition     = length(aws_security_group.this) == 2 && length(aws_network_interface.this) == 2 && length(aws_instance.this) == 2
    error_message = "The per-node security group, ENI and instance are created as in the default mode."
  }

  assert {
    condition     = alltrue([for i in range(2) : aws_network_interface.this[i].subnet_id == var.subnet_ids[i]])
    error_message = "Each ENI must sit in the caller's subnet of the same index."
  }

  assert {
    condition     = alltrue([for sg in aws_security_group.this : sg.vpc_id == var.vpc_id])
    error_message = "Each security group must belong to the caller's VPC."
  }

  assert {
    condition     = alltrue([for eni in aws_network_interface.this : eni.ipv6_prefix_count == 1])
    error_message = "Each ENI still requests one delegated IPv6 prefix."
  }

  assert {
    condition     = output.vpc_id == var.vpc_id && tolist(output.subnet_ids) == tolist(var.subnet_ids) && output.vpc_ipv6_cidr_block == "2600:1f28:3d:c000::/56"
    error_message = "The vpc_id, subnet_ids and vpc_ipv6_cidr_block outputs describe the caller's network."
  }
}

run "rejects_vpc_id_without_subnet_ids" {
  command = plan

  variables {
    subnet_ids = null
  }

  expect_failures = [var.subnet_ids]
}

run "rejects_subnet_ids_without_vpc_id" {
  command = plan

  variables {
    vpc_id = null
  }

  expect_failures = [var.subnet_ids]
}

run "rejects_a_subnet_count_that_differs_from_instance_count" {
  command = plan

  variables {
    subnet_ids = ["subnet-00000000000000001"]
  }

  expect_failures = [var.subnet_ids]
}

run "rejects_a_vpc_without_an_ipv6_block" {
  command = plan

  override_data {
    target = data.aws_vpc.existing[0]
    values = {
      ipv6_cidr_block_associations = []
    }
  }

  expect_failures = [data.aws_vpc.existing[0]]
}

run "rejects_a_subnet_without_an_ipv6_block" {
  command = plan

  override_data {
    target = data.aws_subnet.existing[1]
    values = {
      ipv6_cidr_block = ""
    }
  }

  expect_failures = [data.aws_subnet.existing[1]]
}
