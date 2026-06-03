# Dev environment - smaller, cost-effective
region          = "ap-southeast-1"
vpc_cidr        = "10.0.0.0/16"
subnet_count    = 2
cluster_name    = "shoppingapp-dev"
node_group_name = "shoppingapp-dev-ng"
instance_types  = ["t2.medium"]

node_desired_size = 3
node_max_size     = 3
node_min_size     = 1
