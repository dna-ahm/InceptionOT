#!/usr/bin/env bash

echo "available at http://localhost:8082"
echo "password:"

echo "$(kubectl get secret argocd-initial-admin-secret -n argocd -o jsonpath='{.data.password}' | base64 -d)"
echo "username: admin"

kubectl port-forward -n argocd service/argocd-server 8082:443
