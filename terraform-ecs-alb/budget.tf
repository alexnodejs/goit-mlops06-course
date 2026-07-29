# Бюджетний алерт — три рядки, безкоштовно, і рятує від рахунку за
# забуте на місяць демо.
#
# Створюється, лише якщо задано email:
#     terraform apply -var="budget_email=you@example.com"
# або через make:
#     make up TF_VARS_EXTRA='-var=budget_email=you@example.com'

resource "aws_budgets_budget" "monthly" {
  count = var.budget_email == "" ? 0 : 1

  name         = "${var.project}-monthly"
  budget_type  = "COST"
  limit_amount = tostring(var.budget_limit_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  notification {
    comparison_operator = "GREATER_THAN"
    threshold           = 80
    threshold_type      = "PERCENTAGE"
    # FORECASTED, а не ACTUAL: попереджає ще ДО того, як гроші витрачено.
    notification_type          = "FORECASTED"
    subscriber_email_addresses = [var.budget_email]
  }
}
