#!/usr/bin/env bash


# kubectl get secret argocd-initial-admin-secret -n argocd -o yaml \
echo "$(kubectl get secret argocd-initial-admin-secret -n argocd -o jsonpath='{.data.password}' | base64 -d)"

kubectl port-forward -n argocd service/argocd-server 8082:443