# Workgroup com limite rígido: o Athena cancela a consulta que passar de 100 MB
# lidos (no máximo US$ 0,0005 por consulta, a US$ 5/TB).
resource "aws_athena_workgroup" "lake" {
  name          = local.name
  force_destroy = true

  configuration {
    enforce_workgroup_configuration    = true
    publish_cloudwatch_metrics_enabled = true
    bytes_scanned_cutoff_per_query     = 104857600

    result_configuration {
      output_location = "s3://${aws_s3_bucket.lake.bucket}/athena-results/"
    }
  }
}

output "athena_workgroup" { value = aws_athena_workgroup.lake.name }
