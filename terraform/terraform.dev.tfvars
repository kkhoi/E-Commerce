region          = "ap-southeast-1"
vpc_cidr        = "10.1.0.0/16"
subnet_count    = 2
cluster_name    = "shoppingapp-dev"
node_group_name = "shoppingapp-dev-node-group"
instance_types  = ["t2.medium"]

node_desired_size = 2
node_max_size     = 2
node_min_size     = 1
