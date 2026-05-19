terraform {
  backend "s3" {
    bucket = "ecommerce-terraform-state-bucket"
    key    = "dev/terraform.tfstate"
    region = "ap-southeast-1"
  }
}
