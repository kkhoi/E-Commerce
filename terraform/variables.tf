variable "region" {
  description = "AWS region to deploy resources"
  type        = string
  default     = "ap-southeast-1"
}

variable "environment" {
  description = "Environment name (dev, prod)"
  type        = string
  default     = "dev"
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC"
  type        = string
  default     = "10.0.0.0/16"
}

variable "subnet_count" {
  description = "Number of public subnets to create"
  type        = number
  default     = 2
}

variable "cluster_name" {
  description = "Name of the EKS cluster"
  type        = string
  default     = "shoppingapp"
}

variable "node_group_name" {
  description = "Name prefix of the EKS node group (a random suffix is appended so replacements can be created before the old group is destroyed)"
  type        = string
  default     = "shoppingapp-node-group"
}

variable "instance_types" {
  description = "EC2 instance types for the node group"
  type        = list(string)
  default     = ["t2.medium"]
}

variable "node_desired_size" {
  description = "Desired number of worker nodes"
  type        = number
  default     = 2
}

variable "node_max_size" {
  description = "Maximum number of worker nodes"
  type        = number
  default     = 2
}

variable "node_min_size" {
  description = "Minimum number of worker nodes"
  type        = number
  default     = 1
}

variable "capacity_type" {
  description = "EKS node group capacity type (ON_DEMAND or SPOT)"
  type        = string
  default     = "ON_DEMAND"
}

variable "enable_cluster_autoscaler" {
  description = "Create the OIDC provider + IRSA role + ASG tags Cluster Autoscaler needs (the EKS-cluster Jenkins pipeline then installs it)"
  type        = bool
  default     = false
}
