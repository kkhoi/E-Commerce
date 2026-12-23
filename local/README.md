# local/

Source for running things **locally** with Docker Compose. Nothing here is used by the
Jenkins/ArgoCD/EKS pipelines — the deployed manifests live in [../kustomize/base/](../kustomize/base/).

| File | Purpose |
|------|---------|
| [docker-compose.jenkins.yml](docker-compose.jenkins.yml) | Runs the custom Jenkins controller (built from [../jenkins/Dockerfile](../jenkins/Dockerfile)) on `localhost:8080`. |
| [docker-compose.yml](docker-compose.yml) | Runs the Online Boutique services + Redis locally (frontend on `localhost:8000`). |

## Usage

```bash
# Jenkins controller
docker compose -f local/docker-compose.jenkins.yml up -d --build

# Online Boutique
docker compose -f local/docker-compose.yml up -d
```

Notes:
- `docker-compose.yml` references images by bare name (`frontend`, `cartservice`, ...). The app source
  lives on the per-service branches, so build each image from its branch first
  (e.g. `docker build -t frontend .` on the `frontend` branch) or change `image:` to `khoi2010/<svc>:<tag>`.
- `docker-compose.yml` has no `shoppingassistantservice`; the frontend's assistant feature will not work locally.
