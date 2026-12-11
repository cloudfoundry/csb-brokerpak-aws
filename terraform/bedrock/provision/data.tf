data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

locals {
  model_ids               = jsondecode(var.models)
  ttl_hours               = coalesce(var.ttl_hours, 8)
  ttl_expires_at          = timeadd(timestamp(), "${local.ttl_hours}h")
  budget_enforcement_mode = trimspace(var.budget_alert_email) == "" ? "alert-email-optional-unset" : "alert-email-configured"
  cf_context              = try(jsondecode(var.cf_context_json), {})
  cf_originating_identity = try(jsondecode(var.cf_originating_identity_json), {})
  cf_user_id              = try(local.cf_originating_identity.user_id, local.cf_originating_identity.value.user_id, "")

  cf_provenance = {
    cf_organization_guid = try(local.cf_context.organization_guid, "")
    cf_organization_name = try(local.cf_context.organization_name, "")
    cf_space_guid        = try(local.cf_context.space_guid, "")
    cf_space_name        = try(local.cf_context.space_name, "")
    cf_user_id           = local.cf_user_id
  }

  # Strip cross-region inference profile prefixes (us., global., eu., apac., au., jp., ca., in., us-gov.)
  # so IAM policies authorize both the inference profile and the underlying regional foundation model.
  base_model_ids = distinct([
    for m in local.model_ids :
    replace(m, "/^(us|global|eu|apac|au|jp|ca|in|us-gov)\\./", "")
  ])

  foundation_model_arns = [
    for m in local.base_model_ids :
    "arn:${data.aws_partition.current.partition}:bedrock:*::foundation-model/${m}"
  ]

  # Enforce US and Global cross-region inference profiles only
  us_or_global_profile_ids = [
    for m in local.model_ids :
    m if can(regex("^(us|global)\\.", m)) || !can(regex("^(eu|apac|au|jp|ca|in|us-gov)\\.", m))
  ]

  inference_profile_arns = flatten([
    for m in local.us_or_global_profile_ids : [
      "arn:${data.aws_partition.current.partition}:bedrock:${var.region}:${data.aws_caller_identity.current.account_id}:inference-profile/${m}",
      "arn:${data.aws_partition.current.partition}:bedrock:*:${data.aws_caller_identity.current.account_id}:inference-profile/${m}",
    ]
  ])

  # Build ARNs for each model ID and inference profile so the IAM policy can reference them directly.
  model_arns = distinct(concat(local.foundation_model_arns, local.inference_profile_arns))

  common_tags = merge(var.labels, local.cf_provenance, {
    TTLExpiry   = local.ttl_expires_at
    ManagedBy   = "cloud-service-broker"
    Environment = "sandbox"
  })
}
