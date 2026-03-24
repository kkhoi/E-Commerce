variable "region" {
  description = "AWS region to deploy resources"
  type        = string
  default     = "ap-southeast-1"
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
  description = "Name of the EKS node group"
  type        = string
  default     = "shoppingapp-node-group"
}

variable "instance_types" {
  description = "EC2 instance types for the node group"
  type        = list(string)
  default     = ["t2.large"]
}

variable "node_desired_size" {
  description = "Desired number of worker nodes"
  type        = number
  default     = 3
}

variable "node_max_size" {
  description = "Maximum number of worker nodes"
  type        = number
  default     = 3
}

variable "node_min_size" {
  description = "Minimum number of worker nodes"
  type        = number
  default     = 2
}

variable "ec2_ssh_key" {
  description = "Name of the EC2 key pair for SSH access to worker nodes"
  type        = string
  default     = "ec2-test"
}

variable "ssh_cidr" {
  description = "CIDR block allowed for SSH access to worker nodes"
  type        = string
}
