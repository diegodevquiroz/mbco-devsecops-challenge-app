# miBanco Hello Service: Reto DevSecOps

Microservicio Java 21 / Spring Boot que responde `Hola Mibanco Challenge`. Se entrega de punta a punta con GitHub Actions: infraestructura con Terraform, quality gates, imagen escaneada en ACR, aprobación y despliegue con Helm en AKS (`aks-mbco-reto`, namespace `mbco-reto-ns`), y al final una validación automática con curl.

## Arquitectura

```mermaid
flowchart LR
  subgraph GH[GitHub]
    INFRA[mbco-devsecops-challenge-infra<br/>infra.yml]
    APP[mbco-devsecops-challenge-app<br/>pr.yml · release.yml · deploy-prod.yml]
    PLAT[mbco-devsecops-challenge-workflows<br/>reusable workflows @v1]
    INFRA -- workflow_call --> PLAT
    APP -- workflow_call --> PLAT
  end
  subgraph AZ[Azure · OIDC, sin secretos]
    ST[(Storage<br/>tfstate)]
    ACR[(ACR)]
    subgraph AKS[aks-mbco-reto]
      NGINX[Ingress NGINX] --> SVC[Service] --> POD[Pods 1..3 · HPA]
    end
  end
  INFRA -- Terraform --> ST & ACR & AKS
  APP -- push por digest --> ACR
  APP -- helm upgrade --> AKS
  ACR -- AcrPull --> POD
  USER((curl)) --> NGINX
```

| Repositorio | Responsabilidad |
|---|---|
| [`mbco-devsecops-challenge-infra`](https://github.com/diegodevquiroz/mbco-devsecops-challenge-infra) | Terraform (RG, VNet, ACR, AKS, RBAC), el bootstrap de OIDC/state y `infra.yml` |
| **`mbco-devsecops-challenge-app`** (este) | Código, `Dockerfile`, chart Helm en `deploy/` y los workflows orquestadores |
| [`mbco-devsecops-challenge-workflows`](https://github.com/diegodevquiroz/mbco-devsecops-challenge-workflows) | Plataforma: reusable workflows y composite actions versionados (`@v1`) |

Los workflows de la app no tienen lógica propia: solo **orquestan** los workflows reutilizables de la plataforma.

## Flujo de ejecución

| # | Workflow | Disparador | Etapas |
|---|---|---|---|
| 1 | `infra.yml` (repo infra) | PR / push a `main` | PR: `fmt`/`validate` + Checkov. En `main`: Checkov → **plan** → ⏸ aprobación `production` → **apply** del plan guardado → bootstrap de AKS (`kubectl get nodes`, Ingress NGINX con Helm, namespace `mbco-reto-ns`) |
| 2 | [`pr.yml`](.github/workflows/pr.yml) (CI) | PR / push a `main` | Build Maven 3.9.16 + tests + JaCoCo · CodeQL · Dependency Review · Checkov (Dockerfile + chart renderizado) |
| 3 | [`release.yml`](.github/workflows/release.yml) | push a `main` | Build + tests → `docker build` → Trivy (gate) → login a ACR por OIDC → push `:<sha>` → digest `sha256` publicado como artefacto `image-metadata` |
| 4 | [`deploy-prod.yml`](.github/workflows/deploy-prod.yml) | Release OK (`workflow_run`) o manual con digest | Resolver y validar el digest → ⏸ aprobación `production` → `helm upgrade --install` por digest → validación E2E |

**Estrategia de ramas (trunk-based):**
- `main` está protegida: exige PR con revisión y los checks de `CI` en verde.
- El trabajo se hace en ramas `feature/*`.
- Cada merge a `main` genera un release inmutable (tag = SHA del commit).
- Producción solo recibe digests que pasaron el gate y requiere aprobación manual.

## Quality / Security Gates

| Control | Herramienta | Evento | Política (bloquea el pipeline) |
|---|---|---|---|
| SAST | GitHub CodeQL (`security-extended`) | PR, push `main` | Alertas con `security-severity >= 7.0` (high/critical) |
| SCA | GitHub Dependency Review | PR | Dependencias nuevas con vulnerabilidades `high` o `critical` |
| Secret scanning | GitHub Secret Scanning + push protection | push | El push con el secreto se rechaza antes de llegar al repo |
| IaC | Checkov | PR (app e infra), `main` (infra) | Cualquier check fallido. Las excepciones se justifican inline (`#checkov:skip=...`) |
| Contenedor | Trivy (imagen) | Release | Cualquier vulnerabilidad `CRITICAL`/`HIGH` con fix disponible, o un secreto en la imagen: la imagen **no se publica** |

No se usa `continue-on-error`. Los reportes (SARIF/JSON y SBOM CycloneDX) se suben como artefactos antes de aplicar cada gate. Trivy fs no se ejecuta porque duplicaría a Dependency Review y Secret Scanning.

## Seguridad de la entrega

- **OIDC en todos los workflows:** no hay client secrets ni credenciales de ACR o kubeconfig guardadas. AKS tiene las cuentas locales deshabilitadas y usa Entra ID + Azure RBAC (kubelogin).
- **Dos identidades con mínimo privilegio:**

  | Identidad | Federated credentials | Permisos |
  |---|---|---|
  | `gh-mbco-devsecops-challenge-infra` | `ref:refs/heads/main`, `environment:production` | Contributor; RBAC Administrator **restringido por ABAC** a 6 roles; datos del state; AKS RBAC Cluster Admin |
  | `gh-mbco-devsecops-challenge-app` | `ref:refs/heads/main`, `environment:production` | AcrPush + Reader sobre el ACR; AKS Cluster User; **AKS RBAC Writer solo en `mbco-reto-ns`** |

- **Supply chain:**
  - Actions fijadas a SHA completo e imágenes base fijadas por digest.
  - Despliegue **solo por digest**: el chart rechaza tags.
  - Dependabot mantiene los pins actualizados.
- **Kubernetes:**
  - Usuario no root (UID 10001), `readOnlyRootFilesystem`, `drop: [ALL]`, seccomp `RuntimeDefault` y sin token de service account.
  - Pod Security Admission `restricted` en el namespace.
  - NetworkPolicy que solo admite tráfico desde Ingress NGINX.
- **Concurrencia:** un solo Terraform y un solo despliegue de producción a la vez (`cancel-in-progress: false`).

## Puesta en marcha (una vez)

1. **Bootstrap de Azure** (desde el repo infra, con Owner de la suscripción). Crea el storage del state, las dos identidades OIDC y los roles. Al terminar imprime los valores que hay que configurar en GitHub.
   ```bash
   GITHUB_OWNER=diegodevquiroz TFSTATE_STORAGE_ACCOUNT=<nombre-unico> ./infra/bootstrap/bootstrap.sh
   ```
2. **Plataforma:** publicar el tag `v1` en `mbco-devsecops-challenge-workflows`. Los consumidores lo referencian como `@v1`.
3. **GitHub, en ambos repos:**
   - Environment `production` con *Required reviewers* y rama permitida `main`.
   - Secret Scanning y push protection activados.
   - En la app, protección de `main` con los checks de `CI` requeridos.
4. **Repo infra:**
   - Secrets `AZURE_CLIENT_ID`, `AZURE_TENANT_ID` y `AZURE_SUBSCRIPTION_ID`.
   - Variables `TFSTATE_RESOURCE_GROUP` y `TFSTATE_STORAGE_ACCOUNT`.
   - Completar `app_principal_object_id` en `infra/terraform/production.tfvars`.
   - Hacer push a `main` y aprobar el apply.
5. **Repo app:**
   - Secrets `AZURE_*`, con el client ID de la identidad **app**.
   - Variable `ACR_LOGIN_SERVER`, con el output `acr_login_server` de Terraform.

| Nombre | Tipo | Repo | Origen |
|---|---|---|---|
| `AZURE_CLIENT_ID` | secret | infra / app | Salida de `bootstrap.sh`: es una identidad distinta por repo |
| `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID` | secret | infra / app | Salida de `bootstrap.sh` |
| `TFSTATE_RESOURCE_GROUP`, `TFSTATE_STORAGE_ACCOUNT` | variable | infra | Salida de `bootstrap.sh` |
| `ACR_LOGIN_SERVER` | variable | app | `terraform output acr_login_server` |

## Cómo ejecutar los workflows

- **Infraestructura:** push a `main` del repo infra que toque `infra/**`, o *Run workflow* en `Infrastructure`. Revisa el plan en el resumen del job y aprueba el environment.
- **CI:** se ejecuta solo en cada PR. El merge queda bloqueado si falla algún gate.
- **Release y despliegue:** al hacer merge a `main` se ejecuta `Release`. Si termina bien, `Deploy Production` queda en espera de aprobación.
- **Redeploy o rollback:** *Run workflow* en `Deploy Production` con un `image-digest` ya publicado en ACR (está en el resumen o en el artefacto `image-metadata` de cada Release).

## Validaciones y evidencias

**Automáticas en `deploy-prod.yml`:**
- Rollout de Helm (`--wait --rollback-on-failure`).
- Pods `Ready`.
- Endpoints del Service.
- HPA dentro del rango 1–3.
- IP pública del Ingress.
- `curl` que exige **HTTP 200** y el texto **`Hola Mibanco Challenge`**, con reintentos.

Si alguna falla, el job termina en error y deja describe, events y logs.

| Evidencia | Dónde |
|---|---|
| Plan de Terraform | Resumen del job `Terraform plan` (el plan binario es un artefacto de 1 día) |
| Bootstrap de AKS | Resumen `AKS bootstrap`: nodos, chart de NGINX con su IP y Pod Security del namespace |
| Gates de PR | Security › Code scanning, check de Dependency Review, artefacto `iac-reports` (Checkov) |
| Imagen | Artefacto `image-reports` (Trivy JSON/SARIF + SBOM) y resumen con tag y digest |
| Despliegue y E2E | Artefacto `deployment-evidence`: recursos, pods, service, endpoints, HPA, ingress, `curl -i` y events |

**Validado localmente** (2026-12-04):

| Validación | Resultado |
|---|---|
| `mvn verify` | 2 clases de test OK |
| `docker build` + `docker run --read-only` | `GET /` → `Hola Mibanco Challenge [200]`, `uid=10001` |
| Trivy (imagen) | 0 hallazgos con la política del gate |
| Checkov | Dockerfile 8/8 (1 skip justificado); chart renderizado 93/93 |
| `helm lint` / `helm template` | OK. El render falla, como debe, con digest vacío o con un tag |
| actionlint | OK en los tres repos |

**Pendiente de ejecución real:** Terraform plan/apply, el despliegue y el E2E en Azure no se han ejecutado todavía. Cuando corran, aquí van los enlaces a esas ejecuciones.

## Troubleshooting

| Síntoma | Causa probable | Acción |
|---|---|---|
| `AADSTS70021: No matching federated identity record` | El subject OIDC no coincide (rama distinta de `main` o environment con otro nombre) | Ejecutar desde `main`. Revisar las federated credentials de la identidad |
| `terraform init` → 403 en el storage | Falta propagar `Storage Blob Data Contributor` o la variable está mal | Esperar unos minutos y revisar `TFSTATE_*` |
| `Forbidden` en kubectl/helm | Rol AKS RBAC faltante o propagándose | Comprobar los roles de `rbac.tf`. La propagación puede tardar ~5 min |
| Release falla en "Enforce vulnerability policy" | La imagen tiene CVE HIGH/CRITICAL con fix | Revisar `image-reports`, subir la versión de la base o de la dependencia |
| `ImagePullBackOff` | Digest inexistente o AcrPull del kubelet sin asignar | `az acr manifest list-metadata`; revisar `aks_acr_pull` |
| E2E sin IP de Ingress | El LB de NGINX no está aprovisionado | Revisar el job `AKS bootstrap` y `kubectl get svc -n ingress-nginx` |

## Trade-offs

- **ACR Basic y AKS Free:** coste mínimo. Las funciones Premium (cuarentena, retention, geo-replicación) se dejaron fuera y su skip en Checkov está justificado.
- **API server y ACR públicos:** los runners hospedados de GitHub no tienen IPs fijas. El acceso se protege con Entra ID + Azure RBAC y sin cuentas locales. Los runners self-hosted dentro de la VNet son la evolución natural.
- **Base Ubuntu Noble en vez de Alpine:** al fijar el digest, Alpine traía CVE HIGH corregibles (busybox, openssl) que bloqueaban el gate. Noble salió con 0 hallazgos.
- **Ingress NGINX:** lo exige el reto. El proyecto upstream está retirado y el chart va fijado en la versión 4.15.1. A futuro conviene migrar a Gateway API o a *application routing* de AKS.
- **Pipelines separados `release` → `deploy-prod` (`workflow_run`):** separan la construcción del despliegue y permiten redeploy o rollback por digest sin reconstruir la imagen.

## Desarrollo local

```bash
mvn verify                                   # build + tests + cobertura (target/site/jacoco)
docker build -t mibanco-hello-service .
docker run --rm -p 8080:8080 --read-only --tmpfs /tmp mibanco-hello-service
curl localhost:8080/                         # Hola Mibanco Challenge
```

Endpoints: `GET /` (mensaje), `GET /health` y `GET /actuator/health/{liveness,readiness}` (probes).
