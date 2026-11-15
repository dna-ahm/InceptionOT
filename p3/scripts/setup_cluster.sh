#!/usr/bin/env bash

k3d cluster create --port "8888:80@loadbalancer"

kubectl apply -f confs/namespaces.yml

kubectl apply -n argocd --server-side --force-conflicts -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml

kubectl apply -f confs/Application.yml

