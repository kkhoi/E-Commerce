terraform {
  backend "s3" {
    bucket = "ecommerce-terraform-state-bucket"
    key    = "prod/terraform.tfstate"
    region = "ap-southeast-1"
  }
}
