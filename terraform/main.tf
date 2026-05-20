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

  # Clean up residual AWS-managed resources (ELBs, ENIs, SGs) left behind
  # by EKS/Kubernetes before VPC deletion to avoid DependencyViolation errors.
  provisioner "local-exec" {
    when    = destroy
    command = <<-EOT
      echo "=== Cleaning up residual resources in VPC ${self.id} ==="

      # 1. Delete Classic Load Balancers created by K8s Services
      echo "Checking for Classic Load Balancers..."
      ELBS=$(aws elb describe-load-balancers \
        --query "LoadBalancerDescriptions[?VPCId=='${self.id}'].LoadBalancerName" \
        --output text 2>/dev/null || true)
      for elb in $ELBS; do
        [ -z "$elb" ] || [ "$elb" = "None" ] && continue
        echo "Deleting Classic ELB: $elb"
        aws elb delete-load-balancer --load-balancer-name "$elb" 2>/dev/null || true
      done

      # 2. Delete ALB/NLB Load Balancers
      echo "Checking for ALB/NLB Load Balancers..."
      ALB_ARNS=$(aws elbv2 describe-load-balancers \
        --query "LoadBalancers[?VpcId=='${self.id}'].LoadBalancerArn" \
        --output text 2>/dev/null || true)
      for arn in $ALB_ARNS; do
        [ -z "$arn" ] || [ "$arn" = "None" ] && continue
        echo "Deleting ALB/NLB: $arn"
        aws elbv2 delete-load-balancer --load-balancer-arn "$arn" 2>/dev/null || true
      done

      # Wait for LB deletion to propagate
      echo "Waiting 60s for load balancer cleanup..."
      sleep 60

      # 3. Detach and delete lingering ENIs
      echo "Cleaning up ENIs..."
      ENIS=$(aws ec2 describe-network-interfaces \
        --filters Name=vpc-id,Values=${self.id} \
        --query 'NetworkInterfaces[].NetworkInterfaceId' \
        --output text 2>/dev/null || true)
      for eni in $ENIS; do
        [ -z "$eni" ] || [ "$eni" = "None" ] && continue
        echo "Processing ENI: $eni"
        ATTACH_ID=$(aws ec2 describe-network-interfaces \
          --network-interface-ids "$eni" \
          --query 'NetworkInterfaces[0].Attachment.AttachmentId' \
          --output text 2>/dev/null || true)
        if [ -n "$ATTACH_ID" ] && [ "$ATTACH_ID" != "None" ]; then
          aws ec2 detach-network-interface --attachment-id "$ATTACH_ID" --force 2>/dev/null || true
          sleep 5
        fi
        aws ec2 delete-network-interface --network-interface-id "$eni" 2>/dev/null || true
      done

      # 4. Delete non-default Security Groups
      echo "Cleaning up Security Groups..."
      SGS=$(aws ec2 describe-security-groups \
        --filters Name=vpc-id,Values=${self.id} \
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

      # 5. Detach and delete remaining Internet Gateways
      echo "Cleaning up Internet Gateways..."
      IGWS=$(aws ec2 describe-internet-gateways \
        --filters Name=attachment.vpc-id,Values=${self.id} \
        --query 'InternetGateways[].InternetGatewayId' \
        --output text 2>/dev/null || true)
      for igw in $IGWS; do
        [ -z "$igw" ] || [ "$igw" = "None" ] && continue
        echo "Detaching and deleting IGW: $igw"
        aws ec2 detach-internet-gateway --internet-gateway-id "$igw" --vpc-id "${self.id}" 2>/dev/null || true
        aws ec2 delete-internet-gateway --internet-gateway-id "$igw" 2>/dev/null || true
      done

      # 6. Delete remaining subnets
      echo "Cleaning up subnets..."
      SUBNETS=$(aws ec2 describe-subnets \
        --filters Name=vpc-id,Values=${self.id} \
        --query 'Subnets[].SubnetId' \
        --output text 2>/dev/null || true)
      for subnet in $SUBNETS; do
        [ -z "$subnet" ] || [ "$subnet" = "None" ] && continue
        echo "Deleting subnet: $subnet"
        aws ec2 delete-subnet --subnet-id "$subnet" 2>/dev/null || true
      done

      # 7. Delete non-main route tables
      echo "Cleaning up route tables..."
      RTS=$(aws ec2 describe-route-tables \
        --filters Name=vpc-id,Values=${self.id} \
        --query "RouteTables[].RouteTableId" \
        --output text 2>/dev/null || true)
      for rt in $RTS; do
        [ -z "$rt" ] || [ "$rt" = "None" ] && continue
        ASSOCS=$(aws ec2 describe-route-tables --route-table-ids "$rt" \
          --query 'RouteTables[0].Associations[?!Main].RouteTableAssociationId' \
          --output text 2>/dev/null || true)
        for assoc in $ASSOCS; do
          [ -z "$assoc" ] || [ "$assoc" = "None" ] && continue
          aws ec2 disassociate-route-table --association-id "$assoc" 2>/dev/null || true
        done
        aws ec2 delete-route-table --route-table-id "$rt" 2>/dev/null || true
      done

      echo "=== VPC cleanup complete ==="
    EOT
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
    Name = "eks-igw-${local.app_name}"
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

resource "aws_eks_cluster" "eks_cluster" {
  name     = var.cluster_name
  role_arn = aws_iam_role.eks_cluster_role.arn

  vpc_config {
    subnet_ids         = aws_subnet.eks_subnet[*].id
    security_group_ids = [aws_security_group.eks_cluster_sg.id]
  }

  depends_on = [
    aws_iam_role_policy_attachment.eks_cluster_role_policy,
  ]
}

resource "aws_eks_node_group" "eks_node_group" {
  cluster_name    = aws_eks_cluster.eks_cluster.name
  node_group_name = var.node_group_name
  node_role_arn   = aws_iam_role.eks_node_group_role.arn
  subnet_ids      = aws_subnet.eks_subnet[*].id

  scaling_config {
    desired_size = var.node_desired_size
    max_size     = var.node_max_size
    min_size     = var.node_min_size
  }

  instance_types = var.instance_types

  depends_on = [
    aws_iam_role_policy_attachment.eks_node_group_role_policy,
    aws_iam_role_policy_attachment.eks_node_group_cni_policy,
    aws_iam_role_policy_attachment.eks_node_group_registry_policy,
  ]
}

resource "aws_dynamodb_table" "terraform_lock" {
  name           = "terraform-lock"
  billing_mode   = "PAY_PER_REQUEST"
  hash_key       = "LockID"

  attribute {
    name = "LockID"
    type = "S"
  }

  tags = {
    Name = "terraform-lock"
  }
}
