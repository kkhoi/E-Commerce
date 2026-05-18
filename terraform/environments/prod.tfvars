# Production environment - larger, high availability
region          = "ap-southeast-1"
vpc_cidr        = "10.1.0.0/16"
subnet_count    = 3
cluster_name    = "shoppingapp-prod"
node_group_name = "shoppingapp-prod-ng"
instance_types  = ["t2.large"]

node_desired_size = 3
node_max_size     = 5
node_min_size     = 2
