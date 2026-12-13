# The part of the router that nix-config decides: DNS names and firewall rules, from homelab.auto.tfvars.json
# (../desired.nix). Everything else on the router stays as it is: OpenTofu only changes what is declared here.
#
# A record or rule that is already on the router is adopted, not added again: records by name, rules by comment.
# So the state file is a cache. Without it, the next plan adopts everything again. It holds no secret.

terraform {
  required_providers {
    routeros = { source = "terraform-routeros/routeros" }
  }
}

variable "hosturl" {
  type        = string
  description = "URL of the router's REST API."
}

variable "username" {
  type        = string
  description = "RouterOS user. Set TF_VAR_username."
}

variable "password" {
  type        = string
  sensitive   = true
  description = "Password of the user. Set TF_VAR_password."
}

variable "ca_certificate" {
  type        = string
  default     = null
  description = "File with the certificate that signed the router's certificate. null uses the system's."
}

variable "dns" {
  type        = map(string)
  description = "Static DNS A records, name to address."
}

variable "dns_comment" {
  type        = string
  description = "Comment on every record made here. Records with it that are not in `dns` are reported."
}

variable "rules" {
  type = map(object({
    comment          = string
    chain            = string
    action           = string
    connection_state = optional(string)
    protocol         = optional(string)
    src_address      = optional(string)
    dst_address      = optional(string)
    dst_port         = optional(string)
    in_interface     = optional(string)
  }))
  description = "Firewall filter rules. The comment is the rule's name on the router."
}

variable "rules_before" {
  type        = string
  description = "Comment of the rule that new rules go above. Adopted rules keep their place."
}

provider "routeros" {
  hosturl        = var.hosturl
  username       = var.username
  password       = var.password
  ca_certificate = var.ca_certificate
}

locals {
  # What is on the router now, as its REST API lists it. homelab-router fetches both before each plan: a data source
  # would keep the password in the state.
  current = {
    dns    = jsondecode(file("${path.module}/current/dns.json"))
    filter = jsondecode(file("${path.module}/current/filter.json"))
  }

  # Name or comment to ids. A name or comment can be on the router twice, the first one is adopted.
  dns_ids    = { for record in local.current.dns : record.name => record[".id"]... if can(record.name) }
  filter_ids = { for rule in local.current.filter : rule.comment => rule[".id"]... if can(rule.comment) }

  dns_not_wanted = sort([
    for record in local.current.dns : record.name
    if can(record.name) && try(record.comment, "") == var.dns_comment && !contains(keys(var.dns), try(record.name, ""))
  ])
}

import {
  for_each = { for name, _ in var.dns : name => local.dns_ids[name][0] if contains(keys(local.dns_ids), name) }
  to       = routeros_ip_dns_record.record[each.key]
  id       = each.value
}

resource "routeros_ip_dns_record" "record" {
  for_each = var.dns

  name    = each.key
  type    = "A"
  address = each.value
  comment = var.dns_comment
}

import {
  for_each = { for key, rule in var.rules : key => local.filter_ids[rule.comment][0] if contains(keys(local.filter_ids), rule.comment) }
  to       = routeros_ip_firewall_filter.rule[each.key]
  id       = each.value
}

resource "routeros_ip_firewall_filter" "rule" {
  for_each = var.rules

  comment          = each.value.comment
  chain            = each.value.chain
  action           = each.value.action
  connection_state = each.value.connection_state
  protocol         = each.value.protocol
  src_address      = each.value.src_address
  dst_address      = each.value.dst_address
  dst_port         = each.value.dst_port
  in_interface     = each.value.in_interface

  # Only read when the rule is made.
  place_before = try(local.filter_ids[var.rules_before][0], null)

  lifecycle {
    ignore_changes = [place_before]

    precondition {
      condition     = contains(keys(local.filter_ids), var.rules_before)
      error_message = "The router has no rule with the comment \"${var.rules_before}\" to put new rules above."
    }
  }
}

# Records that carry the comment but are not in `dns`, and were never in this state: every plan warns of them.
# Remove them on the router by hand.
check "dns_not_wanted" {
  assert {
    condition     = length(local.dns_not_wanted) == 0
    error_message = "The router has DNS records with the comment \"${var.dns_comment}\" that nix-config does not name: ${join(", ", local.dns_not_wanted)}. Remove them by hand."
  }
}
