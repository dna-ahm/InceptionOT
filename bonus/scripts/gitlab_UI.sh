#!/usr/bin/env bash
echo "available at http://localhost:8080"
echo "password: "
kubectl get secret gitlab-gitlab-initial-root-password -n gitlab -o jsonpath="{.data.password}" | base64 --decode ; echo
echo "username: root"

kubectl port-forward svc/gitlab-webservice-default -n gitlab 8080:8181

