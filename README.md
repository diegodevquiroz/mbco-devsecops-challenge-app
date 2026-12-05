# miBanco Hello Service: Reto DevSecOps

## 1. Objetivo

Este repositorio entrega de punta a punta, con GitHub Actions, un microservicio Java 21 / Spring Boot que responde `Hola Mibanco Challenge`:

- Infraestructura con Terraform.
- Quality gates.
- Imagen escaneada y publicada en ACR por digest.
- Aprobación manual.
- Despliegue con Helm en AKS (`aks-mbco-reto`, namespace `mbco-reto-ns`).
- Validación E2E con `curl`.

Los workflows de este repo no tienen lógica propia: llaman a los reusable workflows de la plataforma [`mbco-devsecops-challenge-workflows`](https://github.com/diegodevquiroz/mbco-devsecops-challenge-workflows) (`@main`).

## 2. Arquitectura

| Repositorio | Responsabilidad |
|---|---|
| **`mbco-devsecops-challenge-app`** (este) | Código, `Dockerfile`, Terraform (`infra/`), chart Helm (`deploy/`) y los workflows orquestadores |
| `mbco-devsecops-challenge-workflows` | Plataforma: reusable workflows, composite actions y plantillas, versionados con `@main` |

```mermaid
flowchart LR
  subgraph GH[GitHub]
    APP[mbco-devsecops-challenge-app<br/>ci · release · deploy-production · infra]
    PLAT[mbco-devsecops-challenge-workflows<br/>reusable workflows @main]
    APP -- workflow_call --> PLAT
  end
  subgraph AZ[Azure · OIDC, sin secretos]
    ST[(Storage<br/>tfstate · tfplan)]
    ACR[(ACR)]
    subgraph AKS[aks-mbco-reto]
      NGINX[Ingress NGINX] --> SVC[Service] --> POD[Pods 1..3 · HPA]
    end
  end
  PLAT -- Terraform --> ST & ACR & AKS
  PLAT -- push por digest --> ACR
  PLAT -- helm upgrade --> AKS
  ACR -- AcrPull kubelet --> POD
  USER((curl)) --> NGINX
```

## 3. Diagrama CI/CD

```mermaid
flowchart TD
    DEV[Developer] --> PR[Pull Request]
    PR --> CI[Reusable CI<br/>build · CodeQL · Dependency Review · secretos · Checkov]
    CI -->|merge a main| REL[Reusable Release<br/>build · Trivy gate · SBOM]
    REL --> OIDC1[OIDC Release Identity<br/>ref:refs/heads/main]
    OIDC1 --> ACR[Azure Container Registry]
    ACR --> META[release-metadata<br/>imagen@digest + commit]
    META -->|workflow_run| ENV[Environment production]
    ENV --> APPROVAL[Required Reviewers]
    APPROVAL --> OIDC2[OIDC Production Identity<br/>environment:production]
    OIDC2 --> AKS[Azure Kubernetes Service]
    AKS --> HELM[Helm upgrade por digest]
    HELM --> E2E[Validación E2E<br/>HTTP 200 + Hola Mibanco Challenge]
```

Flujo de infraestructura:

```mermaid
flowchart TD
    APP[Application Repository] --> INFRA[infra.yml]
    INFRA --> TF[Reusable terraform-apply<br/>validate · plan]
    TF --> OIDC[OIDC Infrastructure Identity<br/>environment:infrastructure-plan / infrastructure]
    OIDC --> AZURE[Microsoft Entra ID]
    TF -->|plan con cambios| APPROVAL[Environment infrastructure<br/>Required Reviewers]
    APPROVAL --> APPLY[apply del plan guardado]
    APPLY --> RES[Azure Resources<br/>RG · VNet · ACR · AKS · RBAC]
    APPLY --> BOOT[Reusable aks-bootstrap<br/>kubectl get nodes · Ingress NGINX · namespace]
```

## 4. Estructura del repositorio

```text
.github/
  dependabot.yml              # pins de actions, imágenes base, Maven y providers
  workflows/
    ci.yml                    # PR y main: quality gates
    release.yml               # main: imagen -> ACR + release-metadata
    deploy-production.yml     # tras Release o manual: Helm + E2E
    infra.yml                 # Terraform validate/plan/apply/destroy + bootstrap AKS
infra/                        # Terraform (state remoto en Azure Storage)
  backend.tf providers.tf versions.tf main.tf locals.tf variables.tf
  networking.tf acr.tf aks.tf rbac.tf outputs.tf
  production.tfvars           # variables no sensibles (versionadas)
  bootstrap/bootstrap.sh      # configuración única: state, identidades OIDC, roles
deploy/helm/mbco-app/         # Chart: Deployment, Service, Ingress, HPA, NetworkPolicy
  values.yaml                 # defaults seguros
  values-production.yaml      # overrides de producción
  ci/scan-values.yaml         # solo para renderizar en CI (Checkov)
src/                          # Spring Boot (GET /, /health, /actuator/health/*)
Dockerfile  .dockerignore  pom.xml
```

## 5. Workflows

| Workflow | Disparador | Reusable (`@main`) | Identidad OIDC |
|---|---|---|---|
| [`ci.yml`](.github/workflows/ci.yml) | PR y push a `main` | `ci.yml` | Ninguna |
| [`release.yml`](.github/workflows/release.yml) | Push a `main` (excluye docs e `infra/**`) | `release.yml` | Release |
| [`deploy-production.yml`](.github/workflows/deploy-production.yml) | Release OK (`workflow_run`) o manual con digest | `helm-deploy.yml` | Production |
| [`infra.yml`](.github/workflows/infra.yml) | PR, push a `main` (en `infra/**`) o manual | `terraform-apply.yml` + `aks-bootstrap.yml` | Infrastructure |

Todos declaran `permissions: {}` arriba y permisos mínimos por job. No pasan secretos: los IDs llegan como inputs desde GitHub Variables.

**Estrategia de ramas (trunk-based):**
- `main` está protegida: exige PR con revisión y el check `CI` en verde.
- Cada merge genera un release inmutable (tag = SHA del commit).
- Producción solo recibe digests que pasaron el gate.

## 6. Terraform

El código vive en `infra/` y crea:
- `rg-mbco-reto`.
- VNet/subnet.
- ACR Basic con admin deshabilitado.
- AKS `aks-mbco-reto`, con:
  - Azure CNI Overlay + Cilium.
  - Cuentas locales deshabilitadas.
  - Entra ID + Azure RBAC.
  - OIDC issuer y Azure Policy.
- AcrPull para la identidad kubelet.
- Los roles de `rbac.tf`.

| Operación | Cómo | Protección |
|---|---|---|
| fmt + validate | PR que toque `infra/**` | Sin credenciales |
| plan | *Run workflow* → `plan` (o parte de apply/destroy) | Environment `infrastructure-plan`, solo `main` |
| **Crear / actualizar** | Push a `main` en `infra/**`, o *Run workflow* → `apply` | Plan → ⏸ aprobación `infrastructure` → `apply tfplan`. Después corre el bootstrap de AKS |
| **Destruir** | Solo *Run workflow* → `destroy` | `plan -destroy` → ⏸ aprobación `infrastructure` → apply. Nunca es automático |

**State:**
- Backend `azurerm` en el storage creado por `bootstrap.sh` (contenedor `tfstate`, key `mbco-reto/aks.tfstate`).
- Autenticación Entra ID (`use_oidc`, `use_azuread_auth`); el storage no admite shared keys.
- Locking por lease del blob, más `concurrency: infrastructure`.
- Versionado y soft delete de 30 días.

**Plan revisado:**
- Se aplica exactamente el plan aprobado. Si el state cambió desde el plan, Terraform lo rechaza (*stale plan*).
- El plan binario se guarda en el contenedor `tfplan` y no como artefacto, porque los artefactos de un repo público son descargables.
- Se borra tras el apply.

**Nunca se versionan** el state, los planes ni `terraform.tfvars` (ver `.gitignore`).

## 7. Azure

| Recurso | Nombre | Creado por |
|---|---|---|
| Storage del state | `TFSTATE_STORAGE_ACCOUNT` en `rg-mbco-tfstate` | `bootstrap.sh` |
| Identidades OIDC | `gh-mbco-devsecops-challenge-app-{infra,release,deploy}` | `bootstrap.sh` |
| Resource Group | `rg-mbco-reto` (brazilsouth) | Terraform |
| ACR | `acrmbcoreto<sufijo>` | Terraform |
| AKS | `aks-mbco-reto` (1 nodo `Standard_D2s_v5`) | Terraform |
| Ingress NGINX | chart 4.15.1, namespace `ingress-nginx` | `aks-bootstrap` |
| Namespace | `mbco-reto-ns` (Pod Security `restricted`) | `aks-bootstrap` |

## 8. OIDC

GitHub Actions → token OIDC (`id-token: write`) → Microsoft Entra ID (Workload Identity Federation) → token de acceso temporal → Azure. Lo usan `azure/login`, el provider `azurerm` (`ARM_USE_OIDC`) y kubelogin.

No existen `AZURE_CLIENT_SECRET`, contraseñas, certificados ni kubeconfigs guardados en GitHub.

## 9. Federated Credentials

| Identidad | Subject | Usada por |
|---|---|---|
| Release | `repo:diegodevquiroz@131824504/mbco-devsecops-challenge-app@1480241628:ref:refs/heads/main` | `release.yml` (job sin environment) |
| Production | `repo:diegodevquiroz@131824504/mbco-devsecops-challenge-app@1480241628:environment:production` | `deploy-production.yml` |
| Infrastructure | `…:environment:infrastructure` y `…:environment:infrastructure-plan` | `infra.yml` (plan, apply/destroy y bootstrap) |

Issuer `https://token.actions.githubusercontent.com`, audience `api://AzureADTokenExchange`.

GitHub emite el subject con los IDs inmutables del owner y del repo (`owner@id/repo@id`). Así, un repo borrado y recreado con el mismo nombre no hereda la confianza. `bootstrap.sh` obtiene esos IDs de la API de GitHub y elimina las credenciales con subjects que ya no se usan.

Un job solo obtiene el token de la identidad cuyo subject coincide. Por eso Release no puede desplegar y Deploy no puede publicar imágenes.

## 10. RBAC

| Identidad | Azure | Kubernetes (Azure RBAC) |
|---|---|---|
| Release | `AcrPush` + `Reader` sobre el ACR (`az acr login` lee el registry) | — |
| Production | `AKS Cluster User Role`: solo obtiene el kubeconfig | `AKS RBAC Writer` **solo en `mbco-reto-ns`** |
| Infrastructure | `Contributor` (suscripción), `Storage Blob Data Contributor` (state), `RBAC Administrator` **restringido por ABAC** | `AKS RBAC Cluster Admin` (bootstrap) |
| Kubelet de AKS | `AcrPull` sobre el ACR | — |

La condición ABAC limita a la identidad de infraestructura: solo puede asignar o quitar AcrPull, AcrPush, Reader, AKS Cluster User, AKS RBAC Writer y AKS RBAC Cluster Admin. Nunca Owner ni otros roles.

## 11. GitHub Variables

Son identificadores, no secretos (*Settings › Secrets and variables › Actions › Variables*). El repo no usa secrets de Azure.

| Variable | Origen | Usada por |
|---|---|---|
| `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID` | `bootstrap.sh` | Todos |
| `AZURE_RELEASE_CLIENT_ID` | `bootstrap.sh` | `release.yml` |
| `AZURE_DEPLOY_CLIENT_ID` | `bootstrap.sh` | `deploy-production.yml` |
| `AZURE_INFRA_CLIENT_ID` | `bootstrap.sh` | `infra.yml` |
| `TFSTATE_RESOURCE_GROUP`, `TFSTATE_STORAGE_ACCOUNT` | `bootstrap.sh` | `infra.yml` |
| `ACR_LOGIN_SERVER` | `terraform output acr_login_server` | `release.yml`, `deploy-production.yml` |

Además, `infra/production.tfvars` lleva `release_principal_object_id` y `deploy_principal_object_id`. Los imprime `bootstrap.sh` y la validación de Terraform rechaza el placeholder.

## 12. GitHub Environments

Todos están restringidos a la rama `main` (*Deployment branches*).

| Environment | Reviewers | Para qué |
|---|---|---|
| `infrastructure-plan` | No | Fija el subject OIDC del plan y del bootstrap idempotente |
| `infrastructure` | **Sí** | Aprobar apply y destroy de Terraform |
| `production` | **Sí** | Aprobar cada despliegue |

## 13. CI

Se ejecuta en cada PR y en cada push a `main` (mantiene la línea base de Code Scanning). Los jobs corren en paralelo y todos bloquean:

| Control | Herramienta | Política |
|---|---|---|
| Build y tests | Maven 3.9.16 + JUnit + JaCoCo | Tests en verde (artefacto `java-test-results`) |
| SAST | CodeQL `security-extended` | Alertas con `security-severity >= 7.0` |
| SCA | Dependency Review (solo PR) | Dependencias runtime nuevas con vulnerabilidades `high`/`critical` |
| Secretos | Trivy fs (evidencia) + **GitHub Secret Scanning con push protection** | Cualquier secreto (artefacto `secret-reports`) |
| IaC | Checkov: Dockerfile, Terraform y chart Helm renderizado | Cualquier check fallido. Las excepciones se justifican inline (`#checkov:skip`) |

No se usa `continue-on-error`. Los reportes se suben antes de aplicar cada gate.

## 14. Release

En cada merge a `main`:
1. Build y tests.
2. `docker build`: multi-stage, con bases Temurin 21 fijadas por digest.
3. Trivy (gate `CRITICAL,HIGH` con fix, más secretos) y SBOM CycloneDX. Ambos van al artefacto `image-reports`.
4. Login OIDC con la identidad Release y push `:<sha>`.
5. Artefacto `release-metadata` (90 días):

```json
{ "image": "<acr>.azurecr.io/mibanco-hello-service@sha256:…", "digest": "sha256:…", "tag": "…:<sha>",
  "commit": "<sha>", "ref": "refs/heads/main", "repository": "…", "actor": "…",
  "run_id": "…", "run_url": "…", "created_at": "…" }
```

Si el gate falla, la imagen no se publica. Nunca se usa ni se despliega `latest`.

## 15. Deploy

`deploy-production.yml` sigue estos pasos:
1. **Resolver la imagen.**
   - Tras Release (solo si terminó en `success` y por `push`): descarga `release-metadata` de esa ejecución.
   - Exige que `commit` sea igual al `head_sha` de la ejecución y que el digest coincida con la imagen.
2. **Allow-list:** solo `${ACR_LOGIN_SERVER}/mibanco-hello-service@sha256:<64 hex>`. Se rechazan otras imágenes o tags.
3. ⏸ **Aprobación** del environment `production` (concurrencia `deploy-production`, sin cancelar uno en curso).
4. **Helm upgrade por digest:**
   - Login OIDC con la identidad Production.
   - `helm upgrade --install mbco-app deploy/helm/mbco-app -f values-production.yaml --wait --rollback-on-failure`.
   - El chart y los values se toman del commit de la imagen.
5. **Validación:**
   - Rollout y pods `Ready`.
   - Endpoints del Service.
   - HPA dentro del rango 1–3.
   - IP del Ingress.
   - `curl` que exige **HTTP 200** con **`Hola Mibanco Challenge`**.

El chart refuerza la seguridad:
- Rechaza el despliegue si no recibe un digest.
- Contenedor no root (UID 10001) con `readOnlyRootFilesystem`, `drop: [ALL]`, seccomp `RuntimeDefault` y sin token de service account.
- Probes de startup, liveness y readiness, y requests/limits.
- NetworkPolicy que solo admite tráfico desde `ingress-nginx`.

## 16. Rollback

- **Automático:** si el rollout no queda listo, `--rollback-on-failure` vuelve al release anterior de Helm.
- **Manual:** *Actions › Deploy Production › Run workflow* con el `image-digest` de un release anterior. Está en el resumen o en el artefacto `release-metadata` de esa ejecución de Release, o se obtiene con `az acr manifest list-metadata`. Pasa por la misma aprobación y validación E2E.
- En el despliegue manual, el chart se toma de `main`. Si el cambio que hay que revertir está en el chart, se revierte con un PR.

## 17. Destrucción de infraestructura

1. *Actions › Infrastructure › Run workflow* → `action: destroy`.
2. Revisar el plan de destrucción en el resumen del job `Terraform plan (destroy)`.
3. Aprobar el environment `infrastructure`. Se aplica exactamente ese plan.

El storage del state y las identidades (`bootstrap.sh`) quedan fuera de Terraform y sobreviven al destroy. Para eliminarlos se hace manualmente con `az group delete -n rg-mbco-tfstate` y `az ad app delete`.

## 18. Evidencias

| Evidencia | Dónde |
|---|---|
| Plan de Terraform | Resumen del job `Terraform plan` (solo direcciones de recursos) |
| Bootstrap de AKS | Resumen `AKS bootstrap`: nodos, chart de NGINX e IP, Pod Security del namespace |
| CI | Security › Code scanning, check de Dependency Review, artefactos `java-test-results`, `secret-reports`, `iac-reports` |
| Imagen | Artefactos `image-reports` (Trivy JSON/SARIF + SBOM) y `release-metadata` |
| Despliegue y E2E | Artefacto `deployment-evidence`: helm history, pods, service, endpoints, HPA, ingress, `curl -i` y events |

**Validado localmente** (2026-12-05):

| Validación | Resultado |
|---|---|
| `mvn verify` | 3 tests OK |
| `docker build` + `docker run --read-only` | `GET /` → `Hola Mibanco Challenge…`, readiness `UP`, usuario `10001:10001`, JRE 21 |
| Trivy (imagen, política del gate) | 0 hallazgos |
| Trivy (secretos en el repo) | 0 hallazgos |
| `terraform fmt` / `validate` | OK |
| Checkov | Terraform 14 OK / 0 fallidos (17 skips justificados); Dockerfile 8 / 0 (1 skip); chart renderizado 93 / 0 |
| `helm lint` / `helm template` con `values-production.yaml` | OK (HPA 1–3) |
| actionlint y contratos contra los reusables | OK |

**Pendiente de ejecución real:** los workflows en GitHub Actions y todo lo que toca Azure (bootstrap, plan/apply, push a ACR, despliegue y E2E) todavía no se han ejecutado. Cuando corran, aquí van los enlaces a esas ejecuciones.

## 19. Troubleshooting

| Síntoma | Causa probable | Acción |
|---|---|---|
| `AADSTS700213` / `No matching federated identity record` | El subject no coincide: formato sin IDs (`owner@id/repo@id`), rama distinta de `main`, environment mal escrito o client ID de otra identidad | Comparar el subject del error con la sección 9, volver a ejecutar `bootstrap.sh` y revisar la variable `AZURE_*_CLIENT_ID` del workflow |
| `terraform init` → 403 en el storage | `Storage Blob Data Contributor` propagándose o `TFSTATE_*` incorrectas | Esperar unos minutos y revisar las variables |
| Plan rechaza `*_principal_object_id` | Siguen los placeholders en `production.tfvars` | Copiar los object IDs que imprime `bootstrap.sh` |
| `Saved plan is stale` | El state cambió entre el plan y la aprobación | Volver a ejecutar el workflow |
| `az acr login` → `AuthorizationFailed` | Falta `Reader` sobre el ACR o se está propagando | Revisar `release_acr_reader` en `rbac.tf` |
| `Forbidden` en kubectl/helm | Rol AKS RBAC faltante o propagándose (~5 min) | Revisar `rbac.tf`. El namespace debe existir (bootstrap) |
| Release falla en *Enforce vulnerability policy* | CVE HIGH/CRITICAL con fix en la imagen | Revisar `image-reports` y actualizar la base o la dependencia |
| `ImagePullBackOff` | Digest inexistente o AcrPull del kubelet sin asignar | `az acr manifest list-metadata`; revisar `aks_acr_pull` |
| E2E sin IP de Ingress | LB de NGINX sin aprovisionar | Revisar el job `AKS bootstrap` y `kubectl get svc -n ingress-nginx` |

## 20. Decisiones técnicas

- **Monorepo de entrega (app + infra + chart) y plataforma aparte:** la app versiona todo lo que despliega. La plataforma es genérica y versionada (`@main`), reutilizable por otros microservicios desde `workflows-template/`.
- **Tres identidades OIDC:** cada etapa tiene el mínimo privilegio y un subject distinto. Un workflow comprometido en una etapa no puede actuar en otra.
- **Plan e identidad de infraestructura compartidos:** el plan corre sin aprobación (`infrastructure-plan`) con la misma identidad que el apply. Un endurecimiento posible es una cuarta identidad, solo `Reader` + state, para el plan.
- **Bootstrap de AKS sin segunda aprobación:** es idempotente y no destructivo, y solo corre tras un apply aprobado o un push revisado a `main`.
- **ACR Basic y AKS Free:** coste mínimo. Las funciones Premium (cuarentena, retention, private endpoints) se dejaron fuera y su skip en Checkov está justificado inline.
- **API server y ACR públicos:** los runners hospedados no tienen IPs fijas. El acceso se protege con Entra ID + Azure RBAC y sin cuentas locales. La evolución natural son runners self-hosted dentro de la VNet.
- **Temurin 21 sobre Ubuntu Noble en vez de Alpine:** con Noble, el gate sale con 0 hallazgos. Dependabot no salta de Java 21 LTS ni de Maven 3.9.
- **Ingress NGINX:** lo exige el reto. El proyecto upstream está retirado y el chart va fijado en 4.15.1. A futuro conviene migrar a Gateway API o a *application routing* de AKS.
- **`release` → `deploy-production` por `workflow_run`:** separa la construcción del despliegue y permite redeploy o rollback por digest sin reconstruir la imagen.

## Desarrollo local

```bash
mvn verify
docker build -t mibanco-hello-service .
docker run --rm -p 8080:8080 --read-only --tmpfs /tmp mibanco-hello-service
curl localhost:8080/
```
