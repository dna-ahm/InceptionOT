#!/usr/bin/env bash

# 1. Install PostgreSQL 17
helm install external oci://registry-1.docker.io/bitnamicharts/postgresql \
  --namespace gitlab \
  --set auth.username=gitlab \
  --set auth.password=gitlabpass \
  --set auth.database=gitlabhq_production \
  --set primary.persistence.size=5Gi \
  --set primary.resources.requests.memory=512Mi \
  --set primary.extendedConfiguration="max_locks_per_transaction = 256
  shared_buffers = 256MB" \
  --set primary.livenessProbe.timeoutSeconds=10 \
  --set primary.readinessProbe.timeoutSeconds=10

# 2. Install Redis
helm install redis-external oci://registry-1.docker.io/bitnamicharts/redis \
  --namespace gitlab \
  --set architecture=standalone \
  --set auth.password=redispass \
  --set master.persistence.size=2Gi

# 3. Install MinIO (S3 storage)
helm install minio-external oci://registry-1.docker.io/bitnamicharts/minio \
  --namespace gitlab \
  --set global.security.allowInsecureImages=true \
  --set image.repository=bitnamilegacy/minio \
  --set auth.rootUser=minioadmin \
  --set auth.rootPassword=minioadminpass \
  --set defaultBuckets="gitlab-lfs\,gitlab-artifacts\,gitlab-uploads\,gitlab-packages\,gitlab-mr-diffs\,gitlab-terraform-state\,gitlab-pages\,gitlab-ci-secure-files\,git-backups\,tmp" \
  --set persistence.size=5Gi \
  --set console.enabled=false

#required postgres extensions
kubectl exec -it external-postgresql-0 -n gitlab -- env PGPASSWORD=gitlabpass psql -U gitlab -d gitlabhq_production -c "
ALTER USER gitlab WITH SUPERUSER;
CREATE EXTENSION IF NOT EXISTS pg_trgm;
CREATE EXTENSION IF NOT EXISTS btree_gist;
CREATE EXTENSION IF NOT EXISTS amcheck;
"

# PostgreSQL password secret
kubectl create secret generic gitlab-pg-secret -n gitlab \
  --from-literal=password=gitlabpass

# Redis password secret
kubectl create secret generic gitlab-redis-secret -n gitlab \
  --from-literal=password=redispass

# MinIO password secret
kubectl apply -f confs/minIO-secret.yml


# Helm install
helm repo add gitlab https://charts.gitlab.io/
helm repo update

helm upgrade --install gitlab gitlab/gitlab \
  --namespace gitlab \
  --version 10.6.4 \
  -f confs/gitlab-values.yml \
  --timeout 15m

# fill the gitlab repo
bash scripts/create_repo.sh