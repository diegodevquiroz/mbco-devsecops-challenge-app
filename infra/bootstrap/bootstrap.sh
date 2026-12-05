#!/usr/bin/env bash
# Bootstrap único (lo ejecuta una persona con Owner sobre la suscripción). Crea lo que Terraform necesita
# antes de su primera ejecución:
#   1. Storage Account del state remoto (sin shared keys, versionado y soft delete), con contenedores
#      tfstate (state, locking por lease) y tfplan (planes revisados entre plan y apply).
#   2. Tres identidades OIDC (App Registration + Service Principal + federated credentials), sin secretos:
#        infra   -> environment:infrastructure y environment:infrastructure-plan (Terraform y bootstrap de AKS)
#        release -> ref:refs/heads/main                                         (push a ACR)
#        deploy  -> environment:production                                      (Helm en su namespace)
#   3. Roles de la identidad infra: Contributor + RBAC Administrator restringido (ABAC) + datos del state.
#      Los roles de release y deploy sobre ACR/AKS los crea Terraform (infra/rbac.tf) con scope mínimo.
#
# Uso (idempotente):
#   az login && az account set --subscription <SUBSCRIPTION_ID>
#   TFSTATE_STORAGE_ACCOUNT=<nombre-unico> ./infra/bootstrap/bootstrap.sh
# Opcionales: GITHUB_OWNER (diegodevquiroz), GITHUB_OWNER_ID y GITHUB_REPO_ID (API de GitHub), LOCATION (brazilsouth), TFSTATE_RESOURCE_GROUP (rg-mbco-tfstate), GITHUB_REPO (mbco-devsecops-challenge-app).
set -euo pipefail

: "${GITHUB_OWNER:=diegodevquiroz}"
: "${TFSTATE_STORAGE_ACCOUNT:?Defina TFSTATE_STORAGE_ACCOUNT (3-24 caracteres, minúsculas y números, único en Azure)}"
LOCATION="${LOCATION:-brazilsouth}"
TFSTATE_RESOURCE_GROUP="${TFSTATE_RESOURCE_GROUP:-rg-mbco-tfstate}"
GITHUB_REPO="${GITHUB_REPO:-mbco-devsecops-challenge-app}"
# GitHub emite el subject con IDs inmutables (owner@id/repo@id): un repo borrado y recreado con el mismo
# nombre no hereda la confianza. Los IDs salen de la API pública (repo privado: definir GITHUB_OWNER_ID y GITHUB_REPO_ID).
if [[ -z "${GITHUB_OWNER_ID:-}" || -z "${GITHUB_REPO_ID:-}" ]]; then
  read -r GITHUB_REPO_ID GITHUB_OWNER_ID < <(curl -fsS "https://api.github.com/repos/${GITHUB_OWNER}/${GITHUB_REPO}" | jq -r '"\(.id) \(.owner.id)"')
fi
[[ "$GITHUB_OWNER_ID" =~ ^[0-9]+$ && "$GITHUB_REPO_ID" =~ ^[0-9]+$ ]] || { echo "No se pudieron obtener los IDs de GitHub" >&2; exit 1; }
REPO="repo:${GITHUB_OWNER}@${GITHUB_OWNER_ID}/${GITHUB_REPO}@${GITHUB_REPO_ID}"

[[ "$TFSTATE_STORAGE_ACCOUNT" =~ ^[a-z0-9]{3,24}$ ]] || { echo "TFSTATE_STORAGE_ACCOUNT inválido" >&2; exit 1; }

SUBSCRIPTION_ID="$(az account show --query id -o tsv)"
TENANT_ID="$(az account show --query tenantId -o tsv)"
SUB_SCOPE="/subscriptions/${SUBSCRIPTION_ID}"
echo "Suscripción: ${SUBSCRIPTION_ID} | Tenant: ${TENANT_ID} | Repo: ${GITHUB_OWNER}/${GITHUB_REPO}"

ensure_role() { # $1 object id, $2 tipo de principal, $3 rol, $4 scope, [$5 condición ABAC]
  if [[ -z "$(az role assignment list --assignee "$1" --role "$3" --scope "$4" --query '[0].id' -o tsv)" ]]; then
    local args=(--assignee-object-id "$1" --assignee-principal-type "$2" --role "$3" --scope "$4" --output none)
    if [[ -n "${5:-}" ]]; then args+=(--condition "$5" --condition-version 2.0); fi
    az role assignment create "${args[@]}"
  fi
}

# --- 1. State remoto ---
az group create --name "$TFSTATE_RESOURCE_GROUP" --location "$LOCATION" --output none
if ! az storage account show --name "$TFSTATE_STORAGE_ACCOUNT" --resource-group "$TFSTATE_RESOURCE_GROUP" --output none 2>/dev/null; then
  az storage account create --name "$TFSTATE_STORAGE_ACCOUNT" --resource-group "$TFSTATE_RESOURCE_GROUP" \
    --location "$LOCATION" --sku Standard_LRS --kind StorageV2 --min-tls-version TLS1_2 \
    --allow-blob-public-access false --allow-shared-key-access false --https-only true --output none
fi
az storage account blob-service-properties update --account-name "$TFSTATE_STORAGE_ACCOUNT" \
  --resource-group "$TFSTATE_RESOURCE_GROUP" --enable-versioning true \
  --enable-delete-retention true --delete-retention-days 30 --output none
STORAGE_ID="$(az storage account show --name "$TFSTATE_STORAGE_ACCOUNT" --resource-group "$TFSTATE_RESOURCE_GROUP" --query id -o tsv)"

# Sin shared keys, quien ejecuta el script necesita acceso de datos para crear los contenedores.
ensure_role "$(az ad signed-in-user show --query id -o tsv)" User "Storage Blob Data Contributor" "$STORAGE_ID"
for container in tfstate tfplan; do
  for _ in $(seq 1 12); do # la propagación de RBAC puede tardar
    az storage container create --name "$container" --account-name "$TFSTATE_STORAGE_ACCOUNT" --auth-mode login --output none 2>/dev/null && break
    sleep 10
  done
  az storage container show --name "$container" --account-name "$TFSTATE_STORAGE_ACCOUNT" --auth-mode login --output none
done

# --- 2. Identidades OIDC ---
ensure_identity() { # $1 display name, $2.. subjects -> imprime "appId objectId"
  local display="$1" app_id sp_id subject name; shift
  app_id="$(az ad app list --display-name "$display" --query '[0].appId' -o tsv)"
  [[ -n "$app_id" ]] || app_id="$(az ad app create --display-name "$display" --query appId -o tsv)"
  sp_id="$(az ad sp list --filter "appId eq '${app_id}'" --query '[0].id' -o tsv)"
  [[ -n "$sp_id" ]] || sp_id="$(az ad sp create --id "$app_id" --query id -o tsv)"
  # Quita las federated credentials de esta identidad cuyo subject ya no se usa (p. ej. formato antiguo sin IDs).
  local existing wanted keep
  while IFS=$'\t' read -r existing subject; do
    [[ -n "$existing" ]] || continue
    keep=false
    for wanted in "$@"; do if [[ "$wanted" == "$subject" ]]; then keep=true; fi; done
    if [[ "$keep" == false ]]; then
      echo "Eliminando federated credential obsoleta: ${subject}" >&2
      az ad app federated-credential delete --id "$app_id" --federated-credential-id "$existing" --output none
    fi
  done < <(az ad app federated-credential list --id "$app_id" --query '[].[id, subject]' -o tsv)
  for subject in "$@"; do
    name="$(echo "${subject#repo:*/}" | sed 's#[^A-Za-z0-9-]#-#g' | cut -c1-120)"
    if [[ -z "$(az ad app federated-credential list --id "$app_id" --query "[?subject=='${subject}'].id" -o tsv)" ]]; then
      az ad app federated-credential create --id "$app_id" --output none --parameters \
        "{\"name\":\"${name}\",\"issuer\":\"https://token.actions.githubusercontent.com\",\"subject\":\"${subject}\",\"audiences\":[\"api://AzureADTokenExchange\"]}"
    fi
  done
  echo "$app_id $sp_id"
}

read -r INFRA_CLIENT_ID INFRA_SP_ID < <(ensure_identity "gh-${GITHUB_REPO}-infra" \
  "${REPO}:environment:infrastructure" "${REPO}:environment:infrastructure-plan")
read -r RELEASE_CLIENT_ID RELEASE_SP_ID < <(ensure_identity "gh-${GITHUB_REPO}-release" "${REPO}:ref:refs/heads/main")
read -r DEPLOY_CLIENT_ID DEPLOY_SP_ID < <(ensure_identity "gh-${GITHUB_REPO}-deploy" "${REPO}:environment:production")

# --- 3. Roles de la identidad infra ---
ensure_role "$INFRA_SP_ID" ServicePrincipal "Contributor" "$SUB_SCOPE"
ensure_role "$INFRA_SP_ID" ServicePrincipal "Storage Blob Data Contributor" "$STORAGE_ID"

# Solo puede asignar/quitar los roles que usa rbac.tf (condición ABAC), nunca Owner u otros.
role_guid() { az role definition list --name "$1" --query '[0].name' -o tsv; }
ALLOWED="$(for r in "AcrPull" "AcrPush" "Reader" \
  "Azure Kubernetes Service Cluster User Role" "Azure Kubernetes Service RBAC Writer" \
  "Azure Kubernetes Service RBAC Cluster Admin"; do role_guid "$r"; done | paste -sd, -)"
CONDITION="((!(ActionMatches{'Microsoft.Authorization/roleAssignments/write'})) OR (@Request[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${ALLOWED}})) AND ((!(ActionMatches{'Microsoft.Authorization/roleAssignments/delete'})) OR (@Resource[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${ALLOWED}}))"
ensure_role "$INFRA_SP_ID" ServicePrincipal "Role Based Access Control Administrator" "$SUB_SCOPE" "$CONDITION"

cat <<MSG

Bootstrap completado. Valores a configurar (son identificadores, no secretos):

GitHub > ${GITHUB_OWNER}/${GITHUB_REPO} > Settings > Secrets and variables > Actions > Variables:
  AZURE_TENANT_ID=${TENANT_ID}
  AZURE_SUBSCRIPTION_ID=${SUBSCRIPTION_ID}
  AZURE_INFRA_CLIENT_ID=${INFRA_CLIENT_ID}
  AZURE_RELEASE_CLIENT_ID=${RELEASE_CLIENT_ID}
  AZURE_DEPLOY_CLIENT_ID=${DEPLOY_CLIENT_ID}
  TFSTATE_RESOURCE_GROUP=${TFSTATE_RESOURCE_GROUP}
  TFSTATE_STORAGE_ACCOUNT=${TFSTATE_STORAGE_ACCOUNT}
  ACR_LOGIN_SERVER=<output acr_login_server de Terraform, tras el primer apply>

infra/production.tfvars:
  release_principal_object_id = "${RELEASE_SP_ID}"
  deploy_principal_object_id  = "${DEPLOY_SP_ID}"

Environments (rama de despliegue: main): infrastructure-plan (sin reviewers), infrastructure y production (Required reviewers).
MSG
