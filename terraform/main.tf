provider "aws" {
  region = var.region
}

data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  app_name = var.cluster_name
}

resource "aws_vpc" "eks_vpc" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name = "eks-vpc-${local.app_name}"
  }
}

resource "aws_subnet" "eks_subnet" {
  count                   = var.subnet_count
  vpc_id                  = aws_vpc.eks_vpc.id
  cidr_block              = cidrsubnet(aws_vpc.eks_vpc.cidr_block, 8, count.index)
  availability_zone       = data.aws_availability_zones.available.names[count.index]
  map_public_ip_on_launch = true

  tags = {
    Name = "eks-subnet-${count.index}-${local.app_name}"
    "kubernetes.io/cluster/${var.cluster_name}" = "shared"
    "kubernetes.io/role/elb"                    = "1"
  }
}

resource "aws_internet_gateway" "eks_igw" {
  vpc_id = aws_vpc.eks_vpc.id

  tags = {
    Name    = "eks-igw-${local.app_name}"
    TestTag = "ai-pipeline-check"
  }
}

resource "aws_route_table" "eks_route_table" {
  vpc_id = aws_vpc.eks_vpc.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.eks_igw.id
  }

  tags = {
    Name = "eks-route-table-${local.app_name}"
  }
}

resource "aws_route_table_association" "eks_route_table_association" {
  count          = var.subnet_count
  subnet_id      = aws_subnet.eks_subnet[count.index].id
  route_table_id = aws_route_table.eks_route_table.id
}

# Cleanup residual AWS resources (ENIs, ELBs, SGs) left by EKS/K8s.
# Destroy order: EKS Node Group → EKS Cluster → this cleanup → Subnet/IGW → VPC
resource "null_resource" "cleanup_eks_residual" {
  depends_on = [
    aws_subnet.eks_subnet,
    aws_internet_gateway.eks_igw,
  ]

  triggers = {
    vpc_id = aws_vpc.eks_vpc.id
  }

  provisioner "local-exec" {
    when    = destroy
    command = <<-EOT
      echo "=== Waiting for EKS resources to be fully released ==="
      VPC_ID="${self.triggers.vpc_id}"

      # Delete load balancers created by K8s Services
      echo "Cleaning up load balancers..."
      ELBS=$(aws elb describe-load-balancers \
        --query "LoadBalancerDescriptions[?VPCId=='$VPC_ID'].LoadBalancerName" \
        --output text 2>/dev/null || true)
      for elb in $ELBS; do
        [ -z "$elb" ] || [ "$elb" = "None" ] && continue
        echo "Deleting Classic ELB: $elb"
        aws elb delete-load-balancer --load-balancer-name "$elb" 2>/dev/null || true
      done

      ALB_ARNS=$(aws elbv2 describe-load-balancers \
        --query "LoadBalancers[?VpcId=='$VPC_ID'].LoadBalancerArn" \
        --output text 2>/dev/null || true)
      for arn in $ALB_ARNS; do
        [ -z "$arn" ] || [ "$arn" = "None" ] && continue
        echo "Deleting ALB/NLB: $arn"
        aws elbv2 delete-load-balancer --load-balancer-arn "$arn" 2>/dev/null || true
      done

      # Wait and retry loop for ENI cleanup
      echo "Waiting for ENIs to be released..."
      for i in $(seq 1 12); do
        ENIS=$(aws ec2 describe-network-interfaces \
          --filters Name=vpc-id,Values=$VPC_ID \
          --query 'NetworkInterfaces[].NetworkInterfaceId' \
          --output text 2>/dev/null || true)
        if [ -z "$ENIS" ] || [ "$ENIS" = "None" ]; then
          echo "All ENIs cleaned up"
          break
        fi
        echo "Attempt $i/12: Found lingering ENIs, cleaning up..."
        for eni in $ENIS; do
          [ -z "$eni" ] || [ "$eni" = "None" ] && continue
          ATTACH_ID=$(aws ec2 describe-network-interfaces \
            --network-interface-ids "$eni" \
            --query 'NetworkInterfaces[0].Attachment.AttachmentId' \
            --output text 2>/dev/null || true)
          if [ -n "$ATTACH_ID" ] && [ "$ATTACH_ID" != "None" ]; then
            aws ec2 detach-network-interface --attachment-id "$ATTACH_ID" --force 2>/dev/null || true
          fi
          aws ec2 delete-network-interface --network-interface-id "$eni" 2>/dev/null || true
        done
        sleep 15
      done

      # Delete non-default security groups
      echo "Cleaning up security groups..."
      SGS=$(aws ec2 describe-security-groups \
        --filters Name=vpc-id,Values=$VPC_ID \
        --query "SecurityGroups[?GroupName!='default'].GroupId" \
        --output text 2>/dev/null || true)
      for sg in $SGS; do
        [ -z "$sg" ] || [ "$sg" = "None" ] && continue
        echo "Deleting SG: $sg"
        aws ec2 revoke-security-group-ingress --group-id "$sg" \
          --ip-permissions "$(aws ec2 describe-security-groups --group-ids "$sg" \
          --query 'SecurityGroups[0].IpPermissions' --output json 2>/dev/null)" 2>/dev/null || true
        aws ec2 revoke-security-group-egress --group-id "$sg" \
          --ip-permissions "$(aws ec2 describe-security-groups --group-ids "$sg" \
          --query 'SecurityGroups[0].IpPermissionsEgress' --output json 2>/dev/null)" 2>/dev/null || true
        aws ec2 delete-security-group --group-id "$sg" 2>/dev/null || true
      done

      echo "=== Cleanup complete ==="
    EOT
  }
}

resource "aws_eks_cluster" "eks_cluster" {
  name     = var.cluster_name
  role_arn = aws_iam_role.eks_cluster_role.arn

  vpc_config {
    subnet_ids         = aws_subnet.eks_subnet[*].id
    security_group_ids = [aws_security_group.eks_cluster_sg.id]
  }

  depends_on = [
    aws_iam_role_policy_attachment.eks_cluster_role_policy,
    null_resource.cleanup_eks_residual,
  ]
}

resource "aws_eks_node_group" "eks_node_group" {
  cluster_name = aws_eks_cluster.eks_cluster.name
  # instance_types (and other ForceNew attrs) replace the whole node group.
  # create_before_destroy stands up the new group before draining the old one
  # (blue/green, no zero-node window); that requires a generated name, so use
  # a prefix instead of a fixed node_group_name to avoid a name collision.
  node_group_name_prefix = "${var.node_group_name}-"
  node_role_arn          = aws_iam_role.eks_node_group_role.arn
  subnet_ids             = aws_subnet.eks_subnet[*].id

  scaling_config {
    desired_size = var.node_desired_size
    max_size     = var.node_max_size
    min_size     = var.node_min_size
  }

  instance_types = var.instance_types
  capacity_type  = var.capacity_type

  lifecycle {
    create_before_destroy = true
    # Cluster Autoscaler changes desired_size at runtime; don't let terraform reset it.
    ignore_changes = [scaling_config[0].desired_size]
  }

  depends_on = [
    aws_iam_role_policy_attachment.eks_node_group_role_policy,
    aws_iam_role_policy_attachment.eks_node_group_cni_policy,
    aws_iam_role_policy_attachment.eks_node_group_registry_policy,
  ]
}

# OIDC provider for IRSA (only needed by workloads like Cluster Autoscaler that
# assume an IAM role from inside the cluster via a Kubernetes ServiceAccount).
data "tls_certificate" "eks_oidc" {
  count = var.enable_cluster_autoscaler ? 1 : 0
  url   = aws_eks_cluster.eks_cluster.identity[0].oidc[0].issuer
}

resource "aws_iam_openid_connect_provider" "eks_oidc" {
  count           = var.enable_cluster_autoscaler ? 1 : 0
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = [data.tls_certificate.eks_oidc[0].certificates[0].sha1_fingerprint]
  url             = aws_eks_cluster.eks_cluster.identity[0].oidc[0].issuer
}

# Cluster Autoscaler discovers node groups via these ASG tags — the EKS-managed
# node group doesn't set them itself, so tag its underlying ASG directly.
resource "aws_autoscaling_group_tag" "cluster_autoscaler_enabled" {
  count                  = var.enable_cluster_autoscaler ? 1 : 0
  autoscaling_group_name = aws_eks_node_group.eks_node_group.resources[0].autoscaling_groups[0].name

  tag {
    key                 = "k8s.io/cluster-autoscaler/enabled"
    value               = "true"
    propagate_at_launch = false
  }
}

resource "aws_autoscaling_group_tag" "cluster_autoscaler_owned" {
  count                  = var.enable_cluster_autoscaler ? 1 : 0
  autoscaling_group_name = aws_eks_node_group.eks_node_group.resources[0].autoscaling_groups[0].name

  tag {
    key                 = "k8s.io/cluster-autoscaler/${var.cluster_name}"
    value               = "owned"
    propagate_at_launch = false
  }
}


