# Changelog

## v1.2.0

### Features

- Bring your own network: set `vpc_id` and `subnet_ids` (one subnet per node) and the module creates no VPC, internet gateway, subnet or route table, and leaves the VPC's default security group alone. The per-node security group, ENI with its delegated IPv6 `/80` prefix and instance are unchanged. Both inputs default to `null`, which keeps the module's own network.
- A plan fails, naming the input, when only one of `vpc_id` and `subnet_ids` is set, when `length(subnet_ids)` differs from `instance_count`, or when the VPC or a subnet has no IPv6 CIDR block.
- `vpc_id`, `vpc_ipv6_cidr_block` and `subnet_ids` outputs describe whichever network the nodes are in.

### Upgrade notes

- The VPC, the internet gateway and the default security group are now `count`-indexed (`aws_vpc.this[0]` and so on). `moved` blocks carry an existing deployment's state to the new addresses, so a plan with the defaults shows no changes.

## v1.1.0

### Features

- Add `extra_vars` input — a sensitive `map(string)` merged into the Ansible extra-vars passed to the play, so `extra_roles` can receive configuration and secrets from Terraform. Module-owned keys take precedence on collision.

## v1.0.0

Initial stable release.

### Features

- Single, self-contained OpenTofu/Terraform module that provisions a fleet of IPv6 SOCKS5 proxy nodes on AWS, powered by [3proxy](https://github.com/z3APA3A/3proxy).
- Per-node subnet, route table, security group, and ENI (with a delegated IPv6 `/80` prefix), all inside one shared VPC + internet gateway. Scales by `instance_count`.
- Nodes are configured by Ansible running locally at first boot via cloud-init — no SSH, no Terraform provisioners, no local Ansible install required.
- One SOCKS5 listener per assigned IPv6 address (`/128`s carved from the delegated prefix).
- Optional proxy authentication (`proxy_user` / `proxy_pass`, both-or-neither, enforced by a precondition).
- Optional Prometheus `node_exporter`, with its port opened in the security group when enabled.
- Extensible via `extra_roles` — ship user-supplied Ansible roles into the node without editing the module.
- Secure defaults: IMDSv2 required (`http_tokens = "required"`), encrypted root EBS volume, the VPC default security group locked down to deny all, no SSH ingress unless `ssh_ingress_cidrs` is set, and `proxy_pass` marked `sensitive`.
