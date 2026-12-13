# The part of the router that nix-config decides: DNS names and firewall rules, from homelab.auto.tfvars.json
# (../desired.nix). Everything else on the router stays as it is: OpenTofu only changes what is declared here.
#
# A record or rule that is already on the router is adopted, not added again. homelab-router says which item is
# which before each plan (current/pending.json, made by pending.jq). So the state file is a cache: without it, the
# next plan adopts everything again. It holds no secret: the user and the password come from the environment
# (ROS_USERNAME, ROS_PASSWORD), not from variables, which OpenTofu would write into the plan file.
#
# Nothing is removed here: homelab-router takes what is no longer wanted out of the state before each plan, and
# removes it on the router itself. That works the same with and without a state. It refuses a plan that removes.

terraform {
  required_providers {
    routeros = { source = "terraform-routeros/routeros" }
  }
}

variable "hosturl" {
  type        = string
  description = "URL of the router's REST API."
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

variable "owner" {
  type        = string
  description = "Comment on every record made here: the mark of what nix-config owns. Rule comments start with it."
}

variable "rules" {
  type = map(object({
    comment          = string
    adopt_comment    = string
    chain            = string
    action           = string
    connection_state = optional(string)
    protocol         = optional(string)
    src_address      = optional(string)
    dst_address      = optional(string)
    dst_port         = optional(string)
    in_interface     = optional(string)
  }))
  description = "Firewall filter rules. The comment is the rule's name on the router. `adopt_comment` is the comment from before the owner's mark: pending.jq adopts a rule that has it."
}

variable "rules_before" {
  type        = string
  description = "Comment of the rule that new rules go above. Adopted rules keep their place."
}

provider "routeros" {
  hosturl        = var.hosturl
  ca_certificate = var.ca_certificate
}

locals {
  # Which item on the router is which wanted name or rule, and the rule that new rules go above.
  current = jsondecode(file("${path.module}/current/pending.json"))
}

import {
  for_each = local.current.adopt.dns
  to       = routeros_ip_dns_record.record[each.key]
  id       = each.value
}

resource "routeros_ip_dns_record" "record" {
  for_each = var.dns

  name    = each.key
  type    = "A"
  address = each.value
  comment = var.owner
}

import {
  for_each = local.current.adopt.rules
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
  place_before = local.current.anchor

  lifecycle {
    ignore_changes = [place_before]

    precondition {
      condition     = local.current.anchor != null
      error_message = "The router has no rule with the comment \"${var.rules_before}\" to put new rules above."
    }
  }
}
