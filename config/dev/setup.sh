#!/bin/bash
aws eks --region ap-southeast-1 update-kubeconfig --name shoppingapp-dev
kubectl create namespace webapps-dev
kubectl apply -f svc.yml
kubectl apply -f role.yml
kubectl apply -f role.yml
kubectl apply -f sec.yml -n webapps-dev
kubectl describe secret jenkins -n webapps-dev
kubectl create clusterrolebinding jenkins-admin \
  --clusterrole=cluster-admin \
  --serviceaccount=webapps-dev:jenkins