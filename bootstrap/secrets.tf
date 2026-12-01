# MySQL password in AWS Secrets Manager. Kept between cluster rebuilds;
# External Secrets Operator copies it into the cluster as "mysql-secret".
# The value comes from bootstrap/terraform.tfvars (gitignored). It is sent as a
# write-only argument, so Terraform never stores it in terraform.tfstate.

resource "aws_secretsmanager_secret" "mysql" {
  name        = "emart/mysql"
  description = "MySQL root password for the emart app"

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_secretsmanager_secret_version" "mysql" {
  secret_id        = aws_secretsmanager_secret.mysql.id
  secret_string_wo = jsonencode({ password = var.mysql_password })
  # Terraform cannot see a write-only value change, so bump this number
  # whenever you change mysql_password in terraform.tfvars
  secret_string_wo_version = 1
}

# Grafana admin login, used by the monitoring stack in emart-k8s-config
resource "aws_secretsmanager_secret" "grafana" {
  name        = "emart/grafana"
  description = "Grafana admin login for grafana.registan.xyz"

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_secretsmanager_secret_version" "grafana" {
  secret_id                = aws_secretsmanager_secret.grafana.id
  secret_string_wo         = jsonencode({ username = "admin", password = var.grafana_admin_password })
  secret_string_wo_version = 1
}

# Slack Incoming Webhook URL for Alertmanager, used by the monitoring stack in
# emart-k8s-config. Anyone with this URL can post to the channel, so it is a secret.
resource "aws_secretsmanager_secret" "alertmanager" {
  name        = "emart/alertmanager"
  description = "Slack webhook URL that Alertmanager sends alerts to"

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_secretsmanager_secret_version" "alertmanager" {
  secret_id                = aws_secretsmanager_secret.alertmanager.id
  secret_string_wo         = jsonencode({ slack_webhook_url = var.slack_webhook_url })
  secret_string_wo_version = 1
}
