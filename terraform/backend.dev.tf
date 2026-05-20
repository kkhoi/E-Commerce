terraform {
  backend "s3" {
    bucket = "ecommerce-terraformstate"
    key    = "dev/terraform.tfstate"
    region = "ap-southeast-1"
  }
}
