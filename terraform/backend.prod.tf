terraform {
  backend "s3" {
    bucket = "ecommerce-terraformstate"
    key    = "prod/terraform.tfstate"
    region = "ap-southeast-1"
  }
}
