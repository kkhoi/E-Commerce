# Dev environment - smaller, cost-effective
region          = "ap-southeast-1"
vpc_cidr        = "10.0.0.0/16"
subnet_count    = 2
cluster_name    = "shoppingapp-dev"
node_group_name = "shoppingapp-dev-ng"
# t2.micro only allows 4 pods/node (ENI IP limit) and 1 vCPU/1GB — far too small
# for the ~12-service Online Boutique. t3.medium gives 17 pods/node (insufficient for
# ArgoCD + 11 services + monitoring). t3.large gives 35 pods/node (2 vCPU, 8GB), t3.xlarge 58 (4 vCPU, 16GB).
instance_types  = ["t3.large"]

node_desired_size = 2
node_max_size     = 3
node_min_size     = 1

# Cluster Autoscaler (installed by the EKS-cluster pipeline): adds nodes when pods are Pending,
# removes idle ones. node_desired_size is then only the initial size; min/max are the real bounds.
enable_cluster_autoscaler = true
