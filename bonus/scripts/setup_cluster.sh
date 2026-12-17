#!/usr/bin/env bash

k3d cluster create \
    --port "80:80@loadbalancer" \
    --port "8888:88@loadbalancer" \
    --port "443:443@loadbalancer"

kubectl apply -f confs/namespaces.yml

kubectl apply -n argocd --server-side --force-conflicts -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml

bash scripts/setup_gitlab.sh

kubectl apply -f confs/Application.yml

