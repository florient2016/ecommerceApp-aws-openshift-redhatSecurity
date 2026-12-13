# One queue per environment, orders -> payment, with a dead-letter queue that
# receives a message after 5 failed processings.
resource "aws_sqs_queue" "orders_dlq" {
  for_each                          = local.envs
  name                              = "${var.app_name}-${each.key}-orders-dlq"
  message_retention_seconds         = 1209600
  kms_master_key_id                 = aws_kms_key.main.arn
  kms_data_key_reuse_period_seconds = 3600
}

resource "aws_sqs_queue" "orders" {
  for_each                          = local.envs
  name                              = "${var.app_name}-${each.key}-orders"
  visibility_timeout_seconds        = 60
  receive_wait_time_seconds         = 20
  kms_master_key_id                 = aws_kms_key.main.arn
  kms_data_key_reuse_period_seconds = 3600
  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.orders_dlq[each.key].arn
    maxReceiveCount     = 5
  })
}
