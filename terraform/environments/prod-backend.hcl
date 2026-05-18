bucket         = "shoppingapp-terraform-state"
key            = "prod/terraform.tfstate"
region         = "ap-southeast-1"
encrypt        = true
dynamodb_table = "terraform-lock"
