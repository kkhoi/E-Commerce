# Dev environment - smaller, cost-effective
region          = "ap-southeast-1"
vpc_cidr        = "10.0.0.0/16"
subnet_count    = 2
cluster_name    = "shoppingapp-dev"
node_group_name = "shoppingapp-dev-ng"
# t2.micro only allows 4 pods/node (ENI IP limit) and 1 vCPU/1GB — far too small
# for the ~12-service Online Boutique. t3.medium gives 17 pods/node, 2 vCPU, 4GB.
instance_types  = ["t3.medium"]

node_desired_size = 3
node_max_size     = 4
node_min_size     = 3
