#!/usr/bin/env bash

kubectl get secret gitlab-gitlab-initial-root-password -n gitlab -o jsonpath="{.data.password}" | base64 --decode ; echo

kubectl port-forward svc/gitlab-webservice-default -n gitlab 8080:8181

#available at http://localhost:8080