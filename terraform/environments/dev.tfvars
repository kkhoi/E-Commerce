# Dev environment - smaller, cost-effective
region          = "ap-southeast-1"
vpc_cidr        = "10.0.0.0/16"
subnet_count    = 2
cluster_name    = "shoppingapp-dev"
node_group_name = "shoppingapp-dev-ng"
# t3.medium allows 17 pods/node but runs out when deploying ArgoCD (8-10 pods) + services
# t3.large gives 35 pods/node, 4 vCPU, 8GB — sufficient for dev deployment
instance_types  = ["t3.large"]

node_desired_size = 2
node_max_size     = 3
node_min_size     = 1
